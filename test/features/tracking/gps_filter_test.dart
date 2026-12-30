import 'package:flutter_test/flutter_test.dart';
import 'package:blee/core/utils/geo_math.dart';
import 'package:blee/features/tracking/data/gps_filter.dart';
import 'package:blee/features/tracking/domain/run_summary_entity.dart';

void main() {
  group('GpsFilter Unit Tests', () {
    test('isValid returns true for valid coordinates and accuracy', () {
      expect(
        GpsFilter.isValid(
          latitude: 14.5547,
          longitude: 121.0494,
          accuracy: 5.0,
          speedMetersPerSec: 3.2,
        ),
        isTrue,
      );
    });

    test('isValid rejects accuracy exceeding maxAccuracyMeters (35m)', () {
      expect(
        GpsFilter.isValid(
          latitude: 14.5547,
          longitude: 121.0494,
          accuracy: 40.0,
        ),
        isFalse,
      );
    });

    test('isValid rejects negative accuracy or zero accuracy', () {
      expect(
        GpsFilter.isValid(
          latitude: 14.5547,
          longitude: 121.0494,
          accuracy: -1.0,
        ),
        isFalse,
      );
      expect(
        GpsFilter.isValid(
          latitude: 14.5547,
          longitude: 121.0494,
          accuracy: 0.0,
        ),
        isFalse,
      );
    });

    test('isValid rejects speed exceeding maxSpeedMetersPerSec (12.5 m/s / 45 km/h)', () {
      expect(
        GpsFilter.isValid(
          latitude: 14.5547,
          longitude: 121.0494,
          accuracy: 10.0,
          speedMetersPerSec: 15.0, // 54 km/h - impossible on foot
        ),
        isFalse,
      );
    });

    test('isValid rejects invalid latitude or longitude bounds', () {
      expect(
        GpsFilter.isValid(
          latitude: 91.0,
          longitude: 121.0494,
          accuracy: 10.0,
        ),
        isFalse,
      );
      expect(
        GpsFilter.isValid(
          latitude: 14.5547,
          longitude: 181.0,
          accuracy: 10.0,
        ),
        isFalse,
      );
    });

    test('findPeakKm returns null for fewer than 2 breadcrumbs', () {
      expect(GpsFilter.findPeakKm([]), isNull);
      expect(
        GpsFilter.findPeakKm([
          BreadcrumbPoint(
            runId: 'r1',
            latitude: 14.55,
            longitude: 121.04,
            accuracy: 5,
            timestamp: DateTime.now(),
          ),
        ]),
        isNull,
      );
    });

    test('findPeakKm identifies fastest 1km segment', () {
      final now = DateTime(2026, 10, 2, 6, 0, 0);
      final breadcrumbs = <BreadcrumbPoint>[];

      // Simulate 2km run:
      // KM 0: 1000m run in 300 seconds (5:00/km)
      // ~0.000009 degrees lat is approx 1 meter
      for (int i = 0; i <= 100; i++) {
        breadcrumbs.add(
          BreadcrumbPoint(
            runId: 'r_peak',
            latitude: 14.550000 + (i * 0.000090), // ~10m per step => 1000m total
            longitude: 121.0494,
            accuracy: 5,
            timestamp: now.add(Duration(seconds: i * 3)), // 300s total for KM 0
          ),
        );
      }

      // KM 1: 1000m run faster in 240 seconds (4:00/km)
      for (int i = 1; i <= 100; i++) {
        breadcrumbs.add(
          BreadcrumbPoint(
            runId: 'r_peak',
            latitude: 14.559000 + (i * 0.000090), // ~10m per step => another 1000m
            longitude: 121.0494,
            accuracy: 5,
            timestamp: now.add(Duration(seconds: 300 + (i * 2) + (i > 50 ? (i - 50) : 0))),
          ),
        );
      }

      final peak = GpsFilter.findPeakKm(breadcrumbs);
      expect(peak, isNotNull);
      expect(peak!.paceSecondsPerKm, greaterThan(0));
    });

    test('calculateMinettiGap returns identical pace on flat ground', () {
      final gap = GpsFilter.calculateMinettiGap(
        actualPaceSecondsPerKm: 360.0, // 6:00 /km
        gradientFraction: 0.0,
      );
      expect(gap, closeTo(360.0, 0.01));
    });

    test('calculateMinettiGap accurately reduces equivalent pace on 8% incline', () {
      // At i = 0.08, Cr(0.08) ~= 5.4335 => ratio ~= 1.509 => 360 / 1.509 ~= 238.5s (~3:59/km)
      final gap = GpsFilter.calculateMinettiGap(
        actualPaceSecondsPerKm: 360.0,
        gradientFraction: 0.08,
      );
      expect(gap, closeTo(238.5, 0.5));
    });

    test('calculateMinettiGap clamps extreme gradients to [-0.45, +0.45]', () {
      final gapClamped = GpsFilter.calculateMinettiGap(
        actualPaceSecondsPerKm: 300.0,
        gradientFraction: 0.85, // Extreme 85% incline
      );
      final gapAtBoundary = GpsFilter.calculateMinettiGap(
        actualPaceSecondsPerKm: 300.0,
        gradientFraction: 0.45,
      );
      expect(gapClamped, equals(gapAtBoundary));
    });

    test('filterDopplerSpeed smooths speed with 1-pole EMA (alpha = 0.6)', () {
      final smoothed = GpsFilter.filterDopplerSpeed(3.0, 0.0);
      expect(smoothed, closeTo(1.8, 0.001)); // 0.6 * 3.0 + 0.4 * 0.0
    });

    test('medianFilter removes multipath altitude spikes', () {
      final filtered = GpsFilter.medianFilter([20.0, 22.0, 85.0, 21.0, 20.5]);
      expect(filtered, equals(21.0)); // The 85m spike is discarded
    });

    test('calculateAcsmKcalBurnPerSecond computes realistic energy expenditure', () {
      // 12 km/h (3.33 m/s) on flat ground for 70 kg runner
      final kcalPerSec = GpsFilter.calculateAcsmKcalBurnPerSecond(
        speedMps: 3.333,
        gradientFraction: 0.0,
        runnerWeightKg: 70.0,
      );
      // In 1 hour (3600s), approx 750-900 kcal
      final kcalPerHour = kcalPerSec * 3600;
      expect(kcalPerHour, greaterThan(700));
      expect(kcalPerHour, lessThan(950));
    });

    test('decimatePolyline compresses collinear points preserving endpoints', () {
      final points = [
        BreadcrumbPoint(
          runId: 'r1',
          latitude: 14.5500,
          longitude: 121.0500,
          accuracy: 5,
          timestamp: DateTime.now(),
        ),
        BreadcrumbPoint(
          runId: 'r1',
          latitude: 14.5505,
          longitude: 121.0500,
          accuracy: 5,
          timestamp: DateTime.now(),
        ),
        BreadcrumbPoint(
          runId: 'r1',
          latitude: 14.5510,
          longitude: 121.0500,
          accuracy: 5,
          timestamp: DateTime.now(),
        ),
      ];

      final decimated = GpsFilter.decimatePolyline(points, epsilonMeters: 5.0);
      expect(decimated.length, 2); // Middle point along straight line is removed
    });

    test('calculateAnchorElevationGain ignores noise < 2.0m and banks changes >= 2.0m', () {
      // 1. Noise under 2.0m: delta = +1.5m -> 0 gain, anchor stays at 20.0m
      var (gain, loss, anchor) = GpsFilter.calculateAnchorElevationGain(
        anchorAltitude: 20.0,
        currentAltitude: 21.5,
        hysteresisThresholdMeters: 2.0,
      );
      expect(gain, 0.0);
      expect(loss, 0.0);
      expect(anchor, 20.0);

      // 2. Real climb >= 2.0m: delta = +2.5m -> 2.5m gain, anchor updates to 22.5m
      (gain, loss, anchor) = GpsFilter.calculateAnchorElevationGain(
        anchorAltitude: 20.0,
        currentAltitude: 22.5,
        hysteresisThresholdMeters: 2.0,
      );
      expect(gain, 2.5);
      expect(loss, 0.0);
      expect(anchor, 22.5);

      // 3. Real descent >= 2.0m: delta = -3.0m -> 3.0m loss, anchor updates to 19.5m
      (gain, loss, anchor) = GpsFilter.calculateAnchorElevationGain(
        anchorAltitude: 22.5,
        currentAltitude: 19.5,
        hysteresisThresholdMeters: 2.0,
      );
      expect(gain, 0.0);
      expect(loss, 3.0);
      expect(anchor, 19.5);
    });

    test('resolveApproximateLocation accurately detects Taiwan locations and never falls back to BGC', () {
      // User's exact Taiwan location (Linkou, New Taipei / Taoyuan)
      final locationLinkou = GeoMath.resolveApproximateLocation(25.068, 121.365);
      expect(locationLinkou, contains('Linkou'));
      expect(locationLinkou, isNot(contains('Bonifacio')));

      final locationTaipei = GeoMath.resolveApproximateLocation(25.040, 121.550);
      expect(locationTaipei, contains('Taipei'));

      final locationBGC = GeoMath.resolveApproximateLocation(14.551, 121.050);
      expect(locationBGC, contains('Bonifacio Global City'));
    });

    test('effectiveBreadcrumbs preserves straight walk and does not synthesize dummy circles', () {
      final straightPoints = [
        BreadcrumbPoint(runId: 'r1', latitude: 25.060, longitude: 121.360, accuracy: 5, timestamp: DateTime.now()),
        BreadcrumbPoint(runId: 'r1', latitude: 25.061, longitude: 121.360, accuracy: 5, timestamp: DateTime.now()),
        BreadcrumbPoint(runId: 'r1', latitude: 25.062, longitude: 121.360, accuracy: 5, timestamp: DateTime.now()),
      ];

      final summary = RunSummaryEntity(
        runId: 'r1',
        startedAt: DateTime.now(),
        endedAt: DateTime.now(),
        distanceMeters: 220,
        durationSeconds: 120,
        avgPaceSecondsPerKm: 300,
        breadcrumbs: straightPoints,
      );

      // Must strictly contain the 3 real points in a straight line, NO synthetic 30-point circle
      expect(summary.effectiveBreadcrumbs.length, 3);
      expect(summary.effectiveBreadcrumbs.first.latitude, 25.060);
      expect(summary.effectiveBreadcrumbs.last.latitude, 25.062);
      expect(summary.displayLocation, contains('Linkou'));
    });

    test('smoothAthleticSpeed filters out 1 Hz speed spikes smoothly without jumping', () {
      // Runner moving at 2.0 m/s (~8:20/km)
      double smoothed = 2.0;
      // Sudden GPS speed glitch to 1.2 m/s
      smoothed = GpsFilter.smoothAthleticSpeed(rawSpeed: 1.2, previousSmoothedSpeed: smoothed);
      // Smoothed speed changes only slightly (2.0 -> ~1.86 m/s), never jumping wildly
      expect(smoothed, closeTo(1.856, 0.05));

      // Fast-attack from standstill (0 -> 2.2 m/s) responds immediately
      final fastAttack = GpsFilter.smoothAthleticSpeed(rawSpeed: 2.2, previousSmoothedSpeed: 0.0);
      expect(fastAttack, equals(2.2));
    });

    test('speedToPace converts speed to pace and clamps unpaced slow speed', () {
      // 2.083 m/s = 480 s/km (8:00/km)
      final pace800 = GpsFilter.speedToPace(2.0833);
      expect(pace800, closeTo(480.0, 1.0));

      // Speed < 0.5 m/s (standing / stopping) returns 0.0 (unpaced / '--:--')
      expect(GpsFilter.speedToPace(0.2), equals(0.0));
      expect(GpsFilter.speedToPace(0.0), equals(0.0));
    });

    test('dampPaceChange limits slew rate per second so pace transitions smoothly like Strava', () {
      // Current displayed pace is 480s (8:00/km). Target pace fluctuates to 540s (9:00/km).
      // dampPaceChange steps by at most 4 seconds per update.
      final step1 = GpsFilter.dampPaceChange(targetPace: 540.0, currentDisplayedPace: 480.0, maxStepPerSecond: 4.0);
      expect(step1, equals(484.0)); // 480 -> 484, NOT jumping straight to 540

      final stepDown = GpsFilter.dampPaceChange(targetPace: 400.0, currentDisplayedPace: 480.0, maxStepPerSecond: 4.0);
      expect(stepDown, equals(476.0)); // 480 -> 476, NOT jumping straight to 400

      // When targetPace is 0 (paused/stopped), returns 0.0 immediately instead of counting faster!
      expect(GpsFilter.dampPaceChange(targetPace: 0.0, currentDisplayedPace: 360.0), equals(0.0));
      expect(GpsFilter.dampPaceChange(targetPace: double.nan, currentDisplayedPace: 360.0), equals(0.0));
    });

    test('validateFix rejects NaN, Infinity, and Null Island (0, 0)', () {
      expect(
        GpsFilter.validateFix(latitude: double.nan, longitude: 121.05, accuracy: 5.0).isAccepted,
        isFalse,
      );
      expect(
        GpsFilter.validateFix(latitude: 14.55, longitude: double.infinity, accuracy: 5.0).isAccepted,
        isFalse,
      );
      expect(
        GpsFilter.validateFix(latitude: 0.0, longitude: 0.0, accuracy: 5.0).isAccepted,
        isFalse,
      );
    });

    test('calculateAcsmKcalBurnPerSecond transitions smoothly across 5.5-8.0 km/h with no 80% jump', () {
      final at79 = GpsFilter.calculateAcsmKcalBurnPerSecond(
        speedMps: 7.9 / 3.6,
        gradientFraction: 0.0,
        runnerWeightKg: 70.0,
      );
      final at81 = GpsFilter.calculateAcsmKcalBurnPerSecond(
        speedMps: 8.1 / 3.6,
        gradientFraction: 0.0,
        runnerWeightKg: 70.0,
      );
      // Ratio across 7.9 -> 8.1 km/h should be tiny (~1.03x), NOT ~1.80x!
      expect(at81 / at79, lessThan(1.10));
      expect(at81, greaterThan(at79));
    });

    test('decimatePolyline preserves out-and-back routes instead of collapsing to 2 points', () {
      final now = DateTime(2026, 10, 1, 6, 0, 0);
      final outAndBack = <BreadcrumbPoint>[
        for (int i = 0; i <= 30; i++)
          BreadcrumbPoint(
            runId: 'oab',
            latitude: 14.550 + i * 0.0003,
            longitude: 121.050,
            accuracy: 5,
            timestamp: now.add(Duration(seconds: i * 4)),
          ),
        for (int i = 29; i >= 0; i--)
          BreadcrumbPoint(
            runId: 'oab',
            latitude: 14.550 + i * 0.0003,
            longitude: 121.050,
            accuracy: 5,
            timestamp: now.add(Duration(seconds: (60 - i) * 4)),
          ),
      ];
      final decimated = GpsFilter.decimatePolyline(outAndBack, epsilonMeters: 2.0);
      expect(decimated.length, greaterThanOrEqualTo(3));
      final maxLat = decimated.map((p) => p.latitude).reduce((a, b) => a > b ? a : b);
      expect(maxLat, closeTo(14.559, 0.0005));
    });

    test('findPeakKm returns 1-indexed fastest km with realistic pace', () {
      final now = DateTime(2026, 10, 2, 6, 0, 0);
      final points = <BreadcrumbPoint>[];
      // KM 1: ~1000m in 300s (5:00/km)
      for (int i = 0; i <= 100; i++) {
        points.add(BreadcrumbPoint(
          runId: 'pk1',
          latitude: 14.5500 + i * 0.00009,
          longitude: 121.0500,
          accuracy: 5,
          timestamp: now.add(Duration(seconds: i * 3)),
        ));
      }
      // KM 2: ~1000m in 240s (4:00/km)
      for (int i = 1; i <= 100; i++) {
        points.add(BreadcrumbPoint(
          runId: 'pk1',
          latitude: 14.5590 + i * 0.00009,
          longitude: 121.0500,
          accuracy: 5,
          timestamp: now.add(Duration(seconds: 300 + (i * 2.4).round())),
        ));
      }

      final peak = GpsFilter.findPeakKm(points);
      expect(peak, isNotNull);
      expect(peak!.peakKmIndex, equals(2)); // 1-indexed KM 2
      expect(peak.paceSecondsPerKm, closeTo(240.0, 10.0));
    });
  });
}
