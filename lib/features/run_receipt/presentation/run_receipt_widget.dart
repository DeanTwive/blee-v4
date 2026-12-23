import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:screenshot/screenshot.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_spacing.dart';
import '../../../core/utils/geo_math.dart';
import '../../auth/domain/profile_entity.dart';
import '../../auth/presentation/auth_providers.dart';
import '../../tracking/domain/run_summary_entity.dart';
import '../domain/receipt_generator_service.dart';
import 'run_receipt_notifier.dart';

/// The shareable Run Receipt card — rendered both on-screen and captured for sharing.
class RunReceiptWidget extends ConsumerWidget {
  final RunSummaryEntity summary;
  final ScreenshotController? controller;

  const RunReceiptWidget({
    super.key,
    required this.summary,
    this.controller,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profile = ref.watch(currentProfileProvider).value;
    final activeController =
        controller ?? ref.read(runReceiptNotifierProvider.notifier).screenshotController;
    final tierColor = switch (profile?.tier ?? 'pacer') {
      'strider' => AppColors.primary,
      'elite' => AppColors.safetyOrange,
      _ => AppColors.electricCobaltText,
    };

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

            // ── Route Mini-Map Silhouette (Vector, no raster) ────────────────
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

            // ── Stats grid (Always shows Duration, Avg Pace, and RPE Effort) ─
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.xl,
                vertical: AppSpacing.lg,
              ),
              child: Row(
                children: [
                  _ReceiptStat(
                    value: GeoMath.formatDuration(summary.durationSeconds),
                    label: 'DURATION',
                  ),
                  const _ReceiptDivider(),
                  _ReceiptStat(
                    value: GeoMath.formatPace(summary.avgPaceSecondsPerKm),
                    label: 'AVG PACE',
                  ),
                  const _ReceiptDivider(),
                  _ReceiptStat(
                    value: summary.rpe != null ? '${summary.rpe} / 10' : '--',
                    label: 'RPE EFFORT',
                    valueColor: summary.rpe != null ? tierColor : AppColors.textPrimary,
                  ),
                ],
              ),
            ),

            // ── Peak KM Callout (Displayed alongside RPE Effort) ──────────────
            if (summary.peakKmPaceSecondsPerKm != null &&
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
                        GeoMath.formatPace(summary.peakKmPaceSecondsPerKm!),
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w900,
                          color: AppColors.textPrimary,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                      if (summary.peakKmIndex != null && summary.peakKmIndex! > 0) ...[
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
            if (summary.elevationGainMeters > 0 ||
                summary.totalSteps > 0 ||
                summary.estimatedCalories > 0)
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
                    if (summary.estimatedCalories > 0)
                      _ReceiptBadge(
                        icon: Icons.local_fire_department_rounded,
                        text: '${summary.estimatedCalories.toStringAsFixed(0)} kcal',
                        color: AppColors.safetyOrange,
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
    final dateStr = DateFormat('EEEE, MMM d · h:mm a').format(summary.startedAt);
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
                        border: Border.all(color: tierColor.withValues(alpha: 0.4)),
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

class _RouteSilhouette extends StatelessWidget {
  final List<BreadcrumbPoint> breadcrumbs;
  final Color accentColor;

  const _RouteSilhouette({
    required this.breadcrumbs,
    required this.accentColor,
  });

  @override
  Widget build(BuildContext context) {
    final validPoints = breadcrumbs.where((p) => !p.isRejected).toList();
    final hasRoute = validPoints.length >= 2;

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
            ? CustomPaint(
                painter: RouteSilhouettePainter(
                  breadcrumbs: validPoints,
                  strokeColor: accentColor,
                ),
              )
            : _MinimalBleeEmblem(accentColor: accentColor),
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
            'INDOOR / NO GPS ROUTE',
            style: TextStyle(
              color: AppColors.textSecondary,
              fontSize: 10,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.4,
            ),
          ),
        ],
      ),
    );
  }
}

/// CustomPainter that renders a vector polyline silhouette of the run route.
class RouteSilhouettePainter extends CustomPainter {
  final List<BreadcrumbPoint> breadcrumbs;
  final Color strokeColor;

  RouteSilhouettePainter({
    required this.breadcrumbs,
    required this.strokeColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (breadcrumbs.isEmpty) {
      _paintEmptyState(canvas, size);
      return;
    }

    final normalized = ReceiptGeneratorService.normalizeRoute(
      breadcrumbs,
      width: size.width,
      height: size.height,
      padding: 16.0,
    );

    if (!normalized.hasPath) {
      if (normalized.points.isNotEmpty) {
        final p = normalized.points.first;
        final paint = Paint()
          ..color = strokeColor
          ..style = PaintingStyle.fill;
        canvas.drawCircle(p, 4, paint);
      }
      return;
    }

    // Glowing path underlay
    final glowPaint = Paint()
      ..color = strokeColor.withValues(alpha: 0.25)
      ..strokeWidth = 6.0
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    // Sharp main route path
    final pathPaint = Paint()
      ..color = strokeColor
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    final path = Path();
    final first = normalized.points.first;
    path.moveTo(first.dx, first.dy);

    for (int i = 1; i < normalized.points.length; i++) {
      final pt = normalized.points[i];
      path.lineTo(pt.dx, pt.dy);
    }

    canvas.drawPath(path, glowPaint);
    canvas.drawPath(path, pathPaint);

    // Draw Start point (Green dot)
    final startPaint = Paint()
      ..color = AppColors.success
      ..style = PaintingStyle.fill;
    canvas.drawCircle(first, 3.5, startPaint);

    // Draw Finish point (White dot with accent ring)
    final last = normalized.points.last;
    final finishPaint = Paint()
      ..color = AppColors.textPrimary
      ..style = PaintingStyle.fill;
    final finishRing = Paint()
      ..color = strokeColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0;

    canvas.drawCircle(last, 4.0, finishPaint);
    canvas.drawCircle(last, 5.5, finishRing);
  }

  void _paintEmptyState(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final paint = Paint()
      ..color = AppColors.textTertiary.withValues(alpha: 0.4)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    canvas.drawCircle(center, 12, paint);
  }

  @override
  bool shouldRepaint(covariant RouteSilhouettePainter oldDelegate) {
    return oldDelegate.breadcrumbs != breadcrumbs ||
        oldDelegate.strokeColor != strokeColor;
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
                'blee.run · Identity > Telemetry',
                style: TextStyle(
                  color: AppColors.textTertiary,
                  fontSize: 10,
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
    final cleanId = runId.replaceAll('-', '');
    final shortId =
        runId.length >= 8 ? runId.substring(0, 8) : runId;
    final bars = <Widget>[];

    for (int i = 0; i < 40; i++) {
      final charCode = i < cleanId.length ? cleanId.codeUnitAt(i) : i * 7;
      final width = (charCode % 3) + 1.2;
      bars.add(
        Container(
          width: width,
          height: 18,
          margin: const EdgeInsets.symmetric(horizontal: 1.0),
          color: (charCode % 2 == 0)
              ? AppColors.textSecondary.withValues(alpha: 0.55)
              : AppColors.textTertiary.withValues(alpha: 0.3),
        ),
      );
    }

    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: bars,
        ),
        const SizedBox(height: AppSpacing.xxs),
        Text(
          'RUN ID: ${shortId.toUpperCase()}',
          style: const TextStyle(
            fontSize: 9,
            letterSpacing: 2,
            fontFamily: 'monospace',
            color: AppColors.textTertiary,
          ),
        ),
      ],
    );
  }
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
              fontSize: 10,
              fontWeight: FontWeight.w700,
              color: color,
              letterSpacing: 0.5,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}
