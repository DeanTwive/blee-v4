import 'package:flutter/foundation.dart';

/// Immutable state for the 7-step onboarding funnel.
@immutable
class OnboardingState {
  final int currentStep; // 0-indexed, 0..6
  final String firstName;
  final String tier; // 'pacer' | 'strider' | 'elite'
  final String motivation; // identity goal
  final int weeklyRhythmTarget; // 1..6 (strictly capped at 6 to protect >= 1 rest day)
  final bool locationGranted;
  final bool locationPermanentlyDenied;
  final bool notificationGranted;
  final bool isRequestingPermissions;
  final bool isSubmitting;
  final bool launchRunAfterComplete;
  final String? errorMessage;

  const OnboardingState({
    this.currentStep = 0,
    this.firstName = '',
    this.tier = 'pacer',
    this.motivation = '',
    this.weeklyRhythmTarget = 3,
    this.locationGranted = false,
    this.locationPermanentlyDenied = false,
    this.notificationGranted = false,
    this.isRequestingPermissions = false,
    this.isSubmitting = false,
    this.launchRunAfterComplete = false,
    this.errorMessage,
  });

  bool get canAdvance => switch (currentStep) {
        0 => true, // Manifesto — always can proceed
        1 => firstName.trim().isNotEmpty,
        2 => tier.isNotEmpty,
        3 => motivation.isNotEmpty,
        4 => weeklyRhythmTarget >= 1 && weeklyRhythmTarget <= 6,
        5 => true, // permissions — non-blocking
        6 => true, // declaration — always done
        _ => false,
      };

  OnboardingState copyWith({
    int? currentStep,
    String? firstName,
    String? tier,
    String? motivation,
    int? weeklyRhythmTarget,
    bool? locationGranted,
    bool? locationPermanentlyDenied,
    bool? notificationGranted,
    bool? isRequestingPermissions,
    bool? isSubmitting,
    bool? launchRunAfterComplete,
    String? errorMessage,
  }) {
    return OnboardingState(
      currentStep: currentStep ?? this.currentStep,
      firstName: firstName ?? this.firstName,
      tier: tier ?? this.tier,
      motivation: motivation ?? this.motivation,
      weeklyRhythmTarget: weeklyRhythmTarget ?? this.weeklyRhythmTarget,
      locationGranted: locationGranted ?? this.locationGranted,
      locationPermanentlyDenied:
          locationPermanentlyDenied ?? this.locationPermanentlyDenied,
      notificationGranted: notificationGranted ?? this.notificationGranted,
      isRequestingPermissions:
          isRequestingPermissions ?? this.isRequestingPermissions,
      isSubmitting: isSubmitting ?? this.isSubmitting,
      launchRunAfterComplete:
          launchRunAfterComplete ?? this.launchRunAfterComplete,
      errorMessage: errorMessage,
    );
  }
}
