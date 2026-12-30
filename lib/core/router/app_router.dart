import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../constants/app_colors.dart';
import '../constants/app_spacing.dart';
import '../constants/app_typography.dart';
import '../../features/auth/presentation/auth_providers.dart';
import '../../features/auth/presentation/login_screen.dart';
import '../../features/home/presentation/home_screen.dart';
import '../../features/onboarding/presentation/onboarding_notifier.dart';
import '../../features/onboarding/presentation/onboarding_screen.dart';
import '../../features/tracking/domain/run_history_provider.dart';
import '../../features/tracking/domain/run_summary_entity.dart';
import '../../features/tracking/presentation/activity_detail_screen.dart';
import '../../features/tracking/presentation/post_run_screen.dart';
import '../../features/tracking/presentation/tracking_screen.dart';

// Route name constants — prevents magic strings
abstract final class Routes {
  static const splash = '/splash';
  static const login = '/login';
  static const home = '/home';
  static const onboarding = '/onboarding';
  static const tracking = '/tracking';
  static const postRun = '/post-run';
  static const activityDetail = '/activity-detail';
}

final appRouterProvider = Provider<GoRouter>((ref) {
  // Listenable that rebuilds the router when auth or profile state changes
  final authNotifier = _RouterNotifier(ref);

  final router = GoRouter(
    initialLocation: Routes.splash,
    refreshListenable: authNotifier,
    redirect: (context, state) {
      final authAsync = ref.read(authStateProvider);
      final profileAsync = ref.read(currentProfileProvider);
      final loc = state.matchedLocation;
      final isOnSplash = loc == Routes.splash;
      final isOnLogin = loc == Routes.login;
      final isInActiveRunFlow =
          loc == Routes.tracking || loc == Routes.postRun;

      // 1. While auth is resolving on cold start, show splash (never flash LoginScreen)
      if (authAsync.isLoading) {
        return isOnSplash ? null : Routes.splash;
      }

      final user = authAsync.value;
      final isLoggedIn = user != null;

      // 2. Not logged in → always to login
      if (!isLoggedIn) {
        return isOnLogin ? null : Routes.login;
      }

      // 3. Never redirect away from an active run or post-run screen on late profile updates
      if (isInActiveRunFlow) {
        if (loc == Routes.postRun && state.extra == null) {
          final history = ref.read(runHistoryNotifierProvider);
          if (history.runs.isEmpty) {
            return Routes.home;
          }
        }
        return null;
      }

      // 4. Guest runners enter /home smoothly without mandatory 7-step onboarding
      if (user.isAnonymous) {
        if (isOnSplash || isOnLogin) {
          return Routes.home;
        }
        return null;
      }

      // 5. Logged-in non-guest user while profile is still loading on splash/login
      //    → stay on splash so new users never bounce through /home!
      if (profileAsync.isLoading) {
        if (isOnSplash || isOnLogin) {
          return isOnSplash ? null : Routes.splash;
        }
        return null;
      }

      final profile = profileAsync.value;

      // 6. Enforce onboarding globally for incomplete non-guest profiles
      if (profile != null &&
          !profile.onboardingComplete &&
          loc != Routes.onboarding) {
        return Routes.onboarding;
      }

      // 7. Completed onboarding → move off splash/login/onboarding to home (or tracking)
      if (profile != null &&
          profile.onboardingComplete &&
          (isOnSplash || isOnLogin || loc == Routes.onboarding)) {
        if (loc == Routes.onboarding &&
            ref.read(onboardingNotifierProvider).launchRunAfterComplete) {
          return Routes.tracking;
        }
        return Routes.home;
      }

      // 8. Logged in, profile resolved as null (offline first-time / Supabase unconfigured)
      if (isOnSplash || isOnLogin) {
        return Routes.home;
      }

      return null;
    },
    routes: [
      GoRoute(
        path: Routes.splash,
        name: 'splash',
        builder: (context, state) => const _SplashScreen(),
      ),
      GoRoute(
        path: Routes.login,
        name: 'login',
        builder: (context, state) => const LoginScreen(),
      ),
      GoRoute(
        path: Routes.onboarding,
        name: 'onboarding',
        builder: (context, state) => const OnboardingScreen(),
      ),
      GoRoute(
        path: Routes.home,
        name: 'home',
        builder: (context, state) => const HomeScreen(),
      ),
      GoRoute(
        path: Routes.tracking,
        name: 'tracking',
        builder: (context, state) => const TrackingScreen(),
      ),
      GoRoute(
        path: Routes.postRun,
        name: 'postRun',
        builder: (context, state) {
          RunSummaryEntity? summary;
          if (state.extra is RunSummaryEntity) {
            summary = state.extra as RunSummaryEntity;
          } else {
            final history = ref.read(runHistoryNotifierProvider);
            summary = history.runs.isNotEmpty ? history.runs.first : null;
          }

          if (summary == null) {
            return const HomeScreen();
          }
          return PostRunScreen(summary: summary);
        },
      ),
      GoRoute(
        path: Routes.activityDetail,
        name: 'activityDetail',
        builder: (context, state) {
          RunSummaryEntity? extraRun;
          String? extraRunnerName;

          if (state.extra is Map<String, dynamic>) {
            final extra = state.extra as Map<String, dynamic>;
            if (extra['run'] is RunSummaryEntity) {
              extraRun = extra['run'] as RunSummaryEntity;
            }
            if (extra['runnerName'] is String) {
              extraRunnerName = extra['runnerName'] as String;
            }
          } else if (state.extra is RunSummaryEntity) {
            extraRun = state.extra as RunSummaryEntity;
          }

          return _ActivityDetailLoader(
            initialRun: extraRun,
            initialRunnerName: extraRunnerName,
            runId: state.uri.queryParameters['id'],
          );
        },
      ),
    ],
    errorBuilder: (context, state) => const _ErrorPage(),
  );

  ref.onDispose(() {
    router.dispose();
    authNotifier.dispose();
  });

  return router;
});

/// Makes GoRouter react to auth & profile state changes via Riverpod.
class _RouterNotifier extends ChangeNotifier {
  _RouterNotifier(Ref ref) {
    ref.listen(authStateProvider, (previous, next) => notifyListeners());
    ref.listen(currentProfileProvider, (previous, next) => notifyListeners());
  }
}

class _SplashScreen extends StatelessWidget {
  const _SplashScreen();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.surfaceBackground,
      body: SafeArea(
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.lg,
                  vertical: AppSpacing.sm,
                ),
                decoration: BoxDecoration(
                  gradient: AppColors.primaryGradient,
                  borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                  boxShadow: [
                    BoxShadow(
                      color: AppColors.primary.withValues(alpha: 0.25),
                      blurRadius: 16,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: const Text(
                  '🐝 BLEE',
                  style: TextStyle(
                    color: AppColors.onPrimary,
                    fontWeight: FontWeight.w900,
                    fontSize: 20,
                    letterSpacing: 1.5,
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.xl),
              const SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: AppColors.primary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ActivityDetailLoader extends ConsumerWidget {
  final RunSummaryEntity? initialRun;
  final String? initialRunnerName;
  final String? runId;

  const _ActivityDetailLoader({
    required this.initialRun,
    required this.initialRunnerName,
    required this.runId,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final runnerName = initialRunnerName ??
        ref.watch(currentProfileProvider).value?.displayName ??
        'Runner';

    if (initialRun != null) {
      return ActivityDetailScreen(
        run: initialRun!,
        runnerName: runnerName,
      );
    }

    final id = runId?.trim();
    if (id == null || id.isEmpty) {
      return const _RunNotFoundPage();
    }

    final history = ref.watch(runHistoryNotifierProvider);
    final match = history.runs.where((r) => r.runId == id).firstOrNull;
    if (match != null) {
      return ActivityDetailScreen(
        run: match,
        runnerName: runnerName,
      );
    }

    if (history.isLoading) {
      return const _ActivityDetailSkeleton();
    }

    return const _RunNotFoundPage();
  }
}

class _ActivityDetailSkeleton extends StatelessWidget {
  const _ActivityDetailSkeleton();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Run Details')),
      body: SafeArea(
        child: Padding(
          padding: AppSpacing.paddingMd,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                height: 220,
                decoration: BoxDecoration(
                  color: AppColors.surfaceElevated,
                  borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
                  border: Border.all(color: AppColors.surfaceBorder),
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              Container(
                height: 96,
                decoration: BoxDecoration(
                  color: AppColors.surfaceBase,
                  borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                  border: Border.all(color: AppColors.surfaceBorder),
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              Container(
                height: 72,
                decoration: BoxDecoration(
                  color: AppColors.surfaceBase,
                  borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                  border: Border.all(color: AppColors.surfaceBorder),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RunNotFoundPage extends StatelessWidget {
  const _RunNotFoundPage();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Run Details')),
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: AppSpacing.paddingXl,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.search_off_rounded,
                  size: 56,
                  color: AppColors.textSecondary,
                ),
                const SizedBox(height: AppSpacing.md),
                Text(
                  'Run not found',
                  style: AppTypography.titleLarge,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  'We couldn\'t find that run in your history. It may have been removed or the link is invalid.',
                  style: AppTypography.bodyMedium,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: AppSpacing.xl),
                ElevatedButton(
                  onPressed: () => context.go(Routes.home),
                  child: const Text('Back to Home'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ErrorPage extends StatelessWidget {
  const _ErrorPage();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: AppSpacing.paddingXl,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.explore_off_rounded,
                  size: 56,
                  color: AppColors.textSecondary,
                ),
                const SizedBox(height: AppSpacing.md),
                Text(
                  'Page not found',
                  style: AppTypography.titleLarge,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  'We couldn\'t open that screen. Head back home to keep moving.',
                  style: AppTypography.bodyMedium,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: AppSpacing.xl),
                ElevatedButton(
                  onPressed: () => context.go(Routes.home),
                  child: const Text('Back to Home'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
