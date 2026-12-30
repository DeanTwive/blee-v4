import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';
import '../../../core/analytics/analytics_service.dart';
import '../../../core/utils/crash_reporter.dart';
import '../../../core/utils/result.dart';
import '../../auth/presentation/auth_providers.dart';
import '../domain/onboarding_state.dart';

class OnboardingNotifier extends Notifier<OnboardingState> {
  @override
  OnboardingState build() {
    final displayName = ref.read(authStateProvider).value?.displayName?.trim();
    final prefilled = (displayName != null &&
            displayName.isNotEmpty &&
            displayName.toLowerCase() != 'runner')
        ? displayName
        : '';
    return OnboardingState(firstName: prefilled);
  }

  void setFirstName(String name) => state = state.copyWith(firstName: name);

  void setTier(String tier) => state = state.copyWith(tier: tier);

  void setMotivation(String motivation) =>
      state = state.copyWith(motivation: motivation);

  void setWeeklyRhythmTarget(int target) =>
      state = state.copyWith(weeklyRhythmTarget: target.clamp(1, 6));

  void nextStep() {
    if (!state.canAdvance || state.isSubmitting) return;
    if (state.currentStep < 6) {
      state = state.copyWith(currentStep: state.currentStep + 1);
    }
  }

  void previousStep() {
    if (state.isSubmitting) return;
    if (state.currentStep > 0) {
      state = state.copyWith(currentStep: state.currentStep - 1);
    }
  }

  Future<void> requestPermissions() async {
    if (kIsWeb || state.isRequestingPermissions) return;
    state = state.copyWith(isRequestingPermissions: true, errorMessage: null);
    try {
      final locationStatus = await Permission.locationWhenInUse.request();
      if (!ref.mounted) return;

      final notifStatus = await Permission.notification.request();
      if (!ref.mounted) return;

      state = state.copyWith(
        locationGranted: locationStatus.isGranted,
        locationPermanentlyDenied: locationStatus.isPermanentlyDenied,
        notificationGranted: notifStatus.isGranted,
        isRequestingPermissions: false,
      );
    } catch (e, st) {
      AppCrashReporter.recordError(e, st, reason: 'requestPermissions');
      if (!ref.mounted) return;
      state = state.copyWith(isRequestingPermissions: false);
    }
  }

  Future<void> openPermissionSettings() async {
    if (kIsWeb) return;
    try {
      await openAppSettings();
    } catch (e, st) {
      AppCrashReporter.recordError(e, st, reason: 'openPermissionSettings');
    }
  }

  /// Persists onboarding selections locally and to Supabase, marking completion.
  /// Returns `true` when completed successfully.
  Future<bool> completeOnboarding({bool launchRun = false}) async {
    if (state.isSubmitting) return false;
    state = state.copyWith(
      isSubmitting: true,
      launchRunAfterComplete: launchRun,
      errorMessage: null,
    );

    try {
      final user = ref.read(authStateProvider).value;
      if (user == null) {
        if (!ref.mounted) return false;
        state = state.copyWith(
          isSubmitting: false,
          launchRunAfterComplete: false,
          errorMessage: 'Please sign in again to complete setup.',
        );
        return false;
      }

      final resolvedName = state.firstName.trim().isNotEmpty
          ? state.firstName.trim()
          : ((user.displayName?.trim().isNotEmpty ?? false)
              ? user.displayName!.trim()
              : 'Runner');

      final profileRepo = ref.read(profileRepositoryProvider);
      final result = await profileRepo.updateProfile(
        uid: user.id,
        displayName: resolvedName,
        tier: state.tier,
        identityGoal: state.motivation.isNotEmpty ? state.motivation : null,
        weeklyRhythmTarget: state.weeklyRhythmTarget.clamp(1, 6),
        onboardingComplete: true,
      );
      if (!ref.mounted) return false;

      if (result.isFailure) {
        state = state.copyWith(
          isSubmitting: false,
          launchRunAfterComplete: false,
          errorMessage: result.errorOrThrow,
        );
        return false;
      }

      unawaited(
        ref.read(analyticsServiceProvider).logEvent(
              'onboarding_completed',
              parameters: {
                'tier': state.tier,
                'weekly_target': state.weeklyRhythmTarget,
                'launch_first_run': launchRun ? 1 : 0,
                'skipped': 0,
              },
            ),
      );

      state = state.copyWith(
        isSubmitting: false,
        launchRunAfterComplete: launchRun,
        errorMessage: null,
      );
      ref.invalidate(currentProfileProvider);
      return true;
    } catch (e, st) {
      AppCrashReporter.recordError(e, st, reason: 'completeOnboarding');
      if (!ref.mounted) return false;
      state = state.copyWith(
        isSubmitting: false,
        launchRunAfterComplete: false,
        errorMessage: 'Failed to save profile. Please try again.',
      );
      return false;
    }
  }

  /// Saves sensible defaults with `onboardingComplete: true` so impatient or
  /// returning/guest runners can enter the app in 1–2 taps.
  Future<bool> skipOnboarding() async {
    if (state.isSubmitting) return false;
    state = state.copyWith(
      isSubmitting: true,
      launchRunAfterComplete: false,
      errorMessage: null,
    );

    try {
      final user = ref.read(authStateProvider).value;
      if (user != null) {
        final resolvedName = state.firstName.trim().isNotEmpty
            ? state.firstName.trim()
            : ((user.displayName?.trim().isNotEmpty ?? false)
                ? user.displayName!.trim()
                : 'Runner');
        final profileRepo = ref.read(profileRepositoryProvider);
        await profileRepo.updateProfile(
          uid: user.id,
          displayName: resolvedName,
          tier: state.tier,
          identityGoal: state.motivation.isNotEmpty ? state.motivation : null,
          weeklyRhythmTarget: state.weeklyRhythmTarget.clamp(1, 6),
          onboardingComplete: true,
        );
        if (!ref.mounted) return false;
        ref.invalidate(currentProfileProvider);
      }

      unawaited(
        ref.read(analyticsServiceProvider).logEvent(
              'onboarding_completed',
              parameters: {
                'tier': state.tier,
                'weekly_target': state.weeklyRhythmTarget,
                'launch_first_run': 0,
                'skipped': 1,
              },
            ),
      );

      state = state.copyWith(
        isSubmitting: false,
        launchRunAfterComplete: false,
        errorMessage: null,
      );
      return true;
    } catch (e, st) {
      AppCrashReporter.recordError(e, st, reason: 'skipOnboarding');
      if (!ref.mounted) return false;
      state = state.copyWith(
        isSubmitting: false,
        errorMessage: 'Could not skip setup right now. Please try again.',
      );
      return false;
    }
  }
}

final onboardingNotifierProvider =
    NotifierProvider<OnboardingNotifier, OnboardingState>(
  OnboardingNotifier.new,
);
