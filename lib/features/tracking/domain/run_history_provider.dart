import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/utils/crash_reporter.dart';
import '../../auth/domain/user_entity.dart';
import '../../auth/presentation/auth_providers.dart';
import '../data/run_storage_service.dart';
import 'run_summary_entity.dart';

/// Immutable state containing all recorded and synced runs for the runner.
/// [runs] is always maintained in descending order by [RunSummaryEntity.endedAt].
@immutable
class RunHistoryState {
  final List<RunSummaryEntity> runs;
  final bool isLoading;
  final int pendingSyncCount;

  const RunHistoryState({
    this.runs = const [],
    this.isLoading = false,
    this.pendingSyncCount = 0,
  });

  double get totalDistanceKm =>
      runs.fold(0.0, (acc, r) => acc + r.distanceKm);

  double get weeklyDistanceKm {
    final now = DateTime.now();
    final startOfWeek = DateTime(now.year, now.month, now.day)
        .subtract(Duration(days: now.weekday - 1));
    return runs
        .where((r) => r.endedAt.isAfter(startOfWeek))
        .fold(0.0, (acc, r) => acc + r.distanceKm);
  }

  int get weeklyRunsCount {
    final now = DateTime.now();
    final startOfWeek = DateTime(now.year, now.month, now.day)
        .subtract(Duration(days: now.weekday - 1));
    return runs.where((r) => r.endedAt.isAfter(startOfWeek)).length;
  }

  /// Already sorted descending by [RunSummaryEntity.endedAt] on state mutation.
  List<RunSummaryEntity> get recentRuns => runs;

  RunHistoryState copyWith({
    List<RunSummaryEntity>? runs,
    bool? isLoading,
    int? pendingSyncCount,
  }) {
    return RunHistoryState(
      runs: runs ?? this.runs,
      isLoading: isLoading ?? this.isLoading,
      pendingSyncCount: pendingSyncCount ?? this.pendingSyncCount,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is RunHistoryState &&
        other.isLoading == isLoading &&
        other.pendingSyncCount == pendingSyncCount &&
        listEquals(other.runs, runs);
  }

  @override
  int get hashCode => Object.hash(
        Object.hashAll(runs),
        isLoading,
        pendingSyncCount,
      );
}

class RunHistoryNotifier extends Notifier<RunHistoryState> {
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;

  RunStorageService get _storage => ref.read(runStorageServiceProvider);

  String? get _currentUserId => ref.read(authStateProvider).value?.id;

  bool _isFlutterBindingInitialized() {
    try {
      ServicesBinding.instance;
      return true;
    } catch (_) {
      return false;
    }
  }

  List<RunSummaryEntity> _sortedDescending(Iterable<RunSummaryEntity> items) {
    final sorted = List<RunSummaryEntity>.from(items)
      ..sort((a, b) => b.endedAt.compareTo(a.endedAt));
    return List<RunSummaryEntity>.unmodifiable(sorted);
  }

  @override
  RunHistoryState build() {
    // 1. Initialize persistent storage and cloud sync asynchronously
    Future.microtask(() {
      if (!ref.mounted) return;
      _initializePersistence();
    });

    // 2. Listen to auth changes: clear state on sign-out and load/sync on sign-in
    ref.listen<AsyncValue<UserEntity?>>(authStateProvider, (prev, next) {
      if (next.isLoading) return;
      final prevUserId = prev?.value?.id;
      final nextUser = next.value;

      if (nextUser == null) {
        // Clear in-memory runs immediately on sign-out so accounts never leak data
        state = const RunHistoryState(runs: [], pendingSyncCount: 0);
        return;
      }

      if (prevUserId != nextUser.id) {
        _loadAndSyncForUser(nextUser.id);
      }
    });

    // 3. Listen to network connectivity restoration to sync any pending runs
    _listenToConnectivity();

    return const RunHistoryState();
  }

  void _listenToConnectivity() {
    ref.onDispose(() {
      _connectivitySub?.cancel();
      _connectivitySub = null;
    });

    if (!_isFlutterBindingInitialized()) {
      return;
    }

    try {
      _connectivitySub?.cancel();
      _connectivitySub = Connectivity().onConnectivityChanged.listen(
        (results) {
          if (!ref.mounted) return;
          final hasConnection = results.any((r) => r != ConnectivityResult.none);
          if (hasConnection) {
            if (kDebugMode) {
              debugPrint('[RunHistoryNotifier] Network restored, syncing pending runs...');
            }
            syncPending();
          }
        },
        onError: (Object e, StackTrace st) {
          if (kDebugMode) {
            debugPrint('[RunHistoryNotifier] Connectivity stream error: $e');
          }
          AppCrashReporter.recordError(e, st, reason: 'connectivity_stream_error');
        },
      );
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[RunHistoryNotifier] Connectivity listener skipped in environment: $e');
      }
    }
  }

  Future<void> _initializePersistence() async {
    if (!ref.mounted) return;
    final userId = _currentUserId;
    final storage = _storage;

    try {
      final localRuns = await storage.loadLocalRuns(userId: userId);
      if (!ref.mounted || _currentUserId != userId) return;

      final pendingIds = await storage.getPendingSyncRunIds(userId: userId);
      if (!ref.mounted || _currentUserId != userId) return;

      // Merge any runs added in-memory before local load finished
      final byId = <String, RunSummaryEntity>{
        for (final r in localRuns) r.runId: r,
        for (final r in state.runs) r.runId: r,
      };

      state = state.copyWith(
        runs: _sortedDescending(byId.values),
        pendingSyncCount: pendingIds.length,
      );

      if (userId != null && userId.isNotEmpty) {
        await _syncWithFirestore(userId);
      }
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[RunHistoryNotifier] Error initializing persistence: $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'run_history_init_persistence_error');
    }
  }

  Future<void> _loadAndSyncForUser(String userId) async {
    if (!ref.mounted) return;
    final storage = _storage;

    try {
      state = state.copyWith(isLoading: true);
      final localRuns = await storage.loadLocalRuns(userId: userId);
      if (!ref.mounted || _currentUserId != userId) return;

      final pendingIds = await storage.getPendingSyncRunIds(userId: userId);
      if (!ref.mounted || _currentUserId != userId) return;

      state = RunHistoryState(
        runs: _sortedDescending(localRuns),
        isLoading: false,
        pendingSyncCount: pendingIds.length,
      );

      await _syncWithFirestore(userId);
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[RunHistoryNotifier] Error loading user runs ($userId): $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'run_history_load_user_error');
      if (ref.mounted && _currentUserId == userId) {
        state = state.copyWith(isLoading: false);
      }
    }
  }

  Future<void> _syncWithFirestore(String? userId) async {
    if (!ref.mounted) return;
    if (userId == null || userId.trim().isEmpty || userId.trim() == 'anonymous') {
      return;
    }
    final storage = _storage;

    try {
      // 1. Upload any runs queued locally while offline
      await storage.syncPendingRuns(userId: userId);
      if (!ref.mounted || _currentUserId != userId) return;

      // 2. Fetch runs from Firestore (also persists locally in one batch write,
      //    preserving local imageBytes and un-synced pending local runs)
      final cloudRuns = await storage.fetchUserRunsFromFirestore(userId: userId);
      if (!ref.mounted || _currentUserId != userId) return;

      if (cloudRuns.isNotEmpty) {
        final mergedLocal = await storage.loadLocalRuns(userId: userId);
        if (!ref.mounted || _currentUserId != userId) return;

        final byId = <String, RunSummaryEntity>{
          for (final r in state.runs) r.runId: r,
          for (final r in mergedLocal) r.runId: r,
        };

        final pendingIds = await storage.getPendingSyncRunIds(userId: userId);
        if (!ref.mounted || _currentUserId != userId) return;

        state = state.copyWith(
          runs: _sortedDescending(byId.values),
          pendingSyncCount: pendingIds.length,
        );
      } else {
        final pendingIds = await storage.getPendingSyncRunIds(userId: userId);
        if (!ref.mounted || _currentUserId != userId) return;

        state = state.copyWith(pendingSyncCount: pendingIds.length);
      }
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[RunHistoryNotifier] Background cloud sync error: $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'run_history_cloud_sync_error');
    }
  }

  /// Adds a newly completed run.
  /// 1. Updates in-memory state immediately (kept sorted descending by endedAt).
  /// 2. Saves to namespaced local storage so refresh preserves it.
  /// 3. Asynchronously syncs to Cloud Firestore when authenticated.
  void addRun(RunSummaryEntity run) {
    final byId = <String, RunSummaryEntity>{
      for (final r in state.runs) r.runId: r,
      run.runId: run,
    };
    state = state.copyWith(runs: _sortedDescending(byId.values));

    _persistRun(run);
  }

  void updateRun(RunSummaryEntity run) => addRun(run);

  void removeRun(String runId) {
    state = state.copyWith(
      runs: _sortedDescending(state.runs.where((r) => r.runId != runId)),
    );
    _deleteRun(runId);
  }

  Future<void> _persistRun(RunSummaryEntity run) async {
    if (!ref.mounted) return;
    final userId = _currentUserId;
    final storage = _storage;

    try {
      final synced = await storage.saveRun(run, userId: userId);
      if (!ref.mounted || _currentUserId != userId) return;

      final pendingIds = await storage.getPendingSyncRunIds(userId: userId);
      if (!ref.mounted || _currentUserId != userId) return;

      state = state.copyWith(pendingSyncCount: pendingIds.length);
      if (kDebugMode) {
        if (synced) {
          debugPrint('[RunHistoryNotifier] Run ${run.runId} successfully saved to Cloud Firestore.');
        } else {
          debugPrint('[RunHistoryNotifier] Run ${run.runId} saved to local storage (offline queue).');
        }
      }
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[RunHistoryNotifier] Error persisting run: $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'run_history_persist_error');
    }
  }

  Future<void> _deleteRun(String runId) async {
    if (!ref.mounted) return;
    final userId = _currentUserId;
    final storage = _storage;

    try {
      await storage.deleteRunLocally(runId, userId: userId);
      if (!ref.mounted) return;

      await storage.deleteRunFromFirestore(runId, userId: userId);
      if (!ref.mounted || _currentUserId != userId) return;

      final pendingIds = await storage.getPendingSyncRunIds(userId: userId);
      if (!ref.mounted || _currentUserId != userId) return;

      state = state.copyWith(pendingSyncCount: pendingIds.length);
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[RunHistoryNotifier] Error deleting run $runId: $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'run_history_delete_error');
    }
  }

  /// Triggers a manual sync for all offline-queued runs.
  Future<void> syncPending() async {
    if (!ref.mounted) return;
    final userId = _currentUserId;
    final storage = _storage;

    try {
      final synced = await storage.syncPendingRuns(userId: userId);
      if (!ref.mounted || _currentUserId != userId) return;

      final pendingIds = await storage.getPendingSyncRunIds(userId: userId);
      if (!ref.mounted || _currentUserId != userId) return;

      state = state.copyWith(pendingSyncCount: pendingIds.length);
      if (synced > 0 && kDebugMode) {
        debugPrint('[RunHistoryNotifier] Successfully synced $synced pending runs to Firestore.');
      }
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[RunHistoryNotifier] Error syncing pending runs: $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'run_history_sync_pending_error');
    }
  }
}

final runHistoryNotifierProvider =
    NotifierProvider<RunHistoryNotifier, RunHistoryState>(
  RunHistoryNotifier.new,
);
