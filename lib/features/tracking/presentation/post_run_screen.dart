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
import '../../../core/widgets/bouncy_pressable.dart';
import '../../auth/presentation/auth_providers.dart';
import '../../run_receipt/presentation/run_receipt_notifier.dart';
import '../../run_receipt/presentation/run_receipt_widget.dart';
import '../domain/run_history_provider.dart';
import '../domain/run_summary_entity.dart';
import 'tracking_notifier.dart';
import 'widgets/strava_run_map.dart';
import 'widgets/strava_share_dialog.dart';

class PostRunScreen extends ConsumerStatefulWidget {
  final RunSummaryEntity summary;
  const PostRunScreen({super.key, required this.summary});

  @override
  ConsumerState<PostRunScreen> createState() => _PostRunScreenState();
}

class _PostRunScreenState extends ConsumerState<PostRunScreen> {
  late final TextEditingController _titleController;
  final ScreenshotController _receiptController = ScreenshotController();
  final ImagePicker _picker = ImagePicker();

  Uint8List? _photoBytes;
  int? _selectedRpe;
  String? _bodyFeel; // 'good' | 'sore' | 'pain'
  bool _isPickingPhoto = false;
  bool _isDiscarded = false;

  @override
  void initState() {
    super.initState();
    _titleController = TextEditingController(text: widget.summary.displayTitle);
    _photoBytes = widget.summary.imageBytes;
    // Honest nullable RPE — never fabricate a default RPE of 5.
    _selectedRpe = widget.summary.rpe;
    _bodyFeel = widget.summary.bodyFeel;

    // Auto-save completed run with authentic unfabricated fields
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _isDiscarded) return;
      _saveCurrentRun();
    });
  }

  @override
  void dispose() {
    _titleController.dispose();
    super.dispose();
  }

  RunSummaryEntity get _currentSummary => widget.summary.copyWith(
        rpe: _selectedRpe,
        bodyFeel: _bodyFeel,
        clearBodyFeel: _bodyFeel == null,
        title: _titleController.text.trim(),
        imageBytes: _photoBytes,
      );

  void _saveCurrentRun() {
    if (_isDiscarded) return;
    ref.read(runHistoryNotifierProvider.notifier).addRun(_currentSummary);
  }

  void _saveAndExitToHome() {
    _saveCurrentRun();
    ref.read(trackingNotifierProvider.notifier).resetToIdle();
    context.go(Routes.home);
  }

  void _showPhotoSourceSheet() {
    if (_isPickingPhoto) return;
    if (kIsWeb) {
      _pickPhoto(ImageSource.gallery);
      return;
    }

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surfaceElevated,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(AppSpacing.radiusXl)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Add Workout Photo',
                style: AppTypography.titleMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: AppSpacing.md),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  foregroundColor: AppColors.onPrimary,
                  minimumSize: const Size.fromHeight(AppSpacing.minTouchTarget),
                ),
                icon: const Icon(Icons.camera_alt_rounded, size: 20),
                label: const Text(
                  'Take Photo with Camera',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
                onPressed: () {
                  Navigator.of(ctx).pop();
                  _pickPhoto(ImageSource.camera);
                },
              ),
              const SizedBox(height: AppSpacing.sm),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.textPrimary,
                  side: const BorderSide(color: AppColors.surfaceBorderLight),
                  minimumSize: const Size.fromHeight(AppSpacing.minTouchTarget),
                ),
                icon: const Icon(Icons.photo_library_rounded, size: 20),
                label: const Text(
                  'Choose from Gallery',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                onPressed: () {
                  Navigator.of(ctx).pop();
                  _pickPhoto(ImageSource.gallery);
                },
              ),
            ],
          ),
        ),
      ),
    );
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
          _photoBytes = bytes;
        });
        _saveCurrentRun();
      }
    } catch (e, st) {
      AppCrashReporter.recordError(e, st, reason: 'post_run_pick_photo');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Unable to load photo. Please try again.'),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isPickingPhoto = false);
      }
    }
  }

  void _removePhoto() {
    setState(() {
      _photoBytes = null;
    });
    if (_isDiscarded) return;
    ref.read(runHistoryNotifierProvider.notifier).addRun(
          widget.summary.copyWith(
            rpe: _selectedRpe,
            bodyFeel: _bodyFeel,
            clearBodyFeel: _bodyFeel == null,
            title: _titleController.text.trim(),
            clearImage: true,
          ),
        );
  }

  void _onRpeChanged(int rpe) {
    HapticFeedback.selectionClick();
    setState(() => _selectedRpe = rpe);
    _saveCurrentRun();
  }

  void _onBodyFeelToggled(String feel) {
    HapticFeedback.selectionClick();
    setState(() {
      _bodyFeel = _bodyFeel == feel ? null : feel;
    });
    _saveCurrentRun();
  }

  void _openStravaShare() {
    _saveCurrentRun();
    final runnerName =
        ref.read(currentProfileProvider).value?.displayName ?? 'Runner';
    StravaShareDialog.show(
      context,
      run: _currentSummary,
      runnerName: runnerName,
      initialImageBytes: _photoBytes,
    );
  }

  Future<void> _shareReceipt() async {
    _saveCurrentRun();
    final finalSummary = _currentSummary;
    await ref.read(runReceiptNotifierProvider.notifier).shareReceipt(
          finalSummary,
          controller: _receiptController,
        );
  }

  void _confirmDiscard(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: AppColors.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
          side: const BorderSide(color: AppColors.surfaceBorder),
        ),
        title: const Text(
          'Discard Activity?',
          style: TextStyle(
            color: AppColors.textPrimary,
            fontWeight: FontWeight.w900,
            fontSize: 18,
          ),
        ),
        content: const Text(
          'Are you sure you want to discard this run? It will be permanently removed and not saved to your profile.',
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
              'KEEP ACTIVITY',
              style: TextStyle(
                color: AppColors.textSecondary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.of(dialogCtx).pop();
              _isDiscarded = true;
              ref
                  .read(runHistoryNotifierProvider.notifier)
                  .removeRun(widget.summary.runId);
              ref.read(trackingNotifierProvider.notifier).resetToIdle();
              context.go(Routes.home);
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('Activity discarded'),
                  duration: Duration(seconds: 2),
                ),
              );
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.dangerFill,
              foregroundColor: Colors.white,
              minimumSize: const Size(112, AppSpacing.minTouchTarget),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
              ),
            ),
            child: const Text(
              'DISCARD',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final summary = widget.summary;
    final receiptState = ref.watch(runReceiptNotifierProvider);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final showRecoveryBanner =
        (_selectedRpe ?? 0) >= 8 || _bodyFeel == 'pain';

    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop && !_isDiscarded) {
          _saveCurrentRun();
          ref.read(trackingNotifierProvider.notifier).resetToIdle();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: false,
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.sm,
                  vertical: AppSpacing.xxs,
                ),
                decoration: BoxDecoration(
                  color: AppColors.primary,
                  borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                ),
                child: const Text(
                  '🐝 BLEE',
                  style: TextStyle(
                    color: AppColors.onPrimary,
                    fontWeight: FontWeight.w900,
                    fontSize: 13,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              const Flexible(
                child: Text(
                  'Run Complete',
                  style: AppTypography.titleMedium,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              style: TextButton.styleFrom(
                minimumSize: const Size(64, AppSpacing.minTouchTarget),
              ),
              onPressed: _saveAndExitToHome,
              child: const Text(
                'Done',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        body: SingleChildScrollView(
          padding: AppSpacing.screenPadding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── 1. ABOVE THE FOLD: Celebratory Hero Stats ────────────────────
              _RunStatRow(summary: summary),
              const SizedBox(height: AppSpacing.lg),

              // ── 2. 1-Tap RPE Effort Check-In (Borg CR-10 Talk Test) ──────────
              Container(
                padding: AppSpacing.paddingMd,
                decoration: BoxDecoration(
                  color: AppColors.surfaceElevated,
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
                          'How hard did that feel?',
                          style: AppTypography.titleMedium,
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.sm,
                            vertical: AppSpacing.xxs,
                          ),
                          decoration: BoxDecoration(
                            color: _rpeColor(_selectedRpe).withValues(alpha: 0.14),
                            borderRadius:
                                BorderRadius.circular(AppSpacing.radiusFull),
                            border: Border.all(
                              color:
                                  _rpeColor(_selectedRpe).withValues(alpha: 0.45),
                            ),
                          ),
                          child: Text(
                            _selectedRpe != null
                                ? 'RPE $_selectedRpe / 10'
                                : 'Optional',
                            style: TextStyle(
                              color: _rpeColor(_selectedRpe),
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.xxs),
                    Text(
                      _rpeTalkTestLabel(_selectedRpe),
                      style: AppTypography.bodyMedium.copyWith(
                        color: _rpeColor(_selectedRpe),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    _RpeSlider(
                      value: _selectedRpe,
                      onChanged: _onRpeChanged,
                    ),

                    const SizedBox(height: AppSpacing.md),
                    const Divider(color: AppColors.surfaceBorder, height: 1),
                    const SizedBox(height: AppSpacing.md),

                    // ── 3. Optional 3-Chip Body Check ──────────────────────────
                    const Text(
                      'BODY CHECK (OPTIONAL)',
                      style: AppTypography.sectionHeader,
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Wrap(
                      spacing: AppSpacing.xs,
                      runSpacing: AppSpacing.xs,
                      children: [
                        _BodyCheckChip(
                          label: 'Felt Good',
                          icon: Icons.check_circle_outline_rounded,
                          isSelected: _bodyFeel == 'good',
                          accentColor: AppColors.success,
                          onTap: () => _onBodyFeelToggled('good'),
                        ),
                        _BodyCheckChip(
                          label: 'Sore or Heavy',
                          icon: Icons.fitness_center_rounded,
                          isSelected: _bodyFeel == 'sore',
                          accentColor: AppColors.warning,
                          onTap: () => _onBodyFeelToggled('sore'),
                        ),
                        _BodyCheckChip(
                          label: 'Sharp Pain',
                          icon: Icons.health_and_safety_rounded,
                          isSelected: _bodyFeel == 'pain',
                          accentColor: AppColors.safetyOrangeText,
                          onTap: () => _onBodyFeelToggled('pain'),
                        ),
                      ],
                    ),

                    if (showRecoveryBanner) ...[
                      const SizedBox(height: AppSpacing.md),
                      Semantics(
                        liveRegion: true,
                        child: Container(
                          padding: AppSpacing.paddingSm,
                          decoration: BoxDecoration(
                            color: AppColors.safetyOrangeText.withValues(alpha: 0.12),
                            borderRadius:
                                BorderRadius.circular(AppSpacing.radiusMd),
                            border: Border.all(
                              color: AppColors.safetyOrangeText.withValues(alpha: 0.45),
                            ),
                          ),
                          child: const Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                Icons.favorite_outline_rounded,
                                color: AppColors.safetyOrangeText,
                                size: 20,
                              ),
                              SizedBox(width: AppSpacing.sm),
                              Expanded(
                                child: Text(
                                  'Big effort — prioritize hydration, sleep, and an easy or rest day next. Feel sharp pain or dizziness? Stop and rest. Not medical advice.',
                                  style: TextStyle(
                                    color: AppColors.textPrimary,
                                    fontSize: 13,
                                    height: 1.4,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),

              const SizedBox(height: AppSpacing.xl),

              // ── 4. Run Receipt Preview ───────────────────────────────────────
              const Text('YOUR RUN RECEIPT', style: AppTypography.sectionHeader),
              const SizedBox(height: AppSpacing.sm),
              TweenAnimationBuilder<double>(
                tween: Tween<double>(
                  begin: disableAnimations ? 1.0 : 0.94,
                  end: 1.0,
                ),
                duration: disableAnimations
                    ? Duration.zero
                    : const Duration(milliseconds: 280),
                curve: Curves.easeOutCubic,
                builder: (context, value, child) {
                  final opacity = disableAnimations
                      ? 1.0
                      : ((value - 0.94) / 0.06).clamp(0.0, 1.0);
                  return Opacity(
                    opacity: opacity,
                    child: Transform.scale(
                      scale: value,
                      child: child,
                    ),
                  );
                },
                child: RunReceiptWidget(
                  summary: _currentSummary,
                  controller: _receiptController,
                ),
              ),

              if (receiptState.errorMessage != null) ...[
                const SizedBox(height: AppSpacing.sm),
                Center(
                  child: Text(
                    receiptState.errorMessage!,
                    style: AppTypography.bodyMedium.copyWith(
                      color: AppColors.dangerText,
                    ),
                    textAlign: TextAlign.center,
                  ),
                ),
              ],

              const SizedBox(height: AppSpacing.lg),

              // ── 5. Primary CTA: Share Run Receipt ────────────────────────────
              BouncyPressable(
                child: SizedBox(
                  width: double.infinity,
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
                      elevation: 4,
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
                        : const Icon(Icons.receipt_long_rounded, size: 20),
                    label: Text(
                      receiptState.isSharing
                          ? 'PREPARING RECEIPT...'
                          : 'SHARE RUN RECEIPT',
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 14,
                        letterSpacing: 0.8,
                      ),
                    ),
                    onPressed: receiptState.isSharing ? null : _shareReceipt,
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),

              // ── 6. Secondary CTA: Customize Photo Card ───────────────────────
              BouncyPressable(
                child: SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.textPrimary,
                      side: const BorderSide(color: AppColors.surfaceBorderLight),
                      minimumSize:
                          const Size.fromHeight(AppSpacing.minTouchTarget),
                      padding:
                          const EdgeInsets.symmetric(vertical: AppSpacing.md),
                      shape: RoundedRectangleBorder(
                        borderRadius:
                            BorderRadius.circular(AppSpacing.radiusMd),
                      ),
                    ),
                    icon: const Icon(Icons.photo_filter_rounded, size: 20),
                    label: const Text(
                      'Customize Photo Card',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                      ),
                    ),
                    onPressed: _openStravaShare,
                  ),
                ),
              ),

              const SizedBox(height: AppSpacing.xxl),

              // ── BELOW THE FOLD: Activity Title, Photo, Route Map, Splits ─────
              Container(
                padding: AppSpacing.paddingMd,
                decoration: BoxDecoration(
                  color: AppColors.surfaceElevated,
                  borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
                  border: Border.all(color: AppColors.surfaceBorder),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'ACTIVITY TITLE',
                      style: AppTypography.sectionHeader,
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    TextField(
                      controller: _titleController,
                      maxLength: 80,
                      textInputAction: TextInputAction.done,
                      style: const TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                      decoration: const InputDecoration(
                        hintText: 'e.g. Morning 5K around the park',
                        hintStyle: TextStyle(
                          color: AppColors.textTertiary,
                        ),
                        isDense: true,
                        counterStyle: AppTypography.caption,
                        contentPadding: EdgeInsets.symmetric(vertical: 6),
                        border: InputBorder.none,
                        suffixIcon: Icon(
                          Icons.edit_rounded,
                          color: AppColors.primary,
                          size: 18,
                        ),
                      ),
                      onChanged: (_) => setState(() {}),
                      onEditingComplete: () {
                        _saveCurrentRun();
                        FocusScope.of(context).unfocus();
                      },
                      onSubmitted: (_) => _saveCurrentRun(),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: AppSpacing.md),

              // ── Photo Attachment Card ────────────────────────────────────────
              Container(
                padding: AppSpacing.paddingMd,
                decoration: BoxDecoration(
                  color: AppColors.surfaceElevated,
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
                          'PHOTOS & MEMORIES',
                          style: AppTypography.sectionHeader,
                        ),
                        if (_photoBytes != null)
                          TextButton(
                            style: TextButton.styleFrom(
                              foregroundColor: AppColors.dangerText,
                              minimumSize: const Size(
                                AppSpacing.minTouchTarget,
                                AppSpacing.minTouchTarget,
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.sm,
                              ),
                            ),
                            onPressed: _removePhoto,
                            child: const Text(
                              'Remove',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    if (_photoBytes != null) ...[
                      Stack(
                        children: [
                          ClipRRect(
                            borderRadius:
                                BorderRadius.circular(AppSpacing.radiusMd),
                            child: Image.memory(
                              _photoBytes!,
                              height: 190,
                              width: double.infinity,
                              fit: BoxFit.cover,
                              errorBuilder: (context, error, stackTrace) {
                                return Container(
                                  height: 190,
                                  width: double.infinity,
                                  color: AppColors.surfaceBase,
                                  alignment: Alignment.center,
                                  child: const Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.broken_image_outlined,
                                        color: AppColors.textSecondary,
                                        size: 32,
                                      ),
                                      SizedBox(height: AppSpacing.xs),
                                      Text(
                                        'Unable to display photo',
                                        style: AppTypography.caption,
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ),
                          Positioned(
                            bottom: AppSpacing.sm,
                            right: AppSpacing.sm,
                            child: ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor:
                                    Colors.black.withValues(alpha: 0.8),
                                foregroundColor: Colors.white,
                                minimumSize: const Size(
                                  AppSpacing.minTouchTarget,
                                  AppSpacing.minTouchTarget,
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: AppSpacing.sm,
                                  vertical: AppSpacing.xs,
                                ),
                              ),
                              icon: const Icon(
                                Icons.photo_library_rounded,
                                size: 16,
                              ),
                              label: const Text(
                                'Change',
                                style: TextStyle(fontSize: 12),
                              ),
                              onPressed:
                                  _isPickingPhoto ? null : _showPhotoSourceSheet,
                            ),
                          ),
                        ],
                      ),
                    ] else ...[
                      InkWell(
                        onTap: _isPickingPhoto ? null : _showPhotoSourceSheet,
                        borderRadius:
                            BorderRadius.circular(AppSpacing.radiusMd),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            vertical: AppSpacing.xl,
                            horizontal: AppSpacing.md,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.surfaceBase,
                            borderRadius:
                                BorderRadius.circular(AppSpacing.radiusMd),
                            border: Border.all(
                              color: AppColors.surfaceBorderLight,
                            ),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Container(
                                padding: const EdgeInsets.all(AppSpacing.xs),
                                decoration: BoxDecoration(
                                  color:
                                      AppColors.primary.withValues(alpha: 0.15),
                                  shape: BoxShape.circle,
                                ),
                                child: const Icon(
                                  Icons.add_a_photo_rounded,
                                  color: AppColors.primary,
                                  size: 22,
                                ),
                              ),
                              const SizedBox(width: AppSpacing.md),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text(
                                      'Add Photo to Workout',
                                      style: TextStyle(
                                        color: AppColors.textPrimary,
                                        fontSize: 14,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    Text(
                                      'Take a photo or choose from your gallery for your photo card',
                                      style: AppTypography.caption.copyWith(
                                        color: AppColors.textSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),

              const SizedBox(height: AppSpacing.md),

              // ── Route Map ────────────────────────────────────────────────────
              if (summary.breadcrumbs.isNotEmpty) ...[
                Container(
                  height: 200,
                  width: double.infinity,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
                    border: Border.all(color: AppColors.surfaceBorder),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.35),
                        blurRadius: 16,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: StravaRunMap(
                    breadcrumbs: summary.breadcrumbs,
                    isInteractive: true,
                    showLivePuck: false,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
              ],

              // ── Kilometer Splits ─────────────────────────────────────────────
              if (summary.splits.isNotEmpty) ...[
                _SplitsBreakdownCard(splits: summary.splits),
                const SizedBox(height: AppSpacing.xl),
              ],

              // ── Save & Done + Discard ────────────────────────────────────────
              SizedBox(
                width: double.infinity,
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.textSecondary,
                    side: const BorderSide(color: AppColors.surfaceBorder),
                    minimumSize:
                        const Size.fromHeight(AppSpacing.minTouchTarget),
                    padding:
                        const EdgeInsets.symmetric(vertical: AppSpacing.md),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                    ),
                  ),
                  onPressed: _saveAndExitToHome,
                  child: const Text(
                    'SAVE & DONE',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                      letterSpacing: 0.5,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),

              SizedBox(
                width: double.infinity,
                child: TextButton.icon(
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.dangerText,
                    minimumSize:
                        const Size.fromHeight(AppSpacing.minTouchTarget),
                    padding:
                        const EdgeInsets.symmetric(vertical: AppSpacing.sm),
                  ),
                  icon: const Icon(Icons.delete_outline_rounded, size: 18),
                  onPressed: () => _confirmDiscard(context),
                  label: const Text(
                    'DISCARD ACTIVITY',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                      letterSpacing: 0.5,
                    ),
                  ),
                ),
              ),

              const SizedBox(height: AppSpacing.massive),
            ],
          ),
        ),
      ),
    );
  }

  static String _rpeTalkTestLabel(int? rpe) => switch (rpe) {
        1 || 2 => '1–2: Full conversation',
        3 || 4 => '3–4: Comfortable sentences',
        5 || 6 => '5–6: Short phrases',
        7 || 8 => '7–8: Few words at a time',
        9 => '9: Single words',
        10 => '10: All-out',
        _ => 'Slide or tap to log how it felt (optional)',
      };

  static Color _rpeColor(int? rpe) {
    if (rpe == null) return AppColors.textSecondary;
    if (rpe <= 4) return AppColors.electricCobaltText;
    if (rpe <= 6) return AppColors.primary;
    if (rpe <= 8) return AppColors.warning;
    return AppColors.safetyOrangeText;
  }
}

class _BodyCheckChip extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool isSelected;
  final Color accentColor;
  final VoidCallback onTap;

  const _BodyCheckChip({
    required this.label,
    required this.icon,
    required this.isSelected,
    required this.accentColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: isSelected,
      label: label,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppSpacing.radiusFull),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: AppSpacing.minTouchTarget),
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.xs,
            ),
            decoration: BoxDecoration(
              color: isSelected
                  ? accentColor.withValues(alpha: 0.18)
                  : AppColors.surfaceBase,
              borderRadius: BorderRadius.circular(AppSpacing.radiusFull),
              border: Border.all(
                color: isSelected ? accentColor : AppColors.surfaceBorderLight,
                width: isSelected ? 1.5 : 1.0,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: 16,
                  color: isSelected ? accentColor : AppColors.textSecondary,
                ),
                const SizedBox(width: AppSpacing.xs),
                Text(
                  label,
                  style: TextStyle(
                    color: isSelected ? accentColor : AppColors.textPrimary,
                    fontSize: 13,
                    fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ── Run stats row ──────────────────────────────────────────────────────────────

class _RunStatRow extends StatelessWidget {
  final RunSummaryEntity summary;
  const _RunStatRow({required this.summary});

  @override
  Widget build(BuildContext context) {
    final effectiveDurationSec = summary.movingSeconds > 0
        ? summary.movingSeconds
        : summary.durationSeconds;
    final hasSecondary = summary.elevationGainMeters > 0 ||
        summary.totalSteps > 0 ||
        summary.estimatedCalories > 0;

    return Container(
      padding: AppSpacing.paddingLg,
      decoration: BoxDecoration(
        gradient: AppColors.cardGradient,
        borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
        border: Border.all(color: AppColors.specularHighlight),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.25),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              _Stat(
                value: summary.distanceKm.toStringAsFixed(2),
                unit: 'km',
                label: 'Distance',
              ),
              Container(width: 1, height: 40, color: AppColors.surfaceBorder),
              _Stat(
                value: GeoMath.formatDuration(effectiveDurationSec),
                unit: '',
                label: 'Moving Time',
              ),
              Container(width: 1, height: 40, color: AppColors.surfaceBorder),
              _Stat(
                value: GeoMath.formatPace(summary.avgPaceSecondsPerKm),
                unit: '/km',
                label: 'Avg Pace',
              ),
            ],
          ),
          if (hasSecondary) ...[
            const SizedBox(height: AppSpacing.md),
            const Divider(color: AppColors.surfaceBorder, height: 1),
            const SizedBox(height: AppSpacing.md),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                _Stat(
                  value: '+${summary.elevationGainMeters.toStringAsFixed(0)}',
                  unit: 'm',
                  label: 'Elevation',
                ),
                Container(width: 1, height: 36, color: AppColors.surfaceBorder),
                _Stat(
                  value: summary.totalSteps > 0 ? '${summary.totalSteps}' : '--',
                  unit: '',
                  label: summary.avgCadenceSpm > 0
                      ? 'Steps (${summary.avgCadenceSpm.toStringAsFixed(0)} spm)'
                      : 'Steps',
                ),
                Container(width: 1, height: 36, color: AppColors.surfaceBorder),
                _Stat(
                  value: summary.estimatedCalories > 0
                      ? '~${summary.estimatedCalories.toStringAsFixed(0)}'
                      : '--',
                  unit: 'kcal',
                  label: 'Est. Energy',
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _SplitsBreakdownCard extends StatelessWidget {
  final List<RunSplit> splits;
  const _SplitsBreakdownCard({required this.splits});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: AppSpacing.paddingLg,
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated,
        borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
        border: Border.all(color: AppColors.surfaceBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'KILOMETER SPLITS',
                style: AppTypography.bodyMedium.copyWith(
                  fontWeight: FontWeight.bold,
                  color: AppColors.textPrimary,
                ),
              ),
              Text(
                'Grade-Adj. Pace',
                style: AppTypography.caption.copyWith(
                  color: AppColors.primary,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Table(
            columnWidths: const {
              0: FixedColumnWidth(36),
              1: FlexColumnWidth(2),
              2: FlexColumnWidth(2),
              3: FlexColumnWidth(2),
            },
            children: [
              const TableRow(
                children: [
                  Text('KM', style: AppTypography.caption),
                  Text('PACE', style: AppTypography.caption),
                  Text('ADJ. PACE', style: AppTypography.caption),
                  Text(
                    'ELEV',
                    style: AppTypography.caption,
                    textAlign: TextAlign.right,
                  ),
                ],
              ),
              ...splits.map((s) {
                final elevSign = s.elevationDeltaMeters >= 0 ? '+' : '';
                return TableRow(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Text(
                        '${s.splitIndex}',
                        style: AppTypography.bodyMedium.copyWith(
                          fontWeight: FontWeight.bold,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Text(
                        GeoMath.formatPace(s.paceSecondsPerKm),
                        style: AppTypography.bodyMedium.copyWith(
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Text(
                        GeoMath.formatPace(
                          s.gapSecondsPerKm ?? s.paceSecondsPerKm,
                        ),
                        style: AppTypography.bodyMedium.copyWith(
                          color: AppColors.primary,
                          fontWeight: FontWeight.w600,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Text(
                        '$elevSign${s.elevationDeltaMeters.toStringAsFixed(0)}m',
                        style: AppTypography.bodyMedium.copyWith(
                          color: s.elevationDeltaMeters >= 0
                              ? AppColors.warning
                              : AppColors.success,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                        textAlign: TextAlign.right,
                      ),
                    ),
                  ],
                );
              }),
            ],
          ),
        ],
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  final String value;
  final String unit;
  final String label;
  const _Stat({required this.value, required this.unit, required this.label});

  @override
  Widget build(BuildContext context) {
    return Flexible(
      child: Column(
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text.rich(
              TextSpan(
                text: value,
                style: AppTypography.metricMedium,
                children: unit.isNotEmpty
                    ? [
                        TextSpan(
                          text: ' $unit',
                          style: AppTypography.caption.copyWith(
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ]
                    : null,
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.xxs),
          Text(
            label,
            style: AppTypography.caption.copyWith(
              color: AppColors.textSecondary,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

// ── RPE Slider (Borg CR-10, neutral-to-warm hues) ──────────────────────────────

class _RpeSlider extends StatelessWidget {
  final int? value;
  final ValueChanged<int> onChanged;

  const _RpeSlider({required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final isSet = value != null;
    final sliderValue = (value ?? 5).toDouble();
    final activeColor = _PostRunScreenState._rpeColor(value);

    return Column(
      children: [
        SliderTheme(
          data: SliderThemeData(
            activeTrackColor:
                isSet ? activeColor : AppColors.surfaceBorderLight,
            inactiveTrackColor: AppColors.surfaceBorder,
            thumbColor: isSet ? activeColor : AppColors.textSecondary,
            overlayColor: activeColor.withValues(alpha: 0.16),
            valueIndicatorColor: activeColor,
            valueIndicatorTextStyle: const TextStyle(
              color: AppColors.onPrimary,
              fontWeight: FontWeight.w800,
              fontSize: 12,
            ),
            trackHeight: 6,
          ),
          child: Slider(
            min: 1,
            max: 10,
            divisions: 9,
            value: sliderValue,
            label: isSet ? 'RPE $value / 10' : 'Tap to rate',
            semanticFormatterCallback: (v) {
              final rounded = v.round();
              return 'Effort $rounded out of 10, ${_PostRunScreenState._rpeTalkTestLabel(rounded)}';
            },
            onChanged: (v) => onChanged(v.round()),
          ),
        ),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: AppSpacing.md),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('1 · Easy', style: AppTypography.caption),
              Text('5 · Moderate', style: AppTypography.caption),
              Text('10 · All-Out', style: AppTypography.caption),
            ],
          ),
        ),
      ],
    );
  }
}
