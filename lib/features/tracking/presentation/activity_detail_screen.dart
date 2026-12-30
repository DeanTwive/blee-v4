import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:screenshot/screenshot.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_spacing.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/router/app_router.dart';
import '../../../core/utils/crash_reporter.dart';
import '../../../core/utils/geo_math.dart';
import '../../../core/utils/local_file_saver.dart';
import '../../auth/presentation/auth_providers.dart';
import '../../run_receipt/presentation/run_receipt_notifier.dart';
import '../../run_receipt/presentation/run_receipt_widget.dart';
import '../data/gpx_exporter.dart';
import '../domain/run_history_provider.dart';
import '../domain/run_summary_entity.dart';
import 'widgets/strava_run_map.dart';
import 'widgets/strava_share_dialog.dart';

/// Full-screen Activity Detail Page.
/// Displays interactive route map (or clean empty route state), runner profile header,
/// hero metrics (with Moving Time), performance telemetry (RPE, Body Check, GAP, Steps),
/// normalized kilometer splits, Run Receipt / Photo Card sharing, GPX export, and Delete.
class ActivityDetailScreen extends ConsumerStatefulWidget {
  final RunSummaryEntity run;
  final String runnerName;

  const ActivityDetailScreen({
    super.key,
    required this.run,
    required this.runnerName,
  });

  @override
  ConsumerState<ActivityDetailScreen> createState() =>
      _ActivityDetailScreenState();
}

class _ActivityDetailScreenState extends ConsumerState<ActivityDetailScreen> {
  late RunSummaryEntity _currentRun;
  bool _showPhoto = false;
  bool _isExportingGpx = false;

  @override
  void initState() {
    super.initState();
    _currentRun = widget.run;
    _showPhoto = _currentRun.hasImage;
  }

  void _handleBack() {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go(Routes.home);
    }
  }

  String _formatDateTime(DateTime rawDt) {
    final dt = rawDt.toLocal();
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    const days = [
      'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday',
    ];
    final dayName = days[dt.weekday - 1];
    final month = months[dt.month - 1];
    final hour = dt.hour == 0 ? 12 : (dt.hour > 12 ? dt.hour - 12 : dt.hour);
    final minute = dt.minute.toString().padLeft(2, '0');
    final ampm = dt.hour >= 12 ? 'PM' : 'AM';
    return '$dayName, $month ${dt.day}, ${dt.year} at $hour:$minute $ampm';
  }

  List<BreadcrumbPoint> get _effectiveBreadcrumbs =>
      _currentRun.effectiveBreadcrumbs;

  double? get _averageGapSecondsPerKm {
    final gapValues = _currentRun.splits
        .map((s) => s.gapSecondsPerKm)
        .whereType<double>()
        .where((g) => g.isFinite && g > 0)
        .toList();
    if (gapValues.isEmpty) return null;
    final sum = gapValues.fold<double>(0.0, (a, b) => a + b);
    return sum / gapValues.length;
  }

  String? _formatBodyFeel(String? feel) => switch (feel) {
        'good' => 'Felt Good',
        'sore' => 'Sore or Heavy',
        'pain' => 'Sharp Pain',
        _ => null,
      };

  void _sharePhotoCard() {
    StravaShareDialog.show(
      context,
      run: _currentRun,
      runnerName: widget.runnerName,
      initialImageBytes: _currentRun.imageBytes,
    );
  }

  Future<void> _showReceiptShareModal() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surfaceElevated,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(AppSpacing.radiusXl)),
      ),
      builder: (_) => _ReceiptSharePreviewSheet(summary: _currentRun),
    );
  }

  Future<void> _exportGpx() async {
    if (_isExportingGpx) return;
    setState(() => _isExportingGpx = true);
    try {
      final xml = GpxExporter.toGpxXml(_currentRun);
      final bytes = Uint8List.fromList(utf8.encode(xml));
      final shortId = _currentRun.runId.length >= 8
          ? _currentRun.runId.substring(0, 8)
          : _currentRun.runId;
      final fileName = 'blee_run_$shortId.gpx';

      await saveFileBytesLocally(
        bytes: bytes,
        fileName: fileName,
        mimeType: 'application/gpx+xml',
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: AppColors.surfaceElevated,
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
              side: const BorderSide(color: AppColors.primary, width: 1.5),
            ),
            content: Row(
              children: [
                const Icon(
                  Icons.check_circle_rounded,
                  color: AppColors.primary,
                  size: 20,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    kIsWeb
                        ? 'GPX file downloaded ($fileName)'
                        : 'GPX exported to device ($fileName)',
                    style: const TextStyle(
                      color: AppColors.textPrimary,
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      }
    } catch (e, st) {
      AppCrashReporter.recordError(e, st, reason: 'activity_detail_export_gpx');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Unable to export GPX file. Please try again.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isExportingGpx = false);
    }
  }

  void _confirmDeleteActivity() {
    showDialog<void>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: AppColors.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
          side: const BorderSide(color: AppColors.surfaceBorder),
        ),
        title: const Text(
          'Delete Activity?',
          style: TextStyle(
            color: AppColors.textPrimary,
            fontWeight: FontWeight.w900,
            fontSize: 18,
          ),
        ),
        content: const Text(
          'This run and its GPS telemetry will be permanently removed from your history.',
          style: TextStyle(
            color: AppColors.textSecondary,
            fontSize: 14,
          ),
        ),
        actions: [
          TextButton(
            style: TextButton.styleFrom(
              minimumSize: const Size(112, AppSpacing.minTouchTarget),
            ),
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: const Text(
              'CANCEL',
              style: TextStyle(
                color: AppColors.textSecondary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.dangerFill,
              foregroundColor: Colors.white,
              minimumSize: const Size(112, AppSpacing.minTouchTarget),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
              ),
            ),
            onPressed: () {
              Navigator.of(dialogCtx).pop();
              ref
                  .read(runHistoryNotifierProvider.notifier)
                  .removeRun(_currentRun.runId);
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('Activity deleted'),
                  duration: Duration(seconds: 2),
                ),
              );
              _handleBack();
            },
            child: const Text(
              'DELETE',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showEditDialog() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surfaceElevated,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(AppSpacing.radiusXl)),
      ),
      builder: (_) => _EditActivitySheet(
        run: _currentRun,
        onRunUpdated: (updatedRun, {required bool showPhoto}) {
          setState(() {
            _currentRun = updatedRun;
            _showPhoto = showPhoto;
          });
          ref.read(runHistoryNotifierProvider.notifier).updateRun(updatedRun);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final profile = ref.watch(currentProfileProvider).value;
    final tierLabel = profile?.tierLabel ?? 'PACER';
    final tierColor = switch (profile?.tier ?? 'pacer') {
      'strider' => AppColors.primary,
      'elite' => AppColors.safetyOrangeText,
      _ => AppColors.electricCobaltText,
    };

    final run = _currentRun;
    final activityTitle = run.displayTitle;
    final breadcrumbs = _effectiveBreadcrumbs;
    final hasValidDistance = run.distanceKm > 0.01;
    final formattedPace =
        hasValidDistance ? GeoMath.formatPace(run.avgPaceSecondsPerKm) : '--:--';
    final effectiveMovingSec =
        run.movingSeconds > 0 ? run.movingSeconds : run.durationSeconds;
    final avgGap = _averageGapSecondsPerKm;
    final bodyFeelLabel = _formatBodyFeel(run.bodyFeel);

    return Scaffold(
      backgroundColor: AppColors.surfaceBackground,
      appBar: AppBar(
        backgroundColor: AppColors.surfaceBackground,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(
            Icons.arrow_back_ios_new_rounded,
            color: AppColors.textPrimary,
            size: 20,
          ),
          onPressed: _handleBack,
          tooltip: 'Back',
        ),
        title: Text(
          activityTitle,
          style: const TextStyle(
            color: AppColors.textPrimary,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            icon: const Icon(
              Icons.edit_rounded,
              color: AppColors.textPrimary,
              size: 20,
            ),
            onPressed: _showEditDialog,
            tooltip: 'Edit Activity',
          ),
          IconButton(
            icon: const Icon(
              Icons.ios_share_rounded,
              color: AppColors.textPrimary,
              size: 22,
            ),
            onPressed: _showReceiptShareModal,
            tooltip: 'Share Run Receipt',
          ),
          const SizedBox(width: AppSpacing.xs),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.sm,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── Athlete Profile Header ─────────────────────────────────────────
            Container(
              padding: AppSpacing.paddingMd,
              decoration: BoxDecoration(
                color: AppColors.surfaceBase,
                borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
                border: Border.all(color: AppColors.surfaceBorder),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          color: AppColors.surfaceElevated,
                          shape: BoxShape.circle,
                          border: Border.all(color: tierColor, width: 2),
                        ),
                        alignment: Alignment.center,
                        child: const Text('🐝', style: TextStyle(fontSize: 22)),
                      ),
                      const SizedBox(width: AppSpacing.md),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    widget.runnerName,
                                    style: const TextStyle(
                                      color: AppColors.textPrimary,
                                      fontSize: 16,
                                      fontWeight: FontWeight.w800,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                const SizedBox(width: AppSpacing.xs),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: AppSpacing.xs,
                                    vertical: AppSpacing.xxxs,
                                  ),
                                  decoration: BoxDecoration(
                                    color: tierColor.withValues(alpha: 0.15),
                                    borderRadius:
                                        BorderRadius.circular(AppSpacing.radiusSm),
                                    border: Border.all(
                                      color: tierColor.withValues(alpha: 0.4),
                                    ),
                                  ),
                                  child: Text(
                                    tierLabel,
                                    style: AppTypography.badge.copyWith(
                                      color: tierColor,
                                      fontSize: 10,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: AppSpacing.xxxs),
                            Text(
                              _formatDateTime(run.startedAt),
                              style: const TextStyle(
                                color: AppColors.textSecondary,
                                fontSize: 12,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: AppSpacing.xxxs),
                            Row(
                              children: [
                                const Icon(
                                  Icons.location_on_rounded,
                                  size: 12,
                                  color: AppColors.primary,
                                ),
                                const SizedBox(width: AppSpacing.xxs),
                                Expanded(
                                  child: Text(
                                    run.displayLocation,
                                    style: AppTypography.caption.copyWith(
                                      color: AppColors.textSecondary,
                                      fontSize: 12,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.md),
                  Text(
                    activityTitle,
                    style: const TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 22,
                      fontWeight: FontWeight.w900,
                      letterSpacing: -0.5,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),

            const SizedBox(height: AppSpacing.md),

            // ── Hero Route Map, Workout Photo, or Clean Empty Route State ──────
            Stack(
              children: [
                Container(
                  height: 280,
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: AppColors.surfaceBase,
                    borderRadius: BorderRadius.circular(AppSpacing.radiusXl),
                    border: Border.all(color: AppColors.surfaceBorderLight),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.45),
                        blurRadius: 20,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: (_showPhoto && _currentRun.imageBytes != null)
                      ? Image.memory(
                          _currentRun.imageBytes!,
                          fit: BoxFit.cover,
                          width: double.infinity,
                          height: double.infinity,
                          errorBuilder: (context, error, stackTrace) {
                            return const _EmptyMediaPlaceholder(
                              icon: Icons.broken_image_outlined,
                              title: 'Photo unavailable',
                              subtitle: 'Unable to display the attached photo.',
                            );
                          },
                        )
                      : breadcrumbs.isNotEmpty
                          ? StravaRunMap(
                              breadcrumbs: breadcrumbs,
                              isInteractive: true,
                              showLivePuck: false,
                            )
                          : const _EmptyMediaPlaceholder(
                              icon: Icons.route_rounded,
                              title: 'No GPS Route Recorded',
                              subtitle:
                                  'Indoor run or GPS signal unavailable — your time, pace, and effort are saved safely.',
                            ),
                ),
                if (_currentRun.hasImage && _currentRun.imageBytes != null)
                  Positioned(
                    top: AppSpacing.sm,
                    right: AppSpacing.sm,
                    child: Container(
                      padding: const EdgeInsets.all(AppSpacing.xxs),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.78),
                        borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                        border: Border.all(color: AppColors.glassBorder),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _ViewToggleChip(
                            label: 'Map',
                            isSelected: !_showPhoto,
                            onTap: () => setState(() => _showPhoto = false),
                          ),
                          _ViewToggleChip(
                            label: 'Photo',
                            isSelected: _showPhoto,
                            onTap: () => setState(() => _showPhoto = true),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),

            const SizedBox(height: AppSpacing.md),

            // ── 3-Hero Metrics Card (Moving Time as primary duration) ──────────
            Container(
              padding: const EdgeInsets.symmetric(
                vertical: AppSpacing.lg,
                horizontal: AppSpacing.md,
              ),
              decoration: BoxDecoration(
                color: AppColors.surfaceBase,
                borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
                border: Border.all(color: AppColors.surfaceBorder),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  Expanded(
                    child: _HeroMetric(
                      value: hasValidDistance
                          ? run.distanceKm.toStringAsFixed(2)
                          : '0.00',
                      unit: 'km',
                      label: 'DISTANCE',
                    ),
                  ),
                  Container(width: 1, height: 44, color: AppColors.surfaceBorder),
                  Expanded(
                    child: _HeroMetric(
                      value: formattedPace,
                      unit: hasValidDistance ? '/km' : '',
                      label: 'AVG PACE',
                    ),
                  ),
                  Container(width: 1, height: 44, color: AppColors.surfaceBorder),
                  Expanded(
                    child: _HeroMetric(
                      value: GeoMath.formatDuration(effectiveMovingSec),
                      unit: '',
                      label: 'MOVING TIME',
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: AppSpacing.md),

            // ── Secondary Performance Telemetry Grid ───────────────────────────
            Container(
              padding: AppSpacing.paddingMd,
              decoration: BoxDecoration(
                color: AppColors.surfaceBase,
                borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
                border: Border.all(color: AppColors.surfaceBorder),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'PERFORMANCE STATS',
                    style: AppTypography.sectionHeader,
                  ),
                  const SizedBox(height: AppSpacing.md),
                  Row(
                    children: [
                      Expanded(
                        child: _StatTile(
                          icon: Icons.terrain_rounded,
                          label: 'ELEV GAIN',
                          value: '+${run.elevationGainMeters.round()} m',
                        ),
                      ),
                      Expanded(
                        child: _StatTile(
                          icon: Icons.local_fire_department_rounded,
                          label: 'EST. ENERGY',
                          value: '~${run.estimatedCalories.round()} kcal',
                        ),
                      ),
                    ],
                  ),
                  const Divider(
                    color: AppColors.surfaceBorder,
                    height: AppSpacing.xl,
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: _StatTile(
                          icon: Icons.speed_rounded,
                          label: 'AVG CADENCE',
                          value: run.avgCadenceSpm > 0
                              ? '${run.avgCadenceSpm.round()} SPM'
                              : '--',
                        ),
                      ),
                      Expanded(
                        child: _StatTile(
                          icon: Icons.directions_walk_rounded,
                          label: 'TOTAL STEPS',
                          value: run.totalSteps > 0 ? '${run.totalSteps}' : '--',
                        ),
                      ),
                    ],
                  ),
                  const Divider(
                    color: AppColors.surfaceBorder,
                    height: AppSpacing.xl,
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: _StatTile(
                          icon: Icons.bolt_rounded,
                          label: 'PEAK KM PACE',
                          value: hasValidDistance &&
                                  run.peakKmPaceSecondsPerKm != null &&
                                  run.peakKmPaceSecondsPerKm! > 0
                              ? '${GeoMath.formatPace(run.peakKmPaceSecondsPerKm!)} /km'
                              : '--:--',
                        ),
                      ),
                      Expanded(
                        child: _StatTile(
                          icon: Icons.trending_up_rounded,
                          label: 'GRADE-ADJ. PACE',
                          value: avgGap != null
                              ? '${GeoMath.formatPace(avgGap)} /km'
                              : '--:--',
                        ),
                      ),
                    ],
                  ),
                  const Divider(
                    color: AppColors.surfaceBorder,
                    height: AppSpacing.xl,
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: _StatTile(
                          icon: Icons.hourglass_bottom_rounded,
                          label: 'ELAPSED TIME',
                          value: GeoMath.formatDuration(run.durationSeconds),
                        ),
                      ),
                      Expanded(
                        child: _StatTile(
                          icon: Icons.monitor_heart_outlined,
                          label: 'EFFORT (RPE)',
                          value: run.rpe != null ? '${run.rpe} / 10' : 'Not set',
                        ),
                      ),
                    ],
                  ),
                  if (bodyFeelLabel != null) ...[
                    const Divider(
                      color: AppColors.surfaceBorder,
                      height: AppSpacing.xl,
                    ),
                    _StatTile(
                      icon: Icons.health_and_safety_outlined,
                      label: 'BODY CHECK',
                      value: bodyFeelLabel,
                    ),
                  ],
                ],
              ),
            ),

            const SizedBox(height: AppSpacing.md),

            // ── Kilometer Splits Section ───────────────────────────────────────
            _SplitsSection(run: run),

            const SizedBox(height: AppSpacing.xl),

            // ── Sharing, Export & Management Actions ──────────────────────────
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  foregroundColor: AppColors.onPrimary,
                  minimumSize: const Size.fromHeight(AppSpacing.minTouchTarget),
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                  ),
                  elevation: 4,
                ),
                icon: const Icon(Icons.receipt_long_rounded, size: 20),
                label: const Text(
                  'SHARE RUN RECEIPT',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 14,
                    letterSpacing: 0.5,
                  ),
                ),
                onPressed: _showReceiptShareModal,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.textPrimary,
                  side: const BorderSide(color: AppColors.surfaceBorderLight),
                  minimumSize: const Size.fromHeight(AppSpacing.minTouchTarget),
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                  ),
                ),
                icon: const Icon(Icons.photo_filter_rounded, size: 20),
                label: const Text(
                  'SHARE PHOTO CARD',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                    letterSpacing: 0.5,
                  ),
                ),
                onPressed: _sharePhotoCard,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.textPrimary,
                  side: const BorderSide(color: AppColors.surfaceBorder),
                  minimumSize: const Size.fromHeight(AppSpacing.minTouchTarget),
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                  ),
                ),
                icon: _isExportingGpx
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppColors.primary,
                        ),
                      )
                    : const Icon(Icons.download_rounded, size: 20),
                label: Text(
                  _isExportingGpx ? 'EXPORTING GPX...' : 'EXPORT GPX',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                    letterSpacing: 0.5,
                  ),
                ),
                onPressed: _isExportingGpx ? null : _exportGpx,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            SizedBox(
              width: double.infinity,
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.dangerText,
                  minimumSize: const Size.fromHeight(AppSpacing.minTouchTarget),
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
                ),
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                onPressed: _confirmDeleteActivity,
                label: const Text(
                  'DELETE ACTIVITY',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.xxl),
          ],
        ),
      ),
    );
  }
}

class _EmptyMediaPlaceholder extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;

  const _EmptyMediaPlaceholder({
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppColors.surfaceHeroStart, AppColors.surfaceBase],
        ),
      ),
      padding: AppSpacing.paddingXl,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: AppColors.primary.withValues(alpha: 0.14),
                border: Border.all(
                  color: AppColors.primary.withValues(alpha: 0.4),
                ),
              ),
              alignment: Alignment.center,
              child: Icon(icon, color: AppColors.primary, size: 28),
            ),
            const SizedBox(height: AppSpacing.md),
            Text(
              title,
              style: AppTypography.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              subtitle,
              style: AppTypography.bodyMedium.copyWith(
                color: AppColors.textSecondary,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

class _ReceiptSharePreviewSheet extends ConsumerStatefulWidget {
  final RunSummaryEntity summary;

  const _ReceiptSharePreviewSheet({required this.summary});

  @override
  ConsumerState<_ReceiptSharePreviewSheet> createState() =>
      _ReceiptSharePreviewSheetState();
}

class _ReceiptSharePreviewSheetState
    extends ConsumerState<_ReceiptSharePreviewSheet> {
  final ScreenshotController _controller = ScreenshotController();
  bool _hidePace = false;

  Future<void> _share() async {
    await ref.read(runReceiptNotifierProvider.notifier).shareReceipt(
          widget.summary,
          controller: _controller,
        );
  }

  @override
  Widget build(BuildContext context) {
    final receiptState = ref.watch(runReceiptNotifierProvider);

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          AppSpacing.md,
          AppSpacing.md,
          AppSpacing.md,
          MediaQuery.of(context).viewInsets.bottom + AppSpacing.lg,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'RUN RECEIPT PREVIEW',
                    style: AppTypography.sectionHeader,
                  ),
                  IconButton(
                    icon: const Icon(
                      Icons.close_rounded,
                      color: AppColors.textSecondary,
                    ),
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.xs),
              RunReceiptWidget(
                summary: widget.summary,
                controller: _controller,
                hidePace: _hidePace,
              ),
              const SizedBox(height: AppSpacing.sm),
              Semantics(
                toggled: _hidePace,
                label: 'Hide pace on receipt',
                child: InkWell(
                  onTap: () => setState(() => _hidePace = !_hidePace),
                  borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                  child: ConstrainedBox(
                    constraints:
                        const BoxConstraints(minHeight: AppSpacing.minTouchTarget),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.xs,
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text(
                            'Hide pace on receipt',
                            style: TextStyle(
                              color: AppColors.textPrimary,
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Switch(
                            value: _hidePace,
                            activeThumbColor: AppColors.primary,
                            onChanged: (v) => setState(() => _hidePace = v),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              if (receiptState.errorMessage != null) ...[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  receiptState.errorMessage!,
                  style: AppTypography.caption.copyWith(
                    color: AppColors.dangerText,
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
              const SizedBox(height: AppSpacing.sm),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  foregroundColor: AppColors.onPrimary,
                  minimumSize: const Size.fromHeight(AppSpacing.minTouchTarget),
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                  ),
                ),
                icon: receiptState.isSharing
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppColors.onPrimary,
                        ),
                      )
                    : const Icon(Icons.share_rounded, size: 20),
                label: Text(
                  receiptState.isSharing
                      ? 'PREPARING RECEIPT...'
                      : 'SHARE RUN RECEIPT',
                  style: const TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 14,
                  ),
                ),
                onPressed: receiptState.isSharing ? null : _share,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EditActivitySheet extends StatefulWidget {
  final RunSummaryEntity run;
  final void Function(RunSummaryEntity updatedRun, {required bool showPhoto})
      onRunUpdated;

  const _EditActivitySheet({
    required this.run,
    required this.onRunUpdated,
  });

  @override
  State<_EditActivitySheet> createState() => _EditActivitySheetState();
}

class _EditActivitySheetState extends State<_EditActivitySheet> {
  late final TextEditingController _titleController;
  final ImagePicker _picker = ImagePicker();
  late RunSummaryEntity _draftRun;
  int? _draftRpe;
  String? _draftBodyFeel;
  bool _isPickingPhoto = false;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _draftRun = widget.run;
    _draftRpe = widget.run.rpe;
    _draftBodyFeel = widget.run.bodyFeel;
    _titleController = TextEditingController(text: _draftRun.displayTitle);
  }

  @override
  void dispose() {
    _titleController.dispose();
    super.dispose();
  }

  Future<void> _pickPhoto(ImageSource source) async {
    if (_isPickingPhoto) return;
    setState(() {
      _isPickingPhoto = true;
      _errorText = null;
    });
    try {
      final xFile = await _picker.pickImage(
        source: source,
        maxWidth: 1920,
        maxHeight: 1920,
        imageQuality: 90,
      );
      if (!mounted) return;
      if (xFile != null) {
        final bytes = await xFile.readAsBytes();
        if (!mounted) return;
        // Keep changes strictly in local draft state until SAVE CHANGES is tapped.
        setState(() {
          _draftRun = _draftRun.copyWith(imageBytes: bytes);
        });
      }
    } catch (e, st) {
      AppCrashReporter.recordError(e, st, reason: 'activity_detail_pick_photo');
      if (mounted) {
        setState(() => _errorText = 'Unable to load photo. Please try again.');
      }
    } finally {
      if (mounted) {
        setState(() => _isPickingPhoto = false);
      }
    }
  }

  void _removePhoto() {
    setState(() {
      _draftRun = _draftRun.copyWith(clearImage: true);
      _errorText = null;
    });
  }

  void _saveChanges() {
    final updated = _draftRun.copyWith(
      title: _titleController.text.trim(),
      rpe: _draftRpe,
      bodyFeel: _draftBodyFeel,
      clearBodyFeel: _draftBodyFeel == null,
    );
    widget.onRunUpdated(updated, showPhoto: updated.hasImage);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.md,
          AppSpacing.lg,
          MediaQuery.of(context).viewInsets.bottom + AppSpacing.xl,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'EDIT ACTIVITY',
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.8,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(
                      Icons.close_rounded,
                      color: AppColors.textSecondary,
                    ),
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              TextField(
                controller: _titleController,
                maxLength: 80,
                style: const TextStyle(
                  color: AppColors.textPrimary,
                  fontWeight: FontWeight.w700,
                ),
                decoration: InputDecoration(
                  labelText: 'Activity Title',
                  labelStyle: const TextStyle(color: AppColors.textSecondary),
                  filled: true,
                  fillColor: AppColors.surfaceBase,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                    borderSide:
                        const BorderSide(color: AppColors.surfaceBorder),
                  ),
                ),
              ),
              if (_errorText != null) ...[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  _errorText!,
                  style: AppTypography.caption
                      .copyWith(color: AppColors.dangerText),
                ),
              ],
              const SizedBox(height: AppSpacing.sm),

              // ── Photo Draft Controls (Camera / Gallery / Remove) ────────────
              const Text('WORKOUT PHOTO', style: AppTypography.sectionHeader),
              const SizedBox(height: AppSpacing.xs),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.xs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.surfaceBase,
                      foregroundColor: AppColors.primary,
                      minimumSize: const Size(
                        AppSpacing.minTouchTarget,
                        AppSpacing.minTouchTarget,
                      ),
                      side: const BorderSide(color: AppColors.surfaceBorder),
                    ),
                    icon: const Icon(Icons.photo_library_rounded, size: 18),
                    label: Text(
                      _draftRun.hasImage ? 'Gallery' : 'Choose Photo',
                    ),
                    onPressed: _isPickingPhoto
                        ? null
                        : () => _pickPhoto(ImageSource.gallery),
                  ),
                  if (!kIsWeb)
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.surfaceBase,
                        foregroundColor: AppColors.textPrimary,
                        minimumSize: const Size(
                          AppSpacing.minTouchTarget,
                          AppSpacing.minTouchTarget,
                        ),
                        side: const BorderSide(color: AppColors.surfaceBorder),
                      ),
                      icon: const Icon(Icons.camera_alt_rounded, size: 18),
                      label: const Text('Camera'),
                      onPressed: _isPickingPhoto
                          ? null
                          : () => _pickPhoto(ImageSource.camera),
                    ),
                  if (_draftRun.hasImage)
                    TextButton(
                      style: TextButton.styleFrom(
                        foregroundColor: AppColors.dangerText,
                        minimumSize: const Size(
                          AppSpacing.minTouchTarget,
                          AppSpacing.minTouchTarget,
                        ),
                      ),
                      onPressed: _removePhoto,
                      child: const Text('Remove Photo'),
                    ),
                ],
              ),

              const SizedBox(height: AppSpacing.md),

              // ── RPE Draft Slider ─────────────────────────────────────────────
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('EFFORT (RPE)', style: AppTypography.sectionHeader),
                  Text(
                    _draftRpe != null ? '$_draftRpe / 10' : 'Not set',
                    style: const TextStyle(
                      color: AppColors.primary,
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
              Slider(
                min: 1,
                max: 10,
                divisions: 9,
                value: (_draftRpe ?? 5).toDouble(),
                activeColor: _draftRpe != null
                    ? AppColors.primary
                    : AppColors.surfaceBorderLight,
                inactiveColor: AppColors.surfaceBorder,
                label: _draftRpe != null ? 'RPE $_draftRpe / 10' : 'Tap to rate',
                onChanged: (v) {
                  HapticFeedback.selectionClick();
                  setState(() => _draftRpe = v.round());
                },
              ),

              const SizedBox(height: AppSpacing.xs),

              // ── Body Check Draft Chips ───────────────────────────────────────
              const Text('BODY CHECK', style: AppTypography.sectionHeader),
              const SizedBox(height: AppSpacing.xs),
              Wrap(
                spacing: AppSpacing.xs,
                runSpacing: AppSpacing.xs,
                children: [
                  for (final option in const [
                    ('good', 'Felt Good', AppColors.success),
                    ('sore', 'Sore or Heavy', AppColors.warning),
                    ('pain', 'Sharp Pain', AppColors.safetyOrangeText),
                  ])
                    ChoiceChip(
                      label: Text(option.$2),
                      selected: _draftBodyFeel == option.$1,
                      selectedColor: option.$3.withValues(alpha: 0.2),
                      backgroundColor: AppColors.surfaceBase,
                      side: BorderSide(
                        color: _draftBodyFeel == option.$1
                            ? option.$3
                            : AppColors.surfaceBorder,
                      ),
                      labelStyle: TextStyle(
                        color: _draftBodyFeel == option.$1
                            ? option.$3
                            : AppColors.textPrimary,
                        fontWeight: FontWeight.w700,
                      ),
                      onSelected: (selected) {
                        HapticFeedback.selectionClick();
                        setState(() {
                          _draftBodyFeel = selected ? option.$1 : null;
                        });
                      },
                    ),
                ],
              ),

              const SizedBox(height: AppSpacing.lg),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: AppColors.onPrimary,
                    minimumSize:
                        const Size.fromHeight(AppSpacing.minTouchTarget),
                    padding:
                        const EdgeInsets.symmetric(vertical: AppSpacing.md),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                    ),
                  ),
                  onPressed: _saveChanges,
                  child: const Text(
                    'SAVE CHANGES',
                    style: TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HeroMetric extends StatelessWidget {
  final String value;
  final String unit;
  final String label;

  const _HeroMetric({
    required this.value,
    required this.unit,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                value,
                style: const TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 28,
                  fontWeight: FontWeight.w900,
                  letterSpacing: -1,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              if (unit.isNotEmpty) ...[
                const SizedBox(width: AppSpacing.xxxs),
                Text(
                  unit,
                  style: const TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.xxxs),
        Text(
          label,
          style: const TextStyle(
            color: AppColors.textSecondary,
            fontSize: 12,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.6,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
  }
}

class _StatTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;

  const _StatTile({
    required this.icon,
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, color: AppColors.primary, size: 20),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: const TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.7,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: AppSpacing.xxxs),
              Text(
                value,
                style: const TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SplitsSection extends StatelessWidget {
  final RunSummaryEntity run;

  const _SplitsSection({required this.run});

  @override
  Widget build(BuildContext context) {
    final splits = run.splits;

    // Normalize split bars relative to [fastestPace, slowestPace] scaled to [0.35, 1.0].
    double? fastestPace;
    double? slowestPace;
    for (final s in splits) {
      final p = s.paceSecondsPerKm;
      if (p.isFinite && p > 0) {
        if (fastestPace == null || p < fastestPace) fastestPace = p;
        if (slowestPace == null || p > slowestPace) slowestPace = p;
      }
    }

    return Container(
      padding: AppSpacing.paddingMd,
      decoration: BoxDecoration(
        color: AppColors.surfaceBase,
        borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
        border: Border.all(color: AppColors.surfaceBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'KILOMETER SPLITS',
                style: AppTypography.sectionHeader,
              ),
              if (splits.isNotEmpty)
                const Text(
                  'PACE',
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          if (splits.isNotEmpty)
            ...splits.map((split) {
              double barValue = 0.0;
              if (split.paceSecondsPerKm.isFinite &&
                  split.paceSecondsPerKm > 0 &&
                  fastestPace != null &&
                  slowestPace != null) {
                final range = slowestPace - fastestPace;
                if (range <= 0.001) {
                  barValue = 0.85;
                } else {
                  final normalized =
                      (slowestPace - split.paceSecondsPerKm) / range;
                  barValue = (0.35 + normalized * 0.65).clamp(0.35, 1.0);
                }
              }

              final isFasterOrAvg = run.avgPaceSecondsPerKm > 0 &&
                  split.paceSecondsPerKm <= run.avgPaceSecondsPerKm;

              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    SizedBox(
                      width: 52,
                      child: Text(
                        'KM ${split.kilometer}',
                        style: const TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: barValue,
                          backgroundColor: AppColors.surfaceElevated,
                          valueColor: AlwaysStoppedAnimation<Color>(
                            isFasterOrAvg
                                ? AppColors.primary
                                : AppColors.electricCobaltText,
                          ),
                          minHeight: 8,
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.md),
                    Text(
                      '${GeoMath.formatPace(split.paceSecondsPerKm)} /km',
                      style: const TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              );
            })
          else
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
              child: Text(
                'Split breakdown unavailable for this run',
                style: AppTypography.caption
                    .copyWith(color: AppColors.textSecondary),
              ),
            ),
        ],
      ),
    );
  }
}

class _ViewToggleChip extends StatelessWidget {
  final String label;
  final bool isSelected;
  final VoidCallback onTap;

  const _ViewToggleChip({
    required this.label,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppSpacing.xxs),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: AppSpacing.minTouchTarget,
          minWidth: AppSpacing.minTouchTarget,
        ),
        child: Container(
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
          decoration: BoxDecoration(
            color: isSelected ? AppColors.primary : Colors.transparent,
            borderRadius: BorderRadius.circular(AppSpacing.xxs),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: isSelected ? AppColors.onPrimary : AppColors.textPrimary,
              fontSize: 12,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
      ),
    );
  }
}
