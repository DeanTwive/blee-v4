import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:screenshot/screenshot.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_spacing.dart';
import '../../../core/services/privacy_zone_service.dart';
import '../../../core/utils/geo_math.dart';
import '../../auth/domain/profile_entity.dart';
import '../../auth/presentation/auth_providers.dart';
import '../../tracking/domain/run_summary_entity.dart';
import 'run_receipt_notifier.dart';

/// The shareable Run Receipt card — rendered both on-screen and captured for sharing.
class RunReceiptWidget extends ConsumerWidget {
  final RunSummaryEntity summary;
  final ScreenshotController? controller;
  final bool hidePace;
  final bool showCalories;

  const RunReceiptWidget({
    super.key,
    required this.summary,
    this.controller,
    this.hidePace = false,
    this.showCalories = true,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profile = ref.watch(currentProfileProvider).value;
    final activeController = controller ??
        ref.read(runReceiptNotifierProvider.notifier).screenshotController;
    final tierColor = switch (profile?.tier ?? 'pacer') {
      'strider' => AppColors.primary,
      'elite' => AppColors.safetyOrangeText,
      _ => AppColors.electricCobaltText,
    };

    final hasValidDistance = summary.distanceKm > 0.01;
    final avgPaceText = hasValidDistance
        ? '${GeoMath.formatPace(summary.avgPaceSecondsPerKm)} /km'
        : '--:--';
    final effectiveDurationSec = summary.movingSeconds > 0
        ? summary.movingSeconds
        : summary.durationSeconds;

    final hasBadges = summary.elevationGainMeters > 0 ||
        summary.totalSteps > 0 ||
        (showCalories && summary.estimatedCalories > 0);

    return Screenshot(
      controller: activeController,
      child: Container(
        decoration: BoxDecoration(
          gradient: AppColors.receiptGradient,
          borderRadius: BorderRadius.circular(AppSpacing.radiusXl),
          border: Border.all(
            color: AppColors.glassBorder,
            width: 1.5,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.4),
              blurRadius: 28,
              offset: const Offset(0, 10),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // ── Header ───────────────────────────────────────────────────────
            _ReceiptHeader(
              profile: profile,
              tierColor: tierColor,
              summary: summary,
            ),

            // ── Route Mini-Map Silhouette (Vector, privacy-masked, cached) ───
            _RouteSilhouette(
              breadcrumbs: summary.breadcrumbs,
              accentColor: tierColor,
            ),

            // ── Distance Hero ─────────────────────────────────────────────────
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
              child: Column(
                children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      summary.distanceKm.toStringAsFixed(2),
                      style: const TextStyle(
                        fontSize: 72,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -3,
                        color: AppColors.textPrimary,
                        height: 1.0,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  Text(
                    'KILOMETERS',
                    style: TextStyle(
                      color: tierColor,
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 3,
                    ),
                  ),
                ],
              ),
            ),

            // ── Separator ─────────────────────────────────────────────────────
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: AppSpacing.xl),
              child: Row(
                children: [
                  Expanded(child: Divider(color: AppColors.surfaceBorder)),
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: AppSpacing.sm),
                    child: Text(
                      '🐝',
                      style: TextStyle(fontSize: 16),
                    ),
                  ),
                  Expanded(child: Divider(color: AppColors.surfaceBorder)),
                ],
              ),
            ),

            // ── Stats grid (Duration, optional Avg Pace, and RPE Effort) ─────
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.xl,
                vertical: AppSpacing.lg,
              ),
              child: Row(
                children: [
                  _ReceiptStat(
                    value: GeoMath.formatDuration(effectiveDurationSec),
                    label: 'MOVING TIME',
                  ),
                  if (!hidePace) ...[
                    const _ReceiptDivider(),
                    _ReceiptStat(
                      value: avgPaceText,
                      label: 'AVG PACE',
                    ),
                  ],
                  const _ReceiptDivider(),
                  _ReceiptStat(
                    value: summary.rpe != null ? '${summary.rpe} / 10' : '--',
                    label: 'RPE EFFORT',
                    valueColor: summary.rpe != null
                        ? tierColor
                        : AppColors.textPrimary,
                  ),
                ],
              ),
            ),

            // ── Peak KM Callout (hidden when hidePace is true) ────────────────
            if (!hidePace &&
                summary.peakKmPaceSecondsPerKm != null &&
                summary.peakKmPaceSecondsPerKm! > 0)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.xl,
                  0,
                  AppSpacing.xl,
                  AppSpacing.md,
                ),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                    vertical: AppSpacing.sm,
                  ),
                  decoration: BoxDecoration(
                    color: tierColor.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                    border: Border.all(
                      color: tierColor.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.bolt_rounded, size: 16, color: tierColor),
                      const SizedBox(width: AppSpacing.xs),
                      Text(
                        'PEAK KM',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          color: tierColor,
                          letterSpacing: 1.2,
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Text(
                        '${GeoMath.formatPace(summary.peakKmPaceSecondsPerKm!)} /km',
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w900,
                          color: AppColors.textPrimary,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                      if (summary.peakKmIndex != null &&
                          summary.peakKmIndex! > 0) ...[
                        const SizedBox(width: AppSpacing.xs),
                        Text(
                          '· KM ${summary.peakKmIndex}',
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),

            // ── Secondary Telemetry Badges ─────────────────────────────────────
            if (hasBadges)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.xl,
                  0,
                  AppSpacing.xl,
                  AppSpacing.md,
                ),
                child: Wrap(
                  alignment: WrapAlignment.center,
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.xs,
                  children: [
                    if (summary.elevationGainMeters > 0)
                      _ReceiptBadge(
                        icon: Icons.terrain_rounded,
                        text: '+${summary.elevationGainMeters.toStringAsFixed(0)}m',
                        color: tierColor,
                      ),
                    if (summary.totalSteps > 0)
                      _ReceiptBadge(
                        icon: Icons.directions_walk_rounded,
                        text: '${summary.totalSteps} steps',
                        color: AppColors.textSecondary,
                      ),
                    if (showCalories && summary.estimatedCalories > 0)
                      _ReceiptBadge(
                        icon: Icons.local_fire_department_rounded,
                        text:
                            '~${summary.estimatedCalories.toStringAsFixed(0)} kcal (70kg est)',
                        color: AppColors.safetyOrangeText,
                      ),
                  ],
                ),
              ),

            // ── Footer ────────────────────────────────────────────────────────
            _ReceiptFooter(summary: summary, tierColor: tierColor),
          ],
        ),
      ),
    );
  }
}

class _ReceiptHeader extends StatelessWidget {
  static final DateFormat _headerDateFormat =
      DateFormat('EEEE, MMM d · h:mm a');

  final ProfileEntity? profile;
  final Color tierColor;
  final RunSummaryEntity summary;

  const _ReceiptHeader({
    required this.profile,
    required this.tierColor,
    required this.summary,
  });

  @override
  Widget build(BuildContext context) {
    final dateStr = _headerDateFormat.format(summary.startedAt.toLocal());
    final name = profile?.displayName ?? 'Runner';
    final tierLabel = profile?.tierLabel ?? 'PACER';

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.xl,
        AppSpacing.xl,
        AppSpacing.sm,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.sm,
                        vertical: AppSpacing.xxxs,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.primary,
                        borderRadius: BorderRadius.circular(AppSpacing.xxs),
                      ),
                      child: const Text(
                        '🐝 BLEE',
                        style: TextStyle(
                          color: AppColors.onPrimary,
                          fontWeight: FontWeight.w900,
                          fontSize: 11,
                          letterSpacing: 1,
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.sm,
                        vertical: AppSpacing.xxxs,
                      ),
                      decoration: BoxDecoration(
                        color: tierColor.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(AppSpacing.xxs),
                        border:
                            Border.all(color: tierColor.withValues(alpha: 0.4)),
                      ),
                      child: Text(
                        tierLabel,
                        style: TextStyle(
                          color: tierColor,
                          fontWeight: FontWeight.w800,
                          fontSize: 11,
                          letterSpacing: 1.5,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  name,
                  style: const TextStyle(
                    color: AppColors.textPrimary,
                    fontWeight: FontWeight.w800,
                    fontSize: 22,
                    letterSpacing: -0.5,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: AppSpacing.xxxs),
                Text(
                  summary.displayTitle,
                  style: TextStyle(
                    color: tierColor,
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: AppSpacing.xxxs),
                Text(
                  dateStr,
                  style: const TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _RouteSilhouette extends StatefulWidget {
  final List<BreadcrumbPoint> breadcrumbs;
  final Color accentColor;

  const _RouteSilhouette({
    required this.breadcrumbs,
    required this.accentColor,
  });

  @override
  State<_RouteSilhouette> createState() => _RouteSilhouetteState();
}

class _RouteSilhouetteState extends State<_RouteSilhouette> {
  late List<BreadcrumbPoint> _maskedPoints;
  late RouteSilhouettePainter _painter;

  @override
  void initState() {
    super.initState();
    _rebuildPainter();
  }

  @override
  void didUpdateWidget(covariant _RouteSilhouette oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.breadcrumbs, widget.breadcrumbs) ||
        oldWidget.breadcrumbs.length != widget.breadcrumbs.length ||
        oldWidget.accentColor != widget.accentColor) {
      _rebuildPainter();
    }
  }

  void _rebuildPainter() {
    _maskedPoints = PrivacyZoneService.maskRoute(widget.breadcrumbs);
    _painter = RouteSilhouettePainter(
      breadcrumbs: _maskedPoints,
      strokeColor: widget.accentColor,
      applyPrivacyMask: false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final hasRoute = _maskedPoints.length >= 2;

    return Container(
      margin: const EdgeInsets.symmetric(
        horizontal: AppSpacing.xl,
        vertical: AppSpacing.xs,
      ),
      height: 120,
      width: double.infinity,
      decoration: BoxDecoration(
        color: AppColors.surfaceBackground.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
        border: Border.all(
          color: AppColors.surfaceBorder,
        ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
        child: hasRoute
            ? RepaintBoundary(
                child: CustomPaint(painter: _painter),
              )
            : _MinimalBleeEmblem(accentColor: widget.accentColor),
      ),
    );
  }
}

class _MinimalBleeEmblem extends StatelessWidget {
  final Color accentColor;

  const _MinimalBleeEmblem({required this.accentColor});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: accentColor.withValues(alpha: 0.14),
              border: Border.all(
                color: accentColor.withValues(alpha: 0.4),
                width: 1.5,
              ),
            ),
            alignment: Alignment.center,
            child: const Text('🐝', style: TextStyle(fontSize: 22)),
          ),
          const SizedBox(height: AppSpacing.xs),
          const Text(
            'INDOOR / PRIVACY-PROTECTED ROUTE',
            style: TextStyle(
              color: AppColors.textSecondary,
              fontSize: 10,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.2,
            ),
          ),
        ],
      ),
    );
  }
}

/// CustomPainter that renders a gap-segmented vector polyline silhouette of the run route.
/// Caches normalized [Path] per canvas [Size] and reuses static [Paint] instances.
class RouteSilhouettePainter extends CustomPainter {
  final List<BreadcrumbPoint> breadcrumbs;
  final Color strokeColor;
  final bool applyPrivacyMask;

  static final Paint _emptyPaint = Paint()
    ..color = AppColors.textTertiary.withValues(alpha: 0.4)
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.5;

  static final Paint _startPaint = Paint()
    ..color = AppColors.success
    ..style = PaintingStyle.fill;

  static final Paint _finishPaint = Paint()
    ..color = AppColors.textPrimary
    ..style = PaintingStyle.fill;

  final Paint _glowPaint;
  final Paint _pathPaint;
  final Paint _finishRingPaint;

  Size? _cachedSize;
  Path? _cachedPath;
  Offset? _cachedStart;
  Offset? _cachedFinish;
  bool _hasSinglePoint = false;

  RouteSilhouettePainter({
    required this.breadcrumbs,
    required this.strokeColor,
    this.applyPrivacyMask = true,
  })  : _glowPaint = Paint()
          ..color = strokeColor.withValues(alpha: 0.25)
          ..strokeWidth = 6.0
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..style = PaintingStyle.stroke,
        _pathPaint = Paint()
          ..color = strokeColor
          ..strokeWidth = 2.5
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..style = PaintingStyle.stroke,
        _finishRingPaint = Paint()
          ..color = strokeColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0;

  void _ensureGeometryCache(Size size) {
    if (_cachedSize == size) return;
    _cachedSize = size;
    _cachedPath = null;
    _cachedStart = null;
    _cachedFinish = null;
    _hasSinglePoint = false;

    if (breadcrumbs.isEmpty) return;

    final routePoints = applyPrivacyMask
        ? PrivacyZoneService.maskRoute(breadcrumbs)
        : breadcrumbs;
    if (routePoints.isEmpty) return;

    final segments = PrivacyZoneService.segmentByGaps(routePoints);
    if (segments.isEmpty) return;

    double minLat = double.infinity;
    double maxLat = -double.infinity;
    double minLng = double.infinity;
    double maxLng = -double.infinity;
    int totalPoints = 0;

    for (final seg in segments) {
      for (final p in seg) {
        if (p.latitude < minLat) minLat = p.latitude;
        if (p.latitude > maxLat) maxLat = p.latitude;
        if (p.longitude < minLng) minLng = p.longitude;
        if (p.longitude > maxLng) maxLng = p.longitude;
        totalPoints++;
      }
    }

    const padding = 16.0;
    final availableWidth = math.max(1.0, size.width - (padding * 2));
    final availableHeight = math.max(1.0, size.height - (padding * 2));
    final dLat = maxLat - minLat;
    final dLng = maxLng - minLng;

    if (totalPoints < 2 || (dLat == 0 && dLng == 0)) {
      _hasSinglePoint = true;
      _cachedStart = Offset(size.width / 2, size.height / 2);
      return;
    }

    final scaleX = dLng > 0 ? availableWidth / dLng : double.infinity;
    final scaleY = dLat > 0 ? availableHeight / dLat : double.infinity;
    final scale = math.min(scaleX, scaleY);

    final contentWidth = dLng * scale;
    final contentHeight = dLat * scale;
    final offsetX = padding + (availableWidth - contentWidth) / 2;
    final offsetY = padding + (availableHeight - contentHeight) / 2;

    Offset project(BreadcrumbPoint p) => Offset(
          offsetX + (p.longitude - minLng) * scale,
          offsetY + (maxLat - p.latitude) * scale,
        );

    final path = Path();
    Offset? firstPt;
    Offset? lastPt;

    for (final seg in segments) {
      if (seg.isEmpty) continue;
      final segStart = project(seg.first);
      firstPt ??= segStart;
      lastPt = segStart;
      path.moveTo(segStart.dx, segStart.dy);
      for (int i = 1; i < seg.length; i++) {
        final pt = project(seg[i]);
        path.lineTo(pt.dx, pt.dy);
        lastPt = pt;
      }
    }

    _cachedPath = path;
    _cachedStart = firstPt;
    _cachedFinish = lastPt;
  }

  @override
  void paint(Canvas canvas, Size size) {
    _ensureGeometryCache(size);

    if (_hasSinglePoint && _cachedStart != null) {
      canvas.drawCircle(_cachedStart!, 4, _pathPaint..style = PaintingStyle.fill);
      _pathPaint.style = PaintingStyle.stroke;
      return;
    }

    final path = _cachedPath;
    if (path == null) {
      final center = Offset(size.width / 2, size.height / 2);
      canvas.drawCircle(center, 12, _emptyPaint);
      return;
    }

    canvas.drawPath(path, _glowPaint);
    canvas.drawPath(path, _pathPaint);

    if (_cachedStart != null) {
      canvas.drawCircle(_cachedStart!, 3.5, _startPaint);
    }
    if (_cachedFinish != null) {
      canvas.drawCircle(_cachedFinish!, 4.0, _finishPaint);
      canvas.drawCircle(_cachedFinish!, 5.5, _finishRingPaint);
    }
  }

  @override
  bool shouldRepaint(covariant RouteSilhouettePainter oldDelegate) {
    return !identical(oldDelegate.breadcrumbs, breadcrumbs) ||
        oldDelegate.breadcrumbs.length != breadcrumbs.length ||
        oldDelegate.strokeColor != strokeColor ||
        oldDelegate.applyPrivacyMask != applyPrivacyMask;
  }
}

class _ReceiptStat extends StatelessWidget {
  final String value;
  final String label;
  final Color? valueColor;

  const _ReceiptStat({
    required this.value,
    required this.label,
    this.valueColor,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Column(
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              value,
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w800,
                color: valueColor ?? AppColors.textPrimary,
                letterSpacing: -0.5,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.xxs),
          Text(
            label,
            style: const TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w700,
              color: AppColors.textSecondary,
              letterSpacing: 1.2,
            ),
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

class _ReceiptDivider extends StatelessWidget {
  const _ReceiptDivider();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 1,
      height: 40,
      color: AppColors.surfaceBorder,
    );
  }
}

class _ReceiptFooter extends StatelessWidget {
  final RunSummaryEntity summary;
  final Color tierColor;

  const _ReceiptFooter({required this.summary, required this.tierColor});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.xl,
        vertical: AppSpacing.md,
      ),
      decoration: BoxDecoration(
        color: AppColors.surfaceBase.withValues(alpha: 0.7),
        borderRadius: const BorderRadius.only(
          bottomLeft: Radius.circular(AppSpacing.radiusXl),
          bottomRight: Radius.circular(AppSpacing.radiusXl),
        ),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.location_on_rounded, color: tierColor, size: 14),
                    const SizedBox(width: AppSpacing.xxs),
                    Flexible(
                      child: Text(
                        summary.displayLocation,
                        style: const TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 12,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              const Text(
                'blee.run · Every pace belongs.',
                style: TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          _ReceiptBarcode(runId: summary.runId),
        ],
      ),
    );
  }
}

class _ReceiptBarcode extends StatelessWidget {
  final String runId;
  const _ReceiptBarcode({required this.runId});

  @override
  Widget build(BuildContext context) {
    final shortId = runId.length >= 8 ? runId.substring(0, 8) : runId;

    return Column(
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          child: CustomPaint(
            size: const Size(180, 18),
            painter: _BarcodePainter(runId: runId),
          ),
        ),
        const SizedBox(height: AppSpacing.xxs),
        Text(
          'RUN ID: ${shortId.toUpperCase()}',
          style: const TextStyle(
            fontSize: 10,
            letterSpacing: 2,
            fontFamily: 'monospace',
            color: AppColors.textTertiary,
          ),
        ),
      ],
    );
  }
}

class _BarcodePainter extends CustomPainter {
  final String runId;

  static final Paint _evenPaint = Paint()
    ..color = AppColors.textSecondary.withValues(alpha: 0.55)
    ..style = PaintingStyle.fill;

  static final Paint _oddPaint = Paint()
    ..color = AppColors.textTertiary.withValues(alpha: 0.3)
    ..style = PaintingStyle.fill;

  const _BarcodePainter({required this.runId});

  @override
  void paint(Canvas canvas, Size size) {
    final cleanId = runId.replaceAll('-', '');
    final widths = List<double>.generate(40, (i) {
      final charCode = i < cleanId.length ? cleanId.codeUnitAt(i) : i * 7;
      return (charCode % 3) + 1.2;
    });
    const gap = 2.0;
    final totalWidth = widths.fold<double>(0.0, (a, b) => a + b) + (39 * gap);
    double x = (size.width - totalWidth) / 2;

    for (int i = 0; i < 40; i++) {
      final charCode = i < cleanId.length ? cleanId.codeUnitAt(i) : i * 7;
      final w = widths[i];
      canvas.drawRect(
        Rect.fromLTWH(x, 0, w, size.height),
        (charCode % 2 == 0) ? _evenPaint : _oddPaint,
      );
      x += w + gap;
    }
  }

  @override
  bool shouldRepaint(covariant _BarcodePainter oldDelegate) =>
      oldDelegate.runId != runId;
}

class _ReceiptBadge extends StatelessWidget {
  final IconData icon;
  final String text;
  final Color color;

  const _ReceiptBadge({
    required this.icon,
    required this.text,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xxs,
      ),
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
        border: Border.all(color: AppColors.surfaceBorder),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: AppSpacing.xxs),
          Text(
            text,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: color,
              letterSpacing: 0.4,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}
