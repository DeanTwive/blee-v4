import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import '../../../core/utils/geo_math.dart';
import '../domain/run_summary_entity.dart';

/// Validation result for raw telemetry coordinates.
class GpsValidationResult {
  final bool isAccepted;
  final bool isNoisy;
  final String? rejectionReason;

  const GpsValidationResult({
    required this.isAccepted,
    this.isNoisy = false,
    this.rejectionReason,
  });

  static const acceptedClean = GpsValidationResult(isAccepted: true, isNoisy: false);
  static const acceptedNoisy = GpsValidationResult(isAccepted: true, isNoisy: true);
  static GpsValidationResult rejected(String reason) =>
      GpsValidationResult(isAccepted: false, rejectionReason: reason);
}

/// Athletic telemetry mathematical engine.
/// Encapsulates Doppler auto-pause, anchor-point elevation, windowed Minetti GAP,
/// dual-speed ACSM energy modeling, and RDP polyline decimation.
abstract final class GpsFilter {
  // Gating & Speed Constants
  static const double maxAcceptableAccuracyMeters = 35.0;
  static const double maxWebAcceptableAccuracyMeters = 1000.0;
  static const double maxAccuracyMeters = 35.0;
  static const double cleanAccuracyThresholdMeters = 15.0;
  static const double maxSpeedMetersPerSec = 12.5; // 45 km/h
  static const double minDistanceDeltaMeters = 1.2;

  /// Backward-compatible validation check.
  static bool isValid({
    required double latitude,
    required double longitude,
    required double accuracy,
    double? speedMetersPerSec,
  }) {
    return validateFix(
      latitude: latitude,
      longitude: longitude,
      accuracy: accuracy,
      speedMetersPerSec: speedMetersPerSec,
    ).isAccepted;
  }

  // Auto-pause Hysteresis
  static const double autoPauseThresholdMps = 0.8; // ~2.9 km/h
  static const double autoResumeThresholdMps = 1.2; // ~4.3 km/h
  static const int autoPauseSustainedSeconds = 3;

  // Elevation Hysteresis
  static const double elevationAnchorHysteresisMeters = 2.0;

  // GAP Baseline
  static const double minGapDistanceWarmupMeters = 200.0;
  static const double gapWindowDistanceMeters = 40.0;

  /// Evaluates coordinate accuracy and physical plausibility.
  static GpsValidationResult validateFix({
    required double latitude,
    required double longitude,
    required double accuracy,
    double? speedMetersPerSec,
    double? maxAccuracy,
  }) {
    if (!latitude.isFinite ||
        !longitude.isFinite ||
        !accuracy.isFinite ||
        (speedMetersPerSec != null && !speedMetersPerSec.isFinite)) {
      return GpsValidationResult.rejected('Non-finite telemetry value');
    }
    if (latitude == 0.0 && longitude == 0.0) {
      return GpsValidationResult.rejected('Null Island (0.0, 0.0) coordinate');
    }
    if (latitude < -90.0 || latitude > 90.0) {
      return GpsValidationResult.rejected('Latitude out of bounds');
    }
    if (longitude < -180.0 || longitude > 180.0) {
      return GpsValidationResult.rejected('Longitude out of bounds');
    }
    final effectiveMax = maxAccuracy ?? (kIsWeb ? maxWebAcceptableAccuracyMeters : maxAcceptableAccuracyMeters);
    if (accuracy <= 0 || accuracy > effectiveMax) {
      return GpsValidationResult.rejected('Accuracy > ${effectiveMax.toInt()}m or invalid: $accuracy');
    }
    if (speedMetersPerSec != null && speedMetersPerSec > maxSpeedMetersPerSec) {
      return GpsValidationResult.rejected('Unrealistic speed burst: $speedMetersPerSec m/s');
    }

    if (accuracy > cleanAccuracyThresholdMeters) {
      return GpsValidationResult.acceptedNoisy;
    }
    return GpsValidationResult.acceptedClean;
  }

  /// 1-Pole Recursive Low-Pass Filter on Doppler Speed.
  /// Smooths out 1 Hz GPS speed noise: v_smooth = 0.6 * v_raw + 0.4 * v_prev.
  static double filterDopplerSpeed(double rawSpeed, double previousSmoothedSpeed) {
    final safePrev = (previousSmoothedSpeed.isFinite && previousSmoothedSpeed >= 0)
        ? previousSmoothedSpeed
        : 0.0;
    if (!rawSpeed.isFinite || rawSpeed < 0) return 0.0;
    const alpha = 0.6;
    return (alpha * rawSpeed) + ((1.0 - alpha) * safePrev);
  }

  /// Athletic Pace Speed Filter:
  /// Uses an adaptive low-pass filter specifically tuned for human running kinematics.
  /// When transitioning from a standstill or cold start, applies fast attack
  /// so pace becomes responsive immediately without a 15-second lag.
  /// When [dtSeconds] is provided, uses a continuous time-constant alpha
  /// `1.0 - exp(-dtSeconds / tau)` (`tau = 1.5s` stopping, `4.5s` moving) so
  /// variable GPS intervals and iOS `distanceFilter` behave consistently.
  static double smoothAthleticSpeed({
    required double rawSpeed,
    required double previousSmoothedSpeed,
    double defaultAlpha = 0.18,
    double? dtSeconds,
  }) {
    final safePrev = (previousSmoothedSpeed.isFinite && previousSmoothedSpeed >= 0)
        ? previousSmoothedSpeed
        : 0.0;
    if (!rawSpeed.isFinite || rawSpeed < 0) return 0.0;
    if (rawSpeed <= 0.1 && safePrev <= 0.3) return 0.0;

    // Fast-attack: if starting from stationary or coming out of a pause
    if (safePrev <= 0.2 && rawSpeed > 0.6) {
      return rawSpeed;
    }

    // Time-constant continuous EMA when true inter-fix dtSeconds is supplied
    if (dtSeconds != null && dtSeconds.isFinite && dtSeconds > 0) {
      final tau = rawSpeed < 0.3 ? 1.5 : 4.5;
      final alpha = (1.0 - math.exp(-dtSeconds / tau)).clamp(0.0, 1.0);
      return (alpha * rawSpeed) + ((1.0 - alpha) * safePrev);
    }

    final alpha = defaultAlpha.isFinite ? defaultAlpha.clamp(0.0, 1.0) : 0.18;

    // Gentle decay when slowing down significantly or stopping (legacy 1 Hz path)
    if (rawSpeed < 0.3 && safePrev > 0.5) {
      return safePrev * 0.75;
    }

    return (alpha * rawSpeed) + ((1.0 - alpha) * safePrev);
  }

  /// Converts a physical speed in meters/second to pace in seconds/km.
  /// Returns 0.0 (unpaced / '--:--') when speed is below 0.5 m/s (~1.8 km/h).
  /// Clamps athletic pace to realistic human bounds [120.0, 1500.0] (2:00/km to 25:00/km).
  static double speedToPace(double speedMps) {
    if (speedMps < 0.5 || speedMps.isNaN || speedMps.isInfinite) {
      return 0.0;
    }
    final pace = 1000.0 / speedMps;
    return pace.clamp(120.0, 1500.0);
  }

  /// Pace Display Damping / Slew-Rate Limiter:
  /// Prevents instantaneous pace numbers on the HUD from aggressively jumping back and forth
  /// (e.g. 8:00 -> 12:00 -> 6:00 within seconds).
  /// Enforces a maximum step rate per second (default 4.0 s/s) scaled by [dtSeconds].
  /// Returns `0.0` immediately when stopped/unpaced (`!targetPace.isFinite || targetPace <= 0`)
  /// so the HUD displays `--:--` rather than counting pace downward toward `0:08/km`.
  static double dampPaceChange({
    required double targetPace,
    required double currentDisplayedPace,
    double maxStepPerSecond = 4.0,
    double dtSeconds = 1.0,
  }) {
    if (!targetPace.isFinite || targetPace <= 0) {
      return 0.0;
    }
    if (!currentDisplayedPace.isFinite || currentDisplayedPace <= 0) {
      // Immediate acquisition upon starting to run
      return targetPace;
    }
    final safeDt = dtSeconds.isFinite ? dtSeconds.clamp(0.1, 10.0) : 1.0;
    final safeRate = (maxStepPerSecond.isFinite && maxStepPerSecond > 0)
        ? maxStepPerSecond
        : 4.0;
    final maxStep = safeRate * safeDt;
    final diff = targetPace - currentDisplayedPace;
    if (diff > maxStep) {
      return currentDisplayedPace + maxStep;
    } else if (diff < -maxStep) {
      return currentDisplayedPace - maxStep;
    }
    return targetPace;
  }

  /// Calculates Alberto Minetti Grade Adjusted Pace (GAP).
  /// Cr(i) = 155.4*i^5 - 30.4*i^4 - 43.3*i^3 + 46.3*i^2 + 19.5*i + 3.6 J/(kg*m).
  /// Normalised to flat ground Cr_flat = 3.6 J/(kg*m).
  /// Output is clamped to human physiological pace bounds `[120.0, 1500.0]` s/km.
  static double calculateMinettiGap({
    required double actualPaceSecondsPerKm,
    required double gradientFraction, // e.g. +0.08 for 8%
  }) {
    if (!actualPaceSecondsPerKm.isFinite || actualPaceSecondsPerKm <= 0) {
      return 0.0;
    }
    if (!gradientFraction.isFinite) {
      return actualPaceSecondsPerKm.clamp(120.0, 1500.0);
    }

    // Clamp gradient to Minetti physiological domain [-0.45, +0.45]
    final i = gradientFraction.clamp(-0.45, 0.45);

    // Minetti polynomial
    final i2 = i * i;
    final i3 = i2 * i;
    final i4 = i3 * i;
    final i5 = i4 * i;

    final cr = (155.4 * i5) - (30.4 * i4) - (43.3 * i3) + (46.3 * i2) + (19.5 * i) + 3.6;
    const crFlat = 3.6;

    final costRatio = cr / crFlat;
    if (!costRatio.isFinite || costRatio <= 0.1) {
      return actualPaceSecondsPerKm.clamp(120.0, 1500.0);
    }

    return (actualPaceSecondsPerKm / costRatio).clamp(120.0, 1500.0);
  }

  /// Smooth Dual-Speed ACSM Metabolic Energy Model.
  /// Computes estimated Kcal burned in a 1-second interval.
  /// Smoothly blends walking and running VO2 equations across 5.5–8.0 km/h
  /// to eliminate the discontinuous jump at 8.0 km/h, and clamps uphill grade to [0.0, 0.45].
  static double calculateAcsmKcalBurnPerSecond({
    required double speedMps,
    required double gradientFraction,
    double runnerWeightKg = 70.0,
  }) {
    if (!speedMps.isFinite ||
        !gradientFraction.isFinite ||
        !runnerWeightKg.isFinite ||
        speedMps <= 0.2 ||
        runnerWeightKg <= 0) {
      return 0.0; // Stationary energy handled by BMR if desired
    }

    final speedMPerMin = speedMps * 60.0;
    final speedKmH = speedMps * 3.6;
    final uphillGrade = gradientFraction.clamp(0.0, 0.45);

    // ACSM Walking Equation: VO2 = (0.1 * S) + (1.8 * S * G) + 3.5
    final walkVo2 = (0.1 * speedMPerMin) + (1.8 * speedMPerMin * uphillGrade) + 3.5;
    // ACSM Running Equation: VO2 = (0.2 * S) + (0.9 * S * G) + 3.5
    final runVo2 = (0.2 * speedMPerMin) + (0.9 * speedMPerMin * uphillGrade) + 3.5;

    // Linear blend across 5.5–8.0 km/h for a continuous transition
    final runBlend = ((speedKmH - 5.5) / 2.5).clamp(0.0, 1.0);
    final vo2MlPerKgMin = (walkVo2 * (1.0 - runBlend)) + (runVo2 * runBlend);

    // Kcal per minute = (VO2 * Weight / 1000) * 4.86
    final kcalPerMinute = (vo2MlPerKgMin * runnerWeightKg / 1000.0) * 4.86;
    return kcalPerMinute / 60.0; // Scaled to 1 second
  }

  /// 5-Point Median Filter for Continuous Altitude Smoothing.
  /// Filters out non-finite values (`NaN`, `Infinity`) before sorting.
  static double medianFilter(List<double> recentAltitudes) {
    final sorted = recentAltitudes.where((v) => v.isFinite).toList();
    if (sorted.isEmpty) return 0.0;
    sorted.sort();
    final middle = sorted.length ~/ 2;
    if (sorted.length % 2 == 1) {
      return sorted[middle];
    } else {
      return (sorted[middle - 1] + sorted[middle]) / 2.0;
    }
  }

  /// Anchor-point elevation gain/loss with hysteresis threshold (e.g. 2.0m).
  /// Prevents GPS vertical multipath noise from artificially inflating total climbing numbers.
  static (double gain, double loss, double newAnchor) calculateAnchorElevationGain({
    required double anchorAltitude,
    required double currentAltitude,
    double hysteresisThresholdMeters = elevationAnchorHysteresisMeters,
  }) {
    final delta = currentAltitude - anchorAltitude;
    if (delta >= hysteresisThresholdMeters) {
      return (delta, 0.0, currentAltitude);
    } else if (delta <= -hysteresisThresholdMeters) {
      return (0.0, -delta, currentAltitude);
    }
    return (0.0, 0.0, anchorAltitude);
  }

  /// Calculates Great-Circle Haversine distance in meters.
  /// Delegates directly to [GeoMath.haversineDistance].
  static double haversineDistance(double lat1, double lon1, double lat2, double lon2) {
    return GeoMath.haversineDistance(
      lat1: lat1,
      lng1: lon1,
      lat2: lat2,
      lng2: lon2,
    );
  }

  /// Iterative Ramer-Douglas-Peucker (RDP) Polyline Decimation.
  /// Uses latitude-corrected point-to-segment distance and an iterative index stack
  /// (never infinite-line distance or recursive `sublist()`), preserving out-and-back
  /// and closed-loop routes cleanly.
  static List<BreadcrumbPoint> decimatePolyline(
    List<BreadcrumbPoint> points, {
    double epsilonMeters = 2.0,
  }) {
    if (points.length <= 2) return List.of(points);

    final threshold = (epsilonMeters.isFinite && epsilonMeters >= 0.0)
        ? epsilonMeters
        : 2.0;

    final n = points.length;
    final keep = List<bool>.filled(n, false);
    keep[0] = true;
    keep[n - 1] = true;

    final stack = <(int, int)>[(0, n - 1)];

    while (stack.isNotEmpty) {
      final (startIdx, endIdx) = stack.removeLast();
      if (endIdx - startIdx <= 1) continue;

      double maxDistance = -1.0;
      int maxIndex = startIdx;
      final lineStart = points[startIdx];
      final lineEnd = points[endIdx];

      for (int i = startIdx + 1; i < endIdx; i++) {
        final d = GeoMath.pointToSegmentDistanceMeters(
          pointLat: points[i].latitude,
          pointLng: points[i].longitude,
          segStartLat: lineStart.latitude,
          segStartLng: lineStart.longitude,
          segEndLat: lineEnd.latitude,
          segEndLng: lineEnd.longitude,
        );
        if (d > maxDistance) {
          maxDistance = d;
          maxIndex = i;
        }
      }

      if (maxDistance > threshold) {
        keep[maxIndex] = true;
        stack.add((startIdx, maxIndex));
        stack.add((maxIndex, endIdx));
      }
    }

    final result = <BreadcrumbPoint>[];
    for (int i = 0; i < n; i++) {
      if (keep[i]) result.add(points[i]);
    }
    return result;
  }

  /// Calculates the fastest completed 1,000m segment from a list of breadcrumbs.
  ///
  /// Filters out rejected and invalid fixes, excludes pause/teleport gaps (>300m
  /// or non-positive time delta), interpolates exact 1,000.0m crossing timestamps
  /// in milliseconds, and returns a **1-indexed** `peakKmIndex` (`1` for KM 1,
  /// `2` for KM 2, etc.).
  static ({int peakKmIndex, double paceSecondsPerKm})? findPeakKm(
    List<BreadcrumbPoint> breadcrumbs,
  ) {
    final valid = breadcrumbs
        .where((p) =>
            !p.isRejected &&
            GeoMath.isValidCoordinate(p.latitude, p.longitude))
        .toList();
    if (valid.length < 2) return null;

    double bestPace = double.infinity;
    int bestKmIndex = 0;
    double accumulatedDistance = 0.0;
    int kmIndex = 0;
    double kmStartMs = valid.first.timestamp.millisecondsSinceEpoch.toDouble();

    for (int i = 1; i < valid.length; i++) {
      final prev = valid[i - 1];
      final curr = valid[i];

      final dtMs = curr.timestamp.difference(prev.timestamp).inMilliseconds;
      if (dtMs <= 0) {
        continue;
      }

      final delta = haversineDistance(
        prev.latitude,
        prev.longitude,
        curr.latitude,
        curr.longitude,
      );

      // Exclude jump/pause gaps (>300m) without charging gap duration to the active km
      if (!delta.isFinite || delta > 300.0) {
        kmStartMs += dtMs;
        continue;
      }

      double remainingDist = delta;
      double segStartMs = prev.timestamp.millisecondsSinceEpoch.toDouble();
      double segDtMs = dtMs.toDouble();

      while (accumulatedDistance + remainingDist >= 1000.0 && remainingDist > 0) {
        final neededDist = 1000.0 - accumulatedDistance;
        final fraction = (neededDist / remainingDist).clamp(0.0, 1.0);
        final crossingMs = segStartMs + (segDtMs * fraction);

        kmIndex++; // 1-indexed: 1 for KM 1, 2 for KM 2, ...
        final kmDurationSeconds = (crossingMs - kmStartMs) / 1000.0;
        if (kmDurationSeconds.isFinite && kmDurationSeconds > 0) {
          if (kmDurationSeconds < bestPace) {
            bestPace = kmDurationSeconds;
            bestKmIndex = kmIndex;
          }
        }

        kmStartMs = crossingMs;
        segStartMs = crossingMs;
        segDtMs -= segDtMs * fraction;
        remainingDist -= neededDist;
        accumulatedDistance = 0.0;
      }

      accumulatedDistance += remainingDist;
    }

    if (bestPace == double.infinity || bestKmIndex <= 0) return null;
    return (peakKmIndex: bestKmIndex, paceSecondsPerKm: bestPace);
  }
}
