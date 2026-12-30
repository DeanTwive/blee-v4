import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:uuid/uuid.dart';
import '../../../core/analytics/analytics_service.dart';
import '../../../core/utils/crash_reporter.dart';
import '../../../core/utils/geo_math.dart';
import '../../auth/domain/user_entity.dart';
import '../../auth/presentation/auth_providers.dart';
import '../data/gps_filter.dart';
import '../data/gps_repository.dart';
import '../data/step_cadence_repository.dart';
import '../domain/run_history_provider.dart';
import '../domain/run_summary_entity.dart';
import '../domain/tracking_preferences_provider.dart';

final trackingNotifierProvider =
    NotifierProvider<TrackingNotifier, TrackingState>(TrackingNotifier.new);

class TrackingNotifier extends Notifier<TrackingState> {
  static const int _gpsStaleThresholdMs = 12000;
  static const int _periodicFlushIntervalSeconds = 5;
  static const int _batchFlushPointThreshold = 10;
  static const double _maxAltitudeAccuracyMeters = 25.0;
  static const double _minTeleportDeltaMeters = 20.0;
  static const int _teleportReanchorThreshold = 3;

  // Streams & Timers
  StreamSubscription<Position>? _positionSub;
  StreamSubscription<StepData>? _stepSub;
  Timer? _oneSecondTimer;
  Timer? _demoTimer;
  Timer? _webLocationTimer;
  Timer? _acquisitionTimer;

  // Lifecycle, user scoping & concurrency tokens
  String _boundUserId = 'guest';
  String _activeRunUserId = 'guest';
  int _acquisitionToken = 0;
  int _streamGeneration = 0;
  int _recoveryCheckGeneration = 0;
  bool _useGpsStream = true;
  bool _isGpsStreamActive = false;
  Future<void>? _inFlightFlush;
  final Set<String> _discardedRunIds = <String>{};

  // Monotonic time tracking
  final Stopwatch _monotonicStopwatch = Stopwatch();
  int _elapsedOffsetMs = 0;
  int _movingMs = 0;
  int _lastMovingTickMs = 0;
  int _lastPaceTickMs = 0;
  int _epochId = 0;
  int _secondsSinceLastFlush = 0;

  // Telemetry smoothing & auto-pause state
  double _smoothedSpeedMps = 0.0;
  double _consecutiveSlowSeconds = 0.0;
  bool _isAutoPaused = false;
  double _lastGradient = 0.0;

  // Distance & coordinate memory
  double? _lastValidLat;
  double? _lastValidLng;
  int _consecutiveTeleportRejects = 0;
  final List<double> _recentAltitudes = <double>[];
  final List<({double distance, double altitude})> _distanceAltitudeHistory =
      <({double distance, double altitude})>[];
  double? _lastSmoothedAltitude;

  // Elevation Anchor Hysteresis state (strictly isolated from continuous GAP altitude)
  double? _anchorAltitude;
  double _cumulativeGainMeters = 0.0;
  double _cumulativeLossMeters = 0.0;

  // Fix timing, staleness & smooth damped pace tracking
  int? _lastFixMonotonicMs;
  int? _lastValidFixMonotonicMs;
  int? _gpsStreamStartedMonotonicMs;
  DateTime? _lastFixTimestamp;
  double _currentDampedLivePace = 0.0;

  // Splits tracking
  int _baseCompletedKm = 0;
  double _lastSplitDistanceMeters = 0.0;
  int _lastSplitMovingMs = 0;
  double? _lastSplitAltitude;
  int _lastSplitSteps = 0;
  int _lastFixSteps = 0;
  final List<RunSplit> _splits = <RunSplit>[];

  // Batch checkpointing buffer
  final List<BreadcrumbPoint> _pendingTelemetryBatch = <BreadcrumbPoint>[];

  // Kinematics & Energy
  double _cumulativeCalories = 0.0;
  int _recoveredStepsOffset = 0;
  int _totalSteps = 0;
  double _currentCadenceSpm = 0.0;
  double _avgCadenceSpm = 0.0;
  double _estimatedStepLengthM = 0.0;
  bool _isStepBuffered = false;

  // Synthetic demo variables
  int _demoStep = 0;

  IGpsRepository? _cachedGpsRepo;
  StepCadenceRepository? _cachedStepRepo;

  IGpsRepository get _gpsRepo =>
      _cachedGpsRepo ?? ref.read(gpsRepositoryProvider);
  StepCadenceRepository get _stepRepo =>
      _cachedStepRepo ?? ref.read(stepCadenceRepositoryProvider);

  String _normalizeUserId(String? uid) {
    final trimmed = uid?.trim();
    if (trimmed == null || trimmed.isEmpty) return 'guest';
    return trimmed;
  }

  String get _currentUserId =>
      _normalizeUserId(ref.read(authStateProvider).value?.id);

  @override
  TrackingState build() {
    _cachedGpsRepo = ref.read(gpsRepositoryProvider);
    _cachedStepRepo = ref.read(stepCadenceRepositoryProvider);
    _epochId = 0;
    _boundUserId = _currentUserId;
    _activeRunUserId = _boundUserId;

    ref.onDispose(_cleanup);

    // Isolate tracking state strictly per authenticated account
    ref.listen<AsyncValue<UserEntity?>>(authStateProvider, (prev, next) {
      if (next.isLoading) return;
      final nextUser = next.value;
      final nextUid = _normalizeUserId(nextUser?.id);
      final prevUser = prev?.value;
      final prevUid = _normalizeUserId(prevUser?.id);
      final hadResolvedPrev = prev != null && !prev.isLoading;

      final signedOut = prevUser != null && nextUser == null;
      final switchedAccount = hadResolvedPrev && prevUid != nextUid;

      if (signedOut || switchedAccount) {
        _boundUserId = nextUid;
        _activeRunUserId = nextUid;
        _acquisitionToken++;
        _cleanup();
        _resetTelemetryVariables();
        state = const TrackingState(status: TrackingStatus.idle);
        if (nextUser != null) {
          unawaited(checkUnfinishedRun());
        }
        return;
      }

      // Cold-boot auth resolution from AsyncLoading -> AsyncData(user)
      if (!hadResolvedPrev && nextUser != null && _boundUserId != nextUid) {
        _boundUserId = nextUid;
        if (state.status == TrackingStatus.idle) {
          _activeRunUserId = nextUid;
          state = state.copyWith(clearUnfinishedRun: true);
          unawaited(checkUnfinishedRun());
        }
      }
    });

    Future.microtask(() {
      if (!ref.mounted) return;
      unawaited(checkUnfinishedRun());
      unawaited(_fetchInitialLocation());
    });
    return const TrackingState();
  }

  Future<void> _fetchInitialLocation() async {
    if (!ref.mounted) return;
    try {
      // Zero GNSS spin-up: read OS-cached last known position only
      final pos = await _gpsRepo.getLastKnownPosition();
      if (pos != null &&
          ref.mounted &&
          state.status == TrackingStatus.idle &&
          GeoMath.isValidCoordinate(pos.latitude, pos.longitude)) {
        state = state.copyWith(
          lastKnownLatitude: pos.latitude,
          lastKnownLongitude: pos.longitude,
        );
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[TrackingNotifier] Initial location fetch skipped: $e');
      }
    }
  }

  // ── Cold-Boot Recovery ───────────────────────────────────────────────────────

  Future<void> checkUnfinishedRun() async {
    if (!ref.mounted) return;
    final checkGen = ++_recoveryCheckGeneration;
    final checkUserId = _currentUserId;

    state = state.copyWith(isCheckingRecovery: true);
    try {
      final unfinished = await _gpsRepo.getUnfinishedRun(userId: checkUserId);
      if (!ref.mounted ||
          checkGen != _recoveryCheckGeneration ||
          _currentUserId != checkUserId) {
        return;
      }
      if (state.status == TrackingStatus.idle) {
        if (unfinished != null) {
          state = state.copyWith(
            unfinishedRun: unfinished,
            isCheckingRecovery: false,
          );
        } else {
          state = state.copyWith(
            clearUnfinishedRun: true,
            isCheckingRecovery: false,
          );
        }
        return;
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[TrackingNotifier] Unfinished run check failed: $e');
      }
    } finally {
      if (ref.mounted &&
          checkGen == _recoveryCheckGeneration &&
          state.isCheckingRecovery) {
        state = state.copyWith(isCheckingRecovery: false);
      }
    }
  }

  Future<Map<String, dynamic>?> _loadRunRecordForRecovery(String runId) async {
    final exact = await _gpsRepo.getRunRecord(runId);
    if (exact != null) return exact;
    final fallback = await _gpsRepo.getUnfinishedRun(userId: _currentUserId);
    if (fallback != null && fallback['id'] == runId) {
      return fallback;
    }
    return null;
  }

  /// Cold-Boot Recovery: Finalizes and converts an interrupted run into a RunSummaryEntity.
  Future<RunSummaryEntity?> recoverAndFinishRun(String runId) async {
    final points = await _gpsRepo.getBreadcrumbs(runId);
    if (!ref.mounted) return null;
    final record = await _loadRunRecordForRecovery(runId);
    if (!ref.mounted) return null;

    final userId = _normalizeUserId(
      (record?['user_id'] as String?) ?? _currentUserId,
    );
    final distanceMeters =
        (record?['distance_meters'] as num?)?.toDouble() ?? 0.0;
    final movingMs = (record?['moving_ms'] as num?)?.toInt() ?? 0;
    final elapsedMs = (record?['elapsed_ms'] as num?)?.toInt() ?? movingMs;
    final steps = (record?['total_steps'] as num?)?.toInt() ?? 0;
    final recordLastEpochId =
        (record?['last_epoch_id'] as num?)?.toInt() ?? 0;

    final startedAtEpoch = (record?['started_at'] as num?)?.toInt();
    final DateTime startedAt;
    if (points.isNotEmpty) {
      startedAt = points.first.timestamp.toLocal();
    } else if (startedAtEpoch != null) {
      startedAt = DateTime.fromMillisecondsSinceEpoch(startedAtEpoch).toLocal();
    } else {
      startedAt = DateTime.now();
    }
    final now = DateTime.now();
    final endedAt = now.isBefore(startedAt) ? startedAt : now;

    final movingSec = movingMs ~/ 1000;
    final elapsedSec = elapsedMs ~/ 1000;

    final reconstructed = _reconstructTelemetryFromBreadcrumbs(
      points,
      fallbackDistanceMeters: distanceMeters,
      fallbackMovingMs: movingMs,
      fallbackSteps: steps,
    );
    final resolvedEpochId = math.max(recordLastEpochId, reconstructed.maxEpochId);

    try {
      await _gpsRepo.updateRunRecord(
        runId: runId,
        status: 'completed',
        startedAt: startedAt,
        endedAt: endedAt,
        elapsedMs: elapsedMs,
        movingMs: movingMs,
        distanceMeters: distanceMeters,
        totalSteps: steps,
        userId: userId,
        lastEpochId: resolvedEpochId,
      );
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[recoverAndFinishRun] DB update error: $e');
      }
      AppCrashReporter.recordError(
        e,
        st,
        reason: 'recoverAndFinishRun_db_error',
      );
    }

    if (!ref.mounted) return null;
    state = state.copyWith(clearUnfinishedRun: true);

    ({int peakKmIndex, double paceSecondsPerKm})? peakResult;
    try {
      if (points.length >= 2) {
        peakResult = GpsFilter.findPeakKm(points);
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[recoverAndFinishRun] findPeakKm calculation skipped: $e');
      }
    }

    final avgPace = (movingSec > 0 && distanceMeters >= 10.0)
        ? (movingSec / (distanceMeters / 1000.0))
        : 0.0;
    final avgCadence = (movingSec > 0 && steps > 0)
        ? (steps / (movingSec / 60.0))
            .clamp(0.0, StepCadenceRepository.maxPhysiologicalCadenceSpm)
        : 0.0;
    final avgStepLength =
        (steps > 0 && distanceMeters > 0) ? (distanceMeters / steps) : 0.0;

    final summary = RunSummaryEntity(
      runId: runId,
      startedAt: startedAt,
      endedAt: endedAt,
      distanceMeters: distanceMeters,
      durationSeconds:
          elapsedSec > 0 ? elapsedSec : (movingSec > 0 ? movingSec : 1),
      movingSeconds: movingSec,
      avgPaceSecondsPerKm: avgPace,
      peakKmPaceSecondsPerKm: peakResult?.paceSecondsPerKm,
      peakKmIndex: peakResult?.peakKmIndex,
      elevationGainMeters: reconstructed.elevationGainMeters,
      elevationLossMeters: reconstructed.elevationLossMeters,
      totalSteps: steps,
      avgCadenceSpm: avgCadence,
      avgStepLengthMeters: avgStepLength,
      estimatedCalories: reconstructed.estimatedCalories,
      splits: List<RunSplit>.unmodifiable(reconstructed.splits),
      breadcrumbs: points,
    );

    if (ref.mounted) {
      try {
        ref.read(runHistoryNotifierProvider.notifier).addRun(summary);
        if (kDebugMode) {
          debugPrint(
            '[recoverAndFinishRun] Run $runId auto-persisted to history.',
          );
        }
      } catch (e, st) {
        if (kDebugMode) {
          debugPrint(
            '[recoverAndFinishRun] Error auto-persisting run $runId: $e',
          );
        }
        AppCrashReporter.recordError(
          e,
          st,
          reason: 'recover_auto_persist_error',
        );
      }

      unawaited(
        ref.read(analyticsServiceProvider).logEvent(
          'run_completed',
          parameters: {
            'distance_meters': distanceMeters.round(),
            'moving_seconds': movingSec,
            'elapsed_seconds': elapsedSec,
            'splits_count': reconstructed.splits.length,
            'recovered': 1,
          },
        ),
      );
    }

    return summary;
  }

  /// Cold-Boot Recovery: Resumes tracking an interrupted run seamlessly.
  Future<void> resumeInterruptedRun(String runId) async {
    if (state.isActive || state.status == TrackingStatus.acquiring) return;
    final token = ++_acquisitionToken;

    // 1. Verify location service & permission before starting stream
    final serviceEnabled = await _gpsRepo.isLocationServiceEnabled();
    if (!ref.mounted || _acquisitionToken != token) return;
    if (!serviceEnabled) {
      state = state.copyWith(
        errorMessage:
            'GPS is disabled on your device. Please turn on Location in quick settings.',
      );
      await _gpsRepo.openLocationSettings();
      return;
    }

    final permission = await _gpsRepo.requestPermission();
    if (!ref.mounted || _acquisitionToken != token) return;
    if (!permission) {
      state = state.copyWith(
        errorMessage: 'Location permission denied. Please enable it in Settings.',
      );
      return;
    }

    final points = await _gpsRepo.getBreadcrumbs(runId);
    if (!ref.mounted || _acquisitionToken != token) return;
    final record = await _loadRunRecordForRecovery(runId);
    if (!ref.mounted || _acquisitionToken != token) return;

    final userId = _normalizeUserId(
      (record?['user_id'] as String?) ?? _currentUserId,
    );
    final distanceMeters =
        (record?['distance_meters'] as num?)?.toDouble() ?? 0.0;
    final movingMs = (record?['moving_ms'] as num?)?.toInt() ?? 0;
    final elapsedMs = (record?['elapsed_ms'] as num?)?.toInt() ?? movingMs;
    final steps = (record?['total_steps'] as num?)?.toInt() ?? 0;
    final recordLastEpochId =
        (record?['last_epoch_id'] as num?)?.toInt() ?? 0;
    final startedAtMs = (record?['started_at'] as num?)?.toInt();
    final startedAt = points.isNotEmpty
        ? points.first.timestamp.toLocal()
        : (startedAtMs != null
            ? DateTime.fromMillisecondsSinceEpoch(startedAtMs).toLocal()
            : DateTime.now());

    final reconstructed = _reconstructTelemetryFromBreadcrumbs(
      points,
      fallbackDistanceMeters: distanceMeters,
      fallbackMovingMs: movingMs,
      fallbackSteps: steps,
    );

    _cleanup();
    _resetTelemetryVariables();
    _discardedRunIds.remove(runId);

    _activeRunUserId = userId;
    _useGpsStream = true;
    _elapsedOffsetMs = elapsedMs;
    _movingMs = movingMs;
    _recoveredStepsOffset = steps;
    _totalSteps = steps;
    _lastFixSteps = steps;

    // Restore reconstructed pre-crash telemetry, splits, elevation & calories
    _splits.addAll(reconstructed.splits);
    _baseCompletedKm = reconstructed.splits.isNotEmpty
        ? 0
        : (distanceMeters ~/ 1000);
    _lastSplitDistanceMeters = reconstructed.lastSplitDistanceMeters;
    _lastSplitMovingMs = reconstructed.lastSplitMovingMs;
    _lastSplitAltitude = reconstructed.lastSplitAltitude;
    _lastSplitSteps = reconstructed.lastSplitSteps;
    _cumulativeGainMeters = reconstructed.elevationGainMeters;
    _cumulativeLossMeters = reconstructed.elevationLossMeters;
    _cumulativeCalories = reconstructed.estimatedCalories;
    _anchorAltitude = reconstructed.anchorAltitude;
    _lastSmoothedAltitude = reconstructed.lastSmoothedAltitude;

    final movingSec = movingMs ~/ 1000;
    if (movingSec > 0 && steps > 0) {
      _avgCadenceSpm = (steps / (movingSec / 60.0))
          .clamp(0.0, StepCadenceRepository.maxPhysiologicalCadenceSpm);
    }
    if (steps > 50 && distanceMeters > 100.0) {
      _estimatedStepLengthM = distanceMeters / steps;
    }

    // Recovery Gap Rule: Discontinuous straight-line jump across crash is omitted from distance
    _lastValidLat = null;
    _lastValidLng = null;

    // Increment sequential epoch_id monotonically from persisted run/breadcrumb epoch
    _epochId = math.max(recordLastEpochId, reconstructed.maxEpochId) + 1;

    _monotonicStopwatch.start();
    final nowMono = _monotonicStopwatch.elapsedMilliseconds;
    _lastMovingTickMs = nowMono;
    _lastPaceTickMs = nowMono;
    _startOneSecondTimer();
    _startStepTracking();

    final avgPace = (movingSec > 0 && distanceMeters >= 10.0)
        ? (movingSec / (distanceMeters / 1000.0))
        : 0.0;

    state = TrackingState(
      status: TrackingStatus.running,
      runId: runId,
      epochId: _epochId,
      distanceMeters: distanceMeters,
      elapsedSeconds: elapsedMs ~/ 1000,
      movingSeconds: movingSec,
      averagePaceSecondsPerKm: avgPace,
      splits: List<RunSplit>.unmodifiable(_splits),
      totalSteps: steps,
      averageCadenceSpm: _avgCadenceSpm,
      estimatedStepLengthMeters: _estimatedStepLengthM,
      estimatedCalories: _cumulativeCalories,
      currentAltitude: _lastSmoothedAltitude,
      elevationGainMeters: _cumulativeGainMeters,
      elevationLossMeters: _cumulativeLossMeters,
      breadcrumbs: points,
      lastKnownLatitude:
          points.isNotEmpty ? points.last.latitude : state.lastKnownLatitude,
      lastKnownLongitude:
          points.isNotEmpty ? points.last.longitude : state.lastKnownLongitude,
    );

    _startPositionStream();

    try {
      await _gpsRepo.updateRunRecord(
        runId: runId,
        status: 'running',
        startedAt: startedAt,
        elapsedMs: elapsedMs,
        movingMs: movingMs,
        distanceMeters: distanceMeters,
        totalSteps: steps,
        userId: _activeRunUserId,
        lastEpochId: _epochId,
      );
    } catch (e, st) {
      AppCrashReporter.recordError(
        e,
        st,
        reason: 'resume_interrupted_update_run_error',
      );
    }
    if (!ref.mounted) return;

    try {
      await _gpsRepo.logEvent(
        RunEvent(
          runId: runId,
          epochId: _epochId,
          eventType: 'paused_gap',
          monotonicMs: _monotonicStopwatch.elapsedMilliseconds,
          timestamp: DateTime.now(),
          extraJson:
              '{"resumed_from_crash": true, "suppressed_gap_distance": true}',
        ),
      );
    } catch (e, st) {
      AppCrashReporter.recordError(
        e,
        st,
        reason: 'resume_interrupted_log_event_error',
      );
    }

    if (ref.mounted) {
      unawaited(
        ref.read(analyticsServiceProvider).logEvent(
          'run_started',
          parameters: {
            'mode': 'resumed',
            'epoch_id': _epochId,
          },
        ),
      );
    }
  }

  /// Discards the interrupted run and purges its stored telemetry.
  Future<void> discardUnfinishedRun(String runId) async {
    _discardedRunIds.add(runId);
    await _gpsRepo.deleteBreadcrumbs(runId);
    if (!ref.mounted) return;
    state = state.copyWith(clearUnfinishedRun: true);
  }

  // ── Public API ─────────────────────────────────────────────────────────────

  Future<void> startRun() async {
    if (state.isActive || state.status == TrackingStatus.acquiring) return;

    final token = ++_acquisitionToken;
    final runId = const Uuid().v4();
    final userId = _currentUserId;
    _epochId = 0;
    _activeRunUserId = userId;
    _discardedRunIds.remove(runId);

    state = TrackingState(
      status: TrackingStatus.acquiring,
      runId: runId,
      epochId: _epochId,
      lastKnownLatitude: state.lastKnownLatitude,
      lastKnownLongitude: state.lastKnownLongitude,
    );

    // 1. Check if device location service (GPS switch) is enabled
    final serviceEnabled = await _gpsRepo.isLocationServiceEnabled();
    if (!ref.mounted ||
        _acquisitionToken != token ||
        state.status != TrackingStatus.acquiring) {
      return;
    }
    if (!serviceEnabled) {
      state = state.copyWith(
        status: TrackingStatus.idle,
        errorMessage:
            'GPS is disabled on your device. Please turn on Location in quick settings.',
      );
      await _gpsRepo.openLocationSettings();
      return;
    }

    // 2. Request location and notification permissions
    final permission = await _gpsRepo.requestPermission();
    if (!ref.mounted ||
        _acquisitionToken != token ||
        state.status != TrackingStatus.acquiring) {
      return;
    }
    if (!permission) {
      state = state.copyWith(
        status: TrackingStatus.idle,
        errorMessage: 'Location permission denied. Please enable it in Settings.',
      );
      return;
    }

    _cleanup();
    _resetTelemetryVariables();
    _epochId = 0;
    _activeRunUserId = userId;
    _useGpsStream = true;
    _monotonicStopwatch.start();
    final nowMono = _monotonicStopwatch.elapsedMilliseconds;
    _lastMovingTickMs = nowMono;
    _lastPaceTickMs = nowMono;
    _startOneSecondTimer();
    _startStepTracking();
    _startPositionStream();

    try {
      await _gpsRepo.updateRunRecord(
        runId: runId,
        status: 'running',
        startedAt: DateTime.now(),
        elapsedMs: 0,
        movingMs: 0,
        distanceMeters: 0,
        totalSteps: 0,
        userId: _activeRunUserId,
        lastEpochId: _epochId,
      );
    } catch (e, st) {
      AppCrashReporter.recordError(e, st, reason: 'startRun_db_error');
    }
    if (!ref.mounted ||
        _acquisitionToken != token ||
        _discardedRunIds.contains(runId) ||
        state.status != TrackingStatus.acquiring) {
      if (_discardedRunIds.contains(runId)) {
        _cleanup();
        unawaited(
          _gpsRepo.deleteBreadcrumbs(runId).catchError((Object e, StackTrace st) {
            AppCrashReporter.recordError(
              e,
              st,
              reason: 'cancel_acquisition_late_cleanup_error',
            );
          }),
        );
      }
      return;
    }

    try {
      await _gpsRepo.logEvent(
        RunEvent(
          runId: runId,
          epochId: _epochId,
          eventType: 'start',
          monotonicMs: _monotonicStopwatch.elapsedMilliseconds,
          timestamp: DateTime.now(),
        ),
      );
    } catch (e, st) {
      AppCrashReporter.recordError(e, st, reason: 'startRun_logEvent_error');
    }
    if (!ref.mounted ||
        _acquisitionToken != token ||
        _discardedRunIds.contains(runId) ||
        state.status != TrackingStatus.acquiring) {
      return;
    }

    unawaited(
      ref.read(analyticsServiceProvider).logEvent(
        'run_started',
        parameters: {
          'mode': 'gps',
          'epoch_id': _epochId,
        },
      ),
    );

    // Short loading window (~1.5s): transition into running state so runner
    // never gets held back by delayed satellite/browser fixes.
    _acquisitionTimer?.cancel();
    _acquisitionTimer = Timer(const Duration(milliseconds: 1500), () {
      _acquisitionTimer = null;
      if (!ref.mounted ||
          _acquisitionToken != token ||
          state.status != TrackingStatus.acquiring) {
        return;
      }
      completeAcquisitionAndRun();
    });
  }

  /// Starts an indoor / GPS-free run from the acquiring screen using timer + pedometer
  /// without requiring an initial GPS fix or GNSS lock.
  Future<void> startWithoutGps() async {
    if (state.isActive) return;

    final token = ++_acquisitionToken;
    final runId = state.runId ?? const Uuid().v4();
    final userId = _currentUserId;
    final lastLat = state.lastKnownLatitude;
    final lastLng = state.lastKnownLongitude;

    _cleanup();
    _resetTelemetryVariables();
    _discardedRunIds.remove(runId);

    _epochId = 0;
    _activeRunUserId = userId;
    _useGpsStream = false;
    _isGpsStreamActive = false;

    _monotonicStopwatch.start();
    final nowMono = _monotonicStopwatch.elapsedMilliseconds;
    _lastMovingTickMs = nowMono;
    _lastPaceTickMs = nowMono;
    _startOneSecondTimer();
    _startStepTracking();

    state = TrackingState(
      status: TrackingStatus.running,
      runId: runId,
      epochId: _epochId,
      gpsConfidence: 'Poor',
      lastKnownLatitude: lastLat,
      lastKnownLongitude: lastLng,
    );

    try {
      await _gpsRepo.updateRunRecord(
        runId: runId,
        status: 'running',
        startedAt: DateTime.now(),
        elapsedMs: 0,
        movingMs: 0,
        distanceMeters: 0,
        totalSteps: 0,
        userId: _activeRunUserId,
        lastEpochId: _epochId,
      );
    } catch (e, st) {
      AppCrashReporter.recordError(e, st, reason: 'startWithoutGps_db_error');
    }
    if (!ref.mounted ||
        _acquisitionToken != token ||
        _discardedRunIds.contains(runId)) {
      if (_discardedRunIds.contains(runId)) {
        unawaited(
          _gpsRepo.deleteBreadcrumbs(runId).catchError((Object e, StackTrace st) {
            AppCrashReporter.recordError(
              e,
              st,
              reason: 'startWithoutGps_late_cleanup_error',
            );
          }),
        );
      }
      return;
    }

    try {
      await _gpsRepo.logEvent(
        RunEvent(
          runId: runId,
          epochId: _epochId,
          eventType: 'start',
          monotonicMs: _monotonicStopwatch.elapsedMilliseconds,
          timestamp: DateTime.now(),
          extraJson: '{"without_gps": true}',
        ),
      );
    } catch (e, st) {
      AppCrashReporter.recordError(
        e,
        st,
        reason: 'startWithoutGps_logEvent_error',
      );
    }

    if (ref.mounted && _acquisitionToken == token) {
      unawaited(
        ref.read(analyticsServiceProvider).logEvent(
          'run_started',
          parameters: {
            'mode': 'without_gps',
            'epoch_id': _epochId,
          },
        ),
      );
    }
  }

  void completeAcquisitionAndRun() {
    if (!ref.mounted) return;
    if (state.status == TrackingStatus.acquiring) {
      _acquisitionTimer?.cancel();
      _acquisitionTimer = null;
      final nowMono = _monotonicStopwatch.elapsedMilliseconds;
      _lastMovingTickMs = nowMono;
      _lastPaceTickMs = nowMono;
      state = state.copyWith(
        status: TrackingStatus.running,
        gpsConfidence:
            state.gpsConfidence.isEmpty ? 'High' : state.gpsConfidence,
      );
    }
  }

  void cancelAcquisition() {
    _acquisitionToken++;
    final runId = state.runId;
    final lastLat = state.lastKnownLatitude;
    final lastLng = state.lastKnownLongitude;
    _cleanup();
    _pendingTelemetryBatch.clear();
    if (runId != null) {
      _discardedRunIds.add(runId);
      unawaited(_purgeRunSafely(runId));
    }
    _resetTelemetryVariables();
    if (!ref.mounted) return;
    state = TrackingState(
      status: TrackingStatus.idle,
      lastKnownLatitude: lastLat,
      lastKnownLongitude: lastLng,
    );
  }

  void pauseRun() {
    if (state.status != TrackingStatus.running) return;
    final runId = state.runId;
    if (runId == null) return;

    final nowMono = _monotonicStopwatch.elapsedMilliseconds;
    _integrateMovingTime(nowMono);

    // Release native GPS hardware (Android FGS/WakeLock & iOS CLLocationManager)
    _streamGeneration++;
    _positionSub?.cancel();
    _positionSub = null;
    _webLocationTimer?.cancel();
    _webLocationTimer = null;
    _isGpsStreamActive = false;

    _stepRepo.pause();

    _isAutoPaused = false;
    _consecutiveSlowSeconds = 0.0;
    _smoothedSpeedMps = 0.0;
    _currentDampedLivePace = 0.0;

    state = state.copyWith(
      status: TrackingStatus.paused,
      isAutoPaused: false,
      movingSeconds: _movingMs ~/ 1000,
      currentPaceSecondsPerKm: 0.0,
      currentGapSecondsPerKm: 0.0,
    );

    unawaited(
      _gpsRepo
          .logEvent(
            RunEvent(
              runId: runId,
              epochId: _epochId,
              eventType: 'manual_pause',
              monotonicMs: nowMono,
              timestamp: DateTime.now(),
            ),
          )
          .catchError((Object e, StackTrace st) {
        AppCrashReporter.recordError(e, st, reason: 'manual_pause_log_error');
      }),
    );

    unawaited(_flushBatch(runIdOverride: runId, forceCheckpointWhenEmpty: true));
  }

  void resumeRun() {
    if (state.status != TrackingStatus.paused) return;
    final runId = state.runId;
    if (runId == null) return;

    final nowMono = _monotonicStopwatch.elapsedMilliseconds;
    _isAutoPaused = false;
    _consecutiveSlowSeconds = 0.0;
    _lastMovingTickMs = nowMono;
    _lastPaceTickMs = nowMono;
    _lastFixMonotonicMs = nowMono;
    _lastValidFixMonotonicMs = nowMono;
    _lastValidLat = null;
    _lastValidLng = null;
    _consecutiveTeleportRejects = 0;

    _stepRepo.resume();

    state = state.copyWith(status: TrackingStatus.running, isAutoPaused: false);

    if (_useGpsStream) {
      _startPositionStream();
    }

    unawaited(
      _gpsRepo
          .logEvent(
            RunEvent(
              runId: runId,
              epochId: _epochId,
              eventType: 'manual_resume',
              monotonicMs: nowMono,
              timestamp: DateTime.now(),
            ),
          )
          .catchError((Object e, StackTrace st) {
        AppCrashReporter.recordError(e, st, reason: 'manual_resume_log_error');
      }),
    );
  }

  Future<RunSummaryEntity?> stopRun() async {
    if (!state.isActive) return null;
    final runId = state.runId;
    if (runId == null) return null;

    final nowMono = _monotonicStopwatch.elapsedMilliseconds;
    _integrateMovingTime(nowMono);

    final breadcrumbs = List<BreadcrumbPoint>.from(state.breadcrumbs);
    final distanceM = state.distanceMeters;
    final movingMs = _movingMs;
    final movingSec = movingMs ~/ 1000;
    final elapsedMs = _elapsedOffsetMs + nowMono;
    final elapsedSec = math.max(state.elapsedSeconds, elapsedMs ~/ 1000);

    final currentLat = state.currentLatitude;
    final currentLng = state.currentLongitude;
    final currentAlt = state.currentAltitude;
    final currentAcc = state.currentAccuracyMeters;
    final totalSteps = _totalSteps;
    final gainMeters = _cumulativeGainMeters;
    final lossMeters = _cumulativeLossMeters;
    final calories = _cumulativeCalories;
    final splits = List<RunSplit>.unmodifiable(_splits);
    final epochId = _epochId;
    final userId = _activeRunUserId;

    // Synchronously transition to stopped BEFORE awaiting I/O to guard against double-tap races
    _cleanup();
    state = state.copyWith(
      status: TrackingStatus.stopped,
      movingSeconds: movingSec,
      elapsedSeconds: elapsedSec,
    );

    // Atomically flush any pending breadcrumbs BEFORE marking the run record 'completed'
    await _flushBatch(runIdOverride: runId, updateRecord: true);

    final startedAt = breadcrumbs.isNotEmpty
        ? breadcrumbs.first.timestamp.toLocal()
        : DateTime.now().subtract(
            Duration(seconds: elapsedSec > 0 ? elapsedSec : 0),
          );
    final now = DateTime.now();
    final endedAt = now.isBefore(startedAt) ? startedAt : now;

    try {
      await _gpsRepo.updateRunRecord(
        runId: runId,
        status: 'completed',
        startedAt: startedAt,
        endedAt: endedAt,
        elapsedMs: elapsedSec * 1000,
        movingMs: movingMs,
        distanceMeters: distanceM,
        totalSteps: totalSteps,
        userId: userId,
        lastEpochId: epochId,
      );
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[stopRun] SQLite updateRunRecord failed: $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'stopRun_db_error');
    }

    // Ensure at least one valid breadcrumb exists for summary visualization when GPS was available
    if (breadcrumbs.isEmpty &&
        currentLat != null &&
        currentLng != null &&
        GeoMath.isValidCoordinate(currentLat, currentLng)) {
      breadcrumbs.add(
        BreadcrumbPoint(
          runId: runId,
          epochId: epochId,
          latitude: currentLat,
          longitude: currentLng,
          altitude: (currentAlt != null && currentAlt.isFinite)
              ? currentAlt
              : null,
          accuracy: (currentAcc != null && currentAcc.isFinite && currentAcc > 0)
              ? currentAcc
              : 5.0,
          dopplerSpeed: 0.0,
          hardwareSteps: totalSteps,
          monotonicMs: nowMono,
          timestamp: endedAt,
        ),
      );
    }

    ({int peakKmIndex, double paceSecondsPerKm})? peakResult;
    try {
      if (breadcrumbs.length >= 2) {
        peakResult = GpsFilter.findPeakKm(breadcrumbs);
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[stopRun] findPeakKm calculation skipped: $e');
      }
    }

    final avgPace = (movingSec > 0 && distanceM >= 10.0)
        ? (movingSec / (distanceM / 1000.0))
        : 0.0;

    final finalAvgCadenceSpm = (movingSec > 0 && totalSteps > 0)
        ? (totalSteps / (movingSec / 60.0))
            .clamp(0.0, StepCadenceRepository.maxPhysiologicalCadenceSpm)
        : _avgCadenceSpm;
    final finalAvgStepLengthM = (totalSteps > 0 && distanceM > 0)
        ? (distanceM / totalSteps)
        : _estimatedStepLengthM;

    final summary = RunSummaryEntity(
      runId: runId,
      startedAt: startedAt,
      endedAt: endedAt,
      distanceMeters: distanceM,
      durationSeconds:
          elapsedSec > 0 ? elapsedSec : (movingSec > 0 ? movingSec : 1),
      movingSeconds: movingSec,
      avgPaceSecondsPerKm: avgPace,
      peakKmPaceSecondsPerKm: peakResult?.paceSecondsPerKm,
      peakKmIndex: peakResult?.peakKmIndex,
      elevationGainMeters: gainMeters,
      elevationLossMeters: lossMeters,
      totalSteps: totalSteps,
      avgCadenceSpm: finalAvgCadenceSpm,
      avgStepLengthMeters: finalAvgStepLengthM,
      estimatedCalories: calories,
      splits: splits,
      breadcrumbs: breadcrumbs,
    );

    if (ref.mounted) {
      try {
        ref.read(runHistoryNotifierProvider.notifier).addRun(summary);
        if (kDebugMode) {
          debugPrint(
            '[BLEE_DIAG] stopRun: run $runId auto-persisted to history & local storage',
          );
        }
      } catch (e, st) {
        if (kDebugMode) {
          debugPrint('[stopRun] Error auto-persisting run $runId: $e');
        }
        AppCrashReporter.recordError(
          e,
          st,
          reason: 'stopRun_auto_persist_error',
        );
      }

      unawaited(
        ref.read(analyticsServiceProvider).logEvent(
          'run_completed',
          parameters: {
            'distance_meters': distanceM.round(),
            'moving_seconds': movingSec,
            'elapsed_seconds': elapsedSec,
            'splits_count': splits.length,
            'recovered': 0,
          },
        ),
      );
    }

    if (kDebugMode) {
      debugPrint(
        '[BLEE_DIAG] stopRun: finished run=$runId, dist=${distanceM.toStringAsFixed(1)}m, points=${breadcrumbs.length}',
      );
    }

    if (ref.mounted) {
      state = const TrackingState(status: TrackingStatus.stopped);
    }
    return summary;
  }

  /// Discards the currently active or paused run and purges all recorded telemetry.
  Future<void> discardCurrentRun() async {
    _acquisitionToken++;
    final runId = state.runId;
    final lastLat = state.lastKnownLatitude;
    final lastLng = state.lastKnownLongitude;
    if (runId != null) {
      _discardedRunIds.add(runId);
    }
    _cleanup();
    _pendingTelemetryBatch.clear();

    // Await any in-flight flush before deleting SQLite rows so it can never resurrect the run
    await _awaitInFlightFlush();

    if (runId != null) {
      try {
        await _gpsRepo.deleteBreadcrumbs(runId);
      } catch (e, st) {
        if (kDebugMode) {
          debugPrint('[discardCurrentRun] Error purging run $runId: $e');
        }
        AppCrashReporter.recordError(
          e,
          st,
          reason: 'discard_current_run_error',
        );
      }
    }
    _resetTelemetryVariables();
    if (!ref.mounted) return;
    state = TrackingState(
      status: TrackingStatus.idle,
      lastKnownLatitude: lastLat,
      lastKnownLongitude: lastLng,
    );
  }

  /// Resets the tracker back to idle ready-to-run state.
  void resetToIdle() {
    final lastLat = state.lastKnownLatitude;
    final lastLng = state.lastKnownLongitude;
    _cleanup();
    if (!ref.mounted) return;
    state = TrackingState(
      status: TrackingStatus.idle,
      lastKnownLatitude: lastLat,
      lastKnownLongitude: lastLng,
    );
  }

  /// Starts a synthetic demo run simulating realistic cadence, hills, and splits.
  Future<void> startDemoRun() async {
    if (state.isActive || state.status == TrackingStatus.acquiring) return;
    _cleanup();

    final runId = const Uuid().v4();
    _resetTelemetryVariables();
    _epochId = 0;
    _activeRunUserId = _currentUserId;
    _useGpsStream = false;
    _isGpsStreamActive = false;
    _discardedRunIds.remove(runId);

    _monotonicStopwatch.start();
    final nowMono = _monotonicStopwatch.elapsedMilliseconds;
    _lastMovingTickMs = nowMono;
    _lastPaceTickMs = nowMono;

    state = TrackingState(
      status: TrackingStatus.running,
      runId: runId,
      epochId: _epochId,
      currentAccuracyMeters: 3.5,
      gpsConfidence: 'High',
    );

    const baseLat = 14.5507;
    const baseLng = 121.0500;
    const baseAlt = 25.0;
    _anchorAltitude = baseAlt;
    _lastSplitAltitude = baseAlt;
    _lastSmoothedAltitude = baseAlt;
    _lastGradient = 0.04;
    _demoStep = 0;

    _startOneSecondTimer();

    _demoTimer?.cancel();
    _demoTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!ref.mounted || state.status != TrackingStatus.running) return;
      _demoStep++;

      final nowTickMs = _monotonicStopwatch.elapsedMilliseconds;
      final prevDist = state.distanceMeters;
      final prevMovingMs = _movingMs;
      final prevAlt = _lastSmoothedAltitude;
      final prevSteps = _totalSteps;

      _integrateMovingTime(nowTickMs);

      final stepAngle = _demoStep * 0.08;
      final lat = baseLat + (0.0018 * math.sin(stepAngle));
      final lng = baseLng + (0.0018 * math.cos(stepAngle));
      // Simulate gentle rolling hills: 25m to 45m elevation
      final alt = baseAlt + (10.0 * math.sin(_demoStep * 0.03));
      final newDist = prevDist + 3.33; // ~12 km/h (5:00 /km pace)
      _smoothedSpeedMps = 3.33;

      _totalSteps += 3; // ~180 SPM
      _currentCadenceSpm = 178.0;
      _avgCadenceSpm = 176.0;
      _estimatedStepLengthM = 1.12;

      final smoothedAlt = _handleAltitude(alt, newDist);
      _lastSmoothedAltitude = smoothedAlt;

      final point = BreadcrumbPoint(
        runId: runId,
        epochId: _epochId,
        latitude: lat,
        longitude: lng,
        altitude: alt,
        accuracy: 3.2,
        dopplerSpeed: 3.33,
        hardwareSteps: _totalSteps,
        monotonicMs: nowTickMs,
        timestamp: DateTime.now(),
      );

      _pendingTelemetryBatch.add(point);
      if (_pendingTelemetryBatch.length >= _batchFlushPointThreshold &&
          _inFlightFlush == null) {
        unawaited(_flushBatch(runIdOverride: runId));
      }

      const livePace = 300.0; // 5:00 min/km
      final gap = GpsFilter.calculateMinettiGap(
        actualPaceSecondsPerKm: livePace,
        gradientFraction: 0.04,
      );

      // Accumulate Calories
      _cumulativeCalories += GpsFilter.calculateAcsmKcalBurnPerSecond(
        speedMps: 3.33,
        gradientFraction: 0.04,
        runnerWeightKg: 70.0,
      );

      // Split check with linear interpolation
      _checkSplit(
        runId: runId,
        prevDistanceMeters: prevDist,
        currentDistanceMeters: newDist,
        prevMovingMs: prevMovingMs,
        currentMovingMs: _movingMs,
        prevAltitude: prevAlt,
        currentAltitude: smoothedAlt,
        prevSteps: prevSteps,
        currentSteps: _totalSteps,
      );

      state = state.copyWith(
        distanceMeters: newDist,
        currentPaceSecondsPerKm: livePace,
        currentGapSecondsPerKm: gap,
        currentAltitude: alt,
        elevationGainMeters: _cumulativeGainMeters,
        elevationLossMeters: _cumulativeLossMeters,
        totalSteps: _totalSteps,
        currentCadenceSpm: _currentCadenceSpm,
        averageCadenceSpm: _avgCadenceSpm,
        estimatedStepLengthMeters: _estimatedStepLengthM,
        estimatedCalories: _cumulativeCalories,
        splits: List<RunSplit>.unmodifiable(_splits),
        breadcrumbs: [...state.breadcrumbs, point],
      );
    });
  }

  // ── Private Pipeline & Sensor Handlers ─────────────────────────────────────

  void _startPositionStream() {
    _positionSub?.cancel();
    _webLocationTimer?.cancel();
    final gen = ++_streamGeneration;
    _isGpsStreamActive = true;
    _gpsStreamStartedMonotonicMs = _monotonicStopwatch.elapsedMilliseconds;

    _positionSub = _gpsRepo.getPositionStream().listen(
      (pos) {
        if (gen != _streamGeneration) return;
        _onPosition(pos);
      },
      onError: (Object e, StackTrace st) {
        if (!ref.mounted || gen != _streamGeneration) return;
        AppCrashReporter.recordError(e, st, reason: 'gps_stream_error');
        state = state.copyWith(
          errorMessage: 'GPS signal lost. Reconnecting...',
          gpsConfidence: 'Poor',
        );
      },
    );

    // Prompt immediate fix on web / stationary devices so we don't wait for physical movement
    _gpsRepo.getCurrentPosition().then((pos) {
      if (!ref.mounted ||
          pos == null ||
          gen != _streamGeneration ||
          !_isGpsStreamActive) {
        return;
      }
      if (state.status == TrackingStatus.acquiring ||
          state.status == TrackingStatus.running) {
        _onPosition(pos);
      }
    });

    // In web browsers, watchPosition can be throttled or delayed.
    // Periodic polling ensures continuous GPS updates every 2 seconds while actively running.
    if (kIsWeb) {
      _webLocationTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
        if (!ref.mounted ||
            gen != _streamGeneration ||
            !_isGpsStreamActive ||
            state.status != TrackingStatus.running) {
          return;
        }
        final pos = await _gpsRepo.getCurrentPosition();
        if (!ref.mounted ||
            pos == null ||
            gen != _streamGeneration ||
            !_isGpsStreamActive ||
            state.status != TrackingStatus.running) {
          return;
        }
        _onPosition(pos);
      });
    }
  }

  void _startStepTracking() {
    unawaited(_stepRepo.startTracking());
    _stepSub?.cancel();
    _stepSub = _stepRepo.stepStream.listen((stepData) {
      if (!ref.mounted) return;
      _totalSteps = _recoveredStepsOffset + stepData.totalRunSteps;
      _currentCadenceSpm = stepData.currentCadenceSpm;
      _isStepBuffered = stepData.isBuffered;

      if (_totalSteps > 50 && state.distanceMeters > 100.0) {
        _estimatedStepLengthM = state.distanceMeters / _totalSteps;
      }
      final movingSec = _movingMs ~/ 1000;
      if (movingSec > 0) {
        _avgCadenceSpm = (_totalSteps / (movingSec / 60.0))
            .clamp(0.0, StepCadenceRepository.maxPhysiologicalCadenceSpm);
      }

      if (state.status == TrackingStatus.running) {
        state = state.copyWith(
          totalSteps: _totalSteps,
          currentCadenceSpm: _currentCadenceSpm,
          averageCadenceSpm: _avgCadenceSpm,
          estimatedStepLengthMeters: _estimatedStepLengthM,
          isStepBuffered: _isStepBuffered,
        );
      }
    });
  }

  /// Accumulates moving duration without any artificial Doze cap whenever
  /// the runner is continuously moving (called from both 1s timer and GPS fixes).
  void _integrateMovingTime(int nowMonotonicMs) {
    final isMoving = !_isAutoPaused && state.status == TrackingStatus.running;
    final dtMs = nowMonotonicMs - _lastMovingTickMs;
    if (isMoving && dtMs > 0) {
      _movingMs += dtMs;
    }
    if (nowMonotonicMs > _lastMovingTickMs) {
      _lastMovingTickMs = nowMonotonicMs;
    }
  }

  void _startOneSecondTimer() {
    _oneSecondTimer?.cancel();
    _oneSecondTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!ref.mounted || !state.isActive) return;

      final nowMonotonicMs = _monotonicStopwatch.elapsedMilliseconds;
      final elapsedSec = (_elapsedOffsetMs + nowMonotonicMs) ~/ 1000;

      // 1. Integrate moving time accurately across Doze / background throttling
      _integrateMovingTime(nowMonotonicMs);

      final isMoving = !_isAutoPaused && state.status == TrackingStatus.running;
      final paceDtMs = nowMonotonicMs - _lastPaceTickMs;
      _lastPaceTickMs = nowMonotonicMs;
      final paceDtSec = paceDtMs > 0 ? (paceDtMs / 1000.0) : 1.0;

      // 2. GPS Tunnel Staleness: decay smoothed speed & mark Poor after >12s without valid fix
      String? staleGpsConfidence;
      if (_isGpsStreamActive && state.status == TrackingStatus.running) {
        final lastFixRefMs =
            _lastValidFixMonotonicMs ?? _gpsStreamStartedMonotonicMs;
        if (lastFixRefMs != null &&
            (nowMonotonicMs - lastFixRefMs) > _gpsStaleThresholdMs) {
          _smoothedSpeedMps = GpsFilter.smoothAthleticSpeed(
            rawSpeed: 0.0,
            previousSmoothedSpeed: _smoothedSpeedMps,
            dtSeconds: paceDtSec,
          );
          staleGpsConfidence = 'Poor';
        }
      }

      // 3. Check cadence heartbeat for deep-doze buffering (skipped in synthetic demo mode)
      if (_demoTimer == null) {
        final heartbeat = _stepRepo.checkCadenceHeartbeat(isMoving: isMoving);
        _totalSteps = _recoveredStepsOffset + heartbeat.totalRunSteps;
        _currentCadenceSpm = heartbeat.currentCadenceSpm;
        _isStepBuffered = heartbeat.isBuffered;
      }

      // 4. Average pace, split pace, and cadence
      final movingSec = _movingMs ~/ 1000;
      if (_demoTimer == null) {
        if (movingSec > 0 && _totalSteps > 0) {
          _avgCadenceSpm = (_totalSteps / (movingSec / 60.0))
              .clamp(0.0, StepCadenceRepository.maxPhysiologicalCadenceSpm);
        }
        if (_totalSteps > 50 && state.distanceMeters > 100.0) {
          _estimatedStepLengthM = state.distanceMeters / _totalSteps;
        }
      }

      final avgPace = (movingSec > 0 && state.distanceMeters >= 10.0)
          ? (movingSec / (state.distanceMeters / 1000.0))
          : 0.0;

      final currentSplitDist = state.distanceMeters - _lastSplitDistanceMeters;
      final currentSplitMs = _movingMs - _lastSplitMovingMs;
      final currentSplitSec = currentSplitMs / 1000.0;
      final currentSplitPace = (currentSplitDist >= 15.0 && currentSplitSec > 0)
          ? (currentSplitSec / (currentSplitDist / 1000.0))
          : (state.distanceMeters >= 15.0 ? avgPace : 0.0);

      // 5. Single-source pace damping (never double-invoked, never counts down when paused)
      if (isMoving) {
        final targetPace = GpsFilter.speedToPace(_smoothedSpeedMps);
        _currentDampedLivePace = GpsFilter.dampPaceChange(
          targetPace: targetPace,
          currentDisplayedPace: _currentDampedLivePace,
          dtSeconds: paceDtSec,
        );
      } else {
        _currentDampedLivePace = 0.0;
      }

      final currentGapPace = (isMoving &&
              state.distanceMeters >= GpsFilter.minGapDistanceWarmupMeters &&
              _currentDampedLivePace > 0)
          ? GpsFilter.calculateMinettiGap(
              actualPaceSecondsPerKm: _currentDampedLivePace,
              gradientFraction: _lastGradient,
            )
          : _currentDampedLivePace;

      // 6. Periodic 5-second SQLite checkpoint flush
      _secondsSinceLastFlush++;
      final runId = state.runId;
      if (_secondsSinceLastFlush >= _periodicFlushIntervalSeconds &&
          runId != null &&
          _inFlightFlush == null &&
          (_pendingTelemetryBatch.isNotEmpty ||
              state.status == TrackingStatus.running)) {
        _secondsSinceLastFlush = 0;
        unawaited(
          _flushBatch(
            runIdOverride: runId,
            forceCheckpointWhenEmpty: _pendingTelemetryBatch.isEmpty,
          ),
        );
      }

      state = state.copyWith(
        elapsedSeconds: elapsedSec,
        movingSeconds: movingSec,
        currentPaceSecondsPerKm: _currentDampedLivePace,
        currentSplitPaceSecondsPerKm: currentSplitPace,
        averagePaceSecondsPerKm: avgPace,
        currentGapSecondsPerKm: currentGapPace,
        gpsConfidence: staleGpsConfidence ?? state.gpsConfidence,
        totalSteps: _totalSteps,
        currentCadenceSpm: _currentCadenceSpm,
        averageCadenceSpm: _avgCadenceSpm,
        estimatedStepLengthMeters: _estimatedStepLengthM,
        isStepBuffered: _isStepBuffered,
      );
    });
  }

  void _onPosition(Position pos) {
    if (!ref.mounted) return;
    final runId = state.runId;
    if (runId == null) return;

    // Never process fixes or auto-resume when manually paused or not actively tracking.
    // Allow fixes during auto-pause so physical movement/speed can trigger auto-resume.
    final isManuallyPaused =
        state.status == TrackingStatus.paused && !_isAutoPaused;
    if (isManuallyPaused ||
        (state.status != TrackingStatus.running &&
            state.status != TrackingStatus.acquiring &&
            !_isAutoPaused)) {
      return;
    }

    // Deduplicate stale / cached fixes (especially Web periodic getCurrentPosition polling)
    if (_lastFixTimestamp != null &&
        !pos.timestamp.isAfter(_lastFixTimestamp!)) {
      return;
    }
    _lastFixTimestamp = pos.timestamp;

    final nowMonotonicMs = _monotonicStopwatch.elapsedMilliseconds;

    // 1. Adaptive Accuracy Gate
    final double fixAccuracy = (kIsWeb && (!pos.accuracy.isFinite || pos.accuracy <= 0))
        ? 5.0
        : pos.accuracy;
    final double sanitizedSpeed =
        (pos.speed.isFinite && pos.speed >= 0) ? pos.speed : 0.0;

    final validation = GpsFilter.validateFix(
      latitude: pos.latitude,
      longitude: pos.longitude,
      accuracy: fixAccuracy,
      speedMetersPerSec: sanitizedSpeed > 0 ? sanitizedSpeed : null,
    );

    final bool isAltitudeValid = pos.altitude.isFinite &&
        !(pos.altitude == 0.0 && pos.altitudeAccuracy == 0.0) &&
        pos.altitudeAccuracy.isFinite &&
        pos.altitudeAccuracy <= _maxAltitudeAccuracyMeters;
    final double? validAltitude = isAltitudeValid ? pos.altitude : null;

    if (!validation.isAccepted) {
      final rejectedPoint = BreadcrumbPoint(
        runId: runId,
        epochId: _epochId,
        latitude: pos.latitude.isFinite ? pos.latitude : 0.0,
        longitude: pos.longitude.isFinite ? pos.longitude : 0.0,
        altitude: validAltitude,
        accuracy: fixAccuracy.isFinite ? fixAccuracy : 0.0,
        dopplerSpeed: pos.speed.isFinite ? pos.speed : null,
        hardwareSteps: _totalSteps,
        monotonicMs: nowMonotonicMs,
        timestamp: pos.timestamp,
        isRejected: true,
        rejectionReason: validation.rejectionReason,
      );
      _pendingTelemetryBatch.add(rejectedPoint);

      state = state.copyWith(
        lastKnownLatitude:
            GeoMath.isValidCoordinate(pos.latitude, pos.longitude)
                ? pos.latitude
                : null,
        lastKnownLongitude:
            GeoMath.isValidCoordinate(pos.latitude, pos.longitude)
                ? pos.longitude
                : null,
        currentAccuracyMeters: fixAccuracy.isFinite ? fixAccuracy : null,
        gpsConfidence: 'Poor',
      );
      return;
    }

    final gpsConfidence = validation.isNoisy ? 'Medium' : 'High';

    // True monotonic inter-fix time delta (never floored up to 0.5s for bursts)
    final double rawDtFixSec = (_lastFixMonotonicMs != null)
        ? math.max(0.0, (nowMonotonicMs - _lastFixMonotonicMs!) / 1000.0)
        : 0.0;
    final double autoPauseDtSec = rawDtFixSec.clamp(0.0, 10.0);
    final double calorieDtSec = rawDtFixSec.clamp(0.0, 30.0);

    // 2. Displacement & Teleport / Spike Guard
    double delta = 0.0;
    double impliedSpeed = 0.0;
    if (_lastValidLat != null && _lastValidLng != null) {
      delta = GpsFilter.haversineDistance(
        _lastValidLat!,
        _lastValidLng!,
        pos.latitude,
        pos.longitude,
      );
      impliedSpeed = rawDtFixSec > 0.1 ? (delta / rawDtFixSec) : (delta / 0.1);

      final isTeleportJump =
          impliedSpeed > GpsFilter.maxSpeedMetersPerSec &&
          delta > _minTeleportDeltaMeters;

      if (isTeleportJump) {
        _consecutiveTeleportRejects++;
        final rejectedSpike = BreadcrumbPoint(
          runId: runId,
          epochId: _epochId,
          latitude: pos.latitude,
          longitude: pos.longitude,
          altitude: validAltitude,
          accuracy: fixAccuracy,
          speedMetersPerSec: pos.speed.isFinite ? pos.speed : null,
          dopplerSpeed: sanitizedSpeed,
          hardwareSteps: _totalSteps,
          monotonicMs: nowMonotonicMs,
          timestamp: pos.timestamp,
          isRejected: true,
          rejectionReason:
              'Teleport spike: ${delta.toStringAsFixed(1)}m at ${impliedSpeed.toStringAsFixed(1)}m/s',
        );
        _pendingTelemetryBatch.add(rejectedSpike);

        if (_consecutiveTeleportRejects >= _teleportReanchorThreshold) {
          // Re-anchor baseline without adding distance if the runner genuinely relocated
          _lastValidLat = pos.latitude;
          _lastValidLng = pos.longitude;
          _lastFixMonotonicMs = nowMonotonicMs;
          _consecutiveTeleportRejects = 0;
        }
        return;
      }
      _consecutiveTeleportRejects = 0;
    }

    // 3. Stationary Jitter Gate (tighten displacement gate when Doppler speed < 0.5 m/s)
    final double effectiveMinDelta = sanitizedSpeed < 0.5
        ? math.max(GpsFilter.minDistanceDeltaMeters, fixAccuracy * 0.5)
        : GpsFilter.minDistanceDeltaMeters;
    final bool hasDisplacement =
        _lastValidLat != null && _lastValidLng != null && delta >= effectiveMinDelta;

    // 4. Speed Calculation (Hardware Doppler or Physical Displacement)
    double currentSpeedMps = sanitizedSpeed;
    if (currentSpeedMps <= 0.3 &&
        hasDisplacement &&
        rawDtFixSec > 0.1 &&
        rawDtFixSec < 10.0) {
      final dispSpeed = delta / rawDtFixSec;
      if (dispSpeed <= GpsFilter.maxSpeedMetersPerSec) {
        currentSpeedMps = dispSpeed;
      }
    }

    _smoothedSpeedMps = GpsFilter.smoothAthleticSpeed(
      rawSpeed: currentSpeedMps,
      previousSmoothedSpeed: _smoothedSpeedMps,
      dtSeconds: rawDtFixSec > 0.0 ? rawDtFixSec.clamp(0.1, 10.0) : null,
    );

    // 5. Integrate moving time BEFORE auto-pause / auto-resume transition
    final prevMovingMs = _movingMs;
    _integrateMovingTime(nowMonotonicMs);

    final bool wasAutoPaused = _isAutoPaused;
    _evaluateAutoPause(
      runId: runId,
      speedMps: _smoothedSpeedMps,
      monotonicMs: nowMonotonicMs,
      displacementMeters: delta,
      impliedSpeedMps: impliedSpeed,
      fixAccuracy: fixAccuracy,
      dtFixSec: autoPauseDtSec,
    );

    // 6. Distance & Anchor Accumulation
    final prevDistance = state.distanceMeters;
    double addedDist = 0.0;
    final bool isEffectivelyRunning =
        !_isAutoPaused && (state.status == TrackingStatus.running || wasAutoPaused);

    if (_lastValidLat == null || _lastValidLng == null) {
      // First valid fix establishes the initial baseline anchor
      _lastValidLat = pos.latitude;
      _lastValidLng = pos.longitude;
    } else if (state.status == TrackingStatus.acquiring) {
      // Keep baseline fresh during acquisition without adding pre-run distance
      _lastValidLat = pos.latitude;
      _lastValidLng = pos.longitude;
    } else if (isEffectivelyRunning && hasDisplacement) {
      addedDist = delta;
      _lastValidLat = pos.latitude;
      _lastValidLng = pos.longitude;
    }

    _lastFixMonotonicMs = nowMonotonicMs;
    _lastValidFixMonotonicMs = nowMonotonicMs;

    if (kDebugMode) {
      debugPrint(
        '[BLEE_DIAG] fix: acc=${fixAccuracy.toStringAsFixed(1)}m, spd=${sanitizedSpeed.toStringAsFixed(2)}m/s, delta=${addedDist.toStringAsFixed(2)}m, totalDist=${(prevDistance + addedDist).toStringAsFixed(1)}m, paused=$_isAutoPaused',
      );
    }

    final newDistance = prevDistance + addedDist;

    // 7. Continuous Altitude & 2.0m Anchor Hysteresis (updated ONLY when actively moving)
    final double? prevSmoothedAlt = _lastSmoothedAltitude;
    double? smoothedAlt = _lastSmoothedAltitude;
    if (validAltitude != null) {
      if (addedDist > 0 && !_isAutoPaused) {
        smoothedAlt = _handleAltitude(validAltitude, newDistance);
        _lastSmoothedAltitude = smoothedAlt;
      } else if (_anchorAltitude == null) {
        // Initialize Split 1 and anchor baseline from first valid fix without banking noise
        _anchorAltitude = validAltitude;
        _lastSplitAltitude ??= validAltitude;
        _lastSmoothedAltitude = validAltitude;
        smoothedAlt = validAltitude;
      }
    }

    // 8. Clear damped pace immediately upon entering auto-pause (damping itself runs ONLY in 1s timer)
    if (_isAutoPaused) {
      _currentDampedLivePace = 0.0;
    }

    final currentSplitDist = newDistance - _lastSplitDistanceMeters;
    final currentSplitMs = _movingMs - _lastSplitMovingMs;
    final currentSplitSec = currentSplitMs / 1000.0;
    final currentSplitPace = (currentSplitDist >= 15.0 && currentSplitSec > 0)
        ? (currentSplitSec / (currentSplitDist / 1000.0))
        : (newDistance >= 15.0 && _movingMs > 1000
            ? (_movingMs / 1000.0) / (newDistance / 1000.0)
            : 0.0);

    // 9. 40m Windowed Grade (clamped to [-0.45, 0.45]) & Minetti GAP
    final gradient = _calculate40mWindowGradient(newDistance, smoothedAlt);
    _lastGradient = gradient;
    final gapPace = (isEffectivelyRunning &&
            newDistance >= GpsFilter.minGapDistanceWarmupMeters &&
            _currentDampedLivePace > 0)
        ? GpsFilter.calculateMinettiGap(
            actualPaceSecondsPerKm: _currentDampedLivePace,
            gradientFraction: gradient,
          )
        : _currentDampedLivePace;

    // 10. Dual-Speed ACSM Metabolic Calorie Calculation scaled by true inter-fix duration
    if (isEffectivelyRunning && calorieDtSec > 0) {
      _cumulativeCalories += GpsFilter.calculateAcsmKcalBurnPerSecond(
            speedMps: _smoothedSpeedMps,
            gradientFraction: gradient,
            runnerWeightKg: 70.0,
          ) *
          calorieDtSec;
    }

    // 11. 1 km Auto-Split Check with linear interpolation
    if (addedDist > 0) {
      _checkSplit(
        runId: runId,
        prevDistanceMeters: prevDistance,
        currentDistanceMeters: newDistance,
        prevMovingMs: prevMovingMs,
        currentMovingMs: _movingMs,
        prevAltitude: prevSmoothedAlt,
        currentAltitude: smoothedAlt,
        prevSteps: _lastFixSteps,
        currentSteps: _totalSteps,
      );
    }
    _lastFixSteps = _totalSteps;

    final newPoint = BreadcrumbPoint(
      runId: runId,
      epochId: _epochId,
      latitude: pos.latitude,
      longitude: pos.longitude,
      altitude: validAltitude,
      accuracy: fixAccuracy,
      speedMetersPerSec: pos.speed.isFinite ? pos.speed : null,
      dopplerSpeed: _smoothedSpeedMps,
      hardwareSteps: _totalSteps,
      monotonicMs: nowMonotonicMs,
      timestamp: pos.timestamp,
      isRejected: false,
    );

    _pendingTelemetryBatch.add(newPoint);
    if (_pendingTelemetryBatch.length >= _batchFlushPointThreshold &&
        _inFlightFlush == null) {
      _secondsSinceLastFlush = 0;
      unawaited(_flushBatch(runIdOverride: runId));
    }

    final nextStatus = state.status == TrackingStatus.acquiring
        ? TrackingStatus.acquiring
        : (_isAutoPaused ? TrackingStatus.paused : TrackingStatus.running);

    state = state.copyWith(
      status: nextStatus,
      distanceMeters: newDistance,
      movingSeconds: _movingMs ~/ 1000,
      currentPaceSecondsPerKm: _currentDampedLivePace,
      currentSplitPaceSecondsPerKm: currentSplitPace,
      currentGapSecondsPerKm: gapPace,
      currentAltitude: validAltitude ?? state.currentAltitude,
      elevationGainMeters: _cumulativeGainMeters,
      elevationLossMeters: _cumulativeLossMeters,
      currentAccuracyMeters: fixAccuracy,
      gpsConfidence: gpsConfidence,
      isAutoPaused: _isAutoPaused,
      estimatedCalories: _cumulativeCalories,
      splits: List<RunSplit>.unmodifiable(_splits),
      breadcrumbs: [...state.breadcrumbs, newPoint],
      lastKnownLatitude: pos.latitude,
      lastKnownLongitude: pos.longitude,
      clearError: true,
    );
  }

  void _evaluateAutoPause({
    required String runId,
    required double speedMps,
    required int monotonicMs,
    required double displacementMeters,
    required double impliedSpeedMps,
    required double fixAccuracy,
    required double dtFixSec,
  }) {
    if (kIsWeb) {
      // Browsers do not reliably report Doppler speed. Auto-pause on Web is disabled.
      return;
    }

    final prefs = ref.read(trackingPreferencesProvider);
    if (!prefs.autoPauseEnabled) {
      _consecutiveSlowSeconds = 0.0;
      if (_isAutoPaused) {
        _isAutoPaused = false;
        _lastMovingTickMs = monotonicMs;
      }
      return;
    }

    final pauseThresholdMps = prefs.autoPauseThresholdMetersPerSec;
    final resumeThresholdMps =
        ((pauseThresholdMps + 0.4) * 100.0).round() / 100.0;

    if (_isAutoPaused) {
      // Do NOT auto-resume on a single 1.2m jitter: require sustained speed
      // OR clear physical displacement > max(10m, fixAccuracy) at plausible running speed.
      final bool hasPlausibleDisplacement =
          displacementMeters > math.max(10.0, fixAccuracy) &&
          impliedSpeedMps >= pauseThresholdMps &&
          impliedSpeedMps <= GpsFilter.maxSpeedMetersPerSec;

      if (speedMps >= resumeThresholdMps || hasPlausibleDisplacement) {
        _isAutoPaused = false;
        _consecutiveSlowSeconds = 0.0;
        _lastMovingTickMs = monotonicMs;
        unawaited(
          _gpsRepo
              .logEvent(
                RunEvent(
                  runId: runId,
                  epochId: _epochId,
                  eventType: 'auto_resume',
                  monotonicMs: monotonicMs,
                  timestamp: DateTime.now(),
                ),
              )
              .catchError((Object e, StackTrace st) {
            AppCrashReporter.recordError(e, st, reason: 'auto_resume_log_error');
          }),
        );
      }
      return;
    }

    if (speedMps < pauseThresholdMps) {
      _consecutiveSlowSeconds += dtFixSec;
      if (_consecutiveSlowSeconds >= GpsFilter.autoPauseSustainedSeconds) {
        _isAutoPaused = true;
        unawaited(
          _gpsRepo
              .logEvent(
                RunEvent(
                  runId: runId,
                  epochId: _epochId,
                  eventType: 'auto_pause',
                  monotonicMs: monotonicMs,
                  timestamp: DateTime.now(),
                ),
              )
              .catchError((Object e, StackTrace st) {
            AppCrashReporter.recordError(e, st, reason: 'auto_pause_log_error');
          }),
        );
      }
    } else {
      _consecutiveSlowSeconds = 0.0;
    }
  }

  double _handleAltitude(double rawAltitude, double cumulativeDistanceMeters) {
    _recentAltitudes.add(rawAltitude);
    if (_recentAltitudes.length > 5) {
      _recentAltitudes.removeAt(0);
    }
    final smoothedAlt = GpsFilter.medianFilter(_recentAltitudes);

    _distanceAltitudeHistory.add((
      distance: cumulativeDistanceMeters,
      altitude: smoothedAlt,
    ));
    if (_distanceAltitudeHistory.length > 100) {
      _distanceAltitudeHistory.removeAt(0);
    }

    // Initialize Split 1 altitude baseline from first valid altitude fix (never 0.0 sea-level default)
    _lastSplitAltitude ??= smoothedAlt;

    // Anchor-Point Hysteresis (+-2.0m) strictly for cumulative gain/loss banking
    _anchorAltitude ??= smoothedAlt;
    final (gain, loss, newAnchor) = GpsFilter.calculateAnchorElevationGain(
      anchorAltitude: _anchorAltitude!,
      currentAltitude: smoothedAlt,
      hysteresisThresholdMeters: GpsFilter.elevationAnchorHysteresisMeters,
    );
    _cumulativeGainMeters += gain;
    _cumulativeLossMeters += loss;
    _anchorAltitude = newAnchor;

    return smoothedAlt;
  }

  double _calculate40mWindowGradient(
    double currentDistance,
    double? currentAltitude,
  ) {
    if (currentAltitude == null ||
        !currentAltitude.isFinite ||
        _distanceAltitudeHistory.isEmpty) {
      return 0.0;
    }

    final targetDist = currentDistance - GpsFilter.gapWindowDistanceMeters;
    final baseline = _distanceAltitudeHistory.lastWhere(
      (entry) => entry.distance <= targetDist,
      orElse: () => _distanceAltitudeHistory.first,
    );

    final dDist = currentDistance - baseline.distance;
    if (dDist < 10.0) return 0.0;

    final dAlt = currentAltitude - baseline.altitude;
    return (dAlt / dDist).clamp(-0.45, 0.45);
  }

  void _checkSplit({
    required String runId,
    required double prevDistanceMeters,
    required double currentDistanceMeters,
    required int prevMovingMs,
    required int currentMovingMs,
    required double? prevAltitude,
    required double? currentAltitude,
    required int prevSteps,
    required int currentSteps,
  }) {
    final segmentDist = currentDistanceMeters - prevDistanceMeters;

    while (currentDistanceMeters >=
        (_baseCompletedKm + _splits.length + 1) * 1000.0) {
      final targetKm = _baseCompletedKm + _splits.length + 1;
      final targetDistance = targetKm * 1000.0;

      // Linearly interpolate exact 1,000m crossing time, altitude, and steps
      final double fraction = segmentDist > 0
          ? ((targetDistance - prevDistanceMeters) / segmentDist)
              .clamp(0.0, 1.0)
          : 1.0;

      final int crossingMovingMs =
          (prevMovingMs + ((currentMovingMs - prevMovingMs) * fraction))
              .round();
      final double? crossingAltitude;
      if (prevAltitude != null && currentAltitude != null) {
        crossingAltitude =
            prevAltitude + ((currentAltitude - prevAltitude) * fraction);
      } else {
        crossingAltitude = currentAltitude ?? prevAltitude;
      }
      final int crossingSteps =
          (prevSteps + ((currentSteps - prevSteps) * fraction)).round();

      final splitDistance = targetDistance - _lastSplitDistanceMeters;
      final splitDurationMs = math.max(0, crossingMovingMs - _lastSplitMovingMs);
      final splitDurationSecExact = splitDurationMs / 1000.0;
      final splitSec = splitDurationSecExact.round();
      final paceSecPerKm = (splitDistance > 0 && splitDurationSecExact > 0)
          ? (splitDurationSecExact / (splitDistance / 1000.0))
          : 0.0;

      final double elevDelta;
      if (crossingAltitude != null && _lastSplitAltitude != null) {
        elevDelta = crossingAltitude - _lastSplitAltitude!;
      } else {
        elevDelta = 0.0;
      }
      final splitGradient = splitDistance > 0
          ? (elevDelta / splitDistance).clamp(-0.45, 0.45)
          : 0.0;
      final splitGap = paceSecPerKm > 0
          ? GpsFilter.calculateMinettiGap(
              actualPaceSecondsPerKm: paceSecPerKm,
              gradientFraction: splitGradient,
            )
          : 0.0;

      final splitSteps = math.max(0, crossingSteps - _lastSplitSteps);
      final double? splitCadenceSpm =
          (splitSteps > 0 && splitDurationSecExact > 0)
              ? (splitSteps / (splitDurationSecExact / 60.0))
                  .clamp(0.0, StepCadenceRepository.maxPhysiologicalCadenceSpm)
              : null;

      final split = RunSplit(
        kilometer: targetKm,
        splitDurationSeconds: splitSec,
        averagePaceSecondsPerKm: paceSecPerKm,
        gapSecondsPerKm: splitGap,
        elevationChangeMeters: elevDelta,
        averageCadenceSpm: splitCadenceSpm,
      );

      _splits.add(split);
      _lastSplitDistanceMeters = targetDistance;
      _lastSplitMovingMs = crossingMovingMs;
      if (crossingAltitude != null) {
        _lastSplitAltitude = crossingAltitude;
      }
      _lastSplitSteps = crossingSteps;

      unawaited(
        _gpsRepo
            .logEvent(
              RunEvent(
                runId: runId,
                epochId: _epochId,
                eventType: 'split',
                monotonicMs: _monotonicStopwatch.elapsedMilliseconds,
                timestamp: DateTime.now(),
                extraJson: '{"km": $targetKm, "pace": $paceSecPerKm}',
              ),
            )
            .catchError((Object e, StackTrace st) {
          AppCrashReporter.recordError(e, st, reason: 'split_log_error');
        }),
      );
    }
  }

  /// Reconstructs pre-crash splits, elevation gain/loss, calories, and split baselines
  /// from persisted breadcrumbs so resuming never emits bogus splits or loses stats.
  ({
    List<RunSplit> splits,
    double elevationGainMeters,
    double elevationLossMeters,
    double estimatedCalories,
    double? anchorAltitude,
    double? lastSmoothedAltitude,
    double lastSplitDistanceMeters,
    int lastSplitMovingMs,
    double? lastSplitAltitude,
    int lastSplitSteps,
    int maxEpochId,
  }) _reconstructTelemetryFromBreadcrumbs(
    List<BreadcrumbPoint> points, {
    required double fallbackDistanceMeters,
    required int fallbackMovingMs,
    required int fallbackSteps,
  }) {
    final valid = points
        .where(
          (p) =>
              !p.isRejected &&
              GeoMath.isValidCoordinate(p.latitude, p.longitude),
        )
        .toList();

    final reconstructedSplits = <RunSplit>[];
    final recentAlts = <double>[];
    double cumDist = 0.0;
    int cumMovingMs = 0;
    double gain = 0.0;
    double loss = 0.0;
    double calories = 0.0;
    double? anchorAlt;
    double? lastSmoothedAlt;
    double lastSplitDist = 0.0;
    int lastSplitMovingMs = 0;
    double? lastSplitAlt;
    int lastSplitSteps = 0;
    int maxEpochId = 0;

    for (int i = 0; i < valid.length; i++) {
      final curr = valid[i];
      if (curr.epochId > maxEpochId) {
        maxEpochId = curr.epochId;
      }
      final double? currAlt =
          (curr.altitude != null && curr.altitude!.isFinite)
              ? curr.altitude
              : null;

      if (i == 0) {
        if (currAlt != null) {
          recentAlts.add(currAlt);
          lastSmoothedAlt = currAlt;
          anchorAlt = currAlt;
          lastSplitAlt = currAlt;
        }
        continue;
      }

      final prev = valid[i - 1];
      // Do not bridge straight-line distance or duration across crash/recovery epoch boundaries
      if (curr.epochId != prev.epochId) {
        if (currAlt != null) {
          recentAlts
            ..clear()
            ..add(currAlt);
          lastSmoothedAlt = currAlt;
          anchorAlt = currAlt;
          lastSplitAlt ??= currAlt;
        }
        continue;
      }

      final int dtMs;
      if (curr.monotonicMs != null &&
          prev.monotonicMs != null &&
          curr.monotonicMs! > prev.monotonicMs!) {
        dtMs = curr.monotonicMs! - prev.monotonicMs!;
      } else {
        dtMs = curr.timestamp.difference(prev.timestamp).inMilliseconds;
      }
      if (dtMs <= 0) continue;

      final delta = GpsFilter.haversineDistance(
        prev.latitude,
        prev.longitude,
        curr.latitude,
        curr.longitude,
      );
      if (!delta.isFinite || delta > 300.0) continue;

      final dtSec = dtMs / 1000.0;
      if (delta > _minTeleportDeltaMeters &&
          (delta / dtSec) > GpsFilter.maxSpeedMetersPerSec) {
        continue;
      }

      final prevDist = cumDist;
      final prevMovingMs = cumMovingMs;
      final prevAlt = lastSmoothedAlt;
      final prevSteps = prev.hardwareSteps ?? lastSplitSteps;
      final currSteps = curr.hardwareSteps ?? prevSteps;

      cumDist += delta;
      cumMovingMs += dtMs;

      if (delta > 0 && currAlt != null) {
        recentAlts.add(currAlt);
        if (recentAlts.length > 5) {
          recentAlts.removeAt(0);
        }
        final smoothed = GpsFilter.medianFilter(recentAlts);
        lastSmoothedAlt = smoothed;
        lastSplitAlt ??= smoothed;
        anchorAlt ??= smoothed;
        final (g, l, newAnchor) = GpsFilter.calculateAnchorElevationGain(
          anchorAltitude: anchorAlt,
          currentAltitude: smoothed,
          hysteresisThresholdMeters: GpsFilter.elevationAnchorHysteresisMeters,
        );
        gain += g;
        loss += l;
        anchorAlt = newAnchor;
      }

      final segSpeed = (curr.dopplerSpeed != null &&
              curr.dopplerSpeed!.isFinite &&
              curr.dopplerSpeed! > 0)
          ? curr.dopplerSpeed!
          : (delta / dtSec).clamp(0.0, GpsFilter.maxSpeedMetersPerSec);
      final segGrad = (delta >= 5.0 && prevAlt != null && lastSmoothedAlt != null)
          ? ((lastSmoothedAlt - prevAlt) / delta).clamp(-0.45, 0.45)
          : 0.0;
      calories += GpsFilter.calculateAcsmKcalBurnPerSecond(
            speedMps: segSpeed,
            gradientFraction: segGrad,
            runnerWeightKg: 70.0,
          ) *
          dtSec.clamp(0.0, 30.0);

      while (cumDist >= (reconstructedSplits.length + 1) * 1000.0 && delta > 0) {
        final targetKm = reconstructedSplits.length + 1;
        final targetDistance = targetKm * 1000.0;
        final fraction = ((targetDistance - prevDist) / delta).clamp(0.0, 1.0);

        final crossingMovingMs =
            (prevMovingMs + ((cumMovingMs - prevMovingMs) * fraction)).round();
        final double? crossingAlt = (prevAlt != null && lastSmoothedAlt != null)
            ? prevAlt + ((lastSmoothedAlt - prevAlt) * fraction)
            : (lastSmoothedAlt ?? prevAlt);
        final crossingSteps =
            (prevSteps + ((currSteps - prevSteps) * fraction)).round();

        final splitDist = targetDistance - lastSplitDist;
        final splitDurMs = math.max(0, crossingMovingMs - lastSplitMovingMs);
        final splitDurSecExact = splitDurMs / 1000.0;
        final paceSecPerKm = (splitDist > 0 && splitDurSecExact > 0)
            ? (splitDurSecExact / (splitDist / 1000.0))
            : 0.0;
        final elevDelta = (crossingAlt != null && lastSplitAlt != null)
            ? (crossingAlt - lastSplitAlt)
            : 0.0;
        final splitGrad = splitDist > 0
            ? (elevDelta / splitDist).clamp(-0.45, 0.45)
            : 0.0;
        final splitGap = paceSecPerKm > 0
            ? GpsFilter.calculateMinettiGap(
                actualPaceSecondsPerKm: paceSecPerKm,
                gradientFraction: splitGrad,
              )
            : 0.0;
        final splitSteps = math.max(0, crossingSteps - lastSplitSteps);
        final double? splitCadence =
            (splitSteps > 0 && splitDurSecExact > 0)
                ? (splitSteps / (splitDurSecExact / 60.0))
                    .clamp(0.0, StepCadenceRepository.maxPhysiologicalCadenceSpm)
                : null;

        reconstructedSplits.add(
          RunSplit(
            kilometer: targetKm,
            splitDurationSeconds: splitDurSecExact.round(),
            averagePaceSecondsPerKm: paceSecPerKm,
            gapSecondsPerKm: splitGap,
            elevationChangeMeters: elevDelta,
            averageCadenceSpm: splitCadence,
          ),
        );

        lastSplitDist = targetDistance;
        lastSplitMovingMs = crossingMovingMs;
        if (crossingAlt != null) {
          lastSplitAlt = crossingAlt;
        }
        lastSplitSteps = crossingSteps;
      }
    }

    // Fallback when run crashed without GPS breadcrumbs (e.g. indoor run or pre-flush crash)
    if (valid.length < 2) {
      final completedKm = fallbackDistanceMeters ~/ 1000;
      lastSplitDist = completedKm * 1000.0;
      if (fallbackDistanceMeters > 0) {
        final ratio = (lastSplitDist / fallbackDistanceMeters).clamp(0.0, 1.0);
        lastSplitMovingMs = (fallbackMovingMs * ratio).round();
        lastSplitSteps = (fallbackSteps * ratio).round();
      }
      if (fallbackMovingMs > 0 && calories == 0.0) {
        final fallbackSec = fallbackMovingMs / 1000.0;
        final avgSpeed = fallbackDistanceMeters / fallbackSec;
        calories = GpsFilter.calculateAcsmKcalBurnPerSecond(
              speedMps: avgSpeed,
              gradientFraction: 0.0,
              runnerWeightKg: 70.0,
            ) *
            fallbackSec;
      }
    }

    return (
      splits: reconstructedSplits,
      elevationGainMeters: gain,
      elevationLossMeters: loss,
      estimatedCalories: calories,
      anchorAltitude: anchorAlt,
      lastSmoothedAltitude: lastSmoothedAlt,
      lastSplitDistanceMeters: lastSplitDist,
      lastSplitMovingMs: lastSplitMovingMs,
      lastSplitAltitude: lastSplitAlt,
      lastSplitSteps: lastSplitSteps,
      maxEpochId: maxEpochId,
    );
  }

  Future<void> _awaitInFlightFlush() async {
    while (_inFlightFlush != null) {
      try {
        await _inFlightFlush;
      } catch (_) {
        // Error already reported by _performFlushBatch
      }
    }
  }

  Future<void> _purgeRunSafely(String runId) async {
    await _awaitInFlightFlush();
    try {
      await _gpsRepo.deleteBreadcrumbs(runId);
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[_purgeRunSafely] Error purging run $runId: $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'purge_run_safely_error');
    }
  }

  Future<void> _flushBatch({
    String? runIdOverride,
    bool updateRecord = true,
    bool forceCheckpointWhenEmpty = false,
  }) async {
    await _awaitInFlightFlush();

    final future = _performFlushBatch(
      runIdOverride: runIdOverride,
      updateRecord: updateRecord,
      forceCheckpointWhenEmpty: forceCheckpointWhenEmpty,
    );
    _inFlightFlush = future;
    try {
      await future;
    } finally {
      if (identical(_inFlightFlush, future)) {
        _inFlightFlush = null;
      }
    }
  }

  Future<void> _performFlushBatch({
    String? runIdOverride,
    bool updateRecord = true,
    bool forceCheckpointWhenEmpty = false,
  }) async {
    final runId = runIdOverride ?? (ref.mounted ? state.runId : null);
    if (runId == null || _discardedRunIds.contains(runId)) {
      _pendingTelemetryBatch.clear();
      return;
    }
    if (_pendingTelemetryBatch.isEmpty && !forceCheckpointWhenEmpty) {
      return;
    }

    // Snapshot pending points; only clear from _pendingTelemetryBatch AFTER commit succeeds
    final batchToSave = List<BreadcrumbPoint>.from(_pendingTelemetryBatch);
    final batchCount = batchToSave.length;
    final firstPointRef = batchToSave.isNotEmpty ? batchToSave.first : null;

    final statusName = ref.mounted && state.status == TrackingStatus.paused
        ? 'paused'
        : 'running';
    final startedAt = (ref.mounted && state.breadcrumbs.isNotEmpty)
        ? state.breadcrumbs.first.timestamp.toLocal()
        : (batchToSave.isNotEmpty
            ? batchToSave.first.timestamp.toLocal()
            : null);
    final elapsedMs = _elapsedOffsetMs + _monotonicStopwatch.elapsedMilliseconds;
    final movingMs = _movingMs;
    final distanceMeters = ref.mounted ? state.distanceMeters : 0.0;
    final totalSteps = _totalSteps;
    final epochId = _epochId;
    final userId = _activeRunUserId;

    try {
      if (updateRecord) {
        await _gpsRepo.checkpointBatch(
          runId: runId,
          points: batchToSave,
          status: statusName,
          distanceMeters: distanceMeters,
          movingMs: movingMs,
          totalSteps: totalSteps,
          startedAt: startedAt,
          elapsedMs: elapsedMs,
          userId: userId,
          lastEpochId: epochId,
        );
      } else if (batchToSave.isNotEmpty) {
        await _gpsRepo.saveBreadcrumbBatch(batchToSave);
      }

      // Remove committed prefix ONLY after SQLite transaction succeeds
      if (batchCount > 0 &&
          !_discardedRunIds.contains(runId) &&
          _pendingTelemetryBatch.length >= batchCount &&
          identical(_pendingTelemetryBatch.first, firstPointRef)) {
        _pendingTelemetryBatch.removeRange(0, batchCount);
      }
      _secondsSinceLastFlush = 0;
    } catch (e, st) {
      // If buffer was unexpectedly mutated, re-prepend failed batch so zero telemetry is lost
      if (batchCount > 0 &&
          !_discardedRunIds.contains(runId) &&
          (_pendingTelemetryBatch.isEmpty ||
              !identical(_pendingTelemetryBatch.first, firstPointRef))) {
        _pendingTelemetryBatch.insertAll(0, batchToSave);
      }
      AppCrashReporter.recordError(
        e,
        st,
        reason: 'sqlite_checkpoint_batch_error',
      );
    }
  }

  void _resetTelemetryVariables() {
    _monotonicStopwatch.reset();
    _elapsedOffsetMs = 0;
    _movingMs = 0;
    _lastMovingTickMs = 0;
    _lastPaceTickMs = 0;
    _secondsSinceLastFlush = 0;
    _lastFixMonotonicMs = null;
    _lastValidFixMonotonicMs = null;
    _gpsStreamStartedMonotonicMs = null;
    _lastFixTimestamp = null;
    _smoothedSpeedMps = 0.0;
    _currentDampedLivePace = 0.0;
    _consecutiveSlowSeconds = 0.0;
    _isAutoPaused = false;
    _lastGradient = 0.0;
    _lastValidLat = null;
    _lastValidLng = null;
    _consecutiveTeleportRejects = 0;
    _anchorAltitude = null;
    _lastSmoothedAltitude = null;
    _cumulativeGainMeters = 0.0;
    _cumulativeLossMeters = 0.0;
    _recentAltitudes.clear();
    _distanceAltitudeHistory.clear();
    _splits.clear();
    _baseCompletedKm = 0;
    _lastSplitDistanceMeters = 0.0;
    _lastSplitMovingMs = 0;
    _lastSplitAltitude = null;
    _lastSplitSteps = 0;
    _lastFixSteps = 0;
    _pendingTelemetryBatch.clear();
    _cumulativeCalories = 0.0;
    _recoveredStepsOffset = 0;
    _totalSteps = 0;
    _currentCadenceSpm = 0.0;
    _avgCadenceSpm = 0.0;
    _estimatedStepLengthM = 0.0;
    _isStepBuffered = false;
  }

  void _cleanup() {
    _streamGeneration++;
    _isGpsStreamActive = false;
    _acquisitionTimer?.cancel();
    _acquisitionTimer = null;
    _monotonicStopwatch.stop();
    _oneSecondTimer?.cancel();
    _oneSecondTimer = null;
    _demoTimer?.cancel();
    _demoTimer = null;
    _webLocationTimer?.cancel();
    _webLocationTimer = null;
    _positionSub?.cancel();
    _positionSub = null;
    _stepSub?.cancel();
    _stepSub = null;
    _stepRepo.stopTracking();
  }
}
