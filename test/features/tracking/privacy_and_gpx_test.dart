import 'package:flutter_test/flutter_test.dart';
import 'package:blee/core/services/privacy_zone_service.dart';
import 'package:blee/features/tracking/data/gpx_exporter.dart';
import 'package:blee/features/tracking/domain/run_summary_entity.dart';

void main() {
  group('PrivacyZoneService Tests', () {
    List<BreadcrumbPoint> buildStraightRoute({required int steps, required double stepDeg}) {
      final start = DateTime.utc(2026, 10, 1, 6, 0, 0);
      return List.generate(
        steps,
        (i) => BreadcrumbPoint(
          runId: 'priv_1',
          latitude: 14.5500 + (i * stepDeg),
          longitude: 121.0500,
          altitude: 25.0 + i * 0.2,
          accuracy: 5.0,
          timestamp: start.add(Duration(seconds: i * 5)),
        ),
      );
    }

    test('maskRoute trims first and last 200m by cumulative distance', () {
      // ~111m per 0.001 deg => 20 steps of 0.0005 deg (~55.6m/step) ~= 1056m total
      final route = buildStraightRoute(steps: 20, stepDeg: 0.0005);
      final masked = PrivacyZoneService.maskRoute(route, trimMeters: 200.0);

      expect(masked.length, lessThan(route.length));
      expect(masked.length, greaterThanOrEqualTo(6));
      expect(masked.first.latitude, greaterThan(route.first.latitude));
      expect(masked.last.latitude, lessThan(route.last.latitude));
    });

    test('maskRoute returns empty list when entire short run falls inside privacy zone', () {
      // ~150m total run with 200m start/end trim -> must hide route completely
      final shortRoute = buildStraightRoute(steps: 10, stepDeg: 0.00015);
      final masked = PrivacyZoneService.maskRoute(shortRoute, trimMeters: 200.0);
      expect(masked, isEmpty);
    });

    test('maskRoute preserves full valid route when trimMeters is 0', () {
      final route = buildStraightRoute(steps: 10, stepDeg: 0.0005);
      final unmasked = PrivacyZoneService.maskRoute(route, trimMeters: 0.0);
      expect(unmasked.length, equals(10));
    });

    test('segmentByGaps splits route on >300m GPS jumps', () {
      final start = DateTime.utc(2026, 10, 1, 6, 0, 0);
      final points = [
        BreadcrumbPoint(runId: 'g1', latitude: 14.5500, longitude: 121.0500, accuracy: 5, timestamp: start),
        BreadcrumbPoint(runId: 'g1', latitude: 14.5505, longitude: 121.0500, accuracy: 5, timestamp: start.add(const Duration(seconds: 5))),
        // >500m jump
        BreadcrumbPoint(runId: 'g1', latitude: 14.5560, longitude: 121.0500, accuracy: 5, timestamp: start.add(const Duration(seconds: 10))),
        BreadcrumbPoint(runId: 'g1', latitude: 14.5565, longitude: 121.0500, accuracy: 5, timestamp: start.add(const Duration(seconds: 15))),
      ];

      final segments = PrivacyZoneService.segmentByGaps(points, maxGapMeters: 300.0);
      expect(segments.length, equals(2));
      expect(segments[0].length, equals(2));
      expect(segments[1].length, equals(2));
    });
  });

  group('GpxExporter Tests', () {
    test('toGpxXml emits valid GPX 1.1 with XML-escaped title, UTC timestamps, and pause trkseg split', () {
      final start = DateTime.utc(2026, 10, 1, 6, 0, 0);
      final run = RunSummaryEntity(
        runId: 'gpx_run_1',
        title: 'Hills & Coffee <Morning>',
        startedAt: start,
        endedAt: start.add(const Duration(minutes: 10)),
        distanceMeters: 1500,
        durationSeconds: 600,
        movingSeconds: 540,
        avgPaceSecondsPerKm: 360,
        breadcrumbs: [
          BreadcrumbPoint(runId: 'gpx_run_1', latitude: 14.5500, longitude: 121.0500, altitude: 20.5, accuracy: 5, timestamp: start),
          BreadcrumbPoint(runId: 'gpx_run_1', latitude: 14.5505, longitude: 121.0500, altitude: 21.0, accuracy: 5, timestamp: start.add(const Duration(seconds: 30))),
          // Rejected point must be omitted
          BreadcrumbPoint(runId: 'gpx_run_1', latitude: 14.5506, longitude: 121.0500, accuracy: 80, isRejected: true, timestamp: start.add(const Duration(seconds: 35))),
          // Second segment after pause
          BreadcrumbPoint(runId: 'gpx_run_1', latitude: 14.5510, longitude: 121.0500, altitude: 22.0, accuracy: 5, timestamp: start.add(const Duration(minutes: 5))),
        ],
      );

      final xml = GpxExporter.toGpxXml(
        run,
        runEvents: [
          {
            'event_type': 'paused',
            'timestamp': start.add(const Duration(minutes: 2)).millisecondsSinceEpoch,
          },
        ],
      );

      expect(xml, contains('<?xml version="1.0" encoding="UTF-8"?>'));
      expect(xml, contains('<gpx version="1.1" creator="Blee"'));
      expect(xml, contains('Hills &amp; Coffee &lt;Morning&gt;'));
      expect(xml, contains('<type>running</type>'));
      expect(xml, contains('<ele>20.50</ele>'));
      expect(xml, contains('2026-10-01T06:00:00'));
      // Rejected point at 14.5506 should not be exported
      expect(xml, isNot(contains('14.5506')));
      // Pause event splits into 2 <trkseg> blocks
      expect('<trkseg>'.allMatches(xml).length, equals(2));
    });
  });
}
