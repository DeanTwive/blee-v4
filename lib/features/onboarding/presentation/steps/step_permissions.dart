import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/constants/app_colors.dart';
import '../../../../core/constants/app_spacing.dart';
import '../../../../core/constants/app_typography.dart';
import '../onboarding_notifier.dart';

/// Step 6 — Permission Primer (location while running + notifications).
/// Shown BEFORE the OS dialog to explain WHY — improves grant rate.
/// Primary CTA ("ALLOW LOCATION & ALERTS" + subdued "Skip for now") is unified
/// in OnboardingScreen so there is strictly one primary CTA on screen.
class StepPermissions extends ConsumerWidget {
  const StepPermissions({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(onboardingNotifierProvider);

    return SingleChildScrollView(
      padding: AppSpacing.screenPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: AppSpacing.xxl),
          Text(
            kIsWeb ? 'Ready to run\nin your browser.' : 'Two quick\npermissions.',
            style: AppTypography.titleLarge.copyWith(
              fontSize: 34,
              height: 1.15,
              letterSpacing: -1.0,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            kIsWeb
                ? 'Your browser will ask for location access when you press Start Run so we can map your route.'
                : 'Blee only accesses GPS while you actively track a run, and uses notifications for run status and club reminders.',
            style: AppTypography.bodyMedium,
          ),
          const SizedBox(height: AppSpacing.xxl),
          _PermissionCard(
            icon: Icons.location_on_rounded,
            iconColor: AppColors.safetyOrangeText,
            title: 'Location While Running',
            description: kIsWeb
                ? 'Used only during an active run session to record your distance, pace, and route.'
                : 'Lets Blee track your route, distance, and pace while a run is active — including via foreground notification when your screen is locked.',
            isGranted: state.locationGranted,
            isPermanentlyDenied: state.locationPermanentlyDenied,
            badge: 'FOR GPS',
            onOpenSettings: state.locationPermanentlyDenied
                ? () => ref
                    .read(onboardingNotifierProvider.notifier)
                    .openPermissionSettings()
                : null,
          ),
          const SizedBox(height: AppSpacing.md),
          _PermissionCard(
            icon: Icons.notifications_rounded,
            iconColor: AppColors.electricCobaltText,
            title: 'Notifications',
            description:
                'Shows your active run status bar and optional reminders before community runs or rhythm milestones.',
            isGranted: state.notificationGranted,
            isPermanentlyDenied: false,
            badge: 'OPTIONAL',
          ),
          if (!kIsWeb && state.locationGranted)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.lg),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(
                    Icons.check_circle_rounded,
                    color: AppColors.success,
                    size: 18,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Flexible(
                    child: Text(
                      state.notificationGranted
                          ? 'All permissions granted — you\'re ready to roll!'
                          : 'Location granted — you\'re ready to track runs!',
                      style: AppTypography.bodyMedium.copyWith(
                        color: AppColors.success,
                      ),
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

class _PermissionCard extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String title;
  final String description;
  final bool isGranted;
  final bool isPermanentlyDenied;
  final String badge;
  final VoidCallback? onOpenSettings;

  const _PermissionCard({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.description,
    required this.isGranted,
    required this.isPermanentlyDenied,
    required this.badge,
    this.onOpenSettings,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: AppSpacing.paddingMd,
      decoration: BoxDecoration(
        color: AppColors.surfaceBase,
        borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
        border: Border.all(
          color: isGranted
              ? AppColors.success
              : (isPermanentlyDenied
                  ? AppColors.dangerText
                  : AppColors.surfaceBorder),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: iconColor.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
            ),
            child: Icon(icon, color: iconColor, size: 22),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: AppSpacing.xs,
                  runSpacing: AppSpacing.xxs,
                  children: [
                    Text(
                      title,
                      style: AppTypography.titleMedium.copyWith(fontSize: 15),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.xs,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: iconColor.withValues(alpha: 0.16),
                        borderRadius:
                            BorderRadius.circular(AppSpacing.radiusFull),
                      ),
                      child: Text(
                        badge,
                        style: AppTypography.badge.copyWith(color: iconColor),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.xxs),
                Text(description, style: AppTypography.bodyMedium),
                if (isGranted) ...[
                  const SizedBox(height: AppSpacing.xs),
                  Row(
                    children: [
                      const Icon(
                        Icons.check_rounded,
                        color: AppColors.success,
                        size: 16,
                      ),
                      const SizedBox(width: AppSpacing.xxs),
                      Text(
                        'Granted',
                        style: AppTypography.caption
                            .copyWith(color: AppColors.success),
                      ),
                    ],
                  ),
                ],
                if (isPermanentlyDenied && onOpenSettings != null) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    'Location access was permanently denied in system settings.',
                    style: AppTypography.caption.copyWith(
                      color: AppColors.dangerText,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, AppSpacing.minTouchTarget),
                      foregroundColor: AppColors.textPrimary,
                      side: const BorderSide(color: AppColors.surfaceBorderLight),
                    ),
                    icon: const Icon(Icons.settings_outlined, size: 18),
                    label: const Text('Open Settings'),
                    onPressed: onOpenSettings,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
