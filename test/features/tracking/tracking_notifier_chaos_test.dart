import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:blee/features/tracking/data/gps_repository.dart';
import 'package:blee/features/tracking/data/step_cadence_repository.dart';
import 'package:blee/features/tracking/domain/run_summary_entity.dart';
import 'package:blee/features/tracking/presentation/tracking_notifier.dart';
import '../../qa_harness/test_harness_models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TrackingNotifier Chaos & Lifecycle Tests', () {
    late InMemoryGpsRepository fakeGps;
    late FakeStepCadenceRepository fakeSteps;
    late ProviderContainer container;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      fakeGps = InMemoryGpsRepository();
      fakeSteps = FakeStepCadenceRepository();
      container = ProviderContainer(
        overrides: [
          gpsRepositoryProvider.overrideWithValue(fakeGps),
          stepCadenceRepositoryProvider.overrideWithValue(fakeSteps),
        ],
      );
    });

    tearDown(() async {
      container.dispose();
      await fakeGps.dispose();
      fakeSteps.dispose();
    });

    test('startWithoutGps transitions cleanly to running with sequential epoch 0 and null peakKm on <1km', () async {
      final notifier = container.read(trackingNotifierProvider.notifier);

      await notifier.startWithoutGps();
      final runningState = container.read(trackingNotifierProvider);
      expect(runningState.status, equals(TrackingStatus.running));
      expect(runningState.runId, isNotNull);

      // Pause must pause step tracking
      notifier.pauseRun();
      expect(container.read(trackingNotifierProvider).status, equals(TrackingStatus.paused));
      expect(fakeSteps.isPaused, isTrue);

      // Resume must unpause step tracking
      notifier.resumeRun();
      expect(container.read(trackingNotifierProvider).status, equals(TrackingStatus.running));
      expect(fakeSteps.isPaused, isFalse);

      final summary = await notifier.stopRun();
      expect(summary, isNotNull);
      expect(summary!.peakKmIndex, isNull);
      expect(summary.peakKmPaceSecondsPerKm, isNull);
    });

    test('double-tap startRun while acquiring does not create duplicate runs', () async {
      final notifier = container.read(trackingNotifierProvider.notifier);

      // Start twice concurrently
      await Future.wait([
        notifier.startRun(),
        notifier.startRun(),
      ]);

      final state = container.read(trackingNotifierProvider);
      expect(state.status, equals(TrackingStatus.acquiring));
      expect(fakeGps.runs.length, equals(1));

      // Cancel acquisition purges the SQLite row so no phantom interrupted run remains
      notifier.cancelAcquisition();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(trackingNotifierProvider).status, equals(TrackingStatus.idle));
      expect(fakeGps.runs.isEmpty, isTrue);
    });

    test('rejects 199m teleport spike and normalizes UTC Position.timestamp to local startedAt', () async {
      final notifier = container.read(trackingNotifierProvider.notifier);
      await notifier.startRun();
      notifier.completeAcquisitionAndRun();

      final utcStart = DateTime.utc(2026, 10, 1, 22, 0, 0); // 6:00 AM Manila (UTC+8)
      // Fix 1: anchor
      fakeGps.gpsStream.emit(FakePositionBuilder.create(
        latitude: 14.5500,
        longitude: 121.0500,
        speed: 3.0,
        timestamp: utcStart,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Fix 2: normal ~10m step in 3s
      fakeGps.gpsStream.emit(FakePositionBuilder.create(
        latitude: 14.55009,
        longitude: 121.0500,
        speed: 3.3,
        timestamp: utcStart.add(const Duration(seconds: 3)),
      ));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final distBeforeSpike = container.read(trackingNotifierProvider).distanceMeters;
      expect(distBeforeSpike, greaterThan(5.0));

      // Fix 3: 199m teleport spike in 1s (~199 m/s!) — must be REJECTED
      fakeGps.gpsStream.emit(FakePositionBuilder.create(
        latitude: 14.55188,
        longitude: 121.0500,
        speed: 3.3,
        timestamp: utcStart.add(const Duration(seconds: 4)),
      ));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final distAfterSpike = container.read(trackingNotifierProvider).distanceMeters;
      expect(distAfterSpike, closeTo(distBeforeSpike, 0.01));

      // Stop and verify startedAt is local time (not UTC) and breadcrumbs have sequential epochId == 0
      final summary = await notifier.stopRun();
      expect(summary, isNotNull);
      expect(summary!.startedAt.isUtc, isFalse);
      expect(summary.breadcrumbs.every((b) => b.epochId == 0), isTrue);
    });
  });
}
