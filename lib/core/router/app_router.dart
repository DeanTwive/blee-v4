import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../constants/app_colors.dart';
import '../constants/app_spacing.dart';
import '../constants/app_typography.dart';
import '../../features/auth/presentation/auth_providers.dart';
import '../../features/auth/presentation/login_screen.dart';
import '../../features/home/presentation/home_screen.dart';
import '../../features/onboarding/presentation/onboarding_screen.dart';
import '../../features/tracking/presentation/tracking_screen.dart';
import '../../features/tracking/presentation/post_run_screen.dart';
import '../../features/tracking/presentation/activity_detail_screen.dart';
import '../../features/tracking/domain/run_summary_entity.dart';
import '../../features/tracking/domain/run_history_provider.dart';

// Route name constants — prevents magic strings
abstract final class Routes {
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
    initialLocation: Routes.login,
    refreshListenable: authNotifier,
    redirect: (context, state) {
      final authAsync = ref.read(authStateProvider);
      final profileAsync = ref.read(currentProfileProvider);
      final loc = state.matchedLocation;
      final isOnLoginPage = loc == Routes.login;

      // While auth is loading, stay on login without leaking protected screens
      if (authAsync.isLoading) {
        return isOnLoginPage ? null : Routes.login;
      }

      final user = authAsync.value;
      final isLoggedIn = user != null;

      // Not logged in → always to login
      if (!isLoggedIn) {
        return isOnLoginPage ? null : Routes.login;
      }

      // Logged in + profile still loading while on login → wait before redirecting
      if (profileAsync.isLoading && isOnLoginPage) {
        return null;
      }

      final profile = profileAsync.value;

      // Enforce onboarding globally for incomplete profiles
      if (profile != null &&
          !profile.onboardingComplete &&
          loc != Routes.onboarding) {
        return Routes.onboarding;
      }

      // Completed onboarding → move off login or onboarding to home
      if (profile != null &&
          profile.onboardingComplete &&
          (isOnLoginPage || loc == Routes.onboarding)) {
        return Routes.home;
      }

      // Logged in, profile resolved as null (e.g. offline / Supabase uninitialized)
      if (isOnLoginPage && !profileAsync.isLoading) {
        return Routes.home;
      }

      // Safe guards for web reload / direct navigation to post-run
      if (loc == Routes.postRun && state.extra == null) {
        final history = ref.read(runHistoryNotifierProvider);
        if (history.runs.isEmpty) {
          return Routes.home;
        }
      }

      return null;
    },
    routes: [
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
          RunSummaryEntity? run;
          String runnerName =
              ref.read(currentProfileProvider).value?.displayName ?? 'Runner';

          if (state.extra is Map<String, dynamic>) {
            final extra = state.extra as Map<String, dynamic>;
            if (extra['run'] is RunSummaryEntity) {
              run = extra['run'] as RunSummaryEntity;
            }
            if (extra['runnerName'] is String) {
              runnerName = extra['runnerName'] as String;
            }
          } else if (state.extra is RunSummaryEntity) {
            run = state.extra as RunSummaryEntity;
          } else {
            final runId = state.uri.queryParameters['id'];
            if (runId != null && runId.isNotEmpty) {
              final history = ref.read(runHistoryNotifierProvider);
              run = history.runs.where((r) => r.runId == runId).firstOrNull;
            }
          }

          if (run == null) {
            return const _RunNotFoundPage();
          }
          return ActivityDetailScreen(
            run: run,
            runnerName: runnerName,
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
