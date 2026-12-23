import 'dart:async';
import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/utils/crash_reporter.dart';
import '../domain/run_summary_entity.dart';
import 'gps_filter.dart';

/// Robust offline-first storage and Cloud Firestore synchronization service for completed runs.
///
/// Dual-tier persistence strategy:
/// 1. Local Storage (SharedPreferences): Guaranteed immediate persistence across browser
///    reloads (F5) and native app kills, namespaced per authenticated user (or `'guest'`
///    when signed out / local-only). Runs survive even with zero network connectivity.
/// 2. Cloud Firestore ('runs' collection): Pushes run entities to the cloud when online
///    and authenticated. Always fails closed when unauthenticated (`userId` missing or
///    `'anonymous'`). Runs stay safely queued locally until connectivity returns.
class RunStorageService {
  static const String _localRunsKey = 'blee_local_runs_v1';
  static const String _pendingSyncKey = 'blee_pending_sync_run_ids_v1';

  final FirebaseFirestore? _firestore;

  RunStorageService({FirebaseFirestore? firestore}) : _firestore = firestore;

  bool _isValidCloudUserId(String? userId) {
    final trimmed = userId?.trim();
    return trimmed != null && trimmed.isNotEmpty && trimmed != 'anonymous';
  }

  String _namespaceFor(String? userId) {
    final trimmed = userId?.trim();
    if (trimmed == null || trimmed.isEmpty || trimmed == 'anonymous') {
      return 'guest';
    }
    return trimmed;
  }

  String _runsKeyFor(String? userId) => '${_localRunsKey}_${_namespaceFor(userId)}';

  String _pendingKeyFor(String? userId) => '${_pendingSyncKey}_${_namespaceFor(userId)}';

  FirebaseFirestore? get _effectiveFirestore {
    if (_firestore != null) return _firestore;
    try {
      if (Firebase.apps.isNotEmpty) {
        return FirebaseFirestore.instance;
      }
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[RunStorageService] Firebase not initialized: $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'run_storage_firebase_init_check');
    }
    return null;
  }

  // ─── Local Storage Tier (SharedPreferences) ────────────────────────────────

  /// Loads all locally persisted runs for the given user namespace.
  Future<List<RunSummaryEntity>> loadLocalRuns({String? userId}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final stringList = prefs.getStringList(_runsKeyFor(userId)) ?? const <String>[];
      final List<RunSummaryEntity> runs = [];

      for (final rawJson in stringList) {
        try {
          final map = jsonDecode(rawJson) as Map<String, dynamic>;
          runs.add(RunSummaryEntity.fromMap(map));
        } catch (e, st) {
          if (kDebugMode) {
            debugPrint('[RunStorageService] Corrupted local run entry ignored: $e');
          }
          AppCrashReporter.recordError(e, st, reason: 'load_local_run_corrupt_entry');
        }
      }

      // Sort newest runs first
      runs.sort((a, b) => b.endedAt.compareTo(a.endedAt));
      return runs;
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[RunStorageService] Error reading local runs: $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'load_local_runs_error');
      return [];
    }
  }

  /// Saves a run into local persistent storage. Replaces existing run if runId matches.
  Future<void> saveRunLocally(
    RunSummaryEntity run, {
    bool markAsPending = true,
    String? userId,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final runsKey = _runsKeyFor(userId);
      final pendingKey = _pendingKeyFor(userId);
      final stringList = prefs.getStringList(runsKey) ?? const <String>[];

      // Decode and filter out any previous version of this runId
      final updatedMaps = <Map<String, dynamic>>[];
      for (final raw in stringList) {
        try {
          final map = jsonDecode(raw) as Map<String, dynamic>;
          final id = (map['runId'] as String?) ?? (map['run_id'] as String?);
          if (id != run.runId) {
            updatedMaps.add(map);
          }
        } catch (e, st) {
          if (kDebugMode) {
            debugPrint('[RunStorageService] Corrupted local run skipped during save: $e');
          }
          AppCrashReporter.recordError(e, st, reason: 'save_run_locally_corrupt_entry');
        }
      }

      // Optimize storage: decimate breadcrumbs for local route map visualization
      // if breadcrumbs list exceeds 250 points to prevent SharedPreferences bloating
      final optimizedRun = (run.breadcrumbs.length > 250)
          ? run.copyWith(
              breadcrumbs: GpsFilter.decimatePolyline(
                run.breadcrumbs,
                epsilonMeters: 2.0,
              ),
            )
          : run;
      updatedMaps.insert(0, optimizedRun.toMap(includeImageBytes: true));

      final updatedStrings = updatedMaps.map(jsonEncode).toList();
      await prefs.setStringList(runsKey, updatedStrings);

      if (markAsPending) {
        final pendingIds = (prefs.getStringList(pendingKey) ?? const <String>[]).toSet();
        pendingIds.add(run.runId);
        await prefs.setStringList(pendingKey, pendingIds.toList());
      }
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[RunStorageService] Failed to save run locally: $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'save_run_locally_error');
    }
  }

  /// Merges a batch of runs into local persistent storage in a single disk write.
  /// Preserves local `imageBytes`/`imagePath` when [preserveLocalImages] is true,
  /// and never overwrites runs whose `runId` is currently pending cloud sync.
  Future<void> saveRunsLocallyBatch(
    List<RunSummaryEntity> runs, {
    String? userId,
    bool preserveLocalImages = true,
  }) async {
    if (runs.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final runsKey = _runsKeyFor(userId);
      final pendingKey = _pendingKeyFor(userId);

      final pendingIds = (prefs.getStringList(pendingKey) ?? const <String>[]).toSet();
      final existingStrings = prefs.getStringList(runsKey) ?? const <String>[];

      final existingById = <String, Map<String, dynamic>>{};
      for (final raw in existingStrings) {
        try {
          final map = jsonDecode(raw) as Map<String, dynamic>;
          final id = (map['runId'] as String?) ?? (map['run_id'] as String?);
          if (id != null && id.isNotEmpty) {
            existingById[id] = map;
          }
        } catch (e, st) {
          if (kDebugMode) {
            debugPrint('[RunStorageService] Corrupted local run skipped during batch merge: $e');
          }
          AppCrashReporter.recordError(e, st, reason: 'save_runs_batch_corrupt_entry');
        }
      }

      for (final run in runs) {
        // Never overwrite un-synced local edits/runs waiting for upload
        if (pendingIds.contains(run.runId)) {
          continue;
        }

        final optimizedRun = (run.breadcrumbs.length > 250)
            ? run.copyWith(
                breadcrumbs: GpsFilter.decimatePolyline(
                  run.breadcrumbs,
                  epsilonMeters: 2.0,
                ),
              )
            : run;

        final nextMap = optimizedRun.toMap(includeImageBytes: true);
        if (preserveLocalImages) {
          final existingMap = existingById[run.runId];
          if (existingMap != null) {
            if (nextMap['imageBase64'] == null && existingMap['imageBase64'] != null) {
              nextMap['imageBase64'] = existingMap['imageBase64'];
            }
            final nextImagePath = nextMap['imagePath'] as String?;
            if ((nextImagePath == null || nextImagePath.isEmpty) &&
                existingMap['imagePath'] != null) {
              nextMap['imagePath'] = existingMap['imagePath'];
            }
          }
        }

        existingById[run.runId] = nextMap;
      }

      final updatedStrings = existingById.values.map(jsonEncode).toList();
      await prefs.setStringList(runsKey, updatedStrings);
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[RunStorageService] Failed to batch save runs locally: $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'save_runs_locally_batch_error');
    }
  }

  /// Removes a run from local persistent storage and pending queue.
  Future<void> deleteRunLocally(String runId, {String? userId}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final runsKey = _runsKeyFor(userId);
      final pendingKey = _pendingKeyFor(userId);
      final stringList = prefs.getStringList(runsKey) ?? const <String>[];
      final filtered = <String>[];

      for (final raw in stringList) {
        try {
          final map = jsonDecode(raw) as Map<String, dynamic>;
          final id = (map['runId'] as String?) ?? (map['run_id'] as String?);
          if (id != runId) {
            filtered.add(raw);
          }
        } catch (e, st) {
          if (kDebugMode) {
            debugPrint('[RunStorageService] Corrupted local run entry dropped during delete: $e');
          }
          AppCrashReporter.recordError(e, st, reason: 'delete_run_locally_corrupt_entry');
        }
      }

      await prefs.setStringList(runsKey, filtered);

      final pendingIds = (prefs.getStringList(pendingKey) ?? const <String>[]).toSet();
      pendingIds.remove(runId);
      await prefs.setStringList(pendingKey, pendingIds.toList());
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[RunStorageService] Failed to delete run locally: $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'delete_run_locally_error');
    }
  }

  /// Clears all locally cached runs and pending sync IDs for the given user namespace.
  Future<void> clearLocalRuns({String? userId}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_runsKeyFor(userId));
      await prefs.remove(_pendingKeyFor(userId));
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[RunStorageService] Failed to clear local runs: $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'clear_local_runs_error');
    }
  }

  /// Marks a run as successfully synced to the cloud.
  Future<void> markRunSyncedLocally(String runId, {String? userId}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final pendingKey = _pendingKeyFor(userId);
      final pendingIds = (prefs.getStringList(pendingKey) ?? const <String>[]).toSet();
      if (pendingIds.remove(runId)) {
        await prefs.setStringList(pendingKey, pendingIds.toList());
      }
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[RunStorageService] Failed to mark run as synced: $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'mark_run_synced_error');
    }
  }

  /// Returns list of run IDs that are currently waiting for cloud sync.
  Future<List<String>> getPendingSyncRunIds({String? userId}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getStringList(_pendingKeyFor(userId)) ?? [];
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[RunStorageService] Failed to read pending sync IDs: $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'get_pending_sync_ids_error');
      return [];
    }
  }

  // ─── Cloud Firestore Tier ('runs' collection) ──────────────────────────────

  /// Pushes a run to Cloud Firestore.
  /// Fails closed returning `false` when [userId] is null, empty, or `'anonymous'`.
  Future<bool> syncRunToFirestore(
    RunSummaryEntity run, {
    String? userId,
  }) async {
    if (!_isValidCloudUserId(userId)) {
      if (kDebugMode) {
        debugPrint('[RunStorageService] Skipping Firestore sync for unauthenticated user.');
      }
      return false;
    }
    final normalizedUserId = userId!.trim();

    final firestore = _effectiveFirestore;
    if (firestore == null) {
      if (kDebugMode) {
        debugPrint('[RunStorageService] Firestore unavailable. Run ${run.runId} remains in local queue.');
      }
      return false;
    }

    try {
      final optimizedRun = (run.breadcrumbs.length > 250)
          ? run.copyWith(
              breadcrumbs: GpsFilter.decimatePolyline(
                run.breadcrumbs,
                epsilonMeters: 2.0,
              ),
            )
          : run;
      final data = {
        ...optimizedRun.toMap(includeImageBytes: false),
        'userId': normalizedUserId,
        'updatedAt': FieldValue.serverTimestamp(),
        'source': 'blee_tracker',
      };

      await firestore
          .collection('runs')
          .doc(run.runId)
          .set(data, SetOptions(merge: true))
          .timeout(const Duration(seconds: 8));

      // Successfully saved in Firestore! Clear from pending queue
      await markRunSyncedLocally(run.runId, userId: normalizedUserId);
      if (kDebugMode) {
        debugPrint('[RunStorageService] Successfully synced run ${run.runId} to Firestore.');
      }
      return true;
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[RunStorageService] Firestore write failed (${run.runId}): $e. Preserving in local storage.');
      }
      AppCrashReporter.recordError(e, st, reason: 'firestore_sync_run_error');
      return false;
    }
  }

  /// Fetches saved runs from Firestore strictly scoped to [userId].
  /// Fails closed returning `[]` when [userId] is null, empty, or `'anonymous'`.
  /// Persists fetched runs locally in a single batch write, preserving local images
  /// and un-synced pending local runs.
  Future<List<RunSummaryEntity>> fetchUserRunsFromFirestore({String? userId}) async {
    if (!_isValidCloudUserId(userId)) {
      return [];
    }
    final normalizedUserId = userId!.trim();

    final firestore = _effectiveFirestore;
    if (firestore == null) return [];

    try {
      final snapshot = await firestore
          .collection('runs')
          .where('userId', isEqualTo: normalizedUserId)
          .limit(50)
          .get()
          .timeout(const Duration(seconds: 10));

      final List<RunSummaryEntity> fetchedRuns = [];
      for (final doc in snapshot.docs) {
        try {
          final data = doc.data();
          fetchedRuns.add(RunSummaryEntity.fromMap(data));
        } catch (e, st) {
          if (kDebugMode) {
            debugPrint('[RunStorageService] Failed to parse Firestore doc ${doc.id}: $e');
          }
          AppCrashReporter.recordError(e, st, reason: 'firestore_parse_run_error');
        }
      }

      if (fetchedRuns.isNotEmpty) {
        await saveRunsLocallyBatch(
          fetchedRuns,
          userId: normalizedUserId,
          preserveLocalImages: true,
        );
      }

      fetchedRuns.sort((a, b) => b.endedAt.compareTo(a.endedAt));
      return fetchedRuns;
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[RunStorageService] Failed to fetch runs from Firestore: $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'firestore_fetch_runs_error');
      return [];
    }
  }

  /// Attempts to upload all pending runs to Firestore for [userId].
  Future<int> syncPendingRuns({String? userId}) async {
    if (!_isValidCloudUserId(userId)) return 0;
    final normalizedUserId = userId!.trim();

    final pendingIds = await getPendingSyncRunIds(userId: normalizedUserId);
    if (pendingIds.isEmpty) return 0;

    final localRuns = await loadLocalRuns(userId: normalizedUserId);
    final runMap = {for (final r in localRuns) r.runId: r};

    int syncedCount = 0;
    for (final id in pendingIds) {
      final run = runMap[id];
      if (run != null) {
        final ok = await syncRunToFirestore(run, userId: normalizedUserId);
        if (ok) syncedCount++;
      }
    }
    return syncedCount;
  }

  /// Deletes a run from Firestore.
  /// Fails closed returning `false` when [userId] is null, empty, or `'anonymous'`.
  Future<bool> deleteRunFromFirestore(String runId, {String? userId}) async {
    if (!_isValidCloudUserId(userId)) {
      return false;
    }

    final firestore = _effectiveFirestore;
    if (firestore == null) return false;
    try {
      await firestore
          .collection('runs')
          .doc(runId)
          .delete()
          .timeout(const Duration(seconds: 8));
      return true;
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[RunStorageService] Failed to delete run $runId from Firestore: $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'firestore_delete_run_error');
      return false;
    }
  }

  // ─── Dual-Tier Unified Save Method ─────────────────────────────────────────

  /// Dual-tier save:
  /// 1. Immediately writes to local persistent storage (SharedPreferences) scoped to [userId].
  /// 2. Asynchronously attempts to upload to Cloud Firestore if authenticated.
  /// Returns `true` if synced to Firestore, `false` if stored locally offline.
  Future<bool> saveRun(
    RunSummaryEntity run, {
    String? userId,
  }) async {
    // Step 1: Always save locally first with pending status
    await saveRunLocally(run, markAsPending: true, userId: userId);

    // Step 2: Attempt cloud sync
    final isSynced = await syncRunToFirestore(run, userId: userId);
    return isSynced;
  }
}

/// Global provider for the RunStorageService
final runStorageServiceProvider = Provider<RunStorageService>((ref) {
  return RunStorageService();
});
