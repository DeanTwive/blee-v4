import 'dart:math' as math;

/// Geo math utilities for Blee GPS engine.
/// All computations use double-precision floating-point arithmetic.
abstract final class GeoMath {
  static const double _earthRadiusMeters = 6371000.0;

  /// Calculates the Haversine distance (in meters) between two lat/lng points.
  /// Used to accumulate distance during a run.
  static double haversineDistance({
    required double lat1,
    required double lng1,
    required double lat2,
    required double lng2,
  }) {
    if (!lat1.isFinite || !lng1.isFinite || !lat2.isFinite || !lng2.isFinite) {
      return 0.0;
    }
    if (lat1 == lat2 && lng1 == lng2) {
      return 0.0;
    }
    final dLat = _toRad(lat2 - lat1);
    final dLng = _toRad(lng2 - lng1);
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(_toRad(lat1)) *
            math.cos(_toRad(lat2)) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    final clampedA = a.clamp(0.0, 1.0);
    final c = 2 * math.atan2(math.sqrt(clampedA), math.sqrt(1 - clampedA));
    return _earthRadiusMeters * c;
  }

  /// Converts a duration in seconds to a formatted pace string "M:SS".
  /// Returns "--:--" for zero, non-finite, or out-of-range inputs (>= 30:00/km).
  /// Rounds total seconds before splitting minutes and seconds to prevent "4:60".
  static String formatPace(double paceSecondsPerKm) {
    if (!paceSecondsPerKm.isFinite ||
        paceSecondsPerKm <= 0 ||
        paceSecondsPerKm >= 1800) {
      return '--:--';
    }
    final totalSec = paceSecondsPerKm.round();
    if (totalSec <= 0 || totalSec >= 1800) {
      return '--:--';
    }
    final minutes = totalSec ~/ 60;
    final seconds = totalSec % 60;
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }

  /// Formats elapsed seconds into "MM:SS" or "HH:MM:SS" display string.
  static String formatDuration(int totalSeconds) {
    if (totalSeconds <= 0) return '00:00';
    final h = totalSeconds ~/ 3600;
    final m = (totalSeconds % 3600) ~/ 60;
    final s = totalSeconds % 60;
    if (h > 0) {
      return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  /// Resolves an approximate human-readable region description from GPS coordinates.
  /// Never exposes raw latitude/longitude on public receipts; falls back to 'Outdoor Run'.
  static String resolveApproximateLocation(double lat, double lng) {
    if (!lat.isFinite || !lng.isFinite) {
      return 'Outdoor Run';
    }

    // Taiwan (21.5°N - 25.5°N, 119.5°E - 122.5°E)
    if (lat >= 21.5 && lat <= 25.5 && lng >= 119.5 && lng <= 122.5) {
      if (lat >= 25.04 && lat <= 25.12 && lng >= 121.32 && lng <= 121.42) {
        return 'Linkou, New Taipei City';
      }
      if (lat >= 24.95 && lat <= 25.22 && lng >= 121.43 && lng <= 121.68) {
        return 'Taipei City, Taiwan';
      }
      if (lat >= 24.88 && lat <= 25.12 && lng >= 121.18 && lng <= 121.42) {
        return 'Taoyuan City, Taiwan';
      }
      if (lat >= 24.85 && lat <= 25.35 && lng >= 121.25 && lng <= 121.85) {
        return 'New Taipei City, Taiwan';
      }
      if (lat >= 24.68 && lat < 24.95 && lng >= 120.90 && lng <= 121.25) {
        return 'Hsinchu, Taiwan';
      }
      if (lat >= 24.05 && lat < 24.40 && lng >= 120.50 && lng <= 121.00) {
        return 'Taichung, Taiwan';
      }
      if (lat >= 22.90 && lat < 23.40 && lng >= 120.10 && lng <= 120.50) {
        return 'Tainan, Taiwan';
      }
      if (lat >= 22.45 && lat < 22.90 && lng >= 120.20 && lng <= 120.60) {
        return 'Kaohsiung, Taiwan';
      }
      return 'Taiwan';
    }

    // Philippines (4.5°N - 21.0°N, 116.5°E - 126.5°E)
    if (lat >= 4.5 && lat <= 21.0 && lng >= 116.5 && lng <= 126.5) {
      if (lat >= 14.53 && lat <= 14.565 && lng >= 121.04 && lng <= 121.065) {
        return 'Bonifacio Global City, Taguig';
      }
      if (lat >= 14.54 && lat <= 14.57 && lng >= 121.00 && lng <= 121.04) {
        return 'Makati, Metro Manila';
      }
      if (lat >= 14.40 && lat <= 14.75 && lng >= 120.90 && lng <= 121.15) {
        return 'Metro Manila, Philippines';
      }
      return 'Philippines';
    }

    // United States / California / Silicon Valley (Chrome Sensors & Global)
    if (lat >= 37.0 && lat <= 38.2 && lng >= -123.0 && lng <= -121.5) {
      if (lat >= 37.35 && lat <= 37.45 && lng >= -122.15 && lng <= -122.02) {
        return 'Mountain View, California';
      }
      if (lat >= 37.70 && lat <= 37.85 && lng >= -122.55 && lng <= -122.35) {
        return 'San Francisco, California';
      }
      if (lat >= 37.30 && lat <= 37.42 && lng >= -122.08 && lng <= -121.98) {
        return 'Cupertino, California';
      }
      return 'Silicon Valley, California';
    }

    // New York City
    if (lat >= 40.55 && lat <= 40.95 && lng >= -74.10 && lng <= -73.70) {
      return 'New York City, New York';
    }

    // London, United Kingdom
    if (lat >= 51.30 && lat <= 51.70 && lng >= -0.50 && lng <= 0.30) {
      return 'London, United Kingdom';
    }

    // Global major running hubs
    if (lat >= 1.2 && lat <= 1.5 && lng >= 103.6 && lng <= 104.1) {
      return 'Singapore';
    }
    if (lat >= 22.15 && lat <= 22.58 && lng >= 113.8 && lng <= 114.4) {
      return 'Hong Kong';
    }
    if (lat >= 35.5 && lat <= 35.8 && lng >= 139.5 && lng <= 139.9) {
      return 'Tokyo, Japan';
    }

    return 'Outdoor Run';
  }

  /// Validates that a coordinate pair is finite, within legal GPS bounds,
  /// and not Null Island (0.0, 0.0).
  static bool isValidCoordinate(double lat, double lng) {
    if (!lat.isFinite || !lng.isFinite) return false;
    if (lat == 0.0 && lng == 0.0) return false;
    return lat >= -90.0 && lat <= 90.0 && lng >= -180.0 && lng <= 180.0;
  }

  /// Computes point-to-segment distance in meters using a local equirectangular
  /// projection centered on the segment midpoint latitude (`cos(midLatRad) * 111320.0`).
  ///
  /// Projection parameter `t` is clamped to `[0.0, 1.0]` so out-and-back and
  /// closed-loop routes measure distance to the finite segment rather than an
  /// infinite line.
  static double pointToSegmentDistanceMeters({
    required double pointLat,
    required double pointLng,
    required double segStartLat,
    required double segStartLng,
    required double segEndLat,
    required double segEndLng,
  }) {
    if (!pointLat.isFinite ||
        !pointLng.isFinite ||
        !segStartLat.isFinite ||
        !segStartLng.isFinite ||
        !segEndLat.isFinite ||
        !segEndLng.isFinite) {
      return 0.0;
    }

    const double metersPerDegLat = 111320.0;
    final double midLatRad = _toRad((segStartLat + segEndLat) * 0.5);
    final double metersPerDegLon = math.cos(midLatRad) * metersPerDegLat;

    // Local Cartesian coordinates relative to segment start
    final double px = (pointLng - segStartLng) * metersPerDegLon;
    final double py = (pointLat - segStartLat) * metersPerDegLat;
    final double bx = (segEndLng - segStartLng) * metersPerDegLon;
    final double by = (segEndLat - segStartLat) * metersPerDegLat;

    final double segLenSq = (bx * bx) + (by * by);
    if (segLenSq <= 0.0) {
      return math.sqrt((px * px) + (py * py));
    }

    final double t = (((px * bx) + (py * by)) / segLenSq).clamp(0.0, 1.0);
    final double dx = px - (t * bx);
    final double dy = py - (t * by);
    return math.sqrt((dx * dx) + (dy * dy));
  }

  /// Canonical iterative Ramer-Douglas-Peucker (RDP) polyline simplification.
  ///
  /// Projects `(lon, lat)` into local equirectangular meters using
  /// `cos(midLatRad) * 111320.0` and `111320.0`, evaluates **point-to-segment**
  /// distance with clamped projection `t in [0.0, 1.0]`, and uses an iterative
  /// index-range stack (no recursive `sublist()` allocations).
  ///
  /// [epsilon] is in degrees (~0.00005 deg ≈ 5.57m) for backward compatibility.
  /// Pass [epsilonMeters] to specify the simplification tolerance directly in meters.
  static List<({double lat, double lng})> simplifyPolyline(
    List<({double lat, double lng})> points, {
    double epsilon = 0.00005,
    double? epsilonMeters,
  }) {
    if (points.length <= 2) return List.of(points);

    final double thresholdMeters = (epsilonMeters != null &&
            epsilonMeters.isFinite &&
            epsilonMeters >= 0.0)
        ? epsilonMeters
        : (epsilon.isFinite && epsilon >= 0.0 ? epsilon * 111320.0 : 5.566);

    final int n = points.length;
    final List<bool> keep = List<bool>.filled(n, false);
    keep[0] = true;
    keep[n - 1] = true;

    final List<(int, int)> stack = <(int, int)>[(0, n - 1)];

    while (stack.isNotEmpty) {
      final (int startIdx, int endIdx) = stack.removeLast();
      if (endIdx - startIdx <= 1) continue;

      double maxDist = -1.0;
      int maxIdx = startIdx;
      final ({double lat, double lng}) startPt = points[startIdx];
      final ({double lat, double lng}) endPt = points[endIdx];

      for (int i = startIdx + 1; i < endIdx; i++) {
        final double d = pointToSegmentDistanceMeters(
          pointLat: points[i].lat,
          pointLng: points[i].lng,
          segStartLat: startPt.lat,
          segStartLng: startPt.lng,
          segEndLat: endPt.lat,
          segEndLng: endPt.lng,
        );
        if (d > maxDist) {
          maxDist = d;
          maxIdx = i;
        }
      }

      if (maxDist > thresholdMeters) {
        keep[maxIdx] = true;
        stack.add((startIdx, maxIdx));
        stack.add((maxIdx, endIdx));
      }
    }

    final List<({double lat, double lng})> simplified = <({double lat, double lng})>[];
    for (int i = 0; i < n; i++) {
      if (keep[i]) simplified.add(points[i]);
    }
    return simplified;
  }

  static double _toRad(double degrees) => degrees * math.pi / 180.0;
}
