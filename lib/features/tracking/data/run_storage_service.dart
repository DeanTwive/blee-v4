import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/utils/crash_reporter.dart';
import '../domain/run_summary_entity.dart';
import 'gps_filter.dart';

/// Robust offline-first storage and Cloud Firestore synchronization service for completed runs.
///
/// Dual-tier persistence strategy:
/// 1. Local Storage (SharedPreferences + native photo files): Guaranteed immediate
///    persistence across browser reloads (F5) and native app kills, serialized via a
///    FIFO async mutex queue and namespaced per authenticated user (or `'guest'` when
///    signed out / local-only). Runs survive even with zero network connectivity.
/// 2. Cloud Firestore ('runs' collection): Pushes run entities to the cloud when online
///    and authenticated. Always fails closed when unauthenticated or anonymous.
///    Durable deletion tombstones prevent offline deletions from resurrecting on fetch.
class RunStorageService {
  static const String _localRunsKey = 'blee_local_runs_v1';
  static const String _pendingSyncKey = 'blee_pending_sync_run_ids_v1';
  static const String _pendingDeletesKey = 'blee_pending_deletes_v1';
  static const int _maxCloudBreadcrumbs = 1500;

  final FirebaseFirestore? _firestore;

  /// Async FIFO mutex serializing all local SharedPreferences read-modify-write mutations.
  Future<void> _localQueue = Future<void>.value();

  RunStorageService({FirebaseFirestore? firestore}) : _firestore = firestore;

  Future<T> _enqueueLocalOp<T>(Future<T> Function() op) {
    final completer = Completer<T>();
    _localQueue = _localQueue.then((_) async {
      try {
        final result = await op();
        completer.complete(result);
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  bool _isValidCloudUserId(String? userId) {
    final trimmed = userId?.trim();
    return trimmed != null &&
        trimmed.isNotEmpty &&
        trimmed != 'anonymous' &&
        trimmed != 'guest';
  }

  bool _canSyncCloud(String? userId, {bool isAnonymous = false}) {
    return !isAnonymous && _isValidCloudUserId(userId);
  }

  String _namespaceFor(String? userId) {
    final trimmed = userId?.trim();
    if (trimmed == null || trimmed.isEmpty || trimmed == 'anonymous') {
      return 'guest';
    }
    return trimmed;
  }

  String _runsKeyFor(String? userId) => '${_localRunsKey}_${_namespaceFor(userId)}';

  String _pendingKeyFor(String? userId) =>
      '${_pendingSyncKey}_${_namespaceFor(userId)}';

  String _pendingDeletesKeyFor(String? userId) =>
      '${_pendingDeletesKey}_${_namespaceFor(userId)}';

  String _sanitizePathSegment(String value) {
    final sanitized = value.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    return sanitized.isEmpty ? 'unknown' : sanitized;
  }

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
      AppCrashReporter.recordError(
        e,
        st,
        reason: 'run_storage_firebase_init_check',
      );
    }
    return null;
  }

  /// Persists run photo bytes to `<appDocsDir>/run_photos/<safeUid>/<safeRunId>.jpg`
  /// on native platforms so large Base64 images never bloat `SharedPreferences`.
  Future<String?> _persistNativePhotoFile(
    RunSummaryEntity run, {
    String? userId,
  }) async {
    if (kIsWeb) return run.imagePath;
    final bytes = run.imageBytes;
    if (bytes == null || bytes.isEmpty) return run.imagePath;

    try {
      final docsDir = await getApplicationDocumentsDirectory();
      final safeUid = _sanitizePathSegment(_namespaceFor(userId));
      final safeRunId = _sanitizePathSegment(run.runId);
      final photoDir = Directory(p.join(docsDir.path, 'run_photos', safeUid));
      if (!await photoDir.exists()) {
        await photoDir.create(recursive: true);
      }
      final filePath = p.join(photoDir.path, '$safeRunId.jpg');
      final file = File(filePath);
      await file.writeAsBytes(bytes, flush: true);
      return filePath;
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[RunStorageService] Native photo file persist skipped: $e');
      }
      AppCrashReporter.recordError(
        e,
        st,
        reason: 'persist_native_photo_file_error',
      );
      return run.imagePath;
    }
  }

  Future<void> _deleteNativePhotoFile(
    String runId, {
    String? userId,
    String? explicitImagePath,
  }) async {
    if (kIsWeb) return;
    try {
      if (explicitImagePath != null && explicitImagePath.isNotEmpty) {
        final explicitFile = File(explicitImagePath);
        if (await explicitFile.exists()) {
          await explicitFile.delete();
        }
      }
      final docsDir = await getApplicationDocumentsDirectory();
      final safeUid = _sanitizePathSegment(_namespaceFor(userId));
      final safeRunId = _sanitizePathSegment(runId);
      final filePath = p.join(docsDir.path, 'run_photos', safeUid, '$safeRunId.jpg');
      final file = File(filePath);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[RunStorageService] Native photo file cleanup skipped: $e');
      }
    }
  }

  /// Lazily loads photo bytes from disk on native mobile when `imageBytes` is not
  /// yet in memory, or returns in-memory `imageBytes` immediately if present.
  Future<Uint8List?> loadPhotoBytes(RunSummaryEntity run) async {
    if (run.imageBytes != null && run.imageBytes!.isNotEmpty) {
      return run.imageBytes;
    }
    if (kIsWeb) return null;
    final path = run.imagePath;
    if (path == null || path.isEmpty) return null;

    try {
      final file = File(path);
      if (!await file.exists()) return null;
      final bytes = await file.readAsBytes();
      return bytes.isEmpty ? null : bytes;
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[RunStorageService] Failed to load photo bytes from $path: $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'load_photo_bytes_error');
      return null;
    }
  }

  /// Decimates breadcrumbs ONLY for Cloud Firestore upload (`<= 1500` points)
  /// so local storage retains full-fidelity GPS points for `.gpx` export.
  List<BreadcrumbPoint> _decimateForCloud(List<BreadcrumbPoint> points) {
    if (points.length <= _maxCloudBreadcrumbs) return points;

    var candidate = GpsFilter.decimatePolyline(points, epsilonMeters: 2.0);
    if (candidate.length <= _maxCloudBreadcrumbs) return candidate;

    candidate = GpsFilter.decimatePolyline(candidate, epsilonMeters: 5.0);
    if (candidate.length <= _maxCloudBreadcrumbs) return candidate;

    candidate = GpsFilter.decimatePolyline(candidate, epsilonMeters: 10.0);
    if (candidate.length <= _maxCloudBreadcrumbs) return candidate;

    // Final deterministic stride subsample guaranteeing <= 1500 points
    final sampled = <BreadcrumbPoint>[];
    final step = (candidate.length - 1) / (_maxCloudBreadcrumbs - 1);
    for (int i = 0; i < _maxCloudBreadcrumbs - 1; i++) {
      sampled.add(candidate[(i * step).round()]);
    }
    sampled.add(candidate.last);
    return sampled;
  }

  Future<void> _writeRunsListWithQuotaGuard(
    SharedPreferences prefs,
    String runsKey,
    List<Map<String, dynamic>> maps,
  ) async {
    try {
      await prefs.setStringList(runsKey, maps.map(jsonEncode).toList());
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint(
          '[RunStorageService] Quota/write error saving runs ($e). '
          'Retrying without embedded Base64 photo payloads.',
        );
      }
      AppCrashReporter.recordError(
        e,
        st,
        reason: 'save_runs_quota_fallback_strip_base64',
      );
      final stripped = maps.map((m) {
        if (!m.containsKey('imageBase64')) return m;
        final copy = Map<String, dynamic>.from(m)..remove('imageBase64');
        return copy;
      }).toList();
      await prefs.setStringList(runsKey, stripped.map(jsonEncode).toList());
    }
  }

  // ─── Local Storage Tier (SharedPreferences + Native Photo Files) ───────────

  /// Loads all locally persisted runs for the given user namespace.
  Future<List<RunSummaryEntity>> loadLocalRuns({String? userId}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final stringList =
          prefs.getStringList(_runsKeyFor(userId)) ?? const <String>[];
      final List<RunSummaryEntity> runs = [];

      for (final rawJson in stringList) {
        try {
          final map = jsonDecode(rawJson) as Map<String, dynamic>;
          runs.add(RunSummaryEntity.fromMap(map));
        } catch (e, st) {
          if (kDebugMode) {
            debugPrint(
              '[RunStorageService] Corrupted local run entry ignored: $e',
            );
          }
          AppCrashReporter.recordError(
            e,
            st,
            reason: 'load_local_run_corrupt_entry',
          );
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

  /// Saves a run into local persistent storage (serialized via FIFO mutex).
  /// Preserves full-fidelity breadcrumbs (no destructive local decimation).
  /// On native mobile, stores photos on disk and keeps `imagePath` in prefs.
  Future<void> saveRunLocally(
    RunSummaryEntity run, {
    bool markAsPending = true,
    String? userId,
  }) {
    return _enqueueLocalOp(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final runsKey = _runsKeyFor(userId);
        final pendingKey = _pendingKeyFor(userId);
        final stringList = prefs.getStringList(runsKey) ?? const <String>[];

        // Persist photo bytes to file on native mobile instead of Base64 in SharedPreferences
        String? resolvedImagePath = run.imagePath;
        if (!kIsWeb && run.imageBytes != null && run.imageBytes!.isNotEmpty) {
          resolvedImagePath = await _persistNativePhotoFile(run, userId: userId);
        }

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
              debugPrint(
                '[RunStorageService] Corrupted local run skipped during save: $e',
              );
            }
            AppCrashReporter.recordError(
              e,
              st,
              reason: 'save_run_locally_corrupt_entry',
            );
          }
        }

        final runToStore = (resolvedImagePath != run.imagePath)
            ? run.copyWith(imagePath: resolvedImagePath)
            : run;

        // Native mobile stores photo path only (`includeImageBytes: false`);
        // Web keeps Base64 fallback guarded against QuotaExceededError.
        updatedMaps.insert(
          0,
          runToStore.toMap(includeImageBytes: kIsWeb),
        );

        await _writeRunsListWithQuotaGuard(prefs, runsKey, updatedMaps);

        if (markAsPending) {
          final pendingIds =
              (prefs.getStringList(pendingKey) ?? const <String>[]).toSet();
          pendingIds.add(run.runId);
          await prefs.setStringList(pendingKey, pendingIds.toList());
        }
      } catch (e, st) {
        if (kDebugMode) {
          debugPrint('[RunStorageService] Failed to save run locally: $e');
        }
        AppCrashReporter.recordError(e, st, reason: 'save_run_locally_error');
      }
    });
  }

  /// Merges a batch of runs into local persistent storage in a single serialized disk write.
  /// Preserves local `imageBytes`/`imagePath` when [preserveLocalImages] is true,
  /// skips runs queued for pending deletion (`pendingDeleteIds`), and never overwrites
  /// runs whose `runId` is currently pending cloud sync.
  /// Returns the full merged local run list sorted descending by [RunSummaryEntity.endedAt].
  Future<List<RunSummaryEntity>> saveRunsLocallyBatch(
    List<RunSummaryEntity> runs, {
    String? userId,
    bool preserveLocalImages = true,
  }) {
    return _enqueueLocalOp(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final runsKey = _runsKeyFor(userId);
        final pendingKey = _pendingKeyFor(userId);
        final pendingDeletesKey = _pendingDeletesKeyFor(userId);

        final pendingIds =
            (prefs.getStringList(pendingKey) ?? const <String>[]).toSet();
        final pendingDeleteIds =
            (prefs.getStringList(pendingDeletesKey) ?? const <String>[]).toSet();
        final existingStrings = prefs.getStringList(runsKey) ?? const <String>[];

        final existingById = <String, Map<String, dynamic>>{};
        for (final raw in existingStrings) {
          try {
            final map = jsonDecode(raw) as Map<String, dynamic>;
            final id = (map['runId'] as String?) ?? (map['run_id'] as String?);
            if (id != null && id.isNotEmpty && !pendingDeleteIds.contains(id)) {
              existingById[id] = map;
            }
          } catch (e, st) {
            if (kDebugMode) {
              debugPrint(
                '[RunStorageService] Corrupted local run skipped during batch merge: $e',
              );
            }
            AppCrashReporter.recordError(
              e,
              st,
              reason: 'save_runs_batch_corrupt_entry',
            );
          }
        }

        for (final run in runs) {
          // Never resurrect offline-deleted runs
          if (pendingDeleteIds.contains(run.runId)) {
            continue;
          }
          // Never overwrite un-synced local edits/runs waiting for upload
          if (pendingIds.contains(run.runId)) {
            continue;
          }

          String? resolvedImagePath = run.imagePath;
          if (!kIsWeb && run.imageBytes != null && run.imageBytes!.isNotEmpty) {
            resolvedImagePath = await _persistNativePhotoFile(run, userId: userId);
          }
          final runToStore = (resolvedImagePath != run.imagePath)
              ? run.copyWith(imagePath: resolvedImagePath)
              : run;

          final nextMap = runToStore.toMap(includeImageBytes: kIsWeb);
          if (preserveLocalImages) {
            final existingMap = existingById[run.runId];
            if (existingMap != null) {
              if (kIsWeb &&
                  nextMap['imageBase64'] == null &&
                  existingMap['imageBase64'] != null) {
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

        if (runs.isNotEmpty) {
          await _writeRunsListWithQuotaGuard(
            prefs,
            runsKey,
            existingById.values.toList(),
          );
        }

        final merged = <RunSummaryEntity>[];
        for (final map in existingById.values) {
          try {
            merged.add(RunSummaryEntity.fromMap(map));
          } catch (e, st) {
            AppCrashReporter.recordError(
              e,
              st,
              reason: 'save_runs_batch_decode_merged_error',
            );
          }
        }
        merged.sort((a, b) => b.endedAt.compareTo(a.endedAt));
        return merged;
      } catch (e, st) {
        if (kDebugMode) {
          debugPrint('[RunStorageService] Failed to batch save runs locally: $e');
        }
        AppCrashReporter.recordError(
          e,
          st,
          reason: 'save_runs_locally_batch_error',
        );
        return const [];
      }
    });
  }

  /// Removes a run from local persistent storage, pending upload queue, and native photo cache.
  Future<void> deleteRunLocally(String runId, {String? userId}) {
    return _enqueueLocalOp(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final runsKey = _runsKeyFor(userId);
        final pendingKey = _pendingKeyFor(userId);
        final stringList = prefs.getStringList(runsKey) ?? const <String>[];
        final filtered = <String>[];
        String? deletedImagePath;

        for (final raw in stringList) {
          try {
            final map = jsonDecode(raw) as Map<String, dynamic>;
            final id = (map['runId'] as String?) ?? (map['run_id'] as String?);
            if (id != runId) {
              filtered.add(raw);
            } else {
              deletedImagePath = map['imagePath'] as String?;
            }
          } catch (e, st) {
            if (kDebugMode) {
              debugPrint(
                '[RunStorageService] Corrupted local run entry dropped during delete: $e',
              );
            }
            AppCrashReporter.recordError(
              e,
              st,
              reason: 'delete_run_locally_corrupt_entry',
            );
          }
        }

        await prefs.setStringList(runsKey, filtered);

        final pendingIds =
            (prefs.getStringList(pendingKey) ?? const <String>[]).toSet();
        if (pendingIds.remove(runId)) {
          await prefs.setStringList(pendingKey, pendingIds.toList());
        }

        await _deleteNativePhotoFile(
          runId,
          userId: userId,
          explicitImagePath: deletedImagePath,
        );
      } catch (e, st) {
        if (kDebugMode) {
          debugPrint('[RunStorageService] Failed to delete run locally: $e');
        }
        AppCrashReporter.recordError(e, st, reason: 'delete_run_locally_error');
      }
    });
  }

  /// Clears all locally cached runs, pending sync IDs, and delete tombstones for the user namespace.
  Future<void> clearLocalRuns({String? userId}) {
    return _enqueueLocalOp(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(_runsKeyFor(userId));
        await prefs.remove(_pendingKeyFor(userId));
        await prefs.remove(_pendingDeletesKeyFor(userId));
      } catch (e, st) {
        if (kDebugMode) {
          debugPrint('[RunStorageService] Failed to clear local runs: $e');
        }
        AppCrashReporter.recordError(e, st, reason: 'clear_local_runs_error');
      }
    });
  }

  /// Marks a run as successfully synced to the cloud.
  Future<void> markRunSyncedLocally(String runId, {String? userId}) {
    return _enqueueLocalOp(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final pendingKey = _pendingKeyFor(userId);
        final pendingIds =
            (prefs.getStringList(pendingKey) ?? const <String>[]).toSet();
        if (pendingIds.remove(runId)) {
          await prefs.setStringList(pendingKey, pendingIds.toList());
        }
      } catch (e, st) {
        if (kDebugMode) {
          debugPrint('[RunStorageService] Failed to mark run as synced: $e');
        }
        AppCrashReporter.recordError(e, st, reason: 'mark_run_synced_error');
      }
    });
  }

  /// Records a durable deletion tombstone so offline deletions never resurrect on cloud fetch.
  Future<void> markPendingDelete(String runId, {String? userId}) {
    return _enqueueLocalOp(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final key = _pendingDeletesKeyFor(userId);
        final ids = (prefs.getStringList(key) ?? const <String>[]).toSet();
        if (ids.add(runId)) {
          await prefs.setStringList(key, ids.toList());
        }
      } catch (e, st) {
        if (kDebugMode) {
          debugPrint('[RunStorageService] Failed to mark pending delete: $e');
        }
        AppCrashReporter.recordError(
          e,
          st,
          reason: 'mark_pending_delete_error',
        );
      }
    });
  }

  /// Alias for [markPendingDelete].
  Future<void> addPendingDelete(String runId, {String? userId}) =>
      markPendingDelete(runId, userId: userId);

  /// Returns durable pending deletion tombstone IDs for the given user namespace.
  Future<Set<String>> getPendingDeleteIds({String? userId}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return (prefs.getStringList(_pendingDeletesKeyFor(userId)) ??
              const <String>[])
          .toSet();
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[RunStorageService] Failed to read pending delete IDs: $e');
      }
      AppCrashReporter.recordError(
        e,
        st,
        reason: 'get_pending_delete_ids_error',
      );
      return const {};
    }
  }

  /// Clears a deletion tombstone after Firestore confirms the run is deleted.
  Future<void> clearPendingDelete(String runId, {String? userId}) {
    return _enqueueLocalOp(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final key = _pendingDeletesKeyFor(userId);
        final ids = (prefs.getStringList(key) ?? const <String>[]).toSet();
        if (ids.remove(runId)) {
          await prefs.setStringList(key, ids.toList());
        }
      } catch (e, st) {
        if (kDebugMode) {
          debugPrint('[RunStorageService] Failed to clear pending delete: $e');
        }
        AppCrashReporter.recordError(
          e,
          st,
          reason: 'clear_pending_delete_error',
        );
      }
    });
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
      AppCrashReporter.recordError(
        e,
        st,
        reason: 'get_pending_sync_ids_error',
      );
      return [];
    }
  }

  // ─── Cloud Firestore Tier ('runs' collection) ──────────────────────────────

  /// Pushes a run to Cloud Firestore.
  /// Fails closed returning `false` when [isAnonymous] is true or [userId] is invalid.
  /// Only decimates the cloud copy (`<= 1500` points); local breadcrumbs remain full fidelity.
  Future<bool> syncRunToFirestore(
    RunSummaryEntity run, {
    String? userId,
    bool isAnonymous = false,
  }) async {
    if (!_canSyncCloud(userId, isAnonymous: isAnonymous)) {
      if (kDebugMode) {
        debugPrint(
          '[RunStorageService] Skipping Firestore sync for unauthenticated/anonymous user.',
        );
      }
      return false;
    }
    final normalizedUserId = userId!.trim();

    final firestore = _effectiveFirestore;
    if (firestore == null) {
      if (kDebugMode) {
        debugPrint(
          '[RunStorageService] Firestore unavailable. Run ${run.runId} remains in local queue.',
        );
      }
      return false;
    }

    try {
      final cloudRun = (run.breadcrumbs.length > _maxCloudBreadcrumbs)
          ? run.copyWith(breadcrumbs: _decimateForCloud(run.breadcrumbs))
          : run;
      final data = {
        ...cloudRun.toMap(includeImageBytes: false),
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
        debugPrint(
          '[RunStorageService] Successfully synced run ${run.runId} to Firestore.',
        );
      }
      return true;
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint(
          '[RunStorageService] Firestore write failed (${run.runId}): $e. Preserving in local storage.',
        );
      }
      AppCrashReporter.recordError(e, st, reason: 'firestore_sync_run_error');
      return false;
    }
  }

  /// Fetches saved runs from Firestore strictly scoped to [userId], ordered newest-first.
  /// Fails closed returning `[]` when [isAnonymous] is true or [userId] is invalid.
  /// When [persistLocally] is true, merges fetched runs into local storage in one batch write.
  Future<List<RunSummaryEntity>> fetchUserRunsFromFirestore({
    String? userId,
    bool isAnonymous = false,
    bool persistLocally = true,
  }) async {
    if (!_canSyncCloud(userId, isAnonymous: isAnonymous)) {
      return [];
    }
    final normalizedUserId = userId!.trim();

    final firestore = _effectiveFirestore;
    if (firestore == null) return [];

    try {
      QuerySnapshot<Map<String, dynamic>> snapshot;
      try {
        snapshot = await firestore
            .collection('runs')
            .where('userId', isEqualTo: normalizedUserId)
            .orderBy('endedAt', descending: true)
            .limit(50)
            .get()
            .timeout(const Duration(seconds: 10));
      } catch (e, st) {
        // Composite index (userId + endedAt DESC) may not yet be built in dev;
        // record telemetry and fall back to unordered owner-scoped query.
        if (kDebugMode) {
          debugPrint(
            '[RunStorageService] Ordered Firestore fetch fell back (missing index?): $e',
          );
        }
        AppCrashReporter.recordError(
          e,
          st,
          reason: 'firestore_fetch_runs_index_fallback',
        );
        snapshot = await firestore
            .collection('runs')
            .where('userId', isEqualTo: normalizedUserId)
            .limit(50)
            .get()
            .timeout(const Duration(seconds: 10));
      }

      final List<RunSummaryEntity> fetchedRuns = [];
      for (final doc in snapshot.docs) {
        try {
          final data = doc.data();
          fetchedRuns.add(RunSummaryEntity.fromMap(data));
        } catch (e, st) {
          if (kDebugMode) {
            debugPrint(
              '[RunStorageService] Failed to parse Firestore doc ${doc.id}: $e',
            );
          }
          AppCrashReporter.recordError(
            e,
            st,
            reason: 'firestore_parse_run_error',
          );
        }
      }

      if (persistLocally && fetchedRuns.isNotEmpty) {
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
        debugPrint(
          '[RunStorageService] Failed to fetch runs from Firestore: $e',
        );
      }
      AppCrashReporter.recordError(e, st, reason: 'firestore_fetch_runs_error');
      return [];
    }
  }

  /// Replays pending deletion tombstones, prunes orphaned sync IDs, and uploads
  /// all remaining pending runs to Firestore for [userId].
  Future<int> syncPendingRuns({
    String? userId,
    bool isAnonymous = false,
  }) async {
    if (!_canSyncCloud(userId, isAnonymous: isAnonymous)) return 0;
    final normalizedUserId = userId!.trim();

    // 1. Replay pending deletion tombstones first so deleted runs cannot resurrect
    final pendingDeletes = await getPendingDeleteIds(userId: normalizedUserId);
    for (final deletedId in pendingDeletes) {
      final deleted = await deleteRunFromFirestore(
        deletedId,
        userId: normalizedUserId,
        isAnonymous: isAnonymous,
      );
      if (deleted) {
        await clearPendingDelete(deletedId, userId: normalizedUserId);
      }
    }

    // 2. Load pending uploads and prune orphaned IDs whose run no longer exists locally
    final pendingIds = await getPendingSyncRunIds(userId: normalizedUserId);
    if (pendingIds.isEmpty) return 0;

    final localRuns = await loadLocalRuns(userId: normalizedUserId);
    final runMap = {for (final r in localRuns) r.runId: r};

    int syncedCount = 0;
    for (final id in pendingIds) {
      final run = runMap[id];
      if (run == null) {
        await markRunSyncedLocally(id, userId: normalizedUserId);
        continue;
      }
      final ok = await syncRunToFirestore(
        run,
        userId: normalizedUserId,
        isAnonymous: isAnonymous,
      );
      if (ok) syncedCount++;
    }
    return syncedCount;
  }

  /// Deletes a run from Firestore.
  /// Fails closed returning `false` when [isAnonymous] is true or [userId] is invalid.
  Future<bool> deleteRunFromFirestore(
    String runId, {
    String? userId,
    bool isAnonymous = false,
  }) async {
    if (!_canSyncCloud(userId, isAnonymous: isAnonymous)) {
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
        debugPrint(
          '[RunStorageService] Failed to delete run $runId from Firestore: $e',
        );
      }
      AppCrashReporter.recordError(
        e,
        st,
        reason: 'firestore_delete_run_error',
      );
      return false;
    }
  }

  // ─── Dual-Tier Unified Save Method ─────────────────────────────────────────

  /// Dual-tier save:
  /// 1. Immediately writes to local persistent storage scoped to [userId].
  /// 2. Asynchronously attempts to upload to Cloud Firestore if authenticated and non-anonymous.
  /// Returns `true` if synced to Firestore, `false` if stored locally offline / guest-only.
  Future<bool> saveRun(
    RunSummaryEntity run, {
    String? userId,
    bool isAnonymous = false,
  }) async {
    final canSync = _canSyncCloud(userId, isAnonymous: isAnonymous);

    // Step 1: Always save locally first (only queue pending cloud sync when cloud-eligible)
    await saveRunLocally(run, markAsPending: canSync, userId: userId);

    if (!canSync) return false;

    // Step 2: Attempt cloud sync
    return syncRunToFirestore(run, userId: userId, isAnonymous: isAnonymous);
  }
}

/// Global provider for the RunStorageService
final runStorageServiceProvider = Provider<RunStorageService>((ref) {
  return RunStorageService();
});
