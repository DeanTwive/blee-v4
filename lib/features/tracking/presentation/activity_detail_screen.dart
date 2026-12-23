import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_spacing.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/router/app_router.dart';
import '../../../core/utils/crash_reporter.dart';
import '../../../core/utils/geo_math.dart';
import '../../auth/presentation/auth_providers.dart';
import '../domain/run_history_provider.dart';
import '../domain/run_summary_entity.dart';
import 'widgets/strava_run_map.dart';
import 'widgets/strava_share_dialog.dart';

/// Full-screen Activity Detail Page.
/// Displays interactive route map, runner profile header, hero metrics,
/// secondary telemetry grid, and kilometer splits.
class ActivityDetailScreen extends ConsumerStatefulWidget {
  final RunSummaryEntity run;
  final String runnerName;

  const ActivityDetailScreen({
    super.key,
    required this.run,
    required this.runnerName,
  });

  @override
  ConsumerState<ActivityDetailScreen> createState() => _ActivityDetailScreenState();
}

class _ActivityDetailScreenState extends ConsumerState<ActivityDetailScreen> {
  late RunSummaryEntity _currentRun;
  bool _showPhoto = false;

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

  String _formatDateTime(DateTime dt) {
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
    ];
    const days = [
      'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'
    ];
    final dayName = days[dt.weekday - 1];
    final month = months[dt.month - 1];
    final hour = dt.hour == 0 ? 12 : (dt.hour > 12 ? dt.hour - 12 : dt.hour);
    final minute = dt.minute.toString().padLeft(2, '0');
    final ampm = dt.hour >= 12 ? 'PM' : 'AM';
    return '$dayName, $month ${dt.day}, ${dt.year} at $hour:$minute $ampm';
  }

  List<BreadcrumbPoint> get _effectiveBreadcrumbs => _currentRun.effectiveBreadcrumbs;

  void _shareActivity() {
    StravaShareDialog.show(
      context,
      run: _currentRun,
      runnerName: widget.runnerName,
      initialImageBytes: _currentRun.imageBytes,
    );
  }

  Future<void> _showEditDialog() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surfaceElevated,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppSpacing.radiusXl)),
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
      'elite' => AppColors.safetyOrange,
      _ => AppColors.electricCobaltText,
    };

    final run = _currentRun;
    final activityTitle = run.displayTitle;
    final breadcrumbs = _effectiveBreadcrumbs;
    final hasValidDistance = run.distanceKm > 0.01;
    final formattedPace =
        hasValidDistance ? GeoMath.formatPace(run.avgPaceSecondsPerKm) : '--:--';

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
            icon: const Icon(Icons.edit_rounded, color: AppColors.textPrimary, size: 20),
            onPressed: _showEditDialog,
            tooltip: 'Edit Title & Photo',
          ),
          IconButton(
            icon: const Icon(Icons.ios_share_rounded, color: AppColors.textPrimary, size: 22),
            onPressed: _shareActivity,
            tooltip: 'Share Workout Graphic',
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
                                    borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                                    border: Border.all(color: tierColor.withValues(alpha: 0.4)),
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
                                      fontSize: 11,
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

            // ── Hero Route Map or Workout Photo (Toggleable) ───────────────────
            Stack(
              children: [
                Container(
                  height: 280,
                  width: double.infinity,
                  decoration: BoxDecoration(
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
                        )
                      : StravaRunMap(
                          breadcrumbs: breadcrumbs,
                          isInteractive: true,
                          showLivePuck: false,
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

            // ── 3-Hero Metrics Card ────────────────────────────────────────────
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
                      value: hasValidDistance ? run.distanceKm.toStringAsFixed(2) : '0.00',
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
                      value: GeoMath.formatDuration(run.durationSeconds),
                      unit: '',
                      label: 'TIME',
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
                  const Divider(color: AppColors.surfaceBorder, height: AppSpacing.xl),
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
                          icon: Icons.bolt_rounded,
                          label: 'PEAK KM PACE',
                          value: hasValidDistance &&
                                  run.peakKmPaceSecondsPerKm != null &&
                                  run.peakKmPaceSecondsPerKm! > 0
                              ? '${GeoMath.formatPace(run.peakKmPaceSecondsPerKm!)} /km'
                              : '--:--',
                        ),
                      ),
                    ],
                  ),
                  const Divider(color: AppColors.surfaceBorder, height: AppSpacing.xl),
                  Row(
                    children: [
                      Expanded(
                        child: _StatTile(
                          icon: Icons.timer_rounded,
                          label: 'MOVING TIME',
                          value: GeoMath.formatDuration(
                            run.movingSeconds > 0 ? run.movingSeconds : run.durationSeconds,
                          ),
                        ),
                      ),
                      Expanded(
                        child: _StatTile(
                          icon: Icons.hourglass_bottom_rounded,
                          label: 'ELAPSED TIME',
                          value: GeoMath.formatDuration(run.durationSeconds),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            const SizedBox(height: AppSpacing.md),

            // ── Kilometer Splits Section ───────────────────────────────────────
            _SplitsSection(run: run),

            const SizedBox(height: AppSpacing.xl),

            // ── Primary Action Buttons ──────────────────────────────────────────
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
                icon: const Icon(Icons.share_rounded, size: 20),
                label: const Text(
                  'SHARE WORKOUT',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 14,
                    letterSpacing: 0.5,
                  ),
                ),
                onPressed: _shareActivity,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.textSecondary,
                  side: const BorderSide(color: AppColors.surfaceBorder),
                  minimumSize: const Size.fromHeight(AppSpacing.minTouchTarget),
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                  ),
                ),
                onPressed: _handleBack,
                child: const Text(
                  'BACK TO DASHBOARD',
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

class _EditActivitySheet extends StatefulWidget {
  final RunSummaryEntity run;
  final void Function(RunSummaryEntity updatedRun, {required bool showPhoto}) onRunUpdated;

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
  bool _isPickingPhoto = false;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _draftRun = widget.run;
    _titleController = TextEditingController(text: _draftRun.displayTitle);
  }

  @override
  void dispose() {
    _titleController.dispose();
    super.dispose();
  }

  Future<void> _pickPhoto() async {
    if (_isPickingPhoto) return;
    setState(() {
      _isPickingPhoto = true;
      _errorText = null;
    });
    try {
      final xFile = await _picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 1920,
        maxHeight: 1920,
        imageQuality: 90,
      );
      if (!mounted) return;
      if (xFile != null) {
        final bytes = await xFile.readAsBytes();
        if (!mounted) return;
        final updated = _draftRun.copyWith(imageBytes: bytes);
        setState(() => _draftRun = updated);
        widget.onRunUpdated(updated, showPhoto: true);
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
    final updated = _draftRun.copyWith(clearImage: true);
    setState(() {
      _draftRun = updated;
      _errorText = null;
    });
    widget.onRunUpdated(updated, showPhoto: false);
  }

  void _saveChanges() {
    final updated = _draftRun.copyWith(title: _titleController.text.trim());
    widget.onRunUpdated(updated, showPhoto: updated.hasImage);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.lg,
        MediaQuery.of(context).viewInsets.bottom + AppSpacing.xl,
      ),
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
                icon: const Icon(Icons.close_rounded, color: AppColors.textSecondary),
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
                borderSide: const BorderSide(color: AppColors.surfaceBorder),
              ),
            ),
          ),
          if (_errorText != null) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              _errorText!,
              style: AppTypography.caption.copyWith(color: AppColors.dangerText),
            ),
          ],
          const SizedBox(height: AppSpacing.md),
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
                icon: const Icon(Icons.add_a_photo_rounded, size: 18),
                label: Text(_draftRun.hasImage ? 'Change Photo' : 'Add Photo'),
                onPressed: _isPickingPhoto ? null : _pickPhoto,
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
          const SizedBox(height: AppSpacing.lg),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: AppColors.onPrimary,
                minimumSize: const Size.fromHeight(AppSpacing.minTouchTarget),
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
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
            fontSize: 11,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.8,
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
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.8,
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
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          if (splits.isNotEmpty)
            ...splits.map((split) {
              final rawRatio = split.paceSecondsPerKm > 0
                  ? 600.0 / split.paceSecondsPerKm
                  : 0.0;
              final barValue = rawRatio.isFinite ? rawRatio.clamp(0.0, 1.0) : 0.0;
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    SizedBox(
                      width: 48,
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
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(
                          value: barValue,
                          backgroundColor: AppColors.surfaceElevated,
                          valueColor: AlwaysStoppedAnimation<Color>(
                            split.paceSecondsPerKm <= run.avgPaceSecondsPerKm
                                ? AppColors.primary
                                : AppColors.surfaceBorderLight,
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
                style: AppTypography.caption.copyWith(color: AppColors.textSecondary),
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
