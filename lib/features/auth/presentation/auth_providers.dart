import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/analytics/analytics_service.dart';
import '../../../core/utils/crash_reporter.dart';
import '../../home/domain/clubs_provider.dart';
import '../../home/domain/community_events_provider.dart';
import '../../onboarding/presentation/onboarding_notifier.dart';
import '../../run_receipt/presentation/run_receipt_notifier.dart';
import '../../tracking/domain/tracking_preferences_provider.dart';
import '../../tracking/presentation/tracking_notifier.dart';
import '../data/auth_repository.dart';
import '../data/profile_repository.dart';
import '../domain/profile_entity.dart';
import '../domain/user_entity.dart';

// ─── Auth Repository Provider ─────────────────────────────────────────────────

final authRepositoryProvider = Provider<IAuthRepository>((ref) {
  return FirebaseAuthRepository();
});

// ─── Profile Repository Provider ──────────────────────────────────────────────

final profileRepositoryProvider = Provider<IProfileRepository>((ref) {
  return SupabaseProfileRepository();
});

// ─── Auth State Stream Provider ───────────────────────────────────────────────

/// Streams the current Firebase auth user. Drives the GoRouter redirect guard.
final authStateProvider = StreamProvider<UserEntity?>((ref) {
  return ref.watch(authRepositoryProvider).authStateChanges;
});

// ─── Current Profile Provider ─────────────────────────────────────────────────

/// Streams the profile for the authenticated user (cached locally first, then synced).
/// Automatically ensures the profile exists on first sign-in.
final currentProfileProvider = StreamProvider<ProfileEntity?>((ref) {
  final authAsync = ref.watch(authStateProvider);
  return authAsync.when(
    data: (user) {
      if (user == null) return Stream.value(null);
      final repo = ref.watch(profileRepositoryProvider);
      // Ensure profile row exists (idempotent, guarded against uncaught errors)
      unawaited(() async {
        try {
          await repo.ensureProfileExists(
            uid: user.id,
            displayName: user.displayName ?? '',
            email: user.email,
          );
        } catch (e, st) {
          AppCrashReporter.recordError(
            e,
            st,
            reason: 'currentProfileProvider.ensureProfileExists',
          );
        }
      }());
      return repo.watchProfile(user.id);
    },
    loading: () => const Stream.empty(),
    error: (error, stackTrace) => Stream.value(null),
  );
});

// ─── Auth Actions Notifier ────────────────────────────────────────────────────

class AuthNotifier extends Notifier<void> {
  @override
  void build() {}

  IAuthRepository get _auth => ref.read(authRepositoryProvider);
  IAnalyticsService get _analytics => ref.read(analyticsServiceProvider);

  Future<void> signInWithEmail({
    required String email,
    required String password,
  }) async {
    final user = await _auth.signInWithEmailAndPassword(
      email: email,
      password: password,
    );
    unawaited(_analytics.setUserId(user.id));
  }

  Future<void> signUpWithEmail({
    required String email,
    required String password,
    required String displayName,
  }) async {
    final user = await _auth.signUpWithEmailAndPassword(
      email: email,
      password: password,
      displayName: displayName,
    );
    unawaited(_analytics.setUserId(user.id));
  }

  Future<void> signInAnonymously() async {
    final user = await _auth.signInAnonymously();
    unawaited(_analytics.setUserId(user.id));
  }

  Future<void> sendPasswordResetEmail(String email) async {
    await _auth.sendPasswordResetEmail(email);
  }

  /// Deletes the user's profile, clears local persisted data, deletes the
  /// Firebase Auth account, and invalidates all session-scoped providers.
  Future<void> deleteAccount({String? currentPassword}) async {
    final user = ref.read(authStateProvider).value;
    final uid = user?.id;

    if (uid != null) {
      await ref.read(profileRepositoryProvider).deleteProfile(uid);
    }

    await _auth.deleteAccount(currentPassword: currentPassword);

    if (uid != null) {
      await _clearLocalUserStorage(uid, isAnonymous: user?.isAnonymous ?? false);
    }

    unawaited(_analytics.setUserId(null));
    _invalidateSessionProviders();
  }

  Future<void> signOut() async {
    await _auth.signOut();
    unawaited(_analytics.setUserId(null));
    _invalidateSessionProviders();
  }

  Future<void> _clearLocalUserStorage(
    String uid, {
    required bool isAnonymous,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('blee_cached_profile_v1_$uid');
      await prefs.remove('blee_local_runs_v1_$uid');
      await prefs.remove('blee_pending_sync_run_ids_v1_$uid');
      if (isAnonymous) {
        await prefs.remove('blee_local_runs_v1_guest');
        await prefs.remove('blee_pending_sync_run_ids_v1_guest');
      }
    } catch (e, st) {
      AppCrashReporter.recordError(
        e,
        st,
        reason: 'auth_clear_local_user_storage',
      );
    }
  }

  void _invalidateSessionProviders() {
    ref.invalidate(onboardingNotifierProvider);
    ref.invalidate(currentProfileProvider);
    ref.invalidate(trackingNotifierProvider);
    ref.invalidate(clubsProvider);
    ref.invalidate(communityEventsProvider);
    ref.invalidate(trackingPreferencesProvider);
    ref.invalidate(runReceiptNotifierProvider);
  }
}

final authNotifierProvider = NotifierProvider<AuthNotifier, void>(AuthNotifier.new);
