import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/constants/app_colors.dart';
import '../../../../core/constants/app_spacing.dart';
import '../../../../core/constants/app_typography.dart';
import '../../../../core/widgets/bouncy_pressable.dart';
import '../onboarding_notifier.dart';

/// Step 5 — Weekly rhythm commitment (1–6× / week, always protecting >= 1 rest day).
class StepRhythm extends ConsumerWidget {
  const StepRhythm({super.key});

  static const _options = [
    (value: 1, label: '1× / week', sub: 'Gentle entry — one intentional run'),
    (value: 2, label: '2× / week', sub: 'Easy starter rhythm'),
    (value: 3, label: '3× / week', sub: 'Balanced weekly consistency'),
    (value: 4, label: '4× / week', sub: 'Dedicated base building'),
    (value: 5, label: '5× / week', sub: 'Structured training block'),
    (value: 6, label: '6× / week', sub: 'High volume + 1 protected rest day'),
  ];

  static Set<int> _exampleDaysFor(int target) {
    return switch (target) {
      1 => const {5}, // Sat
      2 => const {1, 5}, // Tue, Sat
      3 => const {1, 3, 5}, // Tue, Thu, Sat
      4 => const {0, 2, 4, 6}, // Mon, Wed, Fri, Sun
      5 => const {0, 1, 3, 4, 6}, // Mon, Tue, Thu, Fri, Sun (Wed & Sat rest)
      _ => const {0, 1, 2, 3, 4, 5}, // Mon–Sat (Sun protected rest day)
    };
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected =
        ref.watch(onboardingNotifierProvider).weeklyRhythmTarget.clamp(1, 6);
    final activeDays = _exampleDaysFor(selected);
    final restDays = 7 - selected;

    return SingleChildScrollView(
      padding: AppSpacing.screenPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: AppSpacing.xl),
          Text(
            'How often will\nyou run?',
            style: AppTypography.titleLarge.copyWith(
              fontSize: 34,
              height: 1.15,
              letterSpacing: -1.0,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            'Build a sustainable weekly rhythm — not a stressful daily streak. Rest days are part of running.',
            style: AppTypography.bodyMedium,
          ),
          const SizedBox(height: AppSpacing.lg),

          // Example 7-Day Rhythm Visualizer
          Container(
            padding: AppSpacing.paddingMd,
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
                      'Example weekly rhythm',
                      style: AppTypography.caption.copyWith(
                        color: AppColors.textPrimary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      '$selected run · $restDays rest',
                      style: AppTypography.caption.copyWith(
                        color: AppColors.primary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.sm),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children:
                      ['M', 'T', 'W', 'T', 'F', 'S', 'S'].asMap().entries.map(
                    (e) {
                      final isRunDay = activeDays.contains(e.key);
                      return Flexible(
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 250),
                          width: 32,
                          height: 32,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: isRunDay
                                ? AppColors.primary
                                : AppColors.surfaceBase,
                            border: Border.all(
                              color: isRunDay
                                  ? AppColors.primary
                                  : AppColors.surfaceBorderLight,
                            ),
                            boxShadow: isRunDay
                                ? [
                                    BoxShadow(
                                      color: AppColors.primary
                                          .withValues(alpha: 0.35),
                                      blurRadius: 8,
                                    ),
                                  ]
                                : null,
                          ),
                          alignment: Alignment.center,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              e.value,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                                color: isRunDay
                                    ? AppColors.onPrimary
                                    : AppColors.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ).toList(),
                ),
              ],
            ),
          ),

          if (selected >= 5) ...[
            const SizedBox(height: AppSpacing.sm),
            Container(
              padding: AppSpacing.paddingSm,
              decoration: BoxDecoration(
                color: AppColors.safetyOrange.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                border: Border.all(
                  color: AppColors.safetyOrangeText.withValues(alpha: 0.4),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    Icons.favorite_outline_rounded,
                    color: AppColors.safetyOrangeText,
                    size: 18,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: Text(
                      'Recovery reminder: Blee caps weekly targets at 6× so you always protect at least 1 full rest day. Mix easy recovery days between harder efforts.',
                      style: AppTypography.caption.copyWith(
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],

          const SizedBox(height: AppSpacing.lg),

          ..._options.map((opt) {
            final isSelected = selected == opt.value;
            return Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.sm),
              child: BouncyPressable(
                onTap: () => ref
                    .read(onboardingNotifierProvider.notifier)
                    .setWeeklyRhythmTarget(opt.value),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOut,
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                    vertical: AppSpacing.md,
                  ),
                  decoration: BoxDecoration(
                    color: isSelected
                        ? AppColors.primaryMuted
                        : AppColors.surfaceBase,
                    borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                    border: Border.all(
                      color: isSelected
                          ? AppColors.primary
                          : AppColors.surfaceBorder,
                      width: isSelected ? 2 : 1,
                    ),
                    boxShadow: isSelected
                        ? [
                            BoxShadow(
                              color: AppColors.primary.withValues(alpha: 0.18),
                              blurRadius: 12,
                              offset: const Offset(0, 4),
                            ),
                          ]
                        : null,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              opt.label,
                              style: AppTypography.titleMedium.copyWith(
                                color: isSelected
                                    ? AppColors.primary
                                    : AppColors.textPrimary,
                              ),
                            ),
                            const SizedBox(height: AppSpacing.xxs),
                            Text(
                              opt.sub,
                              style: AppTypography.bodyMedium.copyWith(
                                color: isSelected
                                    ? AppColors.textPrimary
                                    : AppColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (isSelected)
                        const Icon(
                          Icons.check_circle_rounded,
                          color: AppColors.primary,
                          size: 24,
                        ),
                    ],
                  ),
                ),
              ),
            );
          }),

          const SizedBox(height: AppSpacing.md),
          Container(
            padding: AppSpacing.paddingMd,
            decoration: BoxDecoration(
              color: AppColors.surfaceElevated,
              borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
              border: Border.all(color: AppColors.surfaceBorder),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.shield_rounded,
                  color: AppColors.success,
                  size: 20,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    'Hit 4 active weeks in a row to earn a free Rhythm Shield for rest or recovery weeks.',
                    style: AppTypography.caption
                        .copyWith(color: AppColors.textSecondary),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
