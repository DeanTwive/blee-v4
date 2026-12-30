import 'dart:math' as math;
import 'dart:ui';
import 'package:flutter/foundation.dart';
import '../../../core/services/privacy_zone_service.dart';
import '../../tracking/domain/run_summary_entity.dart';

/// Normalized 2D vector coordinates for drawing route silhouettes on canvas.
class NormalizedRoute {
  final List<Offset> points;
  final Rect bounds;
  final double width;
  final double height;

  const NormalizedRoute({
    required this.points,
    required this.bounds,
    required this.width,
    required this.height,
  });

  bool get isEmpty => points.isEmpty;
  bool get hasPath => points.length >= 2;
}

/// Service for generating run receipt vector assets and measuring export performance.
class ReceiptGeneratorService {
  /// Normalizes geographic breadcrumbs into 2D canvas coordinates fitting [width] x [height].
  /// Preserves the real-world aspect ratio of the runner's path, filters rejected/non-finite
  /// coordinates, and masks [privacyTrimMeters] from both route ends using
  /// [PrivacyZoneService.maskRoute] so home/work doorsteps are never exposed on receipts.
  static NormalizedRoute normalizeRoute(
    List<BreadcrumbPoint> breadcrumbs, {
    double width = 300.0,
    double height = 160.0,
    double padding = 20.0,
    double privacyTrimMeters = 200.0,
  }) {
    final routePoints = PrivacyZoneService.maskRoute(
      breadcrumbs,
      trimMeters: privacyTrimMeters,
    );

    if (routePoints.isEmpty) {
      return NormalizedRoute(
        points: const [],
        bounds: Rect.fromLTWH(0, 0, width, height),
        width: width,
        height: height,
      );
    }

    if (routePoints.length == 1) {
      final center = Offset(width / 2, height / 2);
      return NormalizedRoute(
        points: [center],
        bounds: Rect.fromLTWH(0, 0, width, height),
        width: width,
        height: height,
      );
    }

    double minLat = routePoints.first.latitude;
    double maxLat = routePoints.first.latitude;
    double minLng = routePoints.first.longitude;
    double maxLng = routePoints.first.longitude;

    for (final p in routePoints) {
      if (p.latitude < minLat) minLat = p.latitude;
      if (p.latitude > maxLat) maxLat = p.latitude;
      if (p.longitude < minLng) minLng = p.longitude;
      if (p.longitude > maxLng) maxLng = p.longitude;
    }

    final dLat = maxLat - minLat;
    final dLng = maxLng - minLng;

    final availableWidth = math.max(1.0, width - (padding * 2));
    final availableHeight = math.max(1.0, height - (padding * 2));

    if (dLat == 0 && dLng == 0) {
      final center = Offset(width / 2, height / 2);
      return NormalizedRoute(
        points: List.filled(routePoints.length, center),
        bounds: Rect.fromLTWH(0, 0, width, height),
        width: width,
        height: height,
      );
    }

    // Latitude maps to Y (inverted: higher latitude = top = smaller Y)
    // Longitude maps to X (higher longitude = right = larger X)
    // Scale while preserving aspect ratio
    final scaleX = dLng > 0 ? availableWidth / dLng : double.infinity;
    final scaleY = dLat > 0 ? availableHeight / dLat : double.infinity;
    final scale = scaleX < scaleY ? scaleX : scaleY;

    final contentWidth = dLng * scale;
    final contentHeight = dLat * scale;
    final offsetX = padding + (availableWidth - contentWidth) / 2;
    final offsetY = padding + (availableHeight - contentHeight) / 2;

    final normalizedPoints = <Offset>[];
    for (final p in routePoints) {
      final x = offsetX + (p.longitude - minLng) * scale;
      final y = offsetY + (maxLat - p.latitude) * scale; // invert Y
      normalizedPoints.add(Offset(x, y));
    }

    return NormalizedRoute(
      points: normalizedPoints,
      bounds: Rect.fromLTWH(0, 0, width, height),
      width: width,
      height: height,
    );
  }

  /// Offloads route normalization to a background isolate for datasets with many points.
  static Future<NormalizedRoute> normalizeRouteAsync(
    List<BreadcrumbPoint> breadcrumbs, {
    double width = 300.0,
    double height = 160.0,
    double padding = 20.0,
    double privacyTrimMeters = 200.0,
  }) async {
    if (breadcrumbs.length < 50) {
      return normalizeRoute(
        breadcrumbs,
        width: width,
        height: height,
        padding: padding,
        privacyTrimMeters: privacyTrimMeters,
      );
    }

    return compute(_normalizeRouteEntry, {
      'points': breadcrumbs,
      'width': width,
      'height': height,
      'padding': padding,
      'privacyTrimMeters': privacyTrimMeters,
    });
  }

  static NormalizedRoute _normalizeRouteEntry(Map<String, dynamic> params) {
    final points = params['points'] as List<BreadcrumbPoint>;
    final width = params['width'] as double;
    final height = params['height'] as double;
    final padding = params['padding'] as double;
    final privacyTrimMeters = params['privacyTrimMeters'] as double;
    return normalizeRoute(
      points,
      width: width,
      height: height,
      padding: padding,
      privacyTrimMeters: privacyTrimMeters,
    );
  }
}
