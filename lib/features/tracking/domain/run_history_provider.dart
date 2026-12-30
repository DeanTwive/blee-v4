import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/utils/crash_reporter.dart';
import '../../auth/domain/user_entity.dart';
import '../../auth/presentation/auth_providers.dart';
import '../data/gps_repository.dart';
import '../data/run_storage_service.dart';
import 'run_summary_entity.dart';

/// Computes DST-safe Monday 00:00 local start-of-week timestamp.
DateTime _localStartOfWeek([DateTime? reference]) {
  final now = reference ?? DateTime.now();
  return DateTime(now.year, now.month, now.day - (now.weekday - 1));
}

/// Immutable state containing all recorded and synced runs for the runner.
/// [runs] is always maintained in descending order by [RunSummaryEntity.endedAt].
@immutable
class RunHistoryState {
  final List<RunSummaryEntity> runs;
  final bool isLoading;
  final bool isSyncing;
  final int pendingSyncCount;
  final String? lastSyncError;

  final double? _cachedTotalDistanceKm;
  final double? _cachedWeeklyDistanceKm;
  final int? _cachedWeeklyRunsCount;
  final int? _cachedWeekStartMs;

  const RunHistoryState({
    this.runs = const [],
    this.isLoading = false,
    this.isSyncing = false,
    this.pendingSyncCount = 0,
    this.lastSyncError,
    double? cachedTotalDistanceKm,
    double? cachedWeeklyDistanceKm,
    int? cachedWeeklyRunsCount,
    int? cachedWeekStartMs,
  })  : _cachedTotalDistanceKm = cachedTotalDistanceKm,
        _cachedWeeklyDistanceKm = cachedWeeklyDistanceKm,
        _cachedWeeklyRunsCount = cachedWeeklyRunsCount,
        _cachedWeekStartMs = cachedWeekStartMs;

  factory RunHistoryState.computed({
    required List<RunSummaryEntity> runs,
    bool isLoading = false,
    bool isSyncing = false,
    int pendingSyncCount = 0,
    String? lastSyncError,
  }) {
    final startOfWeek = _localStartOfWeek();
    double totalKm = 0.0;
    double weeklyKm = 0.0;
    int weeklyCount = 0;

    for (final r in runs) {
      final km = r.distanceKm;
      totalKm += km;
      if (!r.endedAt.toLocal().isBefore(startOfWeek)) {
        weeklyKm += km;
        weeklyCount++;
      }
    }

    return RunHistoryState(
      runs: runs,
      isLoading: isLoading,
      isSyncing: isSyncing,
      pendingSyncCount: pendingSyncCount,
      lastSyncError: lastSyncError,
      cachedTotalDistanceKm: totalKm,
      cachedWeeklyDistanceKm: weeklyKm,
      cachedWeeklyRunsCount: weeklyCount,
      cachedWeekStartMs: startOfWeek.millisecondsSinceEpoch,
    );
  }

  double get totalDistanceKm {
    if (_cachedTotalDistanceKm != null) return _cachedTotalDistanceKm;
    return runs.fold(0.0, (acc, r) => acc + r.distanceKm);
  }

  double get weeklyDistanceKm {
    final startOfWeek = _localStartOfWeek();
    if (_cachedWeeklyDistanceKm != null &&
        _cachedWeekStartMs == startOfWeek.millisecondsSinceEpoch) {
      return _cachedWeeklyDistanceKm;
    }
    return runs
        .where((r) => !r.endedAt.toLocal().isBefore(startOfWeek))
        .fold(0.0, (acc, r) => acc + r.distanceKm);
  }

  int get weeklyRunsCount {
    final startOfWeek = _localStartOfWeek();
    if (_cachedWeeklyRunsCount != null &&
        _cachedWeekStartMs == startOfWeek.millisecondsSinceEpoch) {
      return _cachedWeeklyRunsCount;
    }
    return runs.where((r) => !r.endedAt.toLocal().isBefore(startOfWeek)).length;
  }

  /// Already sorted descending by [RunSummaryEntity.endedAt] on state mutation.
  List<RunSummaryEntity> get recentRuns => runs;

  RunHistoryState copyWith({
    List<RunSummaryEntity>? runs,
    bool? isLoading,
    bool? isSyncing,
    int? pendingSyncCount,
    String? lastSyncError,
    bool clearSyncError = false,
  }) {
    final resolvedError =
        clearSyncError ? null : (lastSyncError ?? this.lastSyncError);
    if (runs != null) {
      return RunHistoryState.computed(
        runs: runs,
        isLoading: isLoading ?? this.isLoading,
        isSyncing: isSyncing ?? this.isSyncing,
        pendingSyncCount: pendingSyncCount ?? this.pendingSyncCount,
        lastSyncError: resolvedError,
      );
    }
    return RunHistoryState(
      runs: this.runs,
      isLoading: isLoading ?? this.isLoading,
      isSyncing: isSyncing ?? this.isSyncing,
      pendingSyncCount: pendingSyncCount ?? this.pendingSyncCount,
      lastSyncError: resolvedError,
      cachedTotalDistanceKm: _cachedTotalDistanceKm,
      cachedWeeklyDistanceKm: _cachedWeeklyDistanceKm,
      cachedWeeklyRunsCount: _cachedWeeklyRunsCount,
      cachedWeekStartMs: _cachedWeekStartMs,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is RunHistoryState &&
        other.isLoading == isLoading &&
        other.isSyncing == isSyncing &&
        other.pendingSyncCount == pendingSyncCount &&
        other.lastSyncError == lastSyncError &&
        listEquals(other.runs, runs);
  }

  @override
  int get hashCode => Object.hash(
        Object.hashAll(runs),
        isLoading,
        isSyncing,
        pendingSyncCount,
        lastSyncError,
      );
}

class RunHistoryNotifier extends Notifier<RunHistoryState> {
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  bool _isSyncInFlight = false;
  final Set<String> _inFlightAdds = {};
  final Set<String> _inFlightDeletes = {};

  RunStorageService get _storage => ref.read(runStorageServiceProvider);

  UserEntity? get _currentUser => ref.read(authStateProvider).value;

  String? get _currentUserId => _currentUser?.id;

  bool get _isAnonymous => _currentUser?.isAnonymous ?? true;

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
    // 1. Initialize persistent storage once auth is not in cold-start loading state
    Future.microtask(() {
      if (!ref.mounted) return;
      final authAsync = ref.read(authStateProvider);
      if (authAsync.isLoading) return;
      _initializePersistence();
    });

    // 2. Listen to auth changes: clear state on sign-out and load/sync on sign-in
    ref.listen<AsyncValue<UserEntity?>>(authStateProvider, (prev, next) {
      if (next.isLoading) return;
      final prevUser = prev?.value;
      final nextUser = next.value;

      if (nextUser == null) {
        // Clear in-memory runs immediately on sign-out so accounts never leak data
        _inFlightAdds.clear();
        _inFlightDeletes.clear();
        state = const RunHistoryState();
        return;
      }

      final wasLoading = prev == null || prev.isLoading;
      if (wasLoading ||
          prevUser?.id != nextUser.id ||
          prevUser?.isAnonymous != nextUser.isAnonymous) {
        _loadAndSyncForUser(nextUser.id, isAnonymous: nextUser.isAnonymous);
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
          if (_isAnonymous) return;
          final hasConnection = results.any((r) => r != ConnectivityResult.none);
          if (hasConnection) {
            if (kDebugMode) {
              debugPrint(
                '[RunHistoryNotifier] Network restored, syncing pending runs...',
              );
            }
            unawaited(syncPending());
          }
        },
        onError: (Object e, StackTrace st) {
          if (kDebugMode) {
            debugPrint('[RunHistoryNotifier] Connectivity stream error: $e');
          }
          AppCrashReporter.recordError(
            e,
            st,
            reason: 'connectivity_stream_error',
          );
        },
      );
    } catch (e) {
      if (kDebugMode) {
        debugPrint(
          '[RunHistoryNotifier] Connectivity listener skipped in environment: $e',
        );
      }
    }
  }

  Future<void> _initializePersistence() async {
    if (!ref.mounted) return;
    if (ref.read(authStateProvider).isLoading) return;

    final userId = _currentUserId;
    final isAnonymous = _isAnonymous;
    final storage = _storage;

    try {
      final localRuns = await storage.loadLocalRuns(userId: userId);
      if (!ref.mounted || _currentUserId != userId) return;

      final pendingCount = isAnonymous
          ? 0
          : (await storage.getPendingSyncRunIds(userId: userId)).length;
      if (!ref.mounted || _currentUserId != userId) return;

      // Merge any runs added in-memory before local load finished
      final byId = <String, RunSummaryEntity>{
        for (final r in localRuns) r.runId: r,
        for (final r in state.runs) r.runId: r,
      };
      for (final deletedId in _inFlightDeletes) {
        byId.remove(deletedId);
      }

      state = state.copyWith(
        runs: _sortedDescending(byId.values),
        pendingSyncCount: pendingCount,
      );

      if (!isAnonymous && userId != null && userId.isNotEmpty) {
        await _syncWithFirestore(userId, isAnonymous: isAnonymous);
      }
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[RunHistoryNotifier] Error initializing persistence: $e');
      }
      AppCrashReporter.recordError(
        e,
        st,
        reason: 'run_history_init_persistence_error',
      );
    }
  }

  Future<void> _loadAndSyncForUser(
    String userId, {
    required bool isAnonymous,
  }) async {
    if (!ref.mounted) return;
    final storage = _storage;
    _inFlightAdds.clear();
    _inFlightDeletes.clear();

    try {
      state = state.copyWith(isLoading: true, clearSyncError: true);
      final localRuns = await storage.loadLocalRuns(userId: userId);
      if (!ref.mounted || _currentUserId != userId) return;

      final pendingCount = isAnonymous
          ? 0
          : (await storage.getPendingSyncRunIds(userId: userId)).length;
      if (!ref.mounted || _currentUserId != userId) return;

      state = RunHistoryState.computed(
        runs: _sortedDescending(localRuns),
        isLoading: false,
        pendingSyncCount: pendingCount,
      );

      if (!isAnonymous) {
        await _syncWithFirestore(userId, isAnonymous: isAnonymous);
      }
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[RunHistoryNotifier] Error loading user runs ($userId): $e');
      }
      AppCrashReporter.recordError(
        e,
        st,
        reason: 'run_history_load_user_error',
      );
      if (ref.mounted && _currentUserId == userId) {
        state = state.copyWith(isLoading: false);
      }
    }
  }

  Future<void> _syncWithFirestore(
    String? userId, {
    required bool isAnonymous,
  }) async {
    if (!ref.mounted) return;
    if (isAnonymous ||
        userId == null ||
        userId.trim().isEmpty ||
        userId.trim() == 'anonymous') {
      return;
    }
    if (_isSyncInFlight) return;

    _isSyncInFlight = true;
    final storage = _storage;
    state = state.copyWith(isSyncing: true, clearSyncError: true);

    try {
      // 1. Replay pending deletion tombstones & push pending local runs BEFORE fetching
      await storage.syncPendingRuns(
        userId: userId,
        isAnonymous: isAnonymous,
      );
      if (!ref.mounted || _currentUserId != userId) return;

      // 2. Fetch cloud runs without duplicating local disk reads
      final cloudRuns = await storage.fetchUserRunsFromFirestore(
        userId: userId,
        isAnonymous: isAnonymous,
        persistLocally: false,
      );
      if (!ref.mounted || _currentUserId != userId) return;

      final pendingIds = await storage.getPendingSyncRunIds(userId: userId);
      if (!ref.mounted || _currentUserId != userId) return;

      final pendingDeletes = await storage.getPendingDeleteIds(userId: userId);
      if (!ref.mounted || _currentUserId != userId) return;

      if (cloudRuns.isNotEmpty) {
        // 3. Single batch merge returning merged list (no second loadLocalRuns read)
        final mergedLocal = await storage.saveRunsLocallyBatch(
          cloudRuns,
          userId: userId,
          preserveLocalImages: true,
        );
        if (!ref.mounted || _currentUserId != userId) return;

        final pendingSet = pendingIds.toSet();
        final byId = <String, RunSummaryEntity>{
          for (final r in mergedLocal) r.runId: r,
        };

        // Preserve any in-memory pending runs (and in-memory photo bytes)
        for (final memRun in state.runs) {
          if (_inFlightDeletes.contains(memRun.runId) ||
              pendingDeletes.contains(memRun.runId)) {
            continue;
          }
          if (_inFlightAdds.contains(memRun.runId) ||
              pendingSet.contains(memRun.runId)) {
            byId[memRun.runId] = memRun;
          } else {
            final existing = byId[memRun.runId];
            if (existing != null &&
                existing.imageBytes == null &&
                memRun.imageBytes != null) {
              byId[memRun.runId] = existing.copyWith(
                imageBytes: memRun.imageBytes,
              );
            }
          }
        }

        for (final deletedId in _inFlightDeletes) {
          byId.remove(deletedId);
        }
        for (final deletedId in pendingDeletes) {
          byId.remove(deletedId);
        }

        state = state.copyWith(
          runs: _sortedDescending(byId.values),
          pendingSyncCount: pendingIds.length,
        );
      } else {
        state = state.copyWith(pendingSyncCount: pendingIds.length);
      }
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[RunHistoryNotifier] Background cloud sync error: $e');
      }
      AppCrashReporter.recordError(
        e,
        st,
        reason: 'run_history_cloud_sync_error',
      );
      if (ref.mounted && _currentUserId == userId) {
        state = state.copyWith(
          lastSyncError: 'Sync paused. Your runs are saved safely offline.',
        );
      }
    } finally {
      _isSyncInFlight = false;
      if (ref.mounted && _currentUserId == userId) {
        state = state.copyWith(isSyncing: false);
      }
    }
  }

  /// Adds a newly completed run.
  /// 1. Updates in-memory state immediately (kept sorted descending by endedAt).
  /// 2. Saves to namespaced local storage so refresh preserves it.
  /// 3. Asynchronously syncs to Cloud Firestore when authenticated & non-anonymous.
  void addRun(RunSummaryEntity run) {
    _inFlightDeletes.remove(run.runId);
    _inFlightAdds.add(run.runId);

    final byId = <String, RunSummaryEntity>{
      for (final r in state.runs) r.runId: r,
      run.runId: run,
    };
    state = state.copyWith(runs: _sortedDescending(byId.values));

    unawaited(_persistRun(run));
  }

  void updateRun(RunSummaryEntity run) => addRun(run);

  void removeRun(String runId) {
    _inFlightAdds.remove(runId);
    _inFlightDeletes.add(runId);

    state = state.copyWith(
      runs: _sortedDescending(state.runs.where((r) => r.runId != runId)),
    );
    unawaited(_deleteRun(runId));
  }

  Future<void> _persistRun(RunSummaryEntity run) async {
    if (!ref.mounted) {
      _inFlightAdds.remove(run.runId);
      return;
    }
    final userId = _currentUserId;
    final isAnonymous = _isAnonymous;
    final storage = _storage;

    try {
      final synced = await storage.saveRun(
        run,
        userId: userId,
        isAnonymous: isAnonymous,
      );
      if (!ref.mounted || _currentUserId != userId) return;

      final pendingCount = isAnonymous
          ? 0
          : (await storage.getPendingSyncRunIds(userId: userId)).length;
      if (!ref.mounted || _currentUserId != userId) return;

      state = state.copyWith(pendingSyncCount: pendingCount);
      if (kDebugMode) {
        if (synced) {
          debugPrint(
            '[RunHistoryNotifier] Run ${run.runId} successfully saved to Cloud Firestore.',
          );
        } else {
          debugPrint(
            '[RunHistoryNotifier] Run ${run.runId} saved to local storage.',
          );
        }
      }
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[RunHistoryNotifier] Error persisting run: $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'run_history_persist_error');
    } finally {
      _inFlightAdds.remove(run.runId);
    }
  }

  Future<void> _deleteRun(String runId) async {
    if (!ref.mounted) {
      _inFlightDeletes.remove(runId);
      return;
    }
    final userId = _currentUserId;
    final isAnonymous = _isAnonymous;
    final storage = _storage;

    try {
      // 1. Delete from local SharedPreferences + native photo cache
      await storage.deleteRunLocally(runId, userId: userId);
      if (!ref.mounted) return;

      // 2. Clean raw telemetry & run record from SQLite
      try {
        await ref.read(gpsRepositoryProvider).deleteBreadcrumbs(runId);
      } catch (e, st) {
        if (kDebugMode) {
          debugPrint(
            '[RunHistoryNotifier] SQLite cleanup skipped for run $runId: $e',
          );
        }
        AppCrashReporter.recordError(
          e,
          st,
          reason: 'run_history_delete_sqlite_error',
        );
      }
      if (!ref.mounted) return;

      // 3. Record durable deletion tombstone when signed into a cloud account
      if (!isAnonymous && userId != null && userId.trim().isNotEmpty) {
        await storage.markPendingDelete(runId, userId: userId);
        if (!ref.mounted) return;

        final deletedInCloud = await storage.deleteRunFromFirestore(
          runId,
          userId: userId,
          isAnonymous: isAnonymous,
        );
        if (deletedInCloud) {
          await storage.clearPendingDelete(runId, userId: userId);
        }
      }

      if (!ref.mounted || _currentUserId != userId) return;

      final pendingCount = isAnonymous
          ? 0
          : (await storage.getPendingSyncRunIds(userId: userId)).length;
      if (!ref.mounted || _currentUserId != userId) return;

      state = state.copyWith(pendingSyncCount: pendingCount);
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[RunHistoryNotifier] Error deleting run $runId: $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'run_history_delete_error');
    } finally {
      _inFlightDeletes.remove(runId);
    }
  }

  /// Triggers a manual sync for all offline-queued runs and deletion tombstones.
  /// Returns `true` if all queued cloud operations completed with zero remaining pending items.
  Future<bool> syncPending() async {
    if (!ref.mounted) return false;
    final userId = _currentUserId;
    final isAnonymous = _isAnonymous;

    if (isAnonymous || userId == null || userId.trim().isEmpty) {
      return false;
    }
    if (_isSyncInFlight) return false;

    _isSyncInFlight = true;
    final storage = _storage;
    state = state.copyWith(isSyncing: true, clearSyncError: true);

    try {
      final synced = await storage.syncPendingRuns(
        userId: userId,
        isAnonymous: isAnonymous,
      );
      if (!ref.mounted || _currentUserId != userId) return false;

      final pendingIds = await storage.getPendingSyncRunIds(userId: userId);
      if (!ref.mounted || _currentUserId != userId) return false;

      final pendingDeletes = await storage.getPendingDeleteIds(userId: userId);
      if (!ref.mounted || _currentUserId != userId) return false;

      final allSynced = pendingIds.isEmpty && pendingDeletes.isEmpty;
      state = state.copyWith(
        pendingSyncCount: pendingIds.length,
        lastSyncError: allSynced
            ? null
            : 'Unable to sync right now. Check your connection and try again.',
        clearSyncError: allSynced,
      );

      if (synced > 0 && kDebugMode) {
        debugPrint(
          '[RunHistoryNotifier] Successfully synced $synced pending runs to Firestore.',
        );
      }
      return allSynced;
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[RunHistoryNotifier] Error syncing pending runs: $e');
      }
      AppCrashReporter.recordError(
        e,
        st,
        reason: 'run_history_sync_pending_error',
      );
      if (ref.mounted && _currentUserId == userId) {
        state = state.copyWith(
          lastSyncError: 'Sync failed. Your runs are saved safely on this device.',
        );
      }
      return false;
    } finally {
      _isSyncInFlight = false;
      if (ref.mounted && _currentUserId == userId) {
        state = state.copyWith(isSyncing: false);
      }
    }
  }
}

final runHistoryNotifierProvider =
    NotifierProvider<RunHistoryNotifier, RunHistoryState>(
  RunHistoryNotifier.new,
);
