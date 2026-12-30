import '../utils/geo_math.dart';
import '../../features/tracking/domain/run_summary_entity.dart';

/// Privacy-zone route masking and polyline jump segmentation utilities.
///
/// Ensures runners' start/finish locations (e.g., home or workplace doorstep)
/// are trimmed before routes are displayed on public feed cards or shareable receipts,
/// and provides canonical >300m jump segmentation shared by map and silhouette renderers.
abstract final class PrivacyZoneService {
  static const double defaultTrimMeters = 200.0;
  static const double minRemainingRouteMeters = 100.0;
  static const double defaultMaxGapMeters = 300.0;

  /// Masks start and finish zones of a route by trimming [trimMeters] along the
  /// cumulative path from both ends.
  ///
  /// - Filters out rejected points and non-finite/invalid coordinates.
  /// - If [trimMeters] `<= 0`, returns the filtered valid points unchanged.
  /// - Drops points within [trimMeters] of the start AND within [trimMeters] of the end.
  /// - If fewer than 2 points remain or the remaining route length is `< 100.0m`,
  ///   returns `const []` so callers render a clean emblem instead of exposing a doorstep.
  static List<BreadcrumbPoint> maskRoute(
    List<BreadcrumbPoint> breadcrumbs, {
    double trimMeters = defaultTrimMeters,
  }) {
    final valid = breadcrumbs
        .where((p) =>
            !p.isRejected &&
            GeoMath.isValidCoordinate(p.latitude, p.longitude))
        .toList();

    final effectiveTrim = trimMeters.isFinite ? trimMeters : defaultTrimMeters;
    if (effectiveTrim <= 0.0) {
      return valid;
    }

    if (valid.length < 2) {
      return const [];
    }

    final n = valid.length;
    final distFromStart = List<double>.filled(n, 0.0);
    for (int i = 1; i < n; i++) {
      distFromStart[i] = distFromStart[i - 1] +
          GeoMath.haversineDistance(
            lat1: valid[i - 1].latitude,
            lng1: valid[i - 1].longitude,
            lat2: valid[i].latitude,
            lng2: valid[i].longitude,
          );
    }

    final distFromEnd = List<double>.filled(n, 0.0);
    for (int i = n - 2; i >= 0; i--) {
      distFromEnd[i] = distFromEnd[i + 1] +
          GeoMath.haversineDistance(
            lat1: valid[i].latitude,
            lng1: valid[i].longitude,
            lat2: valid[i + 1].latitude,
            lng2: valid[i + 1].longitude,
          );
    }

    final masked = <BreadcrumbPoint>[];
    for (int i = 0; i < n; i++) {
      if (distFromStart[i] >= effectiveTrim && distFromEnd[i] >= effectiveTrim) {
        masked.add(valid[i]);
      }
    }

    if (masked.length < 2) {
      return const [];
    }

    double remainingLength = 0.0;
    for (int i = 1; i < masked.length; i++) {
      remainingLength += GeoMath.haversineDistance(
        lat1: masked[i - 1].latitude,
        lng1: masked[i - 1].longitude,
        lat2: masked[i].latitude,
        lng2: masked[i].longitude,
      );
    }

    if (remainingLength < minRemainingRouteMeters) {
      return const [];
    }

    return masked;
  }

  /// Splits a sequence of GPS breadcrumbs into contiguous polyline segments
  /// whenever consecutive points are separated by more than [maxGapMeters] (default 300m).
  ///
  /// Shared by both `StravaRunMap` and `RouteSilhouettePainter` so pause/teleport jumps
  /// never draw artificial straight lines across buildings or bodies of water.
  static List<List<BreadcrumbPoint>> segmentByGaps(
    List<BreadcrumbPoint> points, {
    double maxGapMeters = defaultMaxGapMeters,
  }) {
    final valid = points
        .where((p) =>
            !p.isRejected &&
            GeoMath.isValidCoordinate(p.latitude, p.longitude))
        .toList();

    if (valid.isEmpty) {
      return const [];
    }

    final threshold = (maxGapMeters.isFinite && maxGapMeters > 0.0)
        ? maxGapMeters
        : defaultMaxGapMeters;

    final segments = <List<BreadcrumbPoint>>[];
    var currentSegment = <BreadcrumbPoint>[valid.first];

    for (int i = 1; i < valid.length; i++) {
      final prev = valid[i - 1];
      final curr = valid[i];
      final dist = GeoMath.haversineDistance(
        lat1: prev.latitude,
        lng1: prev.longitude,
        lat2: curr.latitude,
        lng2: curr.longitude,
      );

      if (dist > threshold) {
        segments.add(currentSegment);
        currentSegment = <BreadcrumbPoint>[curr];
      } else {
        currentSegment.add(curr);
      }
    }

    segments.add(currentSegment);
    return segments;
  }
}
