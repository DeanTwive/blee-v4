import '../../../core/utils/geo_math.dart';
import '../domain/run_summary_entity.dart';

/// Exports Blee runs to standards-compliant GPX 1.1 XML compatible with
/// Strava, Garmin Connect, Apple Health, and standard geospatial tools.
abstract final class GpxExporter {
  static const double _maxSegmentGapMeters = 300.0;

  /// Serializes [run] into a valid GPX 1.1 XML document string.
  ///
  /// - Uses UTC ISO-8601 timestamps for `<metadata><time>` and every `<trkpt><time>`.
  /// - XML-escapes the track `<name>` and emits `<type>running</type>`.
  /// - Emits only finite, valid, non-rejected breadcrumbs.
  /// - Splits `<trkseg>` boundaries across spatial jumps (`>300m`), crash-recovery
  ///   epoch transitions, and explicit pause/gap events in [runEvents].
  static String toGpxXml(
    RunSummaryEntity run, {
    List<Map<String, dynamic>>? runEvents,
  }) {
    final validPoints = run.breadcrumbs
        .where((p) =>
            !p.isRejected &&
            GeoMath.isValidCoordinate(p.latitude, p.longitude))
        .toList();

    final segments = _splitTrackSegments(validPoints, runEvents);

    final buffer = StringBuffer()
      ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
      ..writeln(
        '<gpx version="1.1" creator="Blee" '
        'xmlns="http://www.topografix.com/GPX/1/1" '
        'xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" '
        'xsi:schemaLocation="http://www.topografix.com/GPX/1/1 '
        'http://www.topografix.com/GPX/1/1/gpx.xsd">',
      )
      ..writeln('  <metadata>')
      ..writeln('    <time>${run.startedAt.toUtc().toIso8601String()}</time>')
      ..writeln('  </metadata>')
      ..writeln('  <trk>')
      ..writeln('    <name>${_escapeXml(run.displayTitle)}</name>')
      ..writeln('    <type>running</type>');

    for (final segment in segments) {
      if (segment.isEmpty) continue;
      buffer.writeln('    <trkseg>');
      for (final pt in segment) {
        final latStr = pt.latitude.toStringAsFixed(6);
        final lonStr = pt.longitude.toStringAsFixed(6);
        final timeStr = pt.timestamp.toUtc().toIso8601String();
        final alt = pt.altitude;
        if (alt != null && alt.isFinite) {
          buffer.writeln(
            '      <trkpt lat="$latStr" lon="$lonStr">'
            '<ele>${alt.toStringAsFixed(2)}</ele>'
            '<time>$timeStr</time>'
            '</trkpt>',
          );
        } else {
          buffer.writeln(
            '      <trkpt lat="$latStr" lon="$lonStr">'
            '<time>$timeStr</time>'
            '</trkpt>',
          );
        }
      }
      buffer.writeln('    </trkseg>');
    }

    buffer
      ..writeln('  </trk>')
      ..writeln('</gpx>');

    return buffer.toString();
  }

  static List<List<BreadcrumbPoint>> _splitTrackSegments(
    List<BreadcrumbPoint> points,
    List<Map<String, dynamic>>? runEvents,
  ) {
    if (points.isEmpty) return const [];

    final pauseBoundaries = _extractPauseBoundaries(runEvents);
    int pauseCursor = 0;

    final segments = <List<BreadcrumbPoint>>[];
    var currentSegment = <BreadcrumbPoint>[points.first];

    for (int i = 1; i < points.length; i++) {
      final prev = points[i - 1];
      final curr = points[i];

      final dist = GeoMath.haversineDistance(
        lat1: prev.latitude,
        lng1: prev.longitude,
        lat2: curr.latitude,
        lng2: curr.longitude,
      );
      final isSpatialJump = dist > _maxSegmentGapMeters;
      final isEpochTransition =
          prev.epochId != 0 && curr.epochId != 0 && curr.epochId != prev.epochId;

      bool crossedPauseEvent = false;
      final prevMs = prev.timestamp.millisecondsSinceEpoch;
      final currMs = curr.timestamp.millisecondsSinceEpoch;

      if (pauseBoundaries.isNotEmpty && prevMs < currMs) {
        while (pauseCursor < pauseBoundaries.length &&
            pauseBoundaries[pauseCursor].timestampMs < prevMs) {
          pauseCursor++;
        }

        while (pauseCursor < pauseBoundaries.length) {
          final boundary = pauseBoundaries[pauseCursor];
          final ts = boundary.timestampMs;
          final fallsInGap = boundary.inclusiveEnd
              ? (ts > prevMs && ts <= currMs) || (ts == prevMs && ts < currMs)
              : (ts >= prevMs && ts < currMs);
          if (fallsInGap) {
            crossedPauseEvent = true;
            pauseCursor++;
          } else {
            break;
          }
        }
      }

      if (isSpatialJump || isEpochTransition || crossedPauseEvent) {
        segments.add(currentSegment);
        currentSegment = <BreadcrumbPoint>[curr];
      } else {
        currentSegment.add(curr);
      }
    }

    segments.add(currentSegment);
    return segments;
  }

  static List<({int timestampMs, bool inclusiveEnd})> _extractPauseBoundaries(
    List<Map<String, dynamic>>? runEvents,
  ) {
    if (runEvents == null || runEvents.isEmpty) return const [];

    final boundaries = <({int timestampMs, bool inclusiveEnd})>[];
    for (final event in runEvents) {
      final rawType =
          (event['event_type'] ?? event['eventType'])?.toString().toLowerCase().trim() ?? '';
      final isGapEvent = rawType == 'paused_gap';
      final isPauseEvent = isGapEvent ||
          rawType == 'paused' ||
          rawType == 'manual_pause' ||
          rawType == 'auto_pause';
      if (!isPauseEvent) continue;

      final tsMs = _parseTimestampMs(event['timestamp']);
      if (tsMs != null) {
        boundaries.add((timestampMs: tsMs, inclusiveEnd: isGapEvent));
      }
    }

    boundaries.sort((a, b) => a.timestampMs.compareTo(b.timestampMs));
    return boundaries;
  }

  static int? _parseTimestampMs(dynamic rawTs) {
    if (rawTs is int) return rawTs;
    if (rawTs is num) return rawTs.toInt();
    if (rawTs is DateTime) return rawTs.millisecondsSinceEpoch;
    if (rawTs is String) return DateTime.tryParse(rawTs)?.millisecondsSinceEpoch;
    return null;
  }

  static String _escapeXml(String input) {
    // Strip illegal XML 1.0 control characters before entity escaping
    final sanitized = input.replaceAll(RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F]'), '');
    return sanitized
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;');
  }
}
