import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/constants/app_colors.dart';
import '../../../../core/constants/app_spacing.dart';
import '../../../../core/constants/app_typography.dart';
import '../../../auth/presentation/auth_providers.dart';
import '../onboarding_notifier.dart';

/// Step 7 — Identity Declaration Card. Peak-End Rule: the memorable ending.
class StepDeclaration extends ConsumerWidget {
  const StepDeclaration({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(onboardingNotifierProvider);
    final profile = ref.watch(currentProfileProvider).value;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final name = state.firstName.trim().isNotEmpty
        ? state.firstName.trim()
        : 'Runner';
    final tierLabel = switch (state.tier) {
      'strider' => 'STRIDER',
      'elite' => 'ELITE',
      _ => 'PACER',
    };
    final tierColor = switch (state.tier) {
      'strider' => AppColors.primary,
      'elite' => AppColors.safetyOrangeText,
      _ => AppColors.electricCobaltText,
    };
    final community = (profile?.city.trim().isNotEmpty ?? false)
        ? profile!.city
        : 'Your Local Community';

    final identityCard = Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.xxl),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            AppColors.surfaceHeroStart,
            AppColors.surfaceElevated,
            tierColor.withValues(alpha: 0.12),
          ],
        ),
        borderRadius: BorderRadius.circular(AppSpacing.radiusXl),
        border: Border.all(color: tierColor.withValues(alpha: 0.5), width: 2),
        boxShadow: [
          BoxShadow(
            color: tierColor.withValues(alpha: 0.25),
            blurRadius: 32,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        children: [
          const Text('🐝', style: TextStyle(fontSize: 48)),
          const SizedBox(height: AppSpacing.md),
          Text(
            'I am a Blee Runner',
            style: AppTypography.titleMedium.copyWith(
              color: AppColors.textSecondary,
              fontStyle: FontStyle.italic,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: AppSpacing.sm),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 280),
              child: Text(
                name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 44,
                  fontWeight: FontWeight.w900,
                  letterSpacing: -1.5,
                  color: AppColors.textPrimary,
                ),
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.xs,
            ),
            decoration: BoxDecoration(
              color: tierColor.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(AppSpacing.radiusFull),
              border: Border.all(color: tierColor.withValues(alpha: 0.4)),
            ),
            child: Text(
              tierLabel,
              style: AppTypography.badge.copyWith(
                color: tierColor,
                fontSize: 13,
                letterSpacing: 2.0,
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          Text(
            '$community · ${DateTime.now().year}',
            style: AppTypography.caption.copyWith(color: AppColors.textSecondary),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            'Every pace belongs · blee.run',
            style: AppTypography.caption.copyWith(
              color: AppColors.primary,
              fontWeight: FontWeight.w700,
            ),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );

    return SingleChildScrollView(
      padding: AppSpacing.screenPadding,
      child: Column(
        children: [
          const SizedBox(height: AppSpacing.xl),
          Text(
            'You\'re ready.',
            style: AppTypography.titleLarge.copyWith(
              fontSize: 32,
              letterSpacing: -0.8,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            'Start your first run right away or explore your home base.',
            style: AppTypography.bodyMedium,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: AppSpacing.xl),

          // Identity Card (respects reduced-motion setting)
          if (disableAnimations)
            identityCard
          else
            TweenAnimationBuilder<double>(
              tween: Tween(begin: 0.85, end: 1.0),
              duration: const Duration(milliseconds: 500),
              curve: Curves.elasticOut,
              builder: (context, scale, child) => Transform.scale(
                scale: scale,
                child: child,
              ),
              child: identityCard,
            ),

          const SizedBox(height: AppSpacing.lg),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.only(top: 2),
                child: Icon(
                  Icons.health_and_safety_outlined,
                  size: 16,
                  color: AppColors.textTertiary,
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Text(
                  'Listen to your body — if you feel sharp pain or dizziness, stop and rest. Blee is not medical advice.',
                  style: AppTypography.caption,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
