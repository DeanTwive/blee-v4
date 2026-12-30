import 'dart:async';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:screenshot/screenshot.dart';
import 'package:share_plus/share_plus.dart';
import '../../../../core/analytics/analytics_service.dart';
import '../../../../core/constants/app_colors.dart';
import '../../../../core/constants/app_spacing.dart';
import '../../../../core/constants/app_typography.dart';
import '../../../../core/services/privacy_zone_service.dart';
import '../../../../core/utils/crash_reporter.dart';
import '../../../../core/utils/geo_math.dart';
import '../../../../core/utils/local_file_saver.dart';
import '../../domain/run_summary_entity.dart';
import 'strava_run_map.dart';

enum ShareOverlayStyle { minimalSticker, lowerBanner, gradientCard }
enum ShareBackgroundSource { photo, routeMap, darkMinimal }
enum ShareAspectRatio { square, story }

/// Strava-style Graphic Share Studio Dialog.
/// Allows athletes to composite their running metrics (as a floating PNG sticker/overlay)
/// on top of their activity photo, privacy-masked route map, or dark theme canvas.
class StravaShareDialog extends ConsumerStatefulWidget {
  final RunSummaryEntity run;
  final String runnerName;
  final Uint8List? initialImageBytes;

  const StravaShareDialog({
    super.key,
    required this.run,
    required this.runnerName,
    this.initialImageBytes,
  });

  static Future<void> show(
    BuildContext context, {
    required RunSummaryEntity run,
    required String runnerName,
    Uint8List? initialImageBytes,
  }) {
    return showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.85),
      builder: (ctx) => StravaShareDialog(
        run: run,
        runnerName: runnerName,
        initialImageBytes: initialImageBytes ?? run.imageBytes,
      ),
    );
  }

  @override
  ConsumerState<StravaShareDialog> createState() => _StravaShareDialogState();
}

class _StravaShareDialogState extends ConsumerState<StravaShareDialog> {
  final ScreenshotController _screenshotController = ScreenshotController();
  final ImagePicker _picker = ImagePicker();

  late ShareBackgroundSource _bgSource;
  ShareOverlayStyle _overlayStyle = ShareOverlayStyle.minimalSticker;
  ShareAspectRatio _aspectRatio = ShareAspectRatio.square;
  bool _hideStartFinish = true;
  Uint8List? _customPhotoBytes;
  bool _isPickingPhoto = false;
  bool _isSavingLocal = false;
  bool _isExporting = false;

  @override
  void initState() {
    super.initState();
    _customPhotoBytes = widget.initialImageBytes ?? widget.run.imageBytes;
    _bgSource = _customPhotoBytes != null
        ? ShareBackgroundSource.photo
        : ShareBackgroundSource.routeMap;
  }

  Future<void> _pickPhoto(ImageSource source) async {
    if (_isPickingPhoto) return;
    setState(() => _isPickingPhoto = true);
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
        setState(() {
          _customPhotoBytes = bytes;
          _bgSource = ShareBackgroundSource.photo;
        });
      }
    } catch (e, st) {
      AppCrashReporter.recordError(e, st, reason: 'strava_share_pick_photo');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Unable to load image. Please try again.'),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isPickingPhoto = false);
      }
    }
  }

  String get _safeRunIdPrefix {
    final id = widget.run.runId;
    return id.length >= 8 ? id.substring(0, 8) : id;
  }

  Future<void> _saveToLocal() async {
    if (_isSavingLocal || _isExporting) return;
    setState(() => _isSavingLocal = true);
    try {
      final Uint8List? imageBytes = await _screenshotController.capture(
        pixelRatio: 3.0,
      );

      if (imageBytes == null) {
        throw Exception('Failed to generate image capture.');
      }

      final fileName = 'blee_run_$_safeRunIdPrefix.png';
      await saveFileBytesLocally(
        bytes: imageBytes,
        fileName: fileName,
        mimeType: 'image/png',
      );

      unawaited(
        ref.read(analyticsServiceProvider).logEvent(
          'photo_card_saved',
          parameters: {
            'run_id': widget.run.runId,
            'aspect_ratio': _aspectRatio.name,
            'overlay_style': _overlayStyle.name,
            'bg_source': _bgSource.name,
            'privacy_masked': _hideStartFinish ? 1 : 0,
          },
        ),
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
                        ? 'Graphic downloaded to your device!'
                        : 'Saved to device',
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
      AppCrashReporter.recordError(e, st, reason: 'strava_share_save_local');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            backgroundColor: AppColors.surfaceElevated,
            content: Text(
              'Unable to save image. Please try again.',
              style: TextStyle(color: AppColors.dangerText),
            ),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isSavingLocal = false);
      }
    }
  }

  Future<void> _exportAndShare() async {
    if (_isSavingLocal || _isExporting) return;
    setState(() => _isExporting = true);
    try {
      final Uint8List? imageBytes = await _screenshotController.capture(
        pixelRatio: 3.0,
      );

      if (imageBytes == null) {
        throw Exception('Failed to generate image capture.');
      }

      final run = widget.run;
      final effectiveDurationSec =
          run.movingSeconds > 0 ? run.movingSeconds : run.durationSeconds;
      final distStr = run.distanceKm > 0.01
          ? '${run.distanceKm.toStringAsFixed(2)} km'
          : '0.00 km';
      final paceStr = run.distanceKm > 0.01
          ? '${GeoMath.formatPace(run.avgPaceSecondsPerKm)} /km'
          : '--:--';
      final timeStr = GeoMath.formatDuration(effectiveDurationSec);
      final locationPart = run.displayLocation != 'Location Unavailable'
          ? ' in ${run.displayLocation}'
          : '';
      final effortPart = run.rpe != null ? ' · Effort: ${run.rpe}/10' : '';

      final shareText = '🏃 ${run.displayTitle}$locationPart with Blee!\n'
          '📏 $distStr · ⏱ $timeStr · ⚡ $paceStr$effortPart\n'
          '🐝 Every pace belongs. blee.run';

      final xFile = XFile.fromData(
        imageBytes,
        name: 'blee_$_safeRunIdPrefix.png',
        mimeType: 'image/png',
      );

      final result = await SharePlus.instance.share(
        ShareParams(
          files: [xFile],
          text: shareText,
        ),
      );

      if (result.status == ShareResultStatus.success) {
        unawaited(
          ref.read(analyticsServiceProvider).logEvent(
            'photo_card_shared',
            parameters: {
              'run_id': widget.run.runId,
              'aspect_ratio': _aspectRatio.name,
              'overlay_style': _overlayStyle.name,
              'bg_source': _bgSource.name,
              'privacy_masked': _hideStartFinish ? 1 : 0,
            },
          ),
        );
        if (mounted) {
          Navigator.of(context).pop();
        }
      }
    } catch (e, st) {
      AppCrashReporter.recordError(e, st, reason: 'strava_share_export');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Unable to share graphic. Please try again.'),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isExporting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final aspect = _aspectRatio == ShareAspectRatio.story ? (9 / 16) : 1.0;

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      child: Container(
        constraints: const BoxConstraints(maxWidth: 440),
        decoration: BoxDecoration(
          color: AppColors.surfaceBackground,
          borderRadius: BorderRadius.circular(AppSpacing.radiusXl),
          border: Border.all(color: AppColors.surfaceBorder),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // ── Dialog Header ───────────────────────────────────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.md,
                AppSpacing.sm,
                AppSpacing.sm,
                AppSpacing.xs,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.primary,
                            borderRadius:
                                BorderRadius.circular(AppSpacing.radiusSm),
                          ),
                          child: const Text(
                            'BLEE SHARE',
                            style: TextStyle(
                              color: AppColors.onPrimary,
                              fontWeight: FontWeight.w900,
                              fontSize: 10,
                              letterSpacing: 1,
                            ),
                          ),
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        const Flexible(
                          child: Text(
                            'Photo Card Studio',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: AppColors.textPrimary,
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(
                      Icons.close_rounded,
                      color: AppColors.textSecondary,
                      size: 22,
                    ),
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            const Divider(color: AppColors.surfaceBorder, height: 1),

            // ── Scrollable Studio Controls & Canvas ───────────────────────────
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(AppSpacing.md),
                child: Column(
                  children: [
                    // Aspect Ratio Toggle (1:1 Square vs 9:16 Story)
                    Row(
                      children: [
                        Expanded(
                          child: _FilterChipButton(
                            icon: Icons.crop_square_rounded,
                            label: '1:1 Square',
                            isSelected: _aspectRatio == ShareAspectRatio.square,
                            onTap: () => setState(
                              () => _aspectRatio = ShareAspectRatio.square,
                            ),
                          ),
                        ),
                        const SizedBox(width: AppSpacing.xs),
                        Expanded(
                          child: _FilterChipButton(
                            icon: Icons.smartphone_rounded,
                            label: '9:16 Story',
                            isSelected: _aspectRatio == ShareAspectRatio.story,
                            onTap: () => setState(
                              () => _aspectRatio = ShareAspectRatio.story,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.sm),

                    // The Capture Canvas (1:1 Square or 9:16 Story)
                    Center(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight:
                              _aspectRatio == ShareAspectRatio.story ? 400 : 380,
                        ),
                        child: Screenshot(
                          controller: _screenshotController,
                          child: ClipRRect(
                            borderRadius:
                                BorderRadius.circular(AppSpacing.radiusLg),
                            child: AspectRatio(
                              aspectRatio: aspect,
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  _buildBackgroundLayer(),
                                  _buildStatsOverlay(),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),

                    const SizedBox(height: AppSpacing.md),

                    // ── Background Selector Controls ──────────────────────────
                    Row(
                      children: [
                        Expanded(
                          child: _FilterChipButton(
                            icon: Icons.photo_library_rounded,
                            label: 'Photo',
                            isSelected:
                                _bgSource == ShareBackgroundSource.photo,
                            onTap: () {
                              if (_customPhotoBytes == null) {
                                _pickPhoto(ImageSource.gallery);
                              } else {
                                setState(
                                  () => _bgSource = ShareBackgroundSource.photo,
                                );
                              }
                            },
                          ),
                        ),
                        const SizedBox(width: AppSpacing.xs),
                        Expanded(
                          child: _FilterChipButton(
                            icon: Icons.map_rounded,
                            label: 'Map',
                            isSelected:
                                _bgSource == ShareBackgroundSource.routeMap,
                            onTap: () => setState(
                              () => _bgSource = ShareBackgroundSource.routeMap,
                            ),
                          ),
                        ),
                        const SizedBox(width: AppSpacing.xs),
                        Expanded(
                          child: _FilterChipButton(
                            icon: Icons.dark_mode_rounded,
                            label: 'Dark',
                            isSelected:
                                _bgSource == ShareBackgroundSource.darkMinimal,
                            onTap: () => setState(
                              () =>
                                  _bgSource = ShareBackgroundSource.darkMinimal,
                            ),
                          ),
                        ),
                      ],
                    ),

                    const SizedBox(height: AppSpacing.xs),

                    // Privacy Mask Toggle (Home-Address Protection) when Map is active
                    if (_bgSource == ShareBackgroundSource.routeMap) ...[
                      Semantics(
                        toggled: _hideStartFinish,
                        label: 'Hide start and finish 200 meters for privacy',
                        child: InkWell(
                          onTap: () => setState(
                            () => _hideStartFinish = !_hideStartFinish,
                          ),
                          borderRadius:
                              BorderRadius.circular(AppSpacing.radiusMd),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              minHeight: AppSpacing.minTouchTarget,
                            ),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.sm,
                                vertical: AppSpacing.xs,
                              ),
                              decoration: BoxDecoration(
                                color: _hideStartFinish
                                    ? AppColors.primary.withValues(alpha: 0.12)
                                    : AppColors.surfaceElevated,
                                borderRadius:
                                    BorderRadius.circular(AppSpacing.radiusMd),
                                border: Border.all(
                                  color: _hideStartFinish
                                      ? AppColors.primary.withValues(alpha: 0.5)
                                      : AppColors.surfaceBorder,
                                ),
                              ),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                    _hideStartFinish
                                        ? Icons.shield_rounded
                                        : Icons.shield_outlined,
                                    size: 16,
                                    color: _hideStartFinish
                                        ? AppColors.primary
                                        : AppColors.textSecondary,
                                  ),
                                  const SizedBox(width: AppSpacing.xs),
                                  Flexible(
                                    child: Text(
                                      'Hide start & finish (200m)',
                                      style: TextStyle(
                                        color: _hideStartFinish
                                            ? AppColors.primary
                                            : AppColors.textSecondary,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  const SizedBox(width: AppSpacing.xs),
                                  Icon(
                                    _hideStartFinish
                                        ? Icons.check_circle_rounded
                                        : Icons.radio_button_unchecked_rounded,
                                    size: 16,
                                    color: _hideStartFinish
                                        ? AppColors.primary
                                        : AppColors.textSecondary,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                    ],

                    // Photo Action Strip (if photo mode active, >= 48dp targets)
                    if (_bgSource == ShareBackgroundSource.photo) ...[
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          TextButton.icon(
                            style: TextButton.styleFrom(
                              foregroundColor: AppColors.primary,
                              minimumSize: const Size(
                                AppSpacing.minTouchTarget,
                                AppSpacing.minTouchTarget,
                              ),
                            ),
                            icon: const Icon(
                              Icons.add_photo_alternate_rounded,
                              size: 18,
                            ),
                            label: Text(
                              _customPhotoBytes != null
                                  ? 'Change Photo'
                                  : 'Select Photo',
                            ),
                            onPressed: _isPickingPhoto
                                ? null
                                : () => _pickPhoto(ImageSource.gallery),
                          ),
                          if (!kIsWeb) ...[
                            const SizedBox(width: AppSpacing.xs),
                            TextButton.icon(
                              style: TextButton.styleFrom(
                                foregroundColor: AppColors.textSecondary,
                                minimumSize: const Size(
                                  AppSpacing.minTouchTarget,
                                  AppSpacing.minTouchTarget,
                                ),
                              ),
                              icon:
                                  const Icon(Icons.camera_alt_rounded, size: 18),
                              label: const Text('Camera'),
                              onPressed: _isPickingPhoto
                                  ? null
                                  : () => _pickPhoto(ImageSource.camera),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: AppSpacing.xs),
                    ],

                    // ── Overlay Style Presets ─────────────────────────────────
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.sm,
                        vertical: AppSpacing.xxs,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.surfaceElevated,
                        borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                        border: Border.all(color: AppColors.surfaceBorder),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceAround,
                        children: [
                          _OverlayStyleTab(
                            title: 'Sticker',
                            isSelected:
                                _overlayStyle == ShareOverlayStyle.minimalSticker,
                            onTap: () => setState(
                              () => _overlayStyle =
                                  ShareOverlayStyle.minimalSticker,
                            ),
                          ),
                          _OverlayStyleTab(
                            title: 'Banner',
                            isSelected:
                                _overlayStyle == ShareOverlayStyle.lowerBanner,
                            onTap: () => setState(
                              () =>
                                  _overlayStyle = ShareOverlayStyle.lowerBanner,
                            ),
                          ),
                          _OverlayStyleTab(
                            title: 'Card',
                            isSelected:
                                _overlayStyle == ShareOverlayStyle.gradientCard,
                            onTap: () => setState(
                              () =>
                                  _overlayStyle = ShareOverlayStyle.gradientCard,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // ── Dialog Bottom Actions (Save Image & Share) ────────────────────
            Padding(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        foregroundColor: AppColors.onPrimary,
                        minimumSize:
                            const Size.fromHeight(AppSpacing.minTouchTarget),
                        padding:
                            const EdgeInsets.symmetric(vertical: AppSpacing.md),
                        shape: RoundedRectangleBorder(
                          borderRadius:
                              BorderRadius.circular(AppSpacing.radiusMd),
                        ),
                        elevation: 3,
                      ),
                      icon: _isSavingLocal
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: AppColors.onPrimary,
                              ),
                            )
                          : const Icon(Icons.download_rounded, size: 20),
                      label: Text(
                        _isSavingLocal ? 'SAVING...' : 'SAVE IMAGE',
                        style: const TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 13,
                          letterSpacing: 0.8,
                        ),
                      ),
                      onPressed:
                          (_isSavingLocal || _isExporting) ? null : _saveToLocal,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    flex: 2,
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.textPrimary,
                        backgroundColor: AppColors.surfaceElevated,
                        side: const BorderSide(
                          color: AppColors.surfaceBorderLight,
                        ),
                        minimumSize:
                            const Size.fromHeight(AppSpacing.minTouchTarget),
                        padding:
                            const EdgeInsets.symmetric(vertical: AppSpacing.md),
                        shape: RoundedRectangleBorder(
                          borderRadius:
                              BorderRadius.circular(AppSpacing.radiusMd),
                        ),
                      ),
                      icon: _isExporting
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: AppColors.primary,
                              ),
                            )
                          : const Icon(Icons.share_rounded, size: 18),
                      label: Text(
                        _isExporting ? 'SHARING...' : 'SHARE',
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 13,
                          letterSpacing: 0.5,
                        ),
                      ),
                      onPressed: (_isSavingLocal || _isExporting)
                          ? null
                          : _exportAndShare,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDarkMinimalCanvas() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppColors.surfaceHeroStart, AppColors.surfaceBackground],
        ),
      ),
    );
  }

  // ── Background Layer Builder ────────────────────────────────────────────────
  Widget _buildBackgroundLayer() {
    switch (_bgSource) {
      case ShareBackgroundSource.photo:
        if (_customPhotoBytes != null) {
          return Image.memory(
            _customPhotoBytes!,
            fit: BoxFit.cover,
            errorBuilder: (context, error, stackTrace) {
              return Container(
                color: AppColors.surfaceHeroStart,
                alignment: Alignment.center,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.broken_image_outlined,
                      color: AppColors.textSecondary,
                      size: 36,
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      'Unable to display photo',
                      style: AppTypography.caption
                          .copyWith(color: AppColors.textSecondary),
                    ),
                  ],
                ),
              );
            },
          );
        }
        return Container(
          color: AppColors.surfaceHeroStart,
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.add_a_photo_outlined,
                  color: AppColors.primary,
                  size: 40,
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  'Tap below to select photo',
                  style: AppTypography.caption
                      .copyWith(color: AppColors.textSecondary),
                ),
              ],
            ),
          ),
        );

      case ShareBackgroundSource.routeMap:
        final maskedBreadcrumbs = PrivacyZoneService.maskRoute(
          widget.run.effectiveBreadcrumbs,
          trimMeters: _hideStartFinish
              ? PrivacyZoneService.defaultTrimMeters
              : 0.0,
        );
        if (maskedBreadcrumbs.isEmpty) {
          return _buildDarkMinimalCanvas();
        }
        return StravaRunMap(
          breadcrumbs: maskedBreadcrumbs,
          isInteractive: false,
          showLivePuck: false,
          hideStartEndPins: _hideStartFinish,
          routeColor: AppColors.primary,
        );

      case ShareBackgroundSource.darkMinimal:
        return _buildDarkMinimalCanvas();
    }
  }

  Widget _buildEffortBadge(Color accent, {bool compact = false}) {
    final rpe = widget.run.rpe;
    if (rpe == null) return const SizedBox.shrink();
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 7 : 9,
        vertical: compact ? 3 : 4,
      ),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(AppSpacing.radiusFull),
        border: Border.all(color: accent.withValues(alpha: 0.55)),
      ),
      child: Text(
        'RPE $rpe/10',
        style: TextStyle(
          color: accent,
          fontSize: compact ? 10 : 11,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.4,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }

  // ── Stats Overlay Sticker Builder (Above the image) ──────────────────────────
  Widget _buildStatsOverlay() {
    final run = widget.run;
    final hasValidDistance = run.distanceKm > 0.01;
    final effectiveDurationSec =
        run.movingSeconds > 0 ? run.movingSeconds : run.durationSeconds;
    final distStr =
        hasValidDistance ? run.distanceKm.toStringAsFixed(2) : '0.00';
    final paceStr =
        hasValidDistance ? GeoMath.formatPace(run.avgPaceSecondsPerKm) : '--:--';
    final timeStr = GeoMath.formatDuration(effectiveDurationSec);
    final title = run.displayTitle;
    const effectiveAccent = AppColors.primary;

    switch (_overlayStyle) {
      // 1. Minimal Transparent Sticker (Floating directly on image/map)
      case ShareOverlayStyle.minimalSticker:
        return Stack(
          children: [
            Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withValues(alpha: 0.55),
                    Colors.transparent,
                    Colors.black.withValues(alpha: 0.78),
                  ],
                  stops: const [0.0, 0.40, 1.0],
                ),
              ),
            ),

            // Top Header: Blee Badge & Runner Pill
            Positioned(
              top: 16,
              left: 16,
              right: 16,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: effectiveAccent,
                      borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                      boxShadow: [
                        BoxShadow(
                          color: effectiveAccent.withValues(alpha: 0.4),
                          blurRadius: 8,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    child: const Text(
                      '🐝 BLEE',
                      style: TextStyle(
                        color: AppColors.onPrimary,
                        fontWeight: FontWeight.w900,
                        fontSize: 12,
                        letterSpacing: 1.2,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Flexible(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.65),
                        borderRadius:
                            BorderRadius.circular(AppSpacing.radiusFull),
                        border: Border.all(color: Colors.white24),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.4),
                            blurRadius: 8,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.directions_run_rounded,
                            color: effectiveAccent,
                            size: 14,
                          ),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              widget.runnerName.toUpperCase(),
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w800,
                                fontSize: 11,
                                letterSpacing: 0.5,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // Bottom Floating Stats + Effort Badge + blee.run Watermark
            Positioned(
              bottom: 16,
              left: 16,
              right: 16,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 19,
                            fontWeight: FontWeight.w900,
                            letterSpacing: -0.3,
                            shadows: [
                              Shadow(
                                color: Colors.black,
                                blurRadius: 10,
                                offset: Offset(0, 2),
                              ),
                            ],
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (run.rpe != null) ...[
                        const SizedBox(width: AppSpacing.xs),
                        _buildEffortBadge(effectiveAccent, compact: true),
                      ],
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: _StickerMetric(
                          value: distStr,
                          unit: 'km',
                          label: 'DISTANCE',
                          highlightColor: effectiveAccent,
                          fontSize: 17,
                        ),
                      ),
                      Expanded(
                        child: _StickerMetric(
                          value: paceStr,
                          unit: hasValidDistance ? '/km' : '',
                          label: 'PACE',
                          highlightColor: effectiveAccent,
                          fontSize: 17,
                        ),
                      ),
                      Expanded(
                        child: _StickerMetric(
                          value: timeStr,
                          unit: '',
                          label: 'TIME',
                          highlightColor: effectiveAccent,
                          fontSize: 17,
                        ),
                      ),
                      if (run.elevationGainMeters > 0)
                        Expanded(
                          child: _StickerMetric(
                            value: '+${run.elevationGainMeters.round()}',
                            unit: 'm',
                            label: 'ELEV',
                            highlightColor: effectiveAccent,
                            fontSize: 17,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Align(
                    alignment: Alignment.centerRight,
                    child: Text(
                      'blee.run',
                      style: TextStyle(
                        color: Colors.white70,
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.0,
                        shadows: [
                          Shadow(
                            color: Colors.black,
                            blurRadius: 6,
                            offset: Offset(0, 1),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );

      // 2. Lower Frosted Glass Banner Overlay
      case ShareOverlayStyle.lowerBanner:
        return Stack(
          children: [
            Positioned(
              top: 14,
              left: 14,
              right: 14,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: effectiveAccent,
                      borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                    ),
                    child: const Text(
                      '🐝 BLEE',
                      style: TextStyle(
                        color: AppColors.onPrimary,
                        fontWeight: FontWeight.w900,
                        fontSize: 11,
                        letterSpacing: 1.0,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Flexible(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.6),
                        borderRadius:
                            BorderRadius.circular(AppSpacing.radiusFull),
                        border: Border.all(color: Colors.white24),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.directions_run_rounded,
                            size: 12,
                            color: effectiveAccent,
                          ),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              widget.runnerName.toUpperCase(),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // Bottom Frosted Card Banner
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: ClipRRect(
                child: BackdropFilter(
                  filter: ui.ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                    decoration: BoxDecoration(
                      color: AppColors.surfaceBackground.withValues(alpha: 0.88),
                      border: Border(
                        top: BorderSide(
                          color: effectiveAccent.withValues(alpha: 0.6),
                          width: 2,
                        ),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                title,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: -0.2,
                                ),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (run.rpe != null) ...[
                              const SizedBox(width: AppSpacing.xs),
                              _buildEffortBadge(effectiveAccent, compact: true),
                            ],
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: _StickerMetric(
                                value: distStr,
                                unit: 'km',
                                label: 'DISTANCE',
                                highlightColor: effectiveAccent,
                                fontSize: 16,
                              ),
                            ),
                            Container(width: 1, height: 28, color: Colors.white24),
                            Expanded(
                              child: _StickerMetric(
                                value: paceStr,
                                unit: hasValidDistance ? '/km' : '',
                                label: 'AVG PACE',
                                highlightColor: effectiveAccent,
                                fontSize: 16,
                              ),
                            ),
                            Container(width: 1, height: 28, color: Colors.white24),
                            Expanded(
                              child: _StickerMetric(
                                value: timeStr,
                                unit: '',
                                label: 'TIME',
                                highlightColor: effectiveAccent,
                                fontSize: 16,
                              ),
                            ),
                            if (run.elevationGainMeters > 0) ...[
                              Container(
                                width: 1,
                                height: 28,
                                color: Colors.white24,
                              ),
                              Expanded(
                                child: _StickerMetric(
                                  value: '+${run.elevationGainMeters.round()}',
                                  unit: 'm',
                                  label: 'ELEV',
                                  highlightColor: effectiveAccent,
                                  fontSize: 16,
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 6),
                        const Align(
                          alignment: Alignment.centerRight,
                          child: Text(
                            'blee.run',
                            style: TextStyle(
                              color: AppColors.textSecondary,
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1.0,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        );

      // 3. Floating Modern Card Overlay
      case ShareOverlayStyle.gradientCard:
        return Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
              child: BackdropFilter(
                filter: ui.ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                child: Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceBackground.withValues(alpha: 0.86),
                    borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
                    border: Border.all(
                      color: effectiveAccent.withValues(alpha: 0.45),
                      width: 1.5,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.65),
                        blurRadius: 20,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text('🐝', style: TextStyle(fontSize: 16)),
                              SizedBox(width: 6),
                              Text(
                                'BLEE',
                                style: TextStyle(
                                  color: effectiveAccent,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: 1.2,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(width: AppSpacing.xs),
                          Flexible(
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(
                                  AppSpacing.radiusFull,
                                ),
                                border: Border.all(color: Colors.white12),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.directions_run_rounded,
                                    size: 12,
                                    color: effectiveAccent,
                                  ),
                                  const SizedBox(width: 4),
                                  Flexible(
                                    child: Text(
                                      widget.runnerName.toUpperCase(),
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 10,
                                        fontWeight: FontWeight.w800,
                                        letterSpacing: 0.5,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Text(
                        title,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 17,
                          fontWeight: FontWeight.w900,
                          letterSpacing: -0.3,
                        ),
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (run.rpe != null) ...[
                        const SizedBox(height: 6),
                        _buildEffortBadge(effectiveAccent, compact: true),
                      ],
                      const SizedBox(height: 8),
                      Container(
                        height: 1.5,
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: [
                              Colors.transparent,
                              effectiveAccent.withValues(alpha: 0.6),
                              Colors.transparent,
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: _StickerMetric(
                              value: distStr,
                              unit: 'km',
                              label: 'DISTANCE',
                              highlightColor: effectiveAccent,
                              fontSize: 17,
                            ),
                          ),
                          Expanded(
                            child: _StickerMetric(
                              value: paceStr,
                              unit: hasValidDistance ? '/km' : '',
                              label: 'PACE',
                              highlightColor: effectiveAccent,
                              fontSize: 17,
                            ),
                          ),
                          Expanded(
                            child: _StickerMetric(
                              value: timeStr,
                              unit: '',
                              label: 'TIME',
                              highlightColor: effectiveAccent,
                              fontSize: 17,
                            ),
                          ),
                          if (run.elevationGainMeters > 0)
                            Expanded(
                              child: _StickerMetric(
                                value: '+${run.elevationGainMeters.round()}',
                                unit: 'm',
                                label: 'ELEV',
                                highlightColor: effectiveAccent,
                                fontSize: 17,
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      const Text(
                        'blee.run',
                        style: TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1.0,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
    }
  }
}

class _StickerMetric extends StatelessWidget {
  final String value;
  final String unit;
  final String label;
  final Color? highlightColor;
  final double fontSize;

  const _StickerMetric({
    required this.value,
    required this.unit,
    required this.label,
    this.highlightColor,
    this.fontSize = 20,
  });

  @override
  Widget build(BuildContext context) {
    final accent = highlightColor ?? AppColors.primary;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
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
                style: TextStyle(
                  color: Colors.white,
                  fontSize: fontSize,
                  fontWeight: FontWeight.w900,
                  letterSpacing: -0.5,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  shadows: const [
                    Shadow(
                      color: Colors.black,
                      blurRadius: 6,
                      offset: Offset(0, 2),
                    ),
                  ],
                ),
              ),
              if (unit.isNotEmpty) ...[
                const SizedBox(width: 2),
                Text(
                  unit,
                  style: TextStyle(
                    color: accent,
                    fontSize: (fontSize * 0.58).clamp(10.0, 14.0),
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ],
          ),
        ),
        Text(
          label,
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.78),
            fontSize: 9,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.8,
            shadows: const [
              Shadow(color: Colors.black, blurRadius: 4, offset: Offset(0, 1)),
            ],
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
        ),
      ],
    );
  }
}

class _FilterChipButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool isSelected;
  final VoidCallback onTap;

  const _FilterChipButton({
    required this.icon,
    required this.label,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: AppSpacing.minTouchTarget),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
          decoration: BoxDecoration(
            color: isSelected
                ? AppColors.primary.withValues(alpha: 0.15)
                : AppColors.surfaceElevated,
            borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
            border: Border.all(
              color: isSelected ? AppColors.primary : AppColors.surfaceBorder,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 16,
                color: isSelected ? AppColors.primary : AppColors.textSecondary,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  style: TextStyle(
                    color:
                        isSelected ? AppColors.primary : AppColors.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OverlayStyleTab extends StatelessWidget {
  final String title;
  final bool isSelected;
  final VoidCallback onTap;

  const _OverlayStyleTab({
    required this.title,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: AppSpacing.minTouchTarget,
          minWidth: AppSpacing.minTouchTarget,
        ),
        child: Container(
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
          child: Text(
            title,
            style: TextStyle(
              color: isSelected ? AppColors.primary : AppColors.textSecondary,
              fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
              fontSize: 12,
            ),
          ),
        ),
      ),
    );
  }
}
