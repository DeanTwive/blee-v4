import 'package:flutter/foundation.dart';
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import '../domain/run_summary_entity.dart';

/// High-throughput SQLite storage for raw telemetry and state events.
/// Implements ACID batch transactions, WAL concurrency, strict user scoping,
/// and crash-safe recovery querying.
/// Falls back to in-memory collections on Flutter Web.
class LocalRunDb {
  static const _dbName = 'blee_gps_v2.db';
  static const _version = 3;

  static const _runsTable = 'runs';
  static const _telemetryTable = 'raw_telemetry';
  static const _eventsTable = 'run_events';

  final List<BreadcrumbPoint> _webTelemetryStore = [];
  final List<RunEvent> _webEventStore = [];
  final Map<String, Map<String, dynamic>> _webRunStore = {};
  Database? _db;
  Future<Database>? _openFuture;

  String _normalizeUserId(String? userId) {
    final trimmed = userId?.trim();
    if (trimmed == null || trimmed.isEmpty) return 'guest';
    return trimmed;
  }

  Future<Database> get _database {
    if (_db != null) return Future.value(_db!);
    _openFuture ??= _open().then((db) {
      _db = db;
      return db;
    }).catchError((Object e, StackTrace st) {
      _openFuture = null;
      Error.throwWithStackTrace(e, st);
    });
    return _openFuture!;
  }

  Future<Database> _open() async {
    final dir = await getApplicationDocumentsDirectory();
    final path = join(dir.path, _dbName);
    return openDatabase(
      path,
      version: _version,
      onConfigure: (db) async {
        await db.rawQuery('PRAGMA journal_mode = WAL');
        await db.execute('PRAGMA synchronous = NORMAL');
        await db.execute('PRAGMA busy_timeout = 5000');
        await db.execute('PRAGMA foreign_keys = ON');
      },
      onCreate: (db, _) async {
        await _createTables(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await _createTables(db);
        }
        if (oldVersion < 3) {
          await _migrateToV3(db);
        }
      },
    );
  }

  Future<void> _migrateToV3(Database db) async {
    final columns = await db.rawQuery('PRAGMA table_info($_runsTable)');
    final columnNames = columns
        .map((c) => c['name'] as String?)
        .whereType<String>()
        .toSet();

    if (!columnNames.contains('user_id')) {
      await db.execute(
        "ALTER TABLE $_runsTable ADD COLUMN user_id TEXT NOT NULL DEFAULT 'guest'",
      );
    }
    if (!columnNames.contains('last_epoch_id')) {
      await db.execute(
        'ALTER TABLE $_runsTable ADD COLUMN last_epoch_id INTEGER NOT NULL DEFAULT 0',
      );
    }

    await _createV3Indexes(db);
  }

  Future<void> _createV3Indexes(Database db) async {
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_runs_user_status_started '
      'ON $_runsTable(user_id, status, started_at DESC)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_telemetry_run_valid '
      'ON $_telemetryTable(run_id, is_rejected, epoch_id, monotonic_ms)',
    );
  }

  Future<void> _createTables(Database db) async {
    // 1. Master Run Record
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $_runsTable (
        id TEXT PRIMARY KEY,
        user_id TEXT NOT NULL DEFAULT 'guest',
        status TEXT NOT NULL,
        started_at INTEGER NOT NULL,
        ended_at INTEGER,
        elapsed_ms INTEGER NOT NULL DEFAULT 0,
        moving_ms INTEGER NOT NULL DEFAULT 0,
        distance_meters REAL NOT NULL DEFAULT 0,
        total_steps INTEGER NOT NULL DEFAULT 0,
        last_epoch_id INTEGER NOT NULL DEFAULT 0
      )
    ''');

    // 2. Raw Telemetry Replay Journal
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $_telemetryTable (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        run_id TEXT NOT NULL,
        epoch_id INTEGER NOT NULL DEFAULT 0,
        latitude REAL NOT NULL,
        longitude REAL NOT NULL,
        altitude REAL,
        accuracy REAL NOT NULL,
        doppler_speed REAL,
        hardware_steps INTEGER,
        monotonic_ms INTEGER NOT NULL,
        timestamp INTEGER NOT NULL,
        is_rejected INTEGER NOT NULL DEFAULT 0,
        rejection_reason TEXT,
        FOREIGN KEY(run_id) REFERENCES $_runsTable(id)
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_telemetry_run ON $_telemetryTable(run_id, timestamp)',
    );

    // 3. Run Event Journal
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $_eventsTable (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        run_id TEXT NOT NULL,
        epoch_id INTEGER NOT NULL DEFAULT 0,
        event_type TEXT NOT NULL,
        monotonic_ms INTEGER NOT NULL,
        timestamp INTEGER NOT NULL,
        extra_json TEXT,
        FOREIGN KEY(run_id) REFERENCES $_runsTable(id)
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_events_run ON $_eventsTable(run_id, timestamp)',
    );

    await _createV3Indexes(db);
  }

  /// Inserts a batch of telemetry points in a single atomic transaction.
  Future<void> insertTelemetryBatch(List<BreadcrumbPoint> points) async {
    if (points.isEmpty) return;
    if (kIsWeb) {
      _webTelemetryStore.addAll(points);
      return;
    }
    final db = await _database;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final p in points) {
        batch.insert(
          _telemetryTable,
          p.toMap(),
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  /// Inserts a single breadcrumb point.
  Future<void> insertPoint(BreadcrumbPoint point) async {
    await insertTelemetryBatch([point]);
  }

  /// Logs a run event (pause, resume, split, etc.).
  Future<void> logEvent(RunEvent event) async {
    if (kIsWeb) {
      _webEventStore.add(event);
      return;
    }
    final db = await _database;
    await db.insert(
      _eventsTable,
      event.toMap(),
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  /// Atomically persists a batch of telemetry points AND upserts the master run record
  /// in ONE SQLite transaction so counters and breadcrumbs can never drift on crash.
  Future<void> checkpointBatch({
    required String runId,
    required List<BreadcrumbPoint> points,
    required String status,
    required double distanceMeters,
    required int movingMs,
    required int totalSteps,
    DateTime? startedAt,
    int? elapsedMs,
    String userId = 'guest',
    int? lastEpochId,
  }) async {
    final safeUserId = _normalizeUserId(userId);
    final resolvedEpochId =
        lastEpochId ?? (points.isNotEmpty ? points.last.epochId : null);
    final insertStartedAtMs =
        (startedAt ?? (points.isNotEmpty ? points.first.timestamp : DateTime.now()))
            .millisecondsSinceEpoch;
    final insertElapsedMs = elapsedMs ?? movingMs;

    if (kIsWeb) {
      final existing = _webRunStore[runId];
      final existingStartedAt = existing?['started_at'] as int?;
      final existingElapsedMs = (existing?['elapsed_ms'] as int?) ?? 0;
      final existingEpochId = (existing?['last_epoch_id'] as int?) ?? 0;

      _webRunStore[runId] = {
        'id': runId,
        'user_id': safeUserId,
        'status': status,
        'started_at': startedAt?.millisecondsSinceEpoch ??
            existingStartedAt ??
            insertStartedAtMs,
        'ended_at': existing?['ended_at'],
        'elapsed_ms': elapsedMs ??
            (movingMs > existingElapsedMs ? movingMs : existingElapsedMs),
        'moving_ms': movingMs,
        'distance_meters': distanceMeters,
        'total_steps': totalSteps,
        'last_epoch_id': resolvedEpochId ?? existingEpochId,
      };
      if (points.isNotEmpty) {
        _webTelemetryStore.addAll(points);
      }
      if (status == 'completed' || status == 'discarded') {
        pruneWebRun(runId);
      }
      return;
    }

    final db = await _database;
    await db.transaction((txn) async {
      await txn.rawInsert(
        '''
        INSERT INTO $_runsTable (
          id, user_id, status, started_at, ended_at,
          elapsed_ms, moving_ms, distance_meters, total_steps, last_epoch_id
        ) VALUES (?, ?, ?, ?, NULL, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
          user_id = excluded.user_id,
          status = excluded.status,
          started_at = COALESCE(?, $_runsTable.started_at),
          elapsed_ms = CASE
            WHEN ? IS NOT NULL THEN ?
            WHEN excluded.moving_ms > $_runsTable.elapsed_ms THEN excluded.moving_ms
            ELSE $_runsTable.elapsed_ms
          END,
          moving_ms = excluded.moving_ms,
          distance_meters = excluded.distance_meters,
          total_steps = excluded.total_steps,
          last_epoch_id = COALESCE(?, $_runsTable.last_epoch_id)
        ''',
        [
          runId,
          safeUserId,
          status,
          insertStartedAtMs,
          insertElapsedMs,
          movingMs,
          distanceMeters,
          totalSteps,
          resolvedEpochId ?? 0,
          startedAt?.millisecondsSinceEpoch,
          elapsedMs,
          elapsedMs,
          resolvedEpochId,
        ],
      );

      if (points.isNotEmpty) {
        final batch = txn.batch();
        for (final p in points) {
          batch.insert(
            _telemetryTable,
            p.toMap(),
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
        }
        await batch.commit(noResult: true);
      }
    });
  }

  /// Creates or updates the master run state row using a true SQLite UPSERT
  /// (never deletes the parent row, preserving foreign key integrity).
  Future<void> updateRunRecord({
    required String runId,
    required String status,
    required DateTime startedAt,
    DateTime? endedAt,
    int elapsedMs = 0,
    int movingMs = 0,
    double distanceMeters = 0.0,
    int totalSteps = 0,
    String userId = 'guest',
    int? lastEpochId,
  }) async {
    final safeUserId = _normalizeUserId(userId);
    final startedAtMs = startedAt.millisecondsSinceEpoch;
    final endedAtMs = endedAt?.millisecondsSinceEpoch;

    if (kIsWeb) {
      final existingEpochId =
          (_webRunStore[runId]?['last_epoch_id'] as int?) ?? 0;
      _webRunStore[runId] = {
        'id': runId,
        'user_id': safeUserId,
        'status': status,
        'started_at': startedAtMs,
        'ended_at': endedAtMs,
        'elapsed_ms': elapsedMs,
        'moving_ms': movingMs,
        'distance_meters': distanceMeters,
        'total_steps': totalSteps,
        'last_epoch_id': lastEpochId ?? existingEpochId,
      };
      if (status == 'completed' || status == 'discarded') {
        pruneWebRun(runId);
      }
      return;
    }

    final db = await _database;
    await db.rawInsert(
      '''
      INSERT INTO $_runsTable (
        id, user_id, status, started_at, ended_at,
        elapsed_ms, moving_ms, distance_meters, total_steps, last_epoch_id
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(id) DO UPDATE SET
        user_id = excluded.user_id,
        status = excluded.status,
        started_at = excluded.started_at,
        ended_at = excluded.ended_at,
        elapsed_ms = excluded.elapsed_ms,
        moving_ms = excluded.moving_ms,
        distance_meters = excluded.distance_meters,
        total_steps = excluded.total_steps,
        last_epoch_id = COALESCE(?, $_runsTable.last_epoch_id)
      ''',
      [
        runId,
        safeUserId,
        status,
        startedAtMs,
        endedAtMs,
        elapsedMs,
        movingMs,
        distanceMeters,
        totalSteps,
        lastEpochId ?? 0,
        lastEpochId,
      ],
    );
  }

  /// Retrieves a specific master run record by [runId].
  Future<Map<String, dynamic>?> getRunRecord(String runId) async {
    if (kIsWeb) {
      final row = _webRunStore[runId];
      return row == null ? null : Map<String, dynamic>.from(row);
    }
    final db = await _database;
    final rows = await db.query(
      _runsTable,
      where: 'id = ?',
      whereArgs: [runId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return rows.first;
  }

  /// Cold-Boot Recovery: Checks if there is an interrupted run.
  /// When [userId] is provided, strictly filters by `user_id = ?` so accounts never leak drafts.
  Future<Map<String, dynamic>?> getUnfinishedRun({String? userId}) async {
    final filterUserId = userId != null ? _normalizeUserId(userId) : null;

    if (kIsWeb) {
      final unfinished = _webRunStore.values.where((row) {
        final isActiveStatus =
            row['status'] == 'running' || row['status'] == 'paused';
        if (!isActiveStatus) return false;
        if (filterUserId != null) {
          return _normalizeUserId(row['user_id'] as String?) == filterUserId;
        }
        return true;
      }).toList()
        ..sort((a, b) =>
            ((b['started_at'] as int?) ?? 0).compareTo((a['started_at'] as int?) ?? 0));
      return unfinished.isEmpty
          ? null
          : Map<String, dynamic>.from(unfinished.first);
    }

    final db = await _database;
    final List<Map<String, dynamic>> rows;
    if (filterUserId != null) {
      rows = await db.query(
        _runsTable,
        where: 'user_id = ? AND (status = ? OR status = ?)',
        whereArgs: [filterUserId, 'running', 'paused'],
        orderBy: 'started_at DESC',
        limit: 1,
      );
    } else {
      rows = await db.query(
        _runsTable,
        where: 'status = ? OR status = ?',
        whereArgs: ['running', 'paused'],
        orderBy: 'started_at DESC',
        limit: 1,
      );
    }
    if (rows.isEmpty) return null;
    return rows.first;
  }

  /// Returns all valid raw telemetry points for a given run,
  /// deterministically ordered by `epoch_id ASC, monotonic_ms ASC, id ASC`.
  Future<List<BreadcrumbPoint>> getPointsForRun(String runId) async {
    if (kIsWeb) {
      return _webTelemetryStore
          .where((p) => p.runId == runId && !p.isRejected)
          .toList()
        ..sort((a, b) {
          final epochCmp = a.epochId.compareTo(b.epochId);
          if (epochCmp != 0) return epochCmp;
          final monoCmp = (a.monotonicMs ?? 0).compareTo(b.monotonicMs ?? 0);
          if (monoCmp != 0) return monoCmp;
          return a.timestamp.compareTo(b.timestamp);
        });
    }
    final db = await _database;
    final rows = await db.query(
      _telemetryTable,
      where: 'run_id = ? AND is_rejected = 0',
      whereArgs: [runId],
      orderBy: 'epoch_id ASC, monotonic_ms ASC, id ASC',
    );
    return rows.map((r) => BreadcrumbPoint.fromMap(r)).toList();
  }

  /// Returns all events for a run.
  Future<List<RunEvent>> getEventsForRun(String runId) async {
    if (kIsWeb) {
      return _webEventStore.where((e) => e.runId == runId).toList()
        ..sort((a, b) => a.timestamp.compareTo(b.timestamp));
    }
    final db = await _database;
    final rows = await db.query(
      _eventsTable,
      where: 'run_id = ?',
      whereArgs: [runId],
      orderBy: 'timestamp ASC',
    );
    return rows.map((r) => RunEvent.fromMap(r)).toList();
  }

  /// Frees in-memory Web telemetry and event buffers for a finished or discarded run.
  void pruneWebRun(String runId) {
    _webTelemetryStore.removeWhere((p) => p.runId == runId);
    _webEventStore.removeWhere((e) => e.runId == runId);
  }

  /// Deletes all data for a run.
  /// Deletes child rows (`raw_telemetry`, `run_events`) before parent (`runs`)
  /// to satisfy `PRAGMA foreign_keys = ON`.
  Future<void> deleteRun(String runId) async {
    if (kIsWeb) {
      pruneWebRun(runId);
      _webRunStore.remove(runId);
      return;
    }
    final db = await _database;
    await db.transaction((txn) async {
      await txn.delete(_telemetryTable, where: 'run_id = ?', whereArgs: [runId]);
      await txn.delete(_eventsTable, where: 'run_id = ?', whereArgs: [runId]);
      await txn.delete(_runsTable, where: 'id = ?', whereArgs: [runId]);
    });
  }

  Future<void> close() async {
    if (kIsWeb) {
      _webTelemetryStore.clear();
      _webEventStore.clear();
      _webRunStore.clear();
      return;
    }
    final pendingOpen = _openFuture;
    _openFuture = null;
    if (_db != null) {
      final dbToClose = _db!;
      _db = null;
      await dbToClose.close();
    } else if (pendingOpen != null) {
      try {
        final db = await pendingOpen;
        _db = null;
        await db.close();
      } catch (e) {
        if (kDebugMode) {
          debugPrint('[LocalRunDb] Pending DB open failed during close: $e');
        }
      }
    }
  }
}
