import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_spacing.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/router/app_router.dart';
import '../../../core/widgets/bouncy_pressable.dart';
import 'onboarding_notifier.dart';
import 'steps/step_declaration.dart';
import 'steps/step_manifesto.dart';
import 'steps/step_motivation.dart';
import 'steps/step_permissions.dart';
import 'steps/step_profile.dart';
import 'steps/step_rhythm.dart';
import 'steps/step_tier.dart';

class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key});

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  late final PageController _pageController;

  @override
  void initState() {
    super.initState();
    final initialStep = ref.read(onboardingNotifierProvider).currentStep;
    _pageController = PageController(initialPage: initialStep);
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  void _syncPage(int step) {
    if (!_pageController.hasClients) return;
    final currentPage = _pageController.page?.round();
    if (currentPage == step) return;

    if (MediaQuery.disableAnimationsOf(context)) {
      _pageController.jumpToPage(step);
    } else {
      _pageController.animateToPage(
        step,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      );
    }
  }

  Future<void> _handleNext() async {
    final state = ref.read(onboardingNotifierProvider);
    if (!state.canAdvance || state.isSubmitting) return;

    final notifier = ref.read(onboardingNotifierProvider.notifier);
    if (state.currentStep == 6) {
      await _finishOnboarding(launchRun: true);
      return;
    }

    notifier.nextStep();
  }

  Future<void> _finishOnboarding({required bool launchRun}) async {
    final state = ref.read(onboardingNotifierProvider);
    if (state.isSubmitting) return;

    HapticFeedback.heavyImpact();
    final notifier = ref.read(onboardingNotifierProvider.notifier);
    final success = await notifier.completeOnboarding(launchRun: launchRun);
    if (!success || !mounted) return;

    GoRouter.maybeOf(context)?.go(launchRun ? Routes.tracking : Routes.home);
  }

  Future<void> _handleSkip() async {
    final state = ref.read(onboardingNotifierProvider);
    if (state.isSubmitting) return;

    final success =
        await ref.read(onboardingNotifierProvider.notifier).skipOnboarding();
    if (!success || !mounted) return;

    GoRouter.maybeOf(context)?.go(Routes.home);
  }

  void _handleBack() {
    final state = ref.read(onboardingNotifierProvider);
    if (state.currentStep > 0 && !state.isSubmitting) {
      ref.read(onboardingNotifierProvider.notifier).previousStep();
    }
  }

  @override
  Widget build(BuildContext context) {
    // Keep PageController strictly synchronized to notifier's authoritative step.
    ref.listen<int>(
      onboardingNotifierProvider.select((s) => s.currentStep),
      (previous, next) => _syncPage(next),
    );

    final state = ref.watch(onboardingNotifierProvider);
    final isPermissionsStep = state.currentStep == 5;
    final needsPermissionsAction =
        isPermissionsStep && !kIsWeb && !state.locationGranted;
    final isDeclarationStep = state.currentStep == 6;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && state.currentStep > 0) {
          _handleBack();
        }
      },
      child: Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              // ── Progress bar + back + skip ────────────────────────────────
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.sm,
                  vertical: AppSpacing.xs,
                ),
                child: Row(
                  children: [
                    if (state.currentStep > 0)
                      IconButton(
                        onPressed: state.isSubmitting ? null : _handleBack,
                        tooltip: 'Previous step',
                        constraints: const BoxConstraints(
                          minWidth: AppSpacing.minTouchTarget,
                          minHeight: AppSpacing.minTouchTarget,
                        ),
                        icon: const Icon(
                          Icons.arrow_back_rounded,
                          color: AppColors.textSecondary,
                          size: 22,
                        ),
                      )
                    else
                      const SizedBox(width: AppSpacing.xs),
                    Expanded(
                      child: Semantics(
                        label: 'Step ${state.currentStep + 1} of 7',
                        excludeSemantics: true,
                        child: Row(
                          children: List.generate(7, (index) {
                            final isCurrent = index == state.currentStep;
                            final isReached = index <= state.currentStep;
                            return Expanded(
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 250),
                                height: 4,
                                margin:
                                    const EdgeInsets.symmetric(horizontal: 2),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(
                                    AppSpacing.radiusFull,
                                  ),
                                  color: isReached
                                      ? AppColors.primary
                                      : AppColors.surfaceBorder,
                                  boxShadow: isCurrent
                                      ? [
                                          BoxShadow(
                                            color: AppColors.primary
                                                .withValues(alpha: 0.6),
                                            blurRadius: 6,
                                            spreadRadius: 1,
                                          ),
                                        ]
                                      : null,
                                ),
                              ),
                            );
                          }),
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    ExcludeSemantics(
                      child: Text(
                        '${state.currentStep + 1} / 7',
                        style: AppTypography.caption.copyWith(
                          fontWeight: FontWeight.w700,
                          color: AppColors.primary,
                        ),
                      ),
                    ),
                    TextButton(
                      style: TextButton.styleFrom(
                        minimumSize: const Size(
                          AppSpacing.minTouchTarget,
                          AppSpacing.minTouchTarget,
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.sm,
                        ),
                      ),
                      onPressed: state.isSubmitting ? null : _handleSkip,
                      child: Text(
                        'Skip',
                        style: AppTypography.bodyMedium.copyWith(
                          color: AppColors.textSecondary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              // ── Step pages ────────────────────────────────────────────────
              Expanded(
                child: PageView(
                  controller: _pageController,
                  physics: const NeverScrollableScrollPhysics(),
                  children: const [
                    StepManifesto(),
                    StepProfile(),
                    StepTier(),
                    StepMotivation(),
                    StepRhythm(),
                    StepPermissions(),
                    StepDeclaration(),
                  ],
                ),
              ),

              // ── Unified Bottom CTA Area (1 Primary CTA + optional subdued secondary) ──
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.md,
                  AppSpacing.xs,
                  AppSpacing.md,
                  AppSpacing.lg,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (state.errorMessage != null)
                      Semantics(
                        liveRegion: true,
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                          child: Text(
                            state.errorMessage!,
                            style: AppTypography.bodyMedium.copyWith(
                              color: AppColors.dangerText,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                    if (needsPermissionsAction) ...[
                      BouncyPressable(
                        enabled: !state.isRequestingPermissions,
                        child: ElevatedButton.icon(
                          icon: state.isRequestingPermissions
                              ? const SizedBox(
                                  height: 18,
                                  width: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.5,
                                    color: AppColors.onPrimary,
                                  ),
                                )
                              : const Icon(
                                  Icons.check_circle_outline_rounded,
                                  size: 20,
                                ),
                          label: Text(
                            state.isRequestingPermissions
                                ? 'REQUESTING PERMISSIONS...'
                                : 'ALLOW LOCATION & ALERTS',
                            style: const TextStyle(fontWeight: FontWeight.w800),
                          ),
                          onPressed: state.isRequestingPermissions
                              ? null
                              : () => ref
                                  .read(onboardingNotifierProvider.notifier)
                                  .requestPermissions(),
                        ),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      TextButton(
                        style: TextButton.styleFrom(
                          minimumSize: const Size.fromHeight(
                            AppSpacing.minTouchTarget,
                          ),
                        ),
                        onPressed:
                            state.isRequestingPermissions ? null : _handleNext,
                        child: Text(
                          'Skip for now',
                          style: AppTypography.bodyMedium.copyWith(
                            color: AppColors.textSecondary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ] else if (isDeclarationStep) ...[
                      BouncyPressable(
                        enabled: !state.isSubmitting,
                        child: ElevatedButton.icon(
                          icon: state.isSubmitting
                              ? const SizedBox(
                                  height: 20,
                                  width: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.5,
                                    color: AppColors.onPrimary,
                                  ),
                                )
                              : const Icon(
                                  Icons.directions_run_rounded,
                                  size: 20,
                                ),
                          label: Text(
                            state.isSubmitting
                                ? 'SETTING UP...'
                                : 'START MY FIRST RUN',
                            style: const TextStyle(fontWeight: FontWeight.w800),
                          ),
                          onPressed: state.isSubmitting
                              ? null
                              : () => _finishOnboarding(launchRun: true),
                        ),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      TextButton(
                        style: TextButton.styleFrom(
                          minimumSize: const Size.fromHeight(
                            AppSpacing.minTouchTarget,
                          ),
                        ),
                        onPressed: state.isSubmitting
                            ? null
                            : () => _finishOnboarding(launchRun: false),
                        child: Text(
                          'Explore Home',
                          style: AppTypography.bodyMedium.copyWith(
                            color: AppColors.textSecondary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ] else
                      BouncyPressable(
                        enabled: state.canAdvance && !state.isSubmitting,
                        child: ElevatedButton(
                          onPressed: (!state.canAdvance || state.isSubmitting)
                              ? null
                              : _handleNext,
                          child: state.isSubmitting
                              ? const SizedBox(
                                  height: 20,
                                  width: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.5,
                                    color: AppColors.onPrimary,
                                  ),
                                )
                              : const Text(
                                  'CONTINUE',
                                  style: TextStyle(fontWeight: FontWeight.w800),
                                ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
