import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/constants/app_colors.dart';
import '../../../../core/constants/app_spacing.dart';
import '../../../../core/constants/app_typography.dart';
import '../../../../core/widgets/bouncy_pressable.dart';
import '../onboarding_notifier.dart';

/// Step 4 — Motivation anchor (identity goal). SDT: Relatedness + Competence.
class StepMotivation extends ConsumerWidget {
  const StepMotivation({super.key});

  static const _motivations = [
    (
      id: 'mental_clarity',
      emoji: '🧘',
      label: 'Mental Clarity',
      sub: 'Running clears my head',
    ),
    (
      id: 'health',
      emoji: '💪',
      label: 'Health & Longevity',
      sub: 'Building a body that lasts',
    ),
    (
      id: 'marathon_prep',
      emoji: '🏅',
      label: 'Race / Marathon Prep',
      sub: 'Training with a goal race in mind',
    ),
    (
      id: 'community',
      emoji: '🤝',
      label: 'Community',
      sub: 'Running is more fun with people',
    ),
    (
      id: 'weight_loss',
      emoji: '🔥',
      label: 'Energy & Vitality',
      sub: 'Feel stronger and more energized',
    ),
    (
      id: 'habit',
      emoji: '🔁',
      label: 'Build a Habit',
      sub: 'Making running part of who I am',
    ),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected = ref.watch(onboardingNotifierProvider).motivation;

    return SingleChildScrollView(
      padding: AppSpacing.screenPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: AppSpacing.xxl),
          Text(
            'Why do you run?',
            style: AppTypography.titleLarge.copyWith(
              fontSize: 34,
              letterSpacing: -1.0,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            'Your honest answer shapes your Blee experience.',
            style: AppTypography.bodyMedium,
          ),
          const SizedBox(height: AppSpacing.xl),
          // 2-column responsive pairs that expand safely under 200% text scaling
          for (var i = 0; i < _motivations.length; i += 2) ...[
            if (i > 0) const SizedBox(height: AppSpacing.md),
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: _MotivationCard(
                      emoji: _motivations[i].emoji,
                      label: _motivations[i].label,
                      sub: _motivations[i].sub,
                      isSelected: selected == _motivations[i].id,
                      onTap: () => ref
                          .read(onboardingNotifierProvider.notifier)
                          .setMotivation(_motivations[i].id),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: i + 1 < _motivations.length
                        ? _MotivationCard(
                            emoji: _motivations[i + 1].emoji,
                            label: _motivations[i + 1].label,
                            sub: _motivations[i + 1].sub,
                            isSelected: selected == _motivations[i + 1].id,
                            onTap: () => ref
                                .read(onboardingNotifierProvider.notifier)
                                .setMotivation(_motivations[i + 1].id),
                          )
                        : const SizedBox.shrink(),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _MotivationCard extends StatelessWidget {
  final String emoji;
  final String label;
  final String sub;
  final bool isSelected;
  final VoidCallback onTap;

  const _MotivationCard({
    required this.emoji,
    required this.label,
    required this.sub,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return BouncyPressable(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
        padding: AppSpacing.paddingMd,
        decoration: BoxDecoration(
          color: isSelected ? AppColors.primaryMuted : AppColors.surfaceBase,
          borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
          border: Border.all(
            color: isSelected ? AppColors.primary : AppColors.surfaceBorder,
            width: isSelected ? 2 : 1,
          ),
          boxShadow: isSelected
              ? [
                  BoxShadow(
                    color: AppColors.primary.withValues(alpha: 0.2),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ]
              : null,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(emoji, style: const TextStyle(fontSize: 24)),
            const SizedBox(height: AppSpacing.xs),
            Text(
              label,
              style: AppTypography.bodyMedium.copyWith(
                fontSize: 14,
                color: AppColors.textPrimary,
                fontWeight: FontWeight.w700,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: AppSpacing.xxs),
            Text(
              sub,
              style: AppTypography.caption.copyWith(
                color: isSelected
                    ? AppColors.textPrimary
                    : AppColors.textSecondary,
              ),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }
}
