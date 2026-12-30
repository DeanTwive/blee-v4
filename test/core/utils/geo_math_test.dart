import 'package:flutter_test/flutter_test.dart';
import 'package:blee/core/utils/geo_math.dart';

void main() {
  group('GeoMath Core & Edge-Case Tests', () {
    test('formatPace rounds total seconds first so 299.6 formats as 5:00 (never 4:60)', () {
      expect(GeoMath.formatPace(299.6), equals('5:00'));
      expect(GeoMath.formatPace(59.9), equals('1:00'));
      expect(GeoMath.formatPace(359.6), equals('6:00'));
      expect(GeoMath.formatPace(300.0), equals('5:00'));
    });

    test('formatPace handles zero, sub-second, negative, NaN, Infinity, and >= 1800 safely', () {
      expect(GeoMath.formatPace(0.0), equals('--:--'));
      expect(GeoMath.formatPace(0.4), equals('--:--'));
      expect(GeoMath.formatPace(-10.0), equals('--:--'));
      expect(GeoMath.formatPace(double.nan), equals('--:--'));
      expect(GeoMath.formatPace(double.infinity), equals('--:--'));
      expect(GeoMath.formatPace(1800.0), equals('--:--'));
    });

    test('formatDuration clamps negative durations to 00:00 and formats hours correctly', () {
      expect(GeoMath.formatDuration(-5), equals('00:00'));
      expect(GeoMath.formatDuration(0), equals('00:00'));
      expect(GeoMath.formatDuration(59), equals('00:59'));
      expect(GeoMath.formatDuration(60), equals('01:00'));
      expect(GeoMath.formatDuration(3661), equals('01:01:01'));
    });

    test('haversineDistance handles antipodal points without NaN and rejects non-finite inputs', () {
      final antipodal = GeoMath.haversineDistance(
        lat1: 0.0,
        lng1: 0.0,
        lat2: 0.0,
        lng2: 180.0,
      );
      expect(antipodal.isFinite, isTrue);
      expect(antipodal, greaterThan(20000000.0));

      expect(
        GeoMath.haversineDistance(lat1: double.nan, lng1: 0.0, lat2: 1.0, lng2: 1.0),
        equals(0.0),
      );
      expect(
        GeoMath.haversineDistance(lat1: 14.55, lng1: 121.05, lat2: 14.55, lng2: 121.05),
        equals(0.0),
      );
    });

    test('resolveApproximateLocation returns Outdoor Run for unknown coords and NaN (no raw lat/lng leak)', () {
      expect(GeoMath.resolveApproximateLocation(double.nan, double.nan), equals('Outdoor Run'));
      final unknown = GeoMath.resolveApproximateLocation(-33.8688, 151.2093);
      expect(unknown, equals('Outdoor Run'));
      expect(unknown, isNot(contains('°')));
    });

    test('simplifyPolyline preserves out-and-back and closed-loop routes (point-to-segment distance)', () {
      final outAndBack = <({double lat, double lng})>[
        for (int i = 0; i <= 20; i++)
          (lat: 14.550 + (i * 0.00045), lng: 121.050),
        for (int i = 19; i >= 0; i--)
          (lat: 14.550 + (i * 0.00045), lng: 121.050),
      ];

      final simplified = GeoMath.simplifyPolyline(outAndBack, epsilonMeters: 2.0);
      // Turnaround vertex must be preserved (never collapsed to [first, last]!)
      expect(simplified.length, greaterThanOrEqualTo(3));
      final maxLat = simplified.map((p) => p.lat).reduce((a, b) => a > b ? a : b);
      expect(maxLat, closeTo(14.559, 0.0005));
    });
  });
}
