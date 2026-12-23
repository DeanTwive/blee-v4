import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:uuid/uuid.dart';
import '../../../core/utils/crash_reporter.dart';
import '../data/gps_filter.dart';
import '../data/gps_repository.dart';
import '../data/step_cadence_repository.dart';
import '../domain/run_history_provider.dart';
import '../domain/run_summary_entity.dart';
import '../domain/tracking_preferences_provider.dart';

final trackingNotifierProvider =
    NotifierProvider<TrackingNotifier, TrackingState>(TrackingNotifier.new);

class TrackingNotifier extends Notifier<TrackingState> {
  // Streams & Timers
  StreamSubscription<Position>? _positionSub;
  StreamSubscription<StepData>? _stepSub;
  Timer? _oneSecondTimer;
  Timer? _demoTimer;
  Timer? _webLocationTimer;
  Timer? _acquisitionTimer;

  // Monotonic time tracking
  final Stopwatch _monotonicStopwatch = Stopwatch();
  int _elapsedOffsetMs = 0;
  int _movingMs = 0;
  int _lastMovingTickMs = 0;
  int _epochId = 0;

  // Telemetry smoothing & auto-pause state
  double _smoothedSpeedMps = 0.0;
  double _consecutiveSlowSeconds = 0.0;
  bool _isAutoPaused = false;

  // Distance & coordinate memory
  double? _lastValidLat;
  double? _lastValidLng;
  final List<double> _recentAltitudes = [];
  final List<({double distance, double altitude})> _distanceAltitudeHistory = [];

  // Elevation Anchor Hysteresis state
  double? _anchorAltitude;
  double _cumulativeGainMeters = 0.0;
  double _cumulativeLossMeters = 0.0;

  // Fix timing & Smooth Damped Pace Tracking
  int? _lastFixMonotonicMs;
  double _currentDampedLivePace = 0.0;

  // Splits tracking
  int _baseCompletedKm = 0;
  double _lastSplitDistanceMeters = 0.0;
  int _lastSplitMovingMs = 0;
  double? _lastSplitAltitude;
  final List<RunSplit> _splits = [];

  // Batch checkpointing buffer
  final List<BreadcrumbPoint> _pendingTelemetryBatch = [];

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

  IGpsRepository get _gpsRepo => _cachedGpsRepo ?? ref.read(gpsRepositoryProvider);
  StepCadenceRepository get _stepRepo => _cachedStepRepo ?? ref.read(stepCadenceRepositoryProvider);

  @override
  TrackingState build() {
    _cachedGpsRepo = ref.read(gpsRepositoryProvider);
    _cachedStepRepo = ref.read(stepCadenceRepositoryProvider);
    _epochId = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    ref.onDispose(_cleanup);
    Future.microtask(() {
      if (!ref.mounted) return;
      checkUnfinishedRun();
      _fetchInitialLocation();
    });
    return const TrackingState();
  }

  Future<void> _fetchInitialLocation() async {
    if (!ref.mounted) return;
    try {
      final pos = await _gpsRepo.getCurrentPosition();
      if (pos != null && ref.mounted && state.status == TrackingStatus.idle) {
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
    try {
      final unfinished = await _gpsRepo.getUnfinishedRun();
      if (!ref.mounted) return;
      if (unfinished != null && state.status == TrackingStatus.idle) {
        state = state.copyWith(unfinishedRun: unfinished);
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[TrackingNotifier] Unfinished run check failed: $e');
      }
    }
  }

  /// Cold-Boot Recovery: Finalizes and converts an interrupted run into a RunSummaryEntity.
  Future<RunSummaryEntity?> recoverAndFinishRun(String runId) async {
    final points = await _gpsRepo.getBreadcrumbs(runId);
    if (!ref.mounted) return null;
    final unfinished = await _gpsRepo.getUnfinishedRun();
    if (!ref.mounted) return null;

    final distanceMeters = (unfinished?['distance_meters'] as num?)?.toDouble() ?? 0.0;
    final movingMs = (unfinished?['moving_ms'] as int?) ?? 0;
    final elapsedMs = (unfinished?['elapsed_ms'] as int?) ?? movingMs;
    final steps = (unfinished?['total_steps'] as int?) ?? 0;
    final startedAtEpoch = (unfinished?['started_at'] as int?) ?? DateTime.now().millisecondsSinceEpoch;
    final startedAt = DateTime.fromMillisecondsSinceEpoch(startedAtEpoch);
    final endedAt = DateTime.now();

    final movingSec = movingMs ~/ 1000;
    final elapsedSec = elapsedMs ~/ 1000;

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
      );
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[recoverAndFinishRun] DB update error: $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'recoverAndFinishRun_db_error');
    }

    if (!ref.mounted) return null;
    state = state.copyWith(clearUnfinishedRun: true);

    // Recompute elevation gain from breadcrumbs using 2.0m hysteresis
    double gain = 0.0;
    double loss = 0.0;
    if (points.length >= 2) {
      double? anchor;
      for (final p in points) {
        final alt = p.altitude;
        if (alt == null || !alt.isFinite) continue;
        anchor ??= alt;
        final (g, l, newAnchor) = GpsFilter.calculateAnchorElevationGain(
          anchorAltitude: anchor,
          currentAltitude: alt,
          hysteresisThresholdMeters: GpsFilter.elevationAnchorHysteresisMeters,
        );
        gain += g;
        loss += l;
        anchor = newAnchor;
      }
    }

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

    final summary = RunSummaryEntity(
      runId: runId,
      startedAt: startedAt,
      endedAt: endedAt,
      distanceMeters: distanceMeters,
      durationSeconds: elapsedSec > 0 ? elapsedSec : (movingSec > 0 ? movingSec : 1),
      movingSeconds: movingSec,
      avgPaceSecondsPerKm: avgPace,
      peakKmPaceSecondsPerKm: peakResult?.paceSecondsPerKm ?? (avgPace > 0 ? avgPace * 0.95 : 0.0),
      peakKmIndex: peakResult?.peakKmIndex ?? 1,
      elevationGainMeters: gain,
      elevationLossMeters: loss,
      totalSteps: steps,
      avgCadenceSpm: movingSec > 0 ? (steps / (movingSec / 60.0)) : 0.0,
      avgStepLengthMeters: steps > 0 ? (distanceMeters / steps) : 0.0,
      estimatedCalories: GpsFilter.calculateAcsmKcalBurnPerSecond(
        speedMps: movingSec > 0 ? (distanceMeters / movingSec) : 0.0,
        gradientFraction: 0.0,
        runnerWeightKg: 70.0,
      ) * movingSec,
      splits: const [],
      breadcrumbs: points,
    );

    // Auto-persist immediately to runner history and local storage
    if (ref.mounted) {
      try {
        ref.read(runHistoryNotifierProvider.notifier).addRun(summary);
        if (kDebugMode) {
          debugPrint('[recoverAndFinishRun] Run $runId auto-persisted to history.');
        }
      } catch (e, st) {
        if (kDebugMode) {
          debugPrint('[recoverAndFinishRun] Error auto-persisting run $runId: $e');
        }
        AppCrashReporter.recordError(e, st, reason: 'recover_auto_persist_error');
      }
    }

    return summary;
  }

  /// Cold-Boot Recovery: Resumes tracking an interrupted run seamlessly.
  Future<void> resumeInterruptedRun(String runId) async {
    final points = await _gpsRepo.getBreadcrumbs(runId);
    if (!ref.mounted) return;
    final unfinished = await _gpsRepo.getUnfinishedRun();
    if (!ref.mounted) return;

    final distanceMeters = (unfinished?['distance_meters'] as num?)?.toDouble() ?? 0.0;
    final movingMs = (unfinished?['moving_ms'] as int?) ?? 0;
    final elapsedMs = (unfinished?['elapsed_ms'] as int?) ?? movingMs;
    final steps = (unfinished?['total_steps'] as int?) ?? 0;

    _cleanup();
    _resetTelemetryVariables();

    // Preserve recovered elapsed time, moving time, steps, and completed 1km split baseline
    _elapsedOffsetMs = elapsedMs;
    _movingMs = movingMs;
    _recoveredStepsOffset = steps;
    _totalSteps = steps;
    _baseCompletedKm = distanceMeters ~/ 1000;
    _lastSplitDistanceMeters = _baseCompletedKm * 1000.0;
    _lastSplitMovingMs = movingMs;

    // Recovery Gap Rule: Discontinuous straight-line jump across crash is strictly omitted from distance
    _lastValidLat = null;
    _lastValidLng = null;
    if (points.isNotEmpty) {
      final lastAlt = points.last.altitude;
      if (lastAlt != null && lastAlt.isFinite) {
        _anchorAltitude = lastAlt;
        _lastSplitAltitude = lastAlt;
      }
    }

    _epochId = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    _monotonicStopwatch.start();
    _lastMovingTickMs = _monotonicStopwatch.elapsedMilliseconds;
    _startOneSecondTimer();
    _startStepTracking();
    _startPositionStream();

    state = TrackingState(
      status: TrackingStatus.running,
      runId: runId,
      epochId: _epochId,
      distanceMeters: distanceMeters,
      elapsedSeconds: elapsedMs ~/ 1000,
      movingSeconds: movingMs ~/ 1000,
      totalSteps: steps,
      breadcrumbs: points,
    );

    try {
      await _gpsRepo.logEvent(RunEvent(
        runId: runId,
        epochId: _epochId,
        eventType: 'paused_gap',
        monotonicMs: _monotonicStopwatch.elapsedMilliseconds,
        timestamp: DateTime.now(),
        extraJson: '{"resumed_from_crash": true, "suppressed_gap_distance": true}',
      ));
    } catch (e, st) {
      AppCrashReporter.recordError(e, st, reason: 'resume_interrupted_log_event_error');
    }
  }

  /// Discards the interrupted run and purges its stored telemetry.
  Future<void> discardUnfinishedRun(String runId) async {
    await _gpsRepo.deleteBreadcrumbs(runId);
    if (!ref.mounted) return;
    state = state.copyWith(clearUnfinishedRun: true);
  }

  // ── Public API ─────────────────────────────────────────────────────────────

  Future<void> startRun() async {
    if (state.isActive || state.status == TrackingStatus.acquiring) return;

    final runId = const Uuid().v4();
    _epochId = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    state = TrackingState(
      status: TrackingStatus.acquiring,
      runId: runId,
      epochId: _epochId,
      lastKnownLatitude: state.lastKnownLatitude,
      lastKnownLongitude: state.lastKnownLongitude,
    );

    // 1. Check if device location service (GPS switch) is enabled
    final serviceEnabled = await _gpsRepo.isLocationServiceEnabled();
    if (!ref.mounted) return;
    if (!serviceEnabled) {
      state = state.copyWith(
        status: TrackingStatus.idle,
        errorMessage: 'GPS is disabled on your device. Please turn on Location in quick settings.',
      );
      // Attempt to prompt the user to open device location settings
      await _gpsRepo.openLocationSettings();
      return;
    }

    // 2. Request location and notification permissions
    final permission = await _gpsRepo.requestPermission();
    if (!ref.mounted) return;
    if (!permission) {
      state = state.copyWith(
        status: TrackingStatus.idle,
        errorMessage: 'Location permission denied. Please enable it in Settings.',
      );
      return;
    }

    _cleanup();
    _resetTelemetryVariables();
    _monotonicStopwatch.start();
    _lastMovingTickMs = _monotonicStopwatch.elapsedMilliseconds;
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
      );
    } catch (e, st) {
      AppCrashReporter.recordError(e, st, reason: 'startRun_db_error');
    }
    if (!ref.mounted) return;

    try {
      await _gpsRepo.logEvent(RunEvent(
        runId: runId,
        epochId: _epochId,
        eventType: 'start',
        monotonicMs: _monotonicStopwatch.elapsedMilliseconds,
        timestamp: DateTime.now(),
      ));
    } catch (e, st) {
      AppCrashReporter.recordError(e, st, reason: 'startRun_logEvent_error');
    }
    if (!ref.mounted) return;

    // Short loading window (~1.5s): transition immediately into running state
    // so runner never gets held back by delayed satellite/browser fixes.
    _acquisitionTimer?.cancel();
    _acquisitionTimer = Timer(const Duration(milliseconds: 1500), () {
      _acquisitionTimer = null;
      if (!ref.mounted) return;
      completeAcquisitionAndRun();
    });
  }

  void completeAcquisitionAndRun() {
    if (!ref.mounted) return;
    if (state.status == TrackingStatus.acquiring) {
      state = state.copyWith(
        status: TrackingStatus.running,
        gpsConfidence: state.gpsConfidence.isEmpty ? 'High' : state.gpsConfidence,
      );
    }
  }

  void cancelAcquisition() {
    _cleanup();
    if (!ref.mounted) return;
    state = const TrackingState(status: TrackingStatus.idle);
  }

  void pauseRun() {
    if (state.status != TrackingStatus.running) return;
    final runId = state.runId;
    if (runId == null) return;

    _positionSub?.pause();
    _isAutoPaused = false;
    _consecutiveSlowSeconds = 0.0;

    state = state.copyWith(status: TrackingStatus.paused, isAutoPaused: false);

    unawaited(_gpsRepo.logEvent(RunEvent(
      runId: runId,
      epochId: _epochId,
      eventType: 'manual_pause',
      monotonicMs: _monotonicStopwatch.elapsedMilliseconds,
      timestamp: DateTime.now(),
    )).catchError((Object e, StackTrace st) {
      AppCrashReporter.recordError(e, st, reason: 'manual_pause_log_error');
    }));

    unawaited(_flushBatch(runIdOverride: runId));
  }

  void resumeRun() {
    if (state.status != TrackingStatus.paused) return;
    final runId = state.runId;
    if (runId == null) return;

    _positionSub?.resume();
    _isAutoPaused = false;
    _consecutiveSlowSeconds = 0.0;
    _lastMovingTickMs = _monotonicStopwatch.elapsedMilliseconds;
    _lastFixMonotonicMs = _monotonicStopwatch.elapsedMilliseconds;
    _lastValidLat = null;
    _lastValidLng = null;

    state = state.copyWith(status: TrackingStatus.running, isAutoPaused: false);

    unawaited(_gpsRepo.logEvent(RunEvent(
      runId: runId,
      epochId: _epochId,
      eventType: 'manual_resume',
      monotonicMs: _monotonicStopwatch.elapsedMilliseconds,
      timestamp: DateTime.now(),
    )).catchError((Object e, StackTrace st) {
      AppCrashReporter.recordError(e, st, reason: 'manual_resume_log_error');
    }));
  }

  Future<RunSummaryEntity?> stopRun() async {
    if (!state.isActive) return null;
    final runId = state.runId;
    if (runId == null) return null;

    final breadcrumbs = List<BreadcrumbPoint>.from(state.breadcrumbs);
    final distanceM = state.distanceMeters;
    final movingSec = state.movingSeconds > 0 ? state.movingSeconds : state.elapsedSeconds;
    final elapsedSec = state.elapsedSeconds > 0 ? state.elapsedSeconds : movingSec;

    final currentLat = state.currentLatitude;
    final currentLng = state.currentLongitude;
    final currentAlt = state.currentAltitude;
    final currentAcc = state.currentAccuracyMeters;

    _cleanup();

    // Synchronously transition to stopped BEFORE awaiting I/O to guard against double-tap races
    state = state.copyWith(status: TrackingStatus.stopped);

    // Flush any pending breadcrumbs BEFORE marking the run record 'completed'
    await _flushBatch(runIdOverride: runId, updateRecord: false);

    final startedAt = breadcrumbs.isNotEmpty
        ? breadcrumbs.first.timestamp
        : DateTime.now().subtract(Duration(seconds: elapsedSec > 0 ? elapsedSec : 1));
    final endedAt = DateTime.now();

    try {
      await _gpsRepo.updateRunRecord(
        runId: runId,
        status: 'completed',
        startedAt: startedAt,
        endedAt: endedAt,
        elapsedMs: elapsedSec * 1000,
        movingMs: movingSec * 1000,
        distanceMeters: distanceM,
        totalSteps: _totalSteps,
      );
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[stopRun] SQLite updateRunRecord failed: $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'stopRun_db_error');
    }

    // Ensure at least one breadcrumb exists for summary visualization
    if (breadcrumbs.isEmpty && currentLat != null && currentLng != null) {
      breadcrumbs.add(BreadcrumbPoint(
        runId: runId,
        epochId: _epochId,
        latitude: currentLat,
        longitude: currentLng,
        altitude: currentAlt,
        accuracy: currentAcc ?? 5.0,
        dopplerSpeed: 0.0,
        hardwareSteps: _totalSteps,
        monotonicMs: _monotonicStopwatch.elapsedMilliseconds,
        timestamp: endedAt,
      ));
    }

    // Safely compute peak km with fast synchronous math (no isolate overhead)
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

    final summary = RunSummaryEntity(
      runId: runId,
      startedAt: startedAt,
      endedAt: endedAt,
      distanceMeters: distanceM,
      durationSeconds: elapsedSec > 0 ? elapsedSec : (movingSec > 0 ? movingSec : 1),
      movingSeconds: movingSec,
      avgPaceSecondsPerKm: avgPace,
      peakKmPaceSecondsPerKm: peakResult?.paceSecondsPerKm ?? (avgPace > 0 ? avgPace * 0.95 : 0.0),
      peakKmIndex: peakResult?.peakKmIndex ?? 1,
      elevationGainMeters: _cumulativeGainMeters,
      elevationLossMeters: _cumulativeLossMeters,
      totalSteps: _totalSteps,
      avgCadenceSpm: _avgCadenceSpm,
      avgStepLengthMeters: _estimatedStepLengthM,
      estimatedCalories: _cumulativeCalories,
      splits: List<RunSplit>.unmodifiable(_splits),
      breadcrumbs: breadcrumbs,
    );

    // Auto-persist immediately into runner's history and local storage
    if (ref.mounted) {
      try {
        ref.read(runHistoryNotifierProvider.notifier).addRun(summary);
        if (kDebugMode) {
          debugPrint('[BLEE_DIAG] stopRun: run $runId auto-persisted to history & local storage');
        }
      } catch (e, st) {
        if (kDebugMode) {
          debugPrint('[stopRun] Error auto-persisting run $runId: $e');
        }
        AppCrashReporter.recordError(e, st, reason: 'stopRun_auto_persist_error');
      }
    }

    if (kDebugMode) {
      debugPrint('[BLEE_DIAG] stopRun: finished run=$runId, dist=${distanceM.toStringAsFixed(1)}m, points=${breadcrumbs.length}');
    }

    if (ref.mounted) {
      state = const TrackingState(status: TrackingStatus.stopped);
    }
    return summary;
  }

  /// Discards the currently active or paused run and purges all recorded telemetry.
  Future<void> discardCurrentRun() async {
    final runId = state.runId;
    _cleanup();
    _pendingTelemetryBatch.clear();
    if (runId != null) {
      try {
        await _gpsRepo.deleteBreadcrumbs(runId);
      } catch (e, st) {
        if (kDebugMode) {
          debugPrint('[discardCurrentRun] Error purging run $runId: $e');
        }
        AppCrashReporter.recordError(e, st, reason: 'discard_current_run_error');
      }
    }
    _resetTelemetryVariables();
    if (!ref.mounted) return;
    state = const TrackingState(status: TrackingStatus.idle);
  }

  /// Resets the tracker back to idle ready-to-run state.
  void resetToIdle() {
    _cleanup();
    if (!ref.mounted) return;
    state = const TrackingState(status: TrackingStatus.idle);
  }

  /// Starts a synthetic demo run simulating realistic cadence, hills, and splits.
  Future<void> startDemoRun() async {
    if (state.isActive || state.status == TrackingStatus.acquiring) return;
    _cleanup();

    final runId = const Uuid().v4();
    _resetTelemetryVariables();
    _monotonicStopwatch.start();
    _lastMovingTickMs = _monotonicStopwatch.elapsedMilliseconds;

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
    _demoStep = 0;

    _startOneSecondTimer();

    _demoTimer?.cancel();
    _demoTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!ref.mounted || state.status != TrackingStatus.running) return;
      _demoStep++;

      final stepAngle = _demoStep * 0.08;
      final lat = baseLat + (0.0018 * math.sin(stepAngle));
      final lng = baseLng + (0.0018 * math.cos(stepAngle));
      // Simulate gentle rolling hills: 25m to 45m elevation
      final alt = baseAlt + (10.0 * math.sin(_demoStep * 0.03));
      final newDist = state.distanceMeters + 3.33; // ~12 km/h (5:00 /km pace)
      _smoothedSpeedMps = 3.33;

      _totalSteps += 3; // ~180 SPM
      _currentCadenceSpm = 178.0;
      _avgCadenceSpm = 176.0;
      _estimatedStepLengthM = 1.12;

      final smoothedAlt = _handleAltitude(alt, 3.33);

      final point = BreadcrumbPoint(
        runId: runId,
        epochId: _epochId,
        latitude: lat,
        longitude: lng,
        altitude: alt,
        accuracy: 3.2,
        dopplerSpeed: 3.33,
        hardwareSteps: _totalSteps,
        monotonicMs: _monotonicStopwatch.elapsedMilliseconds,
        timestamp: DateTime.now(),
      );

      _pendingTelemetryBatch.add(point);
      if (_pendingTelemetryBatch.length >= 10) {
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

      // Split check
      _checkSplit(runId, newDist, smoothedAlt);

      state = state.copyWith(
        distanceMeters: newDist,
        currentPaceSecondsPerKm: livePace,
        currentGapSecondsPerKm: gap,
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
    _positionSub = _gpsRepo.getPositionStream().listen(
      _onPosition,
      onError: (Object e, StackTrace st) {
        if (!ref.mounted) return;
        AppCrashReporter.recordError(e, st, reason: 'gps_stream_error');
        state = state.copyWith(
          errorMessage: 'GPS signal lost. Reconnecting...',
          gpsConfidence: 'Poor',
        );
      },
    );

    // Prompt immediate fix on web / stationary devices so we don't wait for physical movement
    _gpsRepo.getCurrentPosition().then((pos) {
      if (!ref.mounted || pos == null) return;
      if (state.status == TrackingStatus.acquiring || state.status == TrackingStatus.running) {
        _onPosition(pos);
      }
    });

    // In web browsers, watchPosition can be throttled or delayed.
    // Periodic polling ensures continuous GPS updates every 2 seconds while actively running.
    if (kIsWeb) {
      _webLocationTimer?.cancel();
      _webLocationTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
        if (!ref.mounted || state.status != TrackingStatus.running) return;
        final pos = await _gpsRepo.getCurrentPosition();
        if (!ref.mounted || pos == null) return;
        if (state.status != TrackingStatus.running) return;
        _onPosition(pos);
      });
    }
  }

  void _startStepTracking() {
    _stepRepo.startTracking();
    _stepSub = _stepRepo.stepStream.listen((stepData) {
      if (!ref.mounted) return;
      _totalSteps = _recoveredStepsOffset + stepData.totalRunSteps;
      _currentCadenceSpm = stepData.currentCadenceSpm;
      _isStepBuffered = stepData.isBuffered;

      if (_totalSteps > 50 && state.distanceMeters > 100.0) {
        _estimatedStepLengthM = state.distanceMeters / _totalSteps;
      }
      if (state.movingSeconds > 0) {
        _avgCadenceSpm = (_totalSteps / (state.movingSeconds / 60.0)).clamp(0.0, 240.0);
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

  void _startOneSecondTimer() {
    _oneSecondTimer?.cancel();
    _oneSecondTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!ref.mounted || !state.isActive) return;

      final nowMonotonicMs = _monotonicStopwatch.elapsedMilliseconds;
      final elapsedSec = (_elapsedOffsetMs + nowMonotonicMs) ~/ 1000;

      // Moving Time Integration — accumulate actual delta even across OS Doze/background throttling
      final isMoving = !_isAutoPaused && state.status == TrackingStatus.running;
      if (isMoving) {
        final dtMs = nowMonotonicMs - _lastMovingTickMs;
        if (dtMs > 0) {
          _movingMs += dtMs.clamp(0, 60000);
        }
      }
      _lastMovingTickMs = nowMonotonicMs;

      // Check cadence heartbeat for deep-doze buffering
      final heartbeat = _stepRepo.checkCadenceHeartbeat(isMoving: isMoving);
      _totalSteps = _recoveredStepsOffset + heartbeat.totalRunSteps;
      _currentCadenceSpm = heartbeat.currentCadenceSpm;
      _isStepBuffered = heartbeat.isBuffered;

      // Update average pace
      final movingSec = _movingMs ~/ 1000;
      final avgPace = (movingSec > 0 && state.distanceMeters > 10)
          ? (movingSec / (state.distanceMeters / 1000.0))
          : 0.0;

      // Current split pace (average pace of current km split, matching Strava's "Split avg. (/km)")
      final currentSplitDist = state.distanceMeters - _lastSplitDistanceMeters;
      final currentSplitMs = _movingMs - _lastSplitMovingMs;
      final currentSplitSec = currentSplitMs / 1000.0;
      final currentSplitPace = (currentSplitDist >= 15.0 && currentSplitSec > 0)
          ? (currentSplitSec / (currentSplitDist / 1000.0))
          : (state.distanceMeters >= 15.0 ? avgPace : 0.0);

      // Smoothly advance damped live pace every second towards target speed
      if (isMoving) {
        final targetPace = GpsFilter.speedToPace(_smoothedSpeedMps);
        _currentDampedLivePace = GpsFilter.dampPaceChange(
          targetPace: targetPace,
          currentDisplayedPace: _currentDampedLivePace,
        );
      } else {
        _currentDampedLivePace = GpsFilter.dampPaceChange(
          targetPace: 0.0,
          currentDisplayedPace: _currentDampedLivePace,
        );
      }

      state = state.copyWith(
        elapsedSeconds: elapsedSec,
        movingSeconds: movingSec,
        currentPaceSecondsPerKm: _currentDampedLivePace,
        currentSplitPaceSecondsPerKm: currentSplitPace,
        averagePaceSecondsPerKm: avgPace,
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
    final isManuallyPaused = state.status == TrackingStatus.paused && !_isAutoPaused;
    if (isManuallyPaused ||
        (state.status != TrackingStatus.running &&
            state.status != TrackingStatus.acquiring &&
            !_isAutoPaused)) {
      return;
    }

    final nowMonotonicMs = _monotonicStopwatch.elapsedMilliseconds;

    // 1. Adaptive Accuracy Gate
    final fixAccuracy = (kIsWeb && pos.accuracy <= 0) ? 5.0 : pos.accuracy;
    final validation = GpsFilter.validateFix(
      latitude: pos.latitude,
      longitude: pos.longitude,
      accuracy: fixAccuracy,
      speedMetersPerSec: pos.speed > 0 ? pos.speed : null,
    );

    if (!validation.isAccepted) {
      // Discarded point: Log to SQLite journal as rejected
      final rejectedPoint = BreadcrumbPoint(
        runId: runId,
        epochId: _epochId,
        latitude: pos.latitude,
        longitude: pos.longitude,
        altitude: pos.altitude.isFinite ? pos.altitude : null,
        accuracy: pos.accuracy.isFinite ? pos.accuracy : 0.0,
        dopplerSpeed: pos.speed.isFinite ? pos.speed : null,
        hardwareSteps: _totalSteps,
        monotonicMs: nowMonotonicMs,
        timestamp: pos.timestamp,
        isRejected: true,
        rejectionReason: validation.rejectionReason,
      );
      _pendingTelemetryBatch.add(rejectedPoint);

      state = state.copyWith(
        lastKnownLatitude: pos.latitude.isFinite ? pos.latitude : null,
        lastKnownLongitude: pos.longitude.isFinite ? pos.longitude : null,
        currentAccuracyMeters: pos.accuracy.isFinite ? pos.accuracy : null,
        gpsConfidence: 'Poor',
      );
      return;
    }

    final gpsConfidence = validation.isNoisy ? 'Medium' : 'High';

    // Compute inter-fix delta from previous GPS fix monotonic timestamp
    final rawDtFixSec = (_lastFixMonotonicMs != null)
        ? (nowMonotonicMs - _lastFixMonotonicMs!) / 1000.0
        : 1.0;
    final clampedDtFixSec = rawDtFixSec.clamp(0.5, 10.0);

    // 2. Speed Calculation (Hardware Doppler or Physical Displacement)
    double currentSpeedMps = (pos.speed.isFinite && pos.speed > 0) ? pos.speed : 0.0;

    // 3. Distance & Coordinate Accumulation
    double addedDist = 0.0;
    bool hasDisplacement = false;
    final bool wasAutoPaused = _isAutoPaused;

    if (_lastValidLat != null && _lastValidLng != null) {
      final delta = GpsFilter.haversineDistance(
        _lastValidLat!,
        _lastValidLng!,
        pos.latitude,
        pos.longitude,
      );

      // Teleportation / Discontinuous Jump Guard:
      // Uses inter-fix time (_lastFixMonotonicMs) so long tunnel exits aren't misclassified.
      final impliedSpeed = rawDtFixSec > 0.1 ? delta / rawDtFixSec : delta;
      final isTeleportJump = delta > 200.0 && impliedSpeed > GpsFilter.maxSpeedMetersPerSec;

      if (isTeleportJump) {
        _lastValidLat = pos.latitude;
        _lastValidLng = pos.longitude;
        // Teleport jumps reset distance baseline anchor without erasing prior breadcrumbs.
      } else if (delta >= GpsFilter.minDistanceDeltaMeters) {
        hasDisplacement = true;
        if (_isAutoPaused) {
          _isAutoPaused = false;
          _consecutiveSlowSeconds = 0.0;
          _lastMovingTickMs = nowMonotonicMs;
          unawaited(_gpsRepo.logEvent(RunEvent(
            runId: runId,
            epochId: _epochId,
            eventType: 'auto_resume',
            monotonicMs: nowMonotonicMs,
            timestamp: DateTime.now(),
          )).catchError((Object e, StackTrace st) {
            AppCrashReporter.recordError(e, st, reason: 'auto_resume_log_error');
          }));
        }
        if (state.status == TrackingStatus.running || wasAutoPaused) {
          addedDist = delta;
        }
        // Advance baseline anchor only when physical displacement threshold is reached
        _lastValidLat = pos.latitude;
        _lastValidLng = pos.longitude;
      }
    } else {
      // First valid fix establishes the initial baseline anchor
      _lastValidLat = pos.latitude;
      _lastValidLng = pos.longitude;
    }

    _lastFixMonotonicMs = nowMonotonicMs;

    if (kDebugMode) {
      debugPrint('[BLEE_DIAG] fix: acc=${pos.accuracy.toStringAsFixed(1)}m, spd=${pos.speed.toStringAsFixed(2)}m/s, delta=${hasDisplacement ? addedDist.toStringAsFixed(2) : "0.0"}m, totalDist=${(state.distanceMeters + addedDist).toStringAsFixed(1)}m, paused=$_isAutoPaused');
    }

    if (currentSpeedMps <= 0.3 && addedDist > 0 && rawDtFixSec > 0.1 && rawDtFixSec < 10.0) {
      final dispSpeed = addedDist / rawDtFixSec;
      if (dispSpeed <= GpsFilter.maxSpeedMetersPerSec) {
        currentSpeedMps = dispSpeed;
      }
    }

    _smoothedSpeedMps = GpsFilter.smoothAthleticSpeed(
      rawSpeed: currentSpeedMps,
      previousSmoothedSpeed: _smoothedSpeedMps,
    );
    _evaluateAutoPause(
      runId: runId,
      speedMps: _smoothedSpeedMps,
      monotonicMs: nowMonotonicMs,
      hasDisplacement: hasDisplacement,
      dtFixSec: clampedDtFixSec,
    );

    // 4. Continuous Altitude & 2.0m Anchor Hysteresis
    final validAltitude = pos.altitude.isFinite ? pos.altitude : (state.currentAltitude ?? 0.0);
    final smoothedAlt = _handleAltitude(validAltitude, addedDist);

    final newDistance = state.distanceMeters + addedDist;

    // 5. Athletic Live Pace & Current Split Average (Matching Strava)
    final targetPace = (!_isAutoPaused && state.status == TrackingStatus.running)
        ? GpsFilter.speedToPace(_smoothedSpeedMps)
        : 0.0;

    _currentDampedLivePace = GpsFilter.dampPaceChange(
      targetPace: targetPace,
      currentDisplayedPace: _currentDampedLivePace,
    );

    final currentSplitDist = newDistance - _lastSplitDistanceMeters;
    final currentSplitMs = _movingMs - _lastSplitMovingMs;
    final currentSplitSec = currentSplitMs / 1000.0;
    final currentSplitPace = (currentSplitDist >= 15.0 && currentSplitSec > 0)
        ? (currentSplitSec / (currentSplitDist / 1000.0))
        : (newDistance >= 15.0 && _movingMs > 1000 ? (_movingMs / 1000.0) / (newDistance / 1000.0) : 0.0);

    // 6. 40m Windowed Grade & Minetti GAP (consumes continuous median-smoothed altitude)
    final gradient = _calculate40mWindowGradient(newDistance, smoothedAlt);
    final gapPace = (newDistance >= GpsFilter.minGapDistanceWarmupMeters && _currentDampedLivePace > 0)
        ? GpsFilter.calculateMinettiGap(
            actualPaceSecondsPerKm: _currentDampedLivePace,
            gradientFraction: gradient,
          )
        : _currentDampedLivePace;

    // 7. Dual-Speed ACSM Metabolic Calorie Calculation scaled by inter-fix duration
    if (!_isAutoPaused && state.status == TrackingStatus.running) {
      _cumulativeCalories += GpsFilter.calculateAcsmKcalBurnPerSecond(
        speedMps: _smoothedSpeedMps,
        gradientFraction: gradient,
        runnerWeightKg: 70.0,
      ) * clampedDtFixSec;
    }

    // 8. 1 km Auto-Split Check
    _checkSplit(runId, newDistance, smoothedAlt);

    final newPoint = BreadcrumbPoint(
      runId: runId,
      epochId: _epochId,
      latitude: pos.latitude,
      longitude: pos.longitude,
      altitude: validAltitude,
      accuracy: pos.accuracy,
      speedMetersPerSec: pos.speed,
      dopplerSpeed: _smoothedSpeedMps,
      hardwareSteps: _totalSteps,
      monotonicMs: nowMonotonicMs,
      timestamp: pos.timestamp,
      isRejected: false,
    );

    _pendingTelemetryBatch.add(newPoint);
    if (_pendingTelemetryBatch.length >= 10) {
      unawaited(_flushBatch(runIdOverride: runId));
    }

    state = state.copyWith(
      status: _isAutoPaused ? TrackingStatus.paused : TrackingStatus.running,
      distanceMeters: newDistance,
      currentPaceSecondsPerKm: _currentDampedLivePace,
      currentSplitPaceSecondsPerKm: currentSplitPace,
      currentGapSecondsPerKm: gapPace,
      currentAltitude: validAltitude,
      elevationGainMeters: _cumulativeGainMeters,
      elevationLossMeters: _cumulativeLossMeters,
      currentAccuracyMeters: pos.accuracy,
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
    required bool hasDisplacement,
    required double dtFixSec,
  }) {
    if (kIsWeb) {
      // Browsers do not report Doppler speed. Auto-pause on Web is disabled to avoid freezing distance.
      return;
    }

    final autoPauseEnabled = ref.read(trackingPreferencesProvider).autoPauseEnabled;
    if (!autoPauseEnabled) {
      _consecutiveSlowSeconds = 0.0;
      if (_isAutoPaused) {
        _isAutoPaused = false;
        _lastMovingTickMs = monotonicMs;
      }
      return;
    }

    if (hasDisplacement) {
      _consecutiveSlowSeconds = 0.0;
      if (_isAutoPaused) {
        _isAutoPaused = false;
        _lastMovingTickMs = monotonicMs;
      }
      return;
    }

    if (speedMps < GpsFilter.autoPauseThresholdMps) {
      _consecutiveSlowSeconds += dtFixSec;
      if (_consecutiveSlowSeconds >= GpsFilter.autoPauseSustainedSeconds && !_isAutoPaused) {
        _isAutoPaused = true;
        unawaited(_gpsRepo.logEvent(RunEvent(
          runId: runId,
          epochId: _epochId,
          eventType: 'auto_pause',
          monotonicMs: monotonicMs,
          timestamp: DateTime.now(),
        )).catchError((Object e, StackTrace st) {
          AppCrashReporter.recordError(e, st, reason: 'auto_pause_log_error');
        }));
      }
    } else if (speedMps >= GpsFilter.autoResumeThresholdMps) {
      _consecutiveSlowSeconds = 0.0;
      if (_isAutoPaused) {
        _isAutoPaused = false;
        _lastMovingTickMs = monotonicMs;
        unawaited(_gpsRepo.logEvent(RunEvent(
          runId: runId,
          epochId: _epochId,
          eventType: 'auto_resume',
          monotonicMs: monotonicMs,
          timestamp: DateTime.now(),
        )).catchError((Object e, StackTrace st) {
          AppCrashReporter.recordError(e, st, reason: 'auto_resume_log_error');
        }));
      }
    }
  }

  double _handleAltitude(double rawAltitude, double distanceDelta) {
    _recentAltitudes.add(rawAltitude);
    if (_recentAltitudes.length > 5) {
      _recentAltitudes.removeAt(0);
    }
    final smoothedAlt = GpsFilter.medianFilter(_recentAltitudes);

    _distanceAltitudeHistory.add((
      distance: state.distanceMeters + distanceDelta,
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

  double _calculate40mWindowGradient(double currentDistance, double currentAltitude) {
    if (_distanceAltitudeHistory.isEmpty) return 0.0;

    final targetDist = currentDistance - GpsFilter.gapWindowDistanceMeters;
    final baseline = _distanceAltitudeHistory.lastWhere(
      (entry) => entry.distance <= targetDist,
      orElse: () => _distanceAltitudeHistory.first,
    );

    final dDist = currentDistance - baseline.distance;
    if (dDist < 10.0) return 0.0;

    final dAlt = currentAltitude - baseline.altitude;
    return dAlt / dDist;
  }

  void _checkSplit(String runId, double currentDistanceMeters, double currentAltitude) {
    while (currentDistanceMeters >= (_baseCompletedKm + _splits.length + 1) * 1000.0) {
      final targetKm = _baseCompletedKm + _splits.length + 1;
      final targetDistance = targetKm * 1000.0;
      final splitDistance = targetDistance - _lastSplitDistanceMeters;
      final splitDurationMs = _movingMs - _lastSplitMovingMs;
      final splitSec = (splitDurationMs / 1000.0).round();
      final paceSecPerKm = splitDistance > 0 ? (splitSec / (splitDistance / 1000.0)) : 0.0;
      final baselineAltitude = _lastSplitAltitude ?? currentAltitude;
      final elevDelta = currentAltitude - baselineAltitude;
      final splitGradient = splitDistance > 0 ? (elevDelta / splitDistance) : 0.0;
      final splitGap = GpsFilter.calculateMinettiGap(
        actualPaceSecondsPerKm: paceSecPerKm,
        gradientFraction: splitGradient,
      );

      final split = RunSplit(
        kilometer: targetKm,
        splitDurationSeconds: splitSec,
        averagePaceSecondsPerKm: paceSecPerKm,
        gapSecondsPerKm: splitGap,
        elevationChangeMeters: elevDelta,
        averageCadenceSpm: _currentCadenceSpm > 0 ? _currentCadenceSpm : null,
      );

      _splits.add(split);
      _lastSplitDistanceMeters = targetDistance;
      _lastSplitMovingMs = _movingMs;
      _lastSplitAltitude = currentAltitude;

      unawaited(_gpsRepo.logEvent(RunEvent(
        runId: runId,
        epochId: _epochId,
        eventType: 'split',
        monotonicMs: _monotonicStopwatch.elapsedMilliseconds,
        timestamp: DateTime.now(),
        extraJson: '{"km": $targetKm, "pace": $paceSecPerKm}',
      )).catchError((Object e, StackTrace st) {
        AppCrashReporter.recordError(e, st, reason: 'split_log_error');
      }));
    }
  }

  Future<void> _flushBatch({
    String? runIdOverride,
    bool updateRecord = true,
  }) async {
    if (_pendingTelemetryBatch.isEmpty) return;

    final runId = runIdOverride ?? (ref.mounted ? state.runId : null);
    if (runId == null) {
      _pendingTelemetryBatch.clear();
      return;
    }

    final batchToSave = List<BreadcrumbPoint>.from(_pendingTelemetryBatch);
    _pendingTelemetryBatch.clear();

    final statusName = ref.mounted ? state.status.name : 'running';
    final startedAt = (ref.mounted && state.breadcrumbs.isNotEmpty)
        ? state.breadcrumbs.first.timestamp
        : batchToSave.first.timestamp;
    final elapsedMs = _elapsedOffsetMs + _monotonicStopwatch.elapsedMilliseconds;
    final movingMs = _movingMs;
    final distanceMeters = ref.mounted ? state.distanceMeters : 0.0;
    final totalSteps = _totalSteps;

    try {
      await _gpsRepo.saveBreadcrumbBatch(batchToSave);
    } catch (e, st) {
      AppCrashReporter.recordError(e, st, reason: 'sqlite_batch_insert_error');
    }

    if (updateRecord) {
      try {
        await _gpsRepo.updateRunRecord(
          runId: runId,
          status: statusName,
          startedAt: startedAt,
          elapsedMs: elapsedMs,
          movingMs: movingMs,
          distanceMeters: distanceMeters,
          totalSteps: totalSteps,
        );
      } catch (e, st) {
        AppCrashReporter.recordError(e, st, reason: 'sqlite_batch_update_run_error');
      }
    }
  }

  void _resetTelemetryVariables() {
    _monotonicStopwatch.reset();
    _elapsedOffsetMs = 0;
    _movingMs = 0;
    _lastMovingTickMs = 0;
    _lastFixMonotonicMs = null;
    _smoothedSpeedMps = 0.0;
    _currentDampedLivePace = 0.0;
    _consecutiveSlowSeconds = 0.0;
    _isAutoPaused = false;
    _lastValidLat = null;
    _lastValidLng = null;
    _anchorAltitude = null;
    _cumulativeGainMeters = 0.0;
    _cumulativeLossMeters = 0.0;
    _recentAltitudes.clear();
    _distanceAltitudeHistory.clear();
    _splits.clear();
    _baseCompletedKm = 0;
    _lastSplitDistanceMeters = 0.0;
    _lastSplitMovingMs = 0;
    _lastSplitAltitude = null;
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
