import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pedometer/pedometer.dart';
import 'package:permission_handler/permission_handler.dart';
import '../../../core/utils/crash_reporter.dart';

final stepCadenceRepositoryProvider = Provider<StepCadenceRepository>((ref) {
  final repo = StepCadenceRepository();
  ref.onDispose(repo.dispose);
  return repo;
});

class StepData {
  final int totalRunSteps;
  final double currentCadenceSpm;
  final bool isBuffered;

  const StepData({
    required this.totalRunSteps,
    required this.currentCadenceSpm,
    this.isBuffered = false,
  });
}

/// Robust step & cadence telemetry repository.
/// Manages hardware step counting, S0 baseline offsets, reboot wrap-around,
/// and deep-doze buffering.
class StepCadenceRepository {
  static const double maxPhysiologicalCadenceSpm = 240.0;
  static const int _cadenceWindowMs = 10000;
  static const int _heartbeatBufferThresholdMs = 12000;

  StreamSubscription<StepCount>? _stepSub;
  StreamController<StepData>? _stepDataController;

  // Monotonic session token prevents native stream leaks across async permission awaits
  int _sessionToken = 0;

  // Monotonic clock immune to NTP / DST / manual system-clock jumps
  final Stopwatch _clock = Stopwatch();

  // Baseline, reboot accumulation, and pause-offset isolation
  int? _initialHardwareSteps;
  int _lastHardwareSteps = 0;
  int _accumulatedStepsPriorToReset = 0;
  int _pausedHardwareStepsOffset = 0;
  bool _isPaused = false;

  // Cadence calculation rolling window (monotonic ms timestamps)
  final List<({int steps, int monotonicMs})> _stepHistory = [];
  int? _lastStepEventMs;
  double _lastKnownCadence = 0.0;

  StreamController<StepData> _ensureController() {
    if (_stepDataController == null || _stepDataController!.isClosed) {
      _stepDataController = StreamController<StepData>.broadcast();
    }
    return _stepDataController!;
  }

  void _emit(StepData data) {
    final controller = _stepDataController;
    if (controller != null && !controller.isClosed) {
      controller.add(data);
    }
  }

  Stream<StepData> get stepStream => _ensureController().stream;

  /// Requests platform-appropriate motion/activity permission:
  /// `Permission.sensors` on iOS (CoreMotion) and `Permission.activityRecognition` on Android.
  Future<bool> requestPermission() async {
    if (kIsWeb) return false;
    final permission = defaultTargetPlatform == TargetPlatform.iOS
        ? Permission.sensors
        : Permission.activityRecognition;
    final status = await permission.request();
    return status.isGranted;
  }

  /// Starts listening to the hardware step counter.
  Future<void> startTracking() async {
    final token = ++_sessionToken;
    _cleanup();
    _ensureController();
    _initialHardwareSteps = null;
    _lastHardwareSteps = 0;
    _accumulatedStepsPriorToReset = 0;
    _pausedHardwareStepsOffset = 0;
    _isPaused = false;
    _stepHistory.clear();
    _lastKnownCadence = 0.0;
    _lastStepEventMs = null;
    _clock
      ..stop()
      ..reset()
      ..start();

    if (kIsWeb) return;

    try {
      final hasPermission = await requestPermission();
      // Bail out immediately if stopTracking(), dispose(), or a newer startTracking()
      // invalidated this session while awaiting the OS permission prompt.
      if (token != _sessionToken || !hasPermission) return;

      _stepSub = Pedometer.stepCountStream.listen(
        _onStepCount,
        onError: (Object err, StackTrace st) {
          if (kDebugMode) {
            debugPrint('StepCadenceRepository pedometer error: $err');
          }
          AppCrashReporter.recordError(err, st, reason: 'pedometer_stream_error');
        },
      );
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('StepCadenceRepository initialization failed: $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'pedometer_init_error');
    }
  }

  /// Pauses step & cadence accumulation while continuing to track hardware step
  /// increments in [_pausedHardwareStepsOffset] so walking while paused does not
  /// inflate run steps or average cadence.
  void pause() {
    if (_isPaused) return;
    _isPaused = true;
    _stepHistory.clear();
    _lastKnownCadence = 0.0;
  }

  /// Resumes active step & cadence accumulation cleanly from the post-pause baseline.
  void resume() {
    if (!_isPaused) return;
    _isPaused = false;
    _stepHistory.clear();
    _lastKnownCadence = 0.0;
    if (!_clock.isRunning) {
      _clock.start();
    }
    if (_initialHardwareSteps != null) {
      final nowMs = _clock.elapsedMilliseconds;
      _stepHistory.add((steps: _lastHardwareSteps, monotonicMs: nowMs));
      _lastStepEventMs = nowMs;
    }
  }

  int _computeNetRunSteps() {
    if (_initialHardwareSteps == null) return 0;
    final net = _accumulatedStepsPriorToReset +
        (_lastHardwareSteps - _initialHardwareSteps!) -
        _pausedHardwareStepsOffset;
    return net < 0 ? 0 : net;
  }

  void _onStepCount(StepCount event) {
    if (!_clock.isRunning) {
      _clock.start();
    }
    final nowMs = _clock.elapsedMilliseconds;
    final currentSteps = event.steps;

    // 1. Establish S0 Baseline on first event
    if (_initialHardwareSteps == null) {
      _initialHardwareSteps = currentSteps;
      _lastHardwareSteps = currentSteps;
      _lastStepEventMs = nowMs;
      if (!_isPaused) {
        _stepHistory.add((steps: currentSteps, monotonicMs: nowMs));
        _emit(
          const StepData(totalRunSteps: 0, currentCadenceSpm: 0.0),
        );
      }
      return;
    }

    // 2. Hardware Reboot / Wrap-Around Guard
    if (currentSteps < _lastHardwareSteps) {
      // Bank net active run steps accumulated prior to hardware reset
      _accumulatedStepsPriorToReset = _computeNetRunSteps();
      _pausedHardwareStepsOffset = 0;
      _initialHardwareSteps = currentSteps;
      _lastHardwareSteps = currentSteps;
      _stepHistory.clear();
    }

    // 3. Isolate steps taken during manual pause
    if (_isPaused) {
      final deltaWhilePaused = currentSteps - _lastHardwareSteps;
      if (deltaWhilePaused > 0) {
        _pausedHardwareStepsOffset += deltaWhilePaused;
      }
      _lastHardwareSteps = currentSteps;
      _lastStepEventMs = nowMs;
      _lastKnownCadence = 0.0;
      return;
    }

    _lastHardwareSteps = currentSteps;
    _lastStepEventMs = nowMs;

    // 4. Compute net active run steps (excluding paused steps)
    final runSteps = _computeNetRunSteps();

    // 5. Rolling Cadence (SPM) over a 10-second monotonic window.
    // Retain at least the most recent previous sample across >10s Android
    // hardware batch gaps so valid batch cadence is computed instead of
    // collapsing to 0.0.
    while (_stepHistory.length > 1 &&
        (nowMs - _stepHistory.first.monotonicMs) > _cadenceWindowMs) {
      _stepHistory.removeAt(0);
    }
    _stepHistory.add((steps: currentSteps, monotonicMs: nowMs));

    double cadence = _lastKnownCadence;
    if (_stepHistory.length >= 2) {
      final dtSeconds = (nowMs - _stepHistory.first.monotonicMs) / 1000.0;
      final dSteps = _stepHistory.last.steps - _stepHistory.first.steps;
      if (dtSeconds >= 1.0 && dSteps >= 0) {
        cadence = ((dSteps / dtSeconds) * 60.0).clamp(0.0, maxPhysiologicalCadenceSpm);
      }
    }

    _lastKnownCadence = cadence;

    _emit(
      StepData(
        totalRunSteps: runSteps,
        currentCadenceSpm: cadence,
        isBuffered: false,
      ),
    );
  }

  /// Called periodically by the tracker timer to check for deep-doze batching delays.
  StepData checkCadenceHeartbeat({required bool isMoving}) {
    final nowMs = _clock.elapsedMilliseconds;
    final elapsedSinceLastEventMs = _lastStepEventMs == null
        ? _heartbeatBufferThresholdMs + 1
        : (nowMs - _lastStepEventMs!);

    final currentTotal = _computeNetRunSteps();

    if (_isPaused || !isMoving) {
      _lastKnownCadence = 0.0;
      return StepData(
        totalRunSteps: currentTotal,
        currentCadenceSpm: 0.0,
        isBuffered: false,
      );
    }

    // If moving at speed, but sensor hasn't fired in > 12s, buffer the last known cadence
    if (elapsedSinceLastEventMs > _heartbeatBufferThresholdMs && _lastKnownCadence > 0) {
      return StepData(
        totalRunSteps: currentTotal,
        currentCadenceSpm: _lastKnownCadence,
        isBuffered: true,
      );
    }

    return StepData(
      totalRunSteps: currentTotal,
      currentCadenceSpm: _lastKnownCadence,
      isBuffered: false,
    );
  }

  void stopTracking() {
    _sessionToken++;
    _isPaused = false;
    _clock.stop();
    _cleanup();
  }

  void dispose() {
    _sessionToken++;
    _clock.stop();
    _cleanup();
    _stepDataController?.close();
    _stepDataController = null;
  }

  void _cleanup() {
    _stepSub?.cancel();
    _stepSub = null;
  }
}
