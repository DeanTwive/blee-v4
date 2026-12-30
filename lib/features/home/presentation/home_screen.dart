import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart' show LocationPermission;
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/analytics/analytics_service.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_spacing.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/router/app_router.dart';
import '../../../core/utils/geo_math.dart';
import '../../../core/utils/result.dart';
import '../../../core/widgets/bouncy_pressable.dart';
import '../../auth/data/auth_repository.dart' show AuthFailureException;
import '../../auth/domain/profile_entity.dart';
import '../../auth/domain/user_entity.dart';
import '../../auth/presentation/auth_providers.dart';
import '../../tracking/data/gps_repository.dart';
import '../../tracking/domain/run_history_provider.dart';
import '../../tracking/domain/run_summary_entity.dart';
import '../../tracking/domain/tracking_preferences_provider.dart';
import '../../tracking/presentation/tracking_notifier.dart';
import '../domain/clubs_provider.dart';
import '../domain/community_events_provider.dart';

const Map<String, String> _kIdentityGoalLabels = {
  'mental_clarity': 'Mental Clarity',
  'health': 'Health & Longevity',
  'marathon_prep': 'Race / Marathon Prep',
  'community': 'Community',
  'weight_loss': 'Energy & Vitality',
  'habit': 'Build a Habit',
};

const String _kDefaultCommunityLabel = 'Your Local Community';
const String _kPrivacyUrl = 'https://blee.run/privacy';
const String _kTermsUrl = 'https://blee.run/terms';

// ── Local City Override Provider (user-namespaced persistence) ───────────────

class _LocalCityOverrideNotifier extends Notifier<String?> {
  static const String _keyPrefix = 'blee_city_override_v1_';
  String _activeNamespace = 'guest';
  int _generation = 0;

  String _namespaceFor(String? uid) {
    final trimmed = uid?.trim();
    if (trimmed == null || trimmed.isEmpty || trimmed == 'anonymous') {
      return 'guest';
    }
    return trimmed;
  }

  @override
  String? build() {
    _activeNamespace = _namespaceFor(ref.read(authStateProvider).value?.id);
    final initialGen = _generation;

    Future.microtask(() {
      if (!ref.mounted) return;
      unawaited(_load(_activeNamespace, expectedGen: initialGen));
    });

    ref.listen<AsyncValue<UserEntity?>>(authStateProvider, (prev, next) {
      if (next.isLoading) return;
      final nextNs = _namespaceFor(next.value?.id);
      if (nextNs == _activeNamespace) return;
      _activeNamespace = nextNs;
      _generation++;
      final gen = _generation;
      state = null;
      unawaited(_load(nextNs, expectedGen: gen));
    });

    return null;
  }

  Future<void> _load(String namespace, {required int expectedGen}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!ref.mounted ||
          _activeNamespace != namespace ||
          _generation != expectedGen) {
        return;
      }
      final stored = prefs.getString('$_keyPrefix$namespace')?.trim();
      state = (stored != null && stored.isNotEmpty) ? stored : null;
    } catch (_) {
      // Fall back gracefully when SharedPreferences is unavailable.
    }
  }

  Future<void> setCity(String rawCity) async {
    final trimmed = rawCity.trim();
    _generation++;
    state = trimmed.isNotEmpty ? trimmed : null;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (trimmed.isNotEmpty) {
        await prefs.setString('$_keyPrefix$_activeNamespace', trimmed);
      } else {
        await prefs.remove('$_keyPrefix$_activeNamespace');
      }
    } catch (_) {
      // Non-fatal persistence failure.
    }
  }
}

final _localCityOverrideProvider =
    NotifierProvider<_LocalCityOverrideNotifier, String?>(
  _LocalCityOverrideNotifier.new,
);

// ── Formatting & Helper Utilities ────────────────────────────────────────────

String _formatIdentityGoal(String? rawGoal) {
  if (rawGoal == null || rawGoal.trim().isEmpty) {
    return 'Mental Clarity';
  }
  return _kIdentityGoalLabels[rawGoal] ?? rawGoal;
}

String _resolveIdentityGoalKey(String? rawGoal) {
  if (rawGoal == null || rawGoal.trim().isEmpty) {
    return 'mental_clarity';
  }
  if (_kIdentityGoalLabels.containsKey(rawGoal)) {
    return rawGoal;
  }
  final lower = rawGoal.toLowerCase();
  if (lower.contains('mental') || lower.contains('clarity')) {
    return 'mental_clarity';
  }
  if (lower.contains('marathon') || lower.contains('race')) {
    return 'marathon_prep';
  }
  if (lower.contains('community') || lower.contains('social')) {
    return 'community';
  }
  if (lower.contains('weight') ||
      lower.contains('energy') ||
      lower.contains('vitality')) {
    return 'weight_loss';
  }
  if (lower.contains('habit')) {
    return 'habit';
  }
  return 'health';
}

String _resolveCommunityCity(ProfileEntity? profile, String? localOverride) {
  final override = localOverride?.trim();
  if (override != null && override.isNotEmpty) {
    return override;
  }
  final profileCity = profile?.city.trim();
  if (profileCity != null && profileCity.isNotEmpty) {
    return profileCity;
  }
  return _kDefaultCommunityLabel;
}

String _formatRunTimestamp(DateTime rawDate) {
  final local = rawDate.toLocal();
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final runDay = DateTime(local.year, local.month, local.day);
  final dayDiff = today.difference(runDay).inDays;

  final hour12 = local.hour % 12 == 0 ? 12 : local.hour % 12;
  final minute = local.minute.toString().padLeft(2, '0');
  final period = local.hour >= 12 ? 'PM' : 'AM';
  final timeStr = '$hour12:$minute $period';

  if (dayDiff == 0) return 'Today · $timeStr';
  if (dayDiff == 1) return 'Yesterday · $timeStr';

  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  final monthLabel = months[(local.month - 1).clamp(0, 11)];
  if (local.year != now.year) {
    return '$monthLabel ${local.day}, ${local.year} · $timeStr';
  }
  return '$monthLabel ${local.day} · $timeStr';
}

String _formatLifetimeDuration(int totalSeconds) {
  if (totalSeconds <= 0) return '0m';
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  if (hours > 0) {
    return minutes > 0 ? '${hours}h ${minutes}m' : '${hours}h';
  }
  if (minutes > 0) return '${minutes}m';
  return '${totalSeconds}s';
}

bool _shouldShowVolumeSpikeTip(RunHistoryState runHistory) {
  final weeklyKm = runHistory.weeklyDistanceKm;
  if (weeklyKm < 5.0 || runHistory.runs.length < 2) return false;

  final now = DateTime.now();
  final startOfThisWeek =
      DateTime(now.year, now.month, now.day - (now.weekday - 1));
  final startOfPriorWeek = startOfThisWeek.subtract(const Duration(days: 7));

  double priorWeekKm = 0.0;
  int priorRunsCount = 0;
  for (final run in runHistory.runs) {
    final endedLocal = run.endedAt.toLocal();
    if (endedLocal.isBefore(startOfThisWeek)) {
      priorRunsCount++;
      if (!endedLocal.isBefore(startOfPriorWeek)) {
        priorWeekKm += run.distanceKm;
      }
    }
  }

  if (priorWeekKm >= 2.0) {
    return weeklyKm > priorWeekKm * 1.2;
  }
  return (priorRunsCount > 0 && weeklyKm >= 12.0) ||
      (runHistory.weeklyRunsCount >= 4 && weeklyKm >= 25.0);
}

bool _isAlreadyOnTrackingRoute(BuildContext context) {
  try {
    final router = GoRouter.of(context);
    final currentPath = router.routerDelegate.currentConfiguration.uri.path;
    return currentPath == Routes.tracking;
  } catch (_) {
    return false;
  }
}

void _launchTrackerSafely(BuildContext context, WidgetRef ref) {
  final trackingState = ref.read(trackingNotifierProvider);
  if (trackingState.isCheckingRecovery) return;
  if (_isAlreadyOnTrackingRoute(context)) return;

  if (!trackingState.isActive &&
      trackingState.status != TrackingStatus.acquiring &&
      trackingState.unfinishedRun == null) {
    ref.read(trackingNotifierProvider.notifier).startRun();
  }
  context.push(Routes.tracking);
}

void _openTrackerForRecoveryOrResume(BuildContext context, WidgetRef ref) {
  final trackingState = ref.read(trackingNotifierProvider);
  if (trackingState.isCheckingRecovery) return;
  if (_isAlreadyOnTrackingRoute(context)) return;
  context.push(Routes.tracking);
}

void _toggleEventRsvpWithFeedback({
  required BuildContext context,
  required WidgetRef ref,
  required CommunityEvent event,
}) {
  final willConfirm = !event.isRsvp;
  ref.read(communityEventsProvider.notifier).toggleRsvp(event.id);
  unawaited(
    ref.read(analyticsServiceProvider).logEvent(
      willConfirm ? 'event_rsvp_confirmed' : 'event_rsvp_cancelled',
      parameters: {
        'event_id': event.id,
        'event_title': event.title,
      },
    ),
  );
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        willConfirm
            ? 'RSVP confirmed for ${event.title}! 🐝'
            : 'RSVP cancelled for ${event.title}',
      ),
      behavior: SnackBarBehavior.floating,
    ),
  );
}

void _toggleClubJoinWithFeedback({
  required BuildContext context,
  required WidgetRef ref,
  required ClubEntity club,
}) {
  final willJoin = !club.isJoined;
  ref.read(clubsProvider.notifier).toggleJoin(club.id);
  unawaited(
    ref.read(analyticsServiceProvider).logEvent(
      willJoin ? 'club_joined' : 'club_left',
      parameters: {
        'club_id': club.id,
        'club_name': club.name,
      },
    ),
  );
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        willJoin ? 'Joined ${club.name}! 🐝' : 'Left ${club.name}',
      ),
      behavior: SnackBarBehavior.floating,
    ),
  );
}

// ── Home Screen Shell ────────────────────────────────────────────────────────

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  int _selectedIndex = 0;

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authStateProvider).value;
    final profileAsync = ref.watch(currentProfileProvider);
    final profile = profileAsync.value;
    final isProfileLoading = profileAsync.isLoading && profile == null;
    final cityOverride = ref.watch(_localCityOverrideProvider);
    final resolvedCity = _resolveCommunityCity(profile, cityOverride);

    final displayName = profile?.displayName ??
        user?.displayName ??
        (user?.isAnonymous == true ? 'Guest Runner' : 'Runner');

    final tierLabel = profile?.tierLabel ?? 'PACER';
    final tierColor = switch (profile?.tier ?? 'pacer') {
      'strider' => AppColors.primary,
      'elite' => AppColors.safetyOrangeText,
      _ => AppColors.electricCobaltText,
    };

    const titles = ['Home', 'Track', 'Clubs', 'Profile'];

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: AppSpacing.xxs,
              ),
              decoration: BoxDecoration(
                color: AppColors.primary,
                borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
              ),
              child: const Text(
                '🐝 BLEE',
                style: TextStyle(
                  color: AppColors.onPrimary,
                  fontWeight: FontWeight.w900,
                  fontSize: 14,
                  letterSpacing: 1.0,
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Flexible(
              child: Text(
                titles[_selectedIndex],
                style: AppTypography.titleMedium,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
      body: SafeArea(
        child: IndexedStack(
          index: _selectedIndex,
          children: [
            _DashboardTab(
              displayName: displayName,
              tierLabel: tierLabel,
              tierColor: tierColor,
              profile: profile,
              isProfileLoading: isProfileLoading,
              resolvedCity: resolvedCity,
              onNavigateToProfile: () => setState(() => _selectedIndex = 3),
              onNavigateToClubs: () => setState(() => _selectedIndex = 2),
            ),
            _TrackTab(
              tierLabel: tierLabel,
              tierColor: tierColor,
            ),
            _ClubsTab(resolvedCity: resolvedCity),
            _ProfileTab(
              displayName: displayName,
              tierLabel: tierLabel,
              tierColor: tierColor,
              profile: profile,
              isProfileLoading: isProfileLoading,
              resolvedCity: resolvedCity,
            ),
          ],
        ),
      ),
      bottomNavigationBar: Container(
        decoration: const BoxDecoration(
          color: AppColors.surfaceElevated,
          border: Border(
            top: BorderSide(color: AppColors.surfaceBorder, width: 1),
          ),
        ),
        child: NavigationBar(
          selectedIndex: _selectedIndex,
          onDestinationSelected: (index) {
            setState(() => _selectedIndex = index);
          },
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.dashboard_outlined),
              selectedIcon: Icon(Icons.dashboard_rounded),
              label: 'Home',
            ),
            NavigationDestination(
              icon: Icon(Icons.directions_run_outlined),
              selectedIcon: Icon(Icons.directions_run_rounded),
              label: 'Track',
            ),
            NavigationDestination(
              icon: Icon(Icons.groups_outlined),
              selectedIcon: Icon(Icons.groups_rounded),
              label: 'Clubs',
            ),
            NavigationDestination(
              icon: Icon(Icons.person_outline_rounded),
              selectedIcon: Icon(Icons.person_rounded),
              label: 'Profile',
            ),
          ],
        ),
      ),
    );
  }
}

// ── Shared Skeleton & Recovery Widgets ───────────────────────────────────────

class _SkeletonBox extends StatelessWidget {
  final double height;
  final double? width;
  final double radius;

  const _SkeletonBox({
    required this.height,
    this.width,
    this.radius = AppSpacing.radiusSm,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      height: height,
      width: width,
      decoration: BoxDecoration(
        color: AppColors.surfaceBorder.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(radius),
      ),
    );
  }
}

class _InterruptedRunBanner extends StatelessWidget {
  final Map<String, dynamic> unfinishedRun;
  final VoidCallback onRecover;

  const _InterruptedRunBanner({
    required this.unfinishedRun,
    required this.onRecover,
  });

  @override
  Widget build(BuildContext context) {
    final distMeters =
        (unfinishedRun['distance_meters'] as num?)?.toDouble() ?? 0.0;
    final elapsedMs = (unfinishedRun['elapsed_ms'] as num?)?.toInt() ??
        (unfinishedRun['moving_ms'] as num?)?.toInt() ??
        0;
    final subtitle = (distMeters > 0 || elapsedMs > 0)
        ? '${(distMeters / 1000).toStringAsFixed(2)} km · ${GeoMath.formatDuration(elapsedMs ~/ 1000)} saved locally'
        : 'Resume or save your interrupted session';

    return BouncyPressable(
      onTap: onRecover,
      child: Container(
        padding: AppSpacing.paddingMd,
        decoration: BoxDecoration(
          color: AppColors.warning.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
          border: Border.all(
            color: AppColors.warning.withValues(alpha: 0.55),
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: AppColors.warning.withValues(alpha: 0.2),
                shape: BoxShape.circle,
              ),
              alignment: Alignment.center,
              child: const Icon(
                Icons.restore_rounded,
                color: AppColors.warning,
                size: 22,
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'RECOVER INTERRUPTED RUN',
                    style: AppTypography.badge.copyWith(
                      color: AppColors.warning,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: AppSpacing.xxxs),
                  Text(
                    subtitle,
                    style: AppTypography.caption.copyWith(
                      color: AppColors.textPrimary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.xs),
            const Icon(
              Icons.chevron_right_rounded,
              color: AppColors.warning,
              size: 22,
            ),
          ],
        ),
      ),
    );
  }
}

class _ActiveRunStatusPill extends StatelessWidget {
  final TrackingState trackingState;

  const _ActiveRunStatusPill({required this.trackingState});

  @override
  Widget build(BuildContext context) {
    final isPaused = trackingState.status == TrackingStatus.paused;
    final badgeColor = isPaused ? AppColors.warning : AppColors.success;
    final statusText = isPaused ? 'RUN PAUSED' : 'RUN IN PROGRESS';
    final metricsText =
        '${trackingState.distanceKm.toStringAsFixed(2)} km · ${GeoMath.formatDuration(trackingState.elapsedSeconds)}';

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: badgeColor.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
        border: Border.all(color: badgeColor.withValues(alpha: 0.45)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isPaused
                ? Icons.pause_circle_filled_rounded
                : Icons.directions_run_rounded,
            color: badgeColor,
            size: 16,
          ),
          const SizedBox(width: AppSpacing.xs),
          Flexible(
            child: Text(
              '$statusText · $metricsText',
              style: AppTypography.caption.copyWith(
                color: badgeColor,
                fontWeight: FontWeight.w800,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

// ── Tab 0: Home / Dashboard ──────────────────────────────────────────────────

class _DashboardTab extends ConsumerWidget {
  final String displayName;
  final String tierLabel;
  final Color tierColor;
  final ProfileEntity? profile;
  final bool isProfileLoading;
  final String resolvedCity;
  final VoidCallback onNavigateToProfile;
  final VoidCallback onNavigateToClubs;

  const _DashboardTab({
    required this.displayName,
    required this.tierLabel,
    required this.tierColor,
    required this.profile,
    required this.isProfileLoading,
    required this.resolvedCity,
    required this.onNavigateToProfile,
    required this.onNavigateToClubs,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authStateProvider).value;
    final isGuest = user?.isAnonymous == true;
    final runHistory = ref.watch(runHistoryNotifierProvider);
    final trackingState = ref.watch(trackingNotifierProvider);
    final events = ref.watch(communityEventsProvider);
    final nextEvent = events.firstOrNull;

    final isHistoryInitialLoading =
        runHistory.isLoading && runHistory.runs.isEmpty;
    final weeklyKm = runHistory.weeklyDistanceKm;
    final weeklyRunsCount = runHistory.weeklyRunsCount;
    final rhythmTarget = profile?.weeklyRhythmTarget ?? 3;
    final rhythmWeeks = profile?.rhythmWeeks ?? 0;
    final rhythmProgress = rhythmTarget > 0
        ? (weeklyRunsCount / rhythmTarget).clamp(0.0, 1.0)
        : 0.0;
    final showVolumeSpikeTip =
        !isHistoryInitialLoading && _shouldShowVolumeSpikeTip(runHistory);

    final hasActiveRun = trackingState.isActive;
    final hasUnfinishedRun =
        !hasActiveRun && trackingState.unfinishedRun != null;
    final primaryCtaDisabled = trackingState.isCheckingRecovery;

    return ListView(
      padding: AppSpacing.screenPadding,
      children: [
        // Interrupted Run Recovery Banner
        if (hasUnfinishedRun) ...[
          _InterruptedRunBanner(
            unfinishedRun: trackingState.unfinishedRun!,
            onRecover: () => _openTrackerForRecoveryOrResume(context, ref),
          ),
          const SizedBox(height: AppSpacing.md),
        ],

        // Guest Mode Tip OR Offline / Pending Sync Pill
        if (isGuest) ...[
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.sm,
            ),
            decoration: BoxDecoration(
              color: AppColors.electricCobalt.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
              border: Border.all(
                color: AppColors.electricCobaltText.withValues(alpha: 0.35),
              ),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.cloud_off_rounded,
                  color: AppColors.electricCobaltText,
                  size: 18,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    'Guest mode — create an account to back up your runs',
                    style: AppTypography.caption.copyWith(
                      color: AppColors.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.md),
        ] else if (runHistory.pendingSyncCount > 0) ...[
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.xs,
            ),
            decoration: BoxDecoration(
              color: AppColors.warning.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
              border: Border.all(
                color: AppColors.warning.withValues(alpha: 0.45),
              ),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.cloud_upload_outlined,
                  color: AppColors.warning,
                  size: 18,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    '${runHistory.pendingSyncCount} ${runHistory.pendingSyncCount == 1 ? 'run' : 'runs'} pending cloud sync',
                    style: AppTypography.caption.copyWith(
                      color: AppColors.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.primary,
                    minimumSize: const Size(
                      AppSpacing.minTouchTarget,
                      AppSpacing.minTouchTarget,
                    ),
                    padding:
                        const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
                  ),
                  onPressed: runHistory.isSyncing
                      ? null
                      : () async {
                          final messenger = ScaffoldMessenger.of(context);
                          final allSynced = await ref
                              .read(runHistoryNotifierProvider.notifier)
                              .syncPending();
                          messenger.showSnackBar(
                            SnackBar(
                              content: Text(
                                allSynced
                                    ? 'All runs synced!'
                                    : 'Still offline — will sync automatically',
                              ),
                              behavior: SnackBarBehavior.floating,
                            ),
                          );
                        },
                  child: runHistory.isSyncing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: AppColors.primary,
                          ),
                        )
                      : const Text(
                          'Sync Now',
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 12,
                          ),
                        ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.md),
        ],

        // Runner Identity Card (with loading skeleton)
        if (isProfileLoading) ...[
          Container(
            padding: AppSpacing.paddingLg,
            decoration: BoxDecoration(
              color: AppColors.surfaceElevated,
              borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
              border: Border.all(color: AppColors.surfaceBorder),
            ),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    _SkeletonBox(
                      height: 52,
                      width: 52,
                      radius: AppSpacing.radiusFull,
                    ),
                    SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _SkeletonBox(height: 18, width: 140),
                          SizedBox(height: AppSpacing.xs),
                          _SkeletonBox(height: 14, width: 180),
                        ],
                      ),
                    ),
                  ],
                ),
                SizedBox(height: AppSpacing.md),
                _SkeletonBox(height: 8),
              ],
            ),
          ),
        ] else ...[
          BouncyPressable(
            onTap: onNavigateToProfile,
            child: Container(
              padding: AppSpacing.paddingLg,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    AppColors.surfaceElevated,
                    tierColor.withValues(alpha: 0.08),
                  ],
                ),
                borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
                border: Border.all(color: tierColor.withValues(alpha: 0.35)),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.25),
                    blurRadius: 16,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 52,
                        height: 52,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: LinearGradient(
                            colors: [
                              tierColor.withValues(alpha: 0.3),
                              tierColor.withValues(alpha: 0.1),
                            ],
                          ),
                          border: Border.all(
                            color: tierColor.withValues(alpha: 0.5),
                            width: 1.5,
                          ),
                        ),
                        alignment: Alignment.center,
                        child: const Text('🏃', style: TextStyle(fontSize: 26)),
                      ),
                      const SizedBox(width: AppSpacing.md),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              displayName,
                              style: AppTypography.titleMedium,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: AppSpacing.xxs),
                            Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: AppSpacing.xs,
                                    vertical: AppSpacing.xxxs,
                                  ),
                                  decoration: BoxDecoration(
                                    color: tierColor.withValues(alpha: 0.2),
                                    borderRadius: BorderRadius.circular(
                                      AppSpacing.radiusSm,
                                    ),
                                  ),
                                  child: Text(
                                    tierLabel,
                                    style: AppTypography.badge.copyWith(
                                      color: tierColor,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: AppSpacing.xs),
                                Flexible(
                                  child: Text(
                                    '• $resolvedCity',
                                    style: AppTypography.caption,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const Icon(
                        Icons.chevron_right_rounded,
                        color: AppColors.textTertiary,
                        size: 20,
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.md),
                  const Divider(color: AppColors.surfaceBorder, height: 1),
                  const SizedBox(height: AppSpacing.sm),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text(
                            'Weekly Rhythm',
                            style: AppTypography.bodyMedium,
                          ),
                          const SizedBox(width: AppSpacing.xs),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.xs,
                              vertical: AppSpacing.xxxs,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.primaryMuted,
                              borderRadius: BorderRadius.circular(
                                AppSpacing.radiusSm,
                              ),
                            ),
                            child: Text(
                              rhythmWeeks > 0
                                  ? '$rhythmWeeks ${rhythmWeeks == 1 ? 'wk' : 'wks'} rhythm'
                                  : 'Building rhythm',
                              style: AppTypography.caption.copyWith(
                                color: AppColors.primary,
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      Flexible(
                        child: Text(
                          '$weeklyRunsCount of $rhythmTarget runs',
                          style: AppTypography.caption.copyWith(
                            color: AppColors.primary,
                            fontWeight: FontWeight.w700,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(AppSpacing.radiusFull),
                    child: LinearProgressIndicator(
                      value: rhythmProgress,
                      minHeight: 5,
                      backgroundColor: AppColors.surfaceBorder,
                      valueColor: AlwaysStoppedAnimation<Color>(
                        rhythmProgress >= 1.0
                            ? AppColors.success
                            : AppColors.primary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],

        // Gentle Acute Weekly Volume-Spike Recovery Tip (non-blocking)
        if (showVolumeSpikeTip) ...[
          const SizedBox(height: AppSpacing.md),
          Container(
            padding: AppSpacing.paddingMd,
            decoration: BoxDecoration(
              color: AppColors.surfaceElevated,
              borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
              border: Border.all(
                color: AppColors.electricCobaltText.withValues(alpha: 0.35),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.self_improvement_rounded,
                  color: AppColors.electricCobaltText,
                  size: 20,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Easy Recovery Check-In',
                        style: AppTypography.caption.copyWith(
                          color: AppColors.electricCobaltText,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.xxxs),
                      Text(
                        'Your distance jumped this week. Listen to your legs — an easy shakeout or rest day keeps your rhythm sustainable.',
                        style: AppTypography.caption.copyWith(
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],

        const SizedBox(height: AppSpacing.lg),

        // Hero Volume & Start/Resume Run CTA Card
        Container(
          padding: AppSpacing.paddingXl,
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [AppColors.surfaceHeroStart, AppColors.surfaceBase],
            ),
            borderRadius: BorderRadius.circular(AppSpacing.radiusXl),
            border: Border.all(
              color: hasActiveRun
                  ? AppColors.success.withValues(alpha: 0.45)
                  : AppColors.surfaceBorder,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.3),
                blurRadius: 20,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Column(
            children: [
              if (hasActiveRun) ...[
                _ActiveRunStatusPill(trackingState: trackingState),
                const SizedBox(height: AppSpacing.md),
              ],
              Text(
                "THIS WEEK'S VOLUME",
                style: AppTypography.caption.copyWith(
                  color: AppColors.textSecondary,
                  letterSpacing: 1.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              if (isHistoryInitialLoading) ...[
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: AppSpacing.sm),
                  child: _SkeletonBox(height: 44, width: 150),
                ),
                const _SkeletonBox(height: 14, width: 96),
              ] else ...[
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    weeklyKm > 0 ? weeklyKm.toStringAsFixed(2) : '0.00',
                    style: AppTypography.metricLarge,
                  ),
                ),
                Text(
                  'KILOMETERS',
                  style: AppTypography.caption.copyWith(
                    fontWeight: FontWeight.w700,
                    color: AppColors.primary,
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.xl),
              BouncyPressable(
                enabled: !primaryCtaDisabled,
                child: ElevatedButton.icon(
                  icon: Icon(
                    hasActiveRun
                        ? Icons.directions_run_rounded
                        : Icons.play_arrow_rounded,
                    size: 28,
                  ),
                  label: Text(
                    hasActiveRun
                        ? 'RESUME ACTIVE RUN'
                        : 'START RUN',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onPressed: primaryCtaDisabled
                      ? null
                      : () {
                          if (hasActiveRun) {
                            _openTrackerForRecoveryOrResume(context, ref);
                          } else {
                            _launchTrackerSafely(context, ref);
                          }
                        },
                ),
              ),
            ],
          ),
        ),

        // Community Event Card (Interactive RSVP, Details cue & See All)
        if (nextEvent != null) ...[
          const SizedBox(height: AppSpacing.lg),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('UPCOMING EVENT', style: AppTypography.sectionHeader),
              if (events.length > 1)
                TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.primary,
                    minimumSize: const Size(
                      AppSpacing.minTouchTarget,
                      AppSpacing.minTouchTarget,
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.xs,
                    ),
                  ),
                  onPressed: onNavigateToClubs,
                  child: Text(
                    'See all (${events.length}) ›',
                    style: AppTypography.caption.copyWith(
                      color: AppColors.primary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          _CommunityEventCard(
            event: nextEvent,
            onOpenDetails: () => _showEventDetailsSheet(context, nextEvent),
            onToggleRsvp: () => _toggleEventRsvpWithFeedback(
              context: context,
              ref: ref,
              event: nextEvent,
            ),
          ),
        ],

        // Recent Activity Feed, Loading Skeleton, or Empty State
        const SizedBox(height: AppSpacing.lg),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text('RECENT ACTIVITIES', style: AppTypography.sectionHeader),
            if (!isHistoryInitialLoading && runHistory.runs.isNotEmpty)
              TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.primary,
                  minimumSize: const Size(
                    AppSpacing.minTouchTarget,
                    AppSpacing.minTouchTarget,
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.xs,
                  ),
                ),
                onPressed: () => _showAllRunsHistorySheet(context),
                child: Text(
                  'View All (${runHistory.runs.length}) ›',
                  style: AppTypography.caption.copyWith(
                    color: AppColors.primary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        if (isHistoryInitialLoading) ...[
          for (int i = 0; i < 3; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.sm),
              child: Container(
                padding: AppSpacing.paddingMd,
                decoration: BoxDecoration(
                  color: AppColors.surfaceElevated,
                  borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                  border: Border.all(color: AppColors.surfaceBorder),
                ),
                child: const Row(
                  children: [
                    _SkeletonBox(height: 44, width: 44),
                    SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _SkeletonBox(height: 16, width: 140),
                          SizedBox(height: AppSpacing.xs),
                          _SkeletonBox(height: 12, width: 200),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ] else if (runHistory.recentRuns.isNotEmpty) ...[
          for (final run in runHistory.recentRuns.take(3))
            _RecentRunCard(
              run: run,
              onTap: () {
                context.push(Routes.activityDetail, extra: run);
              },
            ),
        ] else ...[
          Container(
            padding: AppSpacing.paddingLg,
            decoration: BoxDecoration(
              color: AppColors.surfaceElevated,
              borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
              border: Border.all(color: AppColors.surfaceBorder),
            ),
            child: Column(
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: const BoxDecoration(
                    color: AppColors.primaryMuted,
                    shape: BoxShape.circle,
                  ),
                  alignment: Alignment.center,
                  child: const Icon(
                    Icons.directions_run_rounded,
                    color: AppColors.primary,
                    size: 24,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                Text(
                  'Your first run starts your rhythm. Any distance counts — even 10 minutes.',
                  textAlign: TextAlign.center,
                  style: AppTypography.bodyMedium.copyWith(
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                BouncyPressable(
                  enabled: !primaryCtaDisabled,
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.primary,
                      side: BorderSide(
                        color: AppColors.primary.withValues(alpha: 0.6),
                      ),
                      minimumSize: const Size.fromHeight(
                        AppSpacing.minTouchTarget,
                      ),
                    ),
                    icon: const Icon(Icons.play_arrow_rounded, size: 20),
                    label: Text(
                      hasActiveRun
                          ? 'RESUME ACTIVE RUN'
                          : 'START YOUR FIRST RUN',
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                    onPressed: primaryCtaDisabled
                        ? null
                        : () {
                            if (hasActiveRun) {
                              _openTrackerForRecoveryOrResume(context, ref);
                            } else {
                              _launchTrackerSafely(context, ref);
                            }
                          },
                  ),
                ),
              ],
            ),
          ),
        ],

        const SizedBox(height: AppSpacing.lg),
      ],
    );
  }
}

// ── Reusable Community Event Card (No nested BouncyPressable) ────────────────

class _CommunityEventCard extends StatelessWidget {
  final CommunityEvent event;
  final VoidCallback onOpenDetails;
  final VoidCallback onToggleRsvp;

  const _CommunityEventCard({
    required this.event,
    required this.onOpenDetails,
    required this.onToggleRsvp,
  });

  @override
  Widget build(BuildContext context) {
    return BouncyPressable(
      onTap: onOpenDetails,
      child: Container(
        padding: AppSpacing.paddingMd,
        decoration: BoxDecoration(
          color: AppColors.surfaceElevated,
          borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
          border: Border.all(
            color: event.isRsvp
                ? AppColors.primary.withValues(alpha: 0.5)
                : AppColors.surfaceBorder,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Flexible(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.groups_rounded,
                        color: AppColors.primary,
                        size: 18,
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      Flexible(
                        child: Text(
                          'COMMUNITY EVENT · ${event.distance}',
                          style: AppTypography.caption.copyWith(
                            color: AppColors.primary,
                            fontWeight: FontWeight.w800,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.xs),
                if (event.isRsvp)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.xs,
                      vertical: AppSpacing.xxxs,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.primaryMuted,
                      borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                      border: Border.all(
                        color: AppColors.primary.withValues(alpha: 0.5),
                      ),
                    ),
                    child: Text(
                      'CONFIRMED ✓',
                      style: AppTypography.badge.copyWith(
                        color: AppColors.primary,
                        fontSize: 10,
                      ),
                    ),
                  )
                else
                  Text(
                    'Details ›',
                    style: AppTypography.caption.copyWith(
                      color: AppColors.textSecondary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              event.title,
              style: AppTypography.titleMedium,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: AppSpacing.xxs),
            Text(
              '${event.dateSchedule} · ${event.location}',
              style: AppTypography.bodyMedium,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: AppSpacing.md),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        "${event.attendeesCount} Runners RSVP'd",
                        style: AppTypography.caption,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (event.isRsvp)
                        Text(
                          'Details ›',
                          style: AppTypography.caption.copyWith(
                            color: AppColors.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                event.isRsvp
                    ? OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          backgroundColor: AppColors.primaryMuted,
                          foregroundColor: AppColors.primary,
                          side: BorderSide(
                            color: AppColors.primary.withValues(alpha: 0.55),
                          ),
                          minimumSize: const Size(
                            104,
                            AppSpacing.minTouchTarget,
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.sm,
                          ),
                        ),
                        icon: const Icon(Icons.check_rounded, size: 16),
                        label: const Text(
                          'GOING',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        onPressed: onToggleRsvp,
                      )
                    : OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(
                            100,
                            AppSpacing.minTouchTarget,
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.md,
                          ),
                        ),
                        onPressed: onToggleRsvp,
                        child: const Text(
                          'RSVP',
                          style: TextStyle(fontSize: 13),
                        ),
                      ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ── Recent Run Card ──────────────────────────────────────────────────────────

class _RecentRunCard extends StatelessWidget {
  final RunSummaryEntity run;
  final VoidCallback onTap;

  const _RecentRunCard({required this.run, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final paceText = run.distanceKm > 0.01
        ? '${GeoMath.formatPace(run.avgPaceSecondsPerKm)} /km'
        : '--:--';
    final timestampLabel = _formatRunTimestamp(run.startedAt);

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: BouncyPressable(
        onTap: onTap,
        child: Container(
          padding: AppSpacing.paddingMd,
          decoration: BoxDecoration(
            color: AppColors.surfaceElevated,
            borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
            border: Border.all(color: AppColors.surfaceBorder),
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: AppColors.primaryMuted,
                  borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                ),
                alignment: Alignment.center,
                child: const Icon(
                  Icons.directions_run_rounded,
                  color: AppColors.primary,
                  size: 24,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            run.displayTitle,
                            style: AppTypography.titleMedium.copyWith(
                              fontSize: 15,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (run.rpe != null) ...[
                          const SizedBox(width: AppSpacing.xs),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.xs,
                              vertical: AppSpacing.xxxs,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.surfaceBorder,
                              borderRadius: BorderRadius.circular(
                                AppSpacing.radiusSm,
                              ),
                            ),
                            child: Text(
                              'Effort ${run.rpe}/10',
                              style: AppTypography.caption.copyWith(
                                fontSize: 10,
                                color: AppColors.textPrimary,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: AppSpacing.xxxs),
                    Text(
                      timestampLabel,
                      style: AppTypography.caption.copyWith(
                        color: AppColors.textTertiary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: AppSpacing.xxxs),
                    Text(
                      '${run.distanceKm.toStringAsFixed(2)} km · ${GeoMath.formatDuration(run.durationSeconds)} · $paceText',
                      style: AppTypography.caption.copyWith(
                        color: AppColors.textSecondary,
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              const Icon(
                Icons.arrow_forward_ios_rounded,
                color: AppColors.textTertiary,
                size: 14,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Live GPS Readiness Status Widget ─────────────────────────────────────────

enum _GpsReadiness { checking, ready, serviceOff, permissionDenied, deniedForever }

class _GpsReadinessBadge extends ConsumerStatefulWidget {
  const _GpsReadinessBadge();

  @override
  ConsumerState<_GpsReadinessBadge> createState() => _GpsReadinessBadgeState();
}

class _GpsReadinessBadgeState extends ConsumerState<_GpsReadinessBadge>
    with WidgetsBindingObserver {
  _GpsReadiness _status = _GpsReadiness.checking;
  bool _isActionBusy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refreshStatus());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_refreshStatus());
    }
  }

  Future<void> _refreshStatus() async {
    final gpsRepo = ref.read(gpsRepositoryProvider);
    try {
      final results = await Future.wait<Object>([
        gpsRepo.isLocationServiceEnabled(),
        gpsRepo.checkPermissionStatus(),
      ]);
      if (!mounted) return;
      final serviceEnabled = results[0] as bool;
      final permission = results[1] as LocationPermission;

      if (!serviceEnabled) {
        setState(() => _status = _GpsReadiness.serviceOff);
        return;
      }

      if (permission == LocationPermission.always ||
          permission == LocationPermission.whileInUse) {
        setState(() => _status = _GpsReadiness.ready);
      } else if (permission == LocationPermission.deniedForever) {
        setState(() => _status = _GpsReadiness.deniedForever);
      } else {
        setState(() => _status = _GpsReadiness.permissionDenied);
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _status = _GpsReadiness.permissionDenied);
    }
  }

  Future<void> _handleAction() async {
    if (_isActionBusy) return;
    setState(() => _isActionBusy = true);
    final gpsRepo = ref.read(gpsRepositoryProvider);
    try {
      switch (_status) {
        case _GpsReadiness.serviceOff:
          await gpsRepo.openLocationSettings();
        case _GpsReadiness.permissionDenied:
          await gpsRepo.requestPermission();
        case _GpsReadiness.deniedForever:
          await gpsRepo.openAppSettings();
        case _GpsReadiness.checking:
        case _GpsReadiness.ready:
          break;
      }
    } finally {
      if (mounted) {
        setState(() => _isActionBusy = false);
        await _refreshStatus();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final (IconData icon, String label, Color color, String? ctaLabel) =
        switch (_status) {
      _GpsReadiness.checking => (
          Icons.gps_not_fixed_rounded,
          'Checking GPS...',
          AppColors.textSecondary,
          null,
        ),
      _GpsReadiness.ready => (
          Icons.gps_fixed_rounded,
          'GPS Ready',
          AppColors.success,
          null,
        ),
      _GpsReadiness.serviceOff => (
          Icons.location_disabled_rounded,
          'GPS Off',
          AppColors.warning,
          'Open Settings',
        ),
      _GpsReadiness.permissionDenied => (
          Icons.location_searching_rounded,
          'Location Permission Needed',
          AppColors.warning,
          'Grant',
        ),
      _GpsReadiness.deniedForever => (
          Icons.location_off_rounded,
          'Location Permission Needed',
          AppColors.dangerText,
          'Open Settings',
        ),
    };

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
          onTap: _refreshStatus,
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: AppSpacing.xs,
            ),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
              border: Border.all(color: color.withValues(alpha: 0.4)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_status == _GpsReadiness.checking)
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: color,
                    ),
                  )
                else
                  Icon(icon, color: color, size: 16),
                const SizedBox(width: AppSpacing.xs),
                Flexible(
                  child: Text(
                    label,
                    style: AppTypography.badge.copyWith(color: color),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        ),
        if (ctaLabel != null) ...[
          const SizedBox(height: AppSpacing.xs),
          TextButton.icon(
            style: TextButton.styleFrom(
              foregroundColor: AppColors.primary,
              minimumSize: const Size(
                AppSpacing.minTouchTarget,
                AppSpacing.minTouchTarget,
              ),
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
            ),
            onPressed: _isActionBusy ? null : _handleAction,
            icon: Icon(
              _status == _GpsReadiness.permissionDenied
                  ? Icons.my_location_rounded
                  : Icons.settings_rounded,
              size: 16,
            ),
            label: Text(
              ctaLabel,
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
            ),
          ),
        ],
      ],
    );
  }
}

// ── Tab 1: Track Launchpad ───────────────────────────────────────────────────

class _TrackTab extends ConsumerWidget {
  final String tierLabel;
  final Color tierColor;

  const _TrackTab({
    required this.tierLabel,
    required this.tierColor,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final prefs = ref.watch(trackingPreferencesProvider);
    final trackingState = ref.watch(trackingNotifierProvider);
    final hasActiveRun = trackingState.isActive;
    final hasUnfinishedRun =
        !hasActiveRun && trackingState.unfinishedRun != null;
    final primaryCtaDisabled = trackingState.isCheckingRecovery;

    return ListView(
      padding: AppSpacing.screenPadding,
      children: [
        if (hasUnfinishedRun) ...[
          _InterruptedRunBanner(
            unfinishedRun: trackingState.unfinishedRun!,
            onRecover: () => _openTrackerForRecoveryOrResume(context, ref),
          ),
          const SizedBox(height: AppSpacing.md),
        ],

        Container(
          padding: AppSpacing.paddingXl,
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [AppColors.surfaceElevated, AppColors.surfaceBase],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(AppSpacing.radiusXl),
            border: Border.all(
              color: hasActiveRun
                  ? AppColors.success.withValues(alpha: 0.45)
                  : AppColors.surfaceBorder,
            ),
          ),
          child: Column(
            children: [
              const _GpsReadinessBadge(),
              if (hasActiveRun) ...[
                const SizedBox(height: AppSpacing.md),
                _ActiveRunStatusPill(trackingState: trackingState),
              ],
              const SizedBox(height: AppSpacing.xl),
              const Text('RECORD ACTIVITY', style: AppTypography.titleLarge),
              const SizedBox(height: AppSpacing.xs),
              Text(
                'Track your route, distance, and pace.',
                textAlign: TextAlign.center,
                style: AppTypography.bodyMedium.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: AppSpacing.xxl),
              BouncyPressable(
                enabled: !primaryCtaDisabled,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    minimumSize: const Size.fromHeight(56),
                    backgroundColor: AppColors.primary,
                    foregroundColor: AppColors.onPrimary,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
                    ),
                  ),
                  icon: Icon(
                    hasActiveRun
                        ? Icons.directions_run_rounded
                        : Icons.play_arrow_rounded,
                    size: 32,
                  ),
                  label: Text(
                    hasActiveRun
                        ? 'RESUME ACTIVE RUN'
                        : 'LAUNCH GPS TRACKER',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w900,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onPressed: primaryCtaDisabled
                      ? null
                      : () {
                          if (hasActiveRun) {
                            _openTrackerForRecoveryOrResume(context, ref);
                          } else {
                            _launchTrackerSafely(context, ref);
                          }
                        },
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        Container(
          padding: AppSpacing.paddingLg,
          decoration: BoxDecoration(
            color: AppColors.surfaceElevated,
            borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
            border: Border.all(color: AppColors.surfaceBorder),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'TRACKING PREFERENCES',
                style: AppTypography.sectionHeader,
              ),
              const SizedBox(height: AppSpacing.md),
              _preferenceRow(
                icon: Icons.directions_run_rounded,
                title: 'Runner Identity',
                value: tierLabel,
                valueColor: tierColor,
              ),
              const Divider(
                color: AppColors.surfaceBorder,
                height: AppSpacing.lg,
              ),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(
                  Icons.pause_circle_outline_rounded,
                  color: AppColors.textSecondary,
                  size: 22,
                ),
                title: const Text('Auto-Pause', style: AppTypography.bodyMedium),
                subtitle: const Text(
                  'Automatically pauses when you stop moving',
                  style: AppTypography.caption,
                ),
                value: prefs.autoPauseEnabled,
                activeTrackColor: AppColors.primary,
                onChanged: (val) {
                  ref
                      .read(trackingPreferencesProvider.notifier)
                      .toggleAutoPause(val);
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _preferenceRow({
    required IconData icon,
    required String title,
    required String value,
    required Color valueColor,
  }) {
    return Row(
      children: [
        Icon(icon, color: AppColors.textSecondary, size: 20),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            title,
            style: AppTypography.bodyMedium,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Text(
          value,
          style: AppTypography.caption.copyWith(
            color: valueColor,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
  }
}

// ── Tab 2: Clubs & Community ─────────────────────────────────────────────────

class _ClubsTab extends ConsumerWidget {
  final String resolvedCity;

  const _ClubsTab({required this.resolvedCity});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final clubs = ref.watch(clubsProvider);
    final events = ref.watch(communityEventsProvider);

    return ListView(
      padding: AppSpacing.screenPadding,
      children: [
        // Upcoming Community Events Section (exposes ALL upcoming events)
        if (events.isNotEmpty) ...[
          const Text('UPCOMING EVENTS', style: AppTypography.sectionHeader),
          const SizedBox(height: AppSpacing.sm),
          for (final event in events) ...[
            _CommunityEventCard(
              event: event,
              onOpenDetails: () => _showEventDetailsSheet(context, event),
              onToggleRsvp: () => _toggleEventRsvpWithFeedback(
                context: context,
                ref: ref,
                event: event,
              ),
            ),
            const SizedBox(height: AppSpacing.md),
          ],
          const SizedBox(height: AppSpacing.xs),
        ],

        // Local Clubs Header (clean, no redundant 'LOCAL CLUBS' pill)
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Local Clubs',
              style: AppTypography.titleLarge,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: AppSpacing.xxxs),
            Text(
              resolvedCity,
              style: AppTypography.caption,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),

        if (clubs.isEmpty) ...[
          Container(
            padding: AppSpacing.paddingXl,
            decoration: BoxDecoration(
              color: AppColors.surfaceElevated,
              borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
              border: Border.all(color: AppColors.surfaceBorder),
            ),
            child: Column(
              children: [
                const Icon(
                  Icons.groups_outlined,
                  color: AppColors.textTertiary,
                  size: 40,
                ),
                const SizedBox(height: AppSpacing.sm),
                const Text(
                  'No local clubs yet',
                  style: AppTypography.titleMedium,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  'Community clubs in $resolvedCity will appear here as runners gather.',
                  style: AppTypography.bodyMedium,
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        ] else ...[
          for (final club in clubs) ...[
            BouncyPressable(
              onTap: () => _showClubDetailsSheet(context, club),
              child: Container(
                padding: AppSpacing.paddingLg,
                decoration: BoxDecoration(
                  color: AppColors.surfaceElevated,
                  borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                  border: Border.all(
                    color: club.isJoined
                        ? AppColors.primary.withValues(alpha: 0.4)
                        : AppColors.surfaceBorder,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        CircleAvatar(
                          radius: 20,
                          backgroundColor: AppColors.surfaceBase,
                          child: Text(
                            club.icon,
                            style: const TextStyle(fontSize: 18),
                          ),
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                club.name,
                                style: AppTypography.titleMedium,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              Text(
                                club.neighborhood,
                                style: AppTypography.caption,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: AppSpacing.xs),
                        club.isJoined
                            ? OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  backgroundColor: AppColors.primaryMuted,
                                  foregroundColor: AppColors.primary,
                                  side: BorderSide(
                                    color:
                                        AppColors.primary.withValues(alpha: 0.55),
                                  ),
                                  minimumSize: const Size(
                                    96,
                                    AppSpacing.minTouchTarget,
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: AppSpacing.sm,
                                  ),
                                ),
                                icon: const Icon(Icons.check_rounded, size: 15),
                                label: const Text(
                                  'JOINED',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                onPressed: () => _toggleClubJoinWithFeedback(
                                  context: context,
                                  ref: ref,
                                  club: club,
                                ),
                              )
                            : OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  minimumSize: const Size(
                                    80,
                                    AppSpacing.minTouchTarget,
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: AppSpacing.sm,
                                  ),
                                ),
                                onPressed: () => _toggleClubJoinWithFeedback(
                                  context: context,
                                  ref: ref,
                                  club: club,
                                ),
                                child: const Text(
                                  'JOIN',
                                  style: TextStyle(fontSize: 12),
                                ),
                              ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    Text(
                      club.description,
                      style: AppTypography.bodyMedium.copyWith(
                        color: AppColors.textSecondary,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    const Divider(color: AppColors.surfaceBorder, height: 1),
                    const SizedBox(height: AppSpacing.sm),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.people_alt_rounded,
                              color: AppColors.textTertiary,
                              size: 14,
                            ),
                            const SizedBox(width: AppSpacing.xxs),
                            Text(
                              '${club.members} active runners',
                              style: AppTypography.caption,
                            ),
                          ],
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Flexible(
                          child: Text(
                            '${club.schedule} · Details ›',
                            style: AppTypography.caption.copyWith(
                              color: AppColors.primary,
                              fontWeight: FontWeight.w600,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.md),
          ],
        ],
      ],
    );
  }
}

// ── Tab 3: Runner Profile ────────────────────────────────────────────────────

class _ProfileTab extends ConsumerStatefulWidget {
  final String displayName;
  final String tierLabel;
  final Color tierColor;
  final ProfileEntity? profile;
  final bool isProfileLoading;
  final String resolvedCity;

  const _ProfileTab({
    required this.displayName,
    required this.tierLabel,
    required this.tierColor,
    required this.profile,
    required this.isProfileLoading,
    required this.resolvedCity,
  });

  @override
  ConsumerState<_ProfileTab> createState() => _ProfileTabState();
}

class _ProfileTabState extends ConsumerState<_ProfileTab> {
  bool _isSigningOut = false;

  Future<void> _confirmAndSignOut(
    UserEntity? user,
    int pendingSyncCount,
  ) async {
    if (_isSigningOut) return;
    final isGuest = user?.isAnonymous == true;
    final String message;
    if (isGuest) {
      message =
          'You are currently using Guest Mode. Signing out will end this guest session and you may lose access to runs saved only on this device.';
    } else if (pendingSyncCount > 0) {
      message =
          'You have $pendingSyncCount ${pendingSyncCount == 1 ? 'run' : 'runs'} waiting to sync to the cloud. Signing out now may leave them unsynced. Continue anyway?';
    } else {
      message =
          'Are you sure you want to sign out of Blee? Your synced runs will be waiting whenever you come back.';
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surfaceElevated,
        title: const Text('Sign Out?', style: AppTypography.titleMedium),
        content: Text(
          message,
          style: AppTypography.bodyMedium.copyWith(
            color: AppColors.textPrimary,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: AppColors.dangerText),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text(
              'Sign Out',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _isSigningOut = true);
    try {
      await ref.read(authNotifierProvider.notifier).signOut();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not sign out right now. Please try again.'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isSigningOut = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authStateProvider).value;
    final runHistory = ref.watch(runHistoryNotifierProvider);
    final totalRuns = runHistory.runs.length;
    final totalKm = runHistory.totalDistanceKm;
    final totalSeconds = runHistory.runs.fold<int>(
      0,
      (sum, run) => sum + run.durationSeconds,
    );

    return ListView(
      padding: AppSpacing.screenPadding,
      children: [
        // Profile Header
        if (widget.isProfileLoading) ...[
          const Center(
            child: Column(
              children: [
                _SkeletonBox(
                  height: 80,
                  width: 80,
                  radius: AppSpacing.radiusFull,
                ),
                SizedBox(height: AppSpacing.md),
                _SkeletonBox(height: 22, width: 140),
                SizedBox(height: AppSpacing.xs),
                _SkeletonBox(height: 14, width: 180),
              ],
            ),
          ),
        ] else ...[
          Center(
            child: Column(
              children: [
                const CircleAvatar(
                  radius: 40,
                  backgroundColor: AppColors.primaryMuted,
                  child: Text('🏃', style: TextStyle(fontSize: 40)),
                ),
                const SizedBox(height: AppSpacing.md),
                Text(
                  widget.displayName,
                  style: AppTypography.titleLarge,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: AppSpacing.xxs),
                Text(
                  user?.email ?? 'Guest Session',
                  style: AppTypography.caption,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: AppSpacing.sm),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                    vertical: AppSpacing.xs,
                  ),
                  decoration: BoxDecoration(
                    color: widget.tierColor.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                    border: Border.all(
                      color: widget.tierColor.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Text(
                    widget.tierLabel,
                    style: AppTypography.badge.copyWith(
                      color: widget.tierColor,
                      fontSize: 13,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],

        const SizedBox(height: AppSpacing.xl),

        // Lifetime Stats Card
        Container(
          padding: AppSpacing.paddingLg,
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
                  const Text(
                    'LIFETIME STATS',
                    style: AppTypography.sectionHeader,
                  ),
                  if (totalRuns > 0)
                    TextButton(
                      style: TextButton.styleFrom(
                        foregroundColor: AppColors.primary,
                        minimumSize: const Size(
                          AppSpacing.minTouchTarget,
                          AppSpacing.minTouchTarget,
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.xs,
                        ),
                      ),
                      onPressed: () => _showAllRunsHistorySheet(context),
                      child: Text(
                        'History ›',
                        style: AppTypography.caption.copyWith(
                          color: AppColors.primary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              if (runHistory.isLoading && runHistory.runs.isEmpty)
                const Row(
                  children: [
                    Expanded(child: _SkeletonBox(height: 48)),
                    SizedBox(width: AppSpacing.sm),
                    Expanded(child: _SkeletonBox(height: 48)),
                    SizedBox(width: AppSpacing.sm),
                    Expanded(child: _SkeletonBox(height: 48)),
                  ],
                )
              else
                Row(
                  children: [
                    Expanded(
                      child: _lifetimeStatTile(
                        label: 'Total Runs',
                        value: '$totalRuns',
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Expanded(
                      child: _lifetimeStatTile(
                        label: 'Total KM',
                        value: totalKm.toStringAsFixed(1),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Expanded(
                      child: _lifetimeStatTile(
                        label: 'Total Time',
                        value: _formatLifetimeDuration(totalSeconds),
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ),

        const SizedBox(height: AppSpacing.lg),

        // Identity Commitment
        Container(
          padding: AppSpacing.paddingLg,
          decoration: BoxDecoration(
            color: AppColors.surfaceElevated,
            borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
            border: Border.all(color: AppColors.surfaceBorder),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'IDENTITY COMMITMENT',
                style: AppTypography.sectionHeader,
              ),
              const SizedBox(height: AppSpacing.md),
              _detailRow(
                'Motivation Anchor',
                _formatIdentityGoal(widget.profile?.identityGoal),
              ),
              const Divider(
                color: AppColors.surfaceBorder,
                height: AppSpacing.lg,
              ),
              _detailRow(
                'Weekly Rhythm Target',
                '${widget.profile?.weeklyRhythmTarget ?? 3} ${(widget.profile?.weeklyRhythmTarget ?? 3) == 1 ? 'run' : 'runs'} per week',
              ),
              const Divider(
                color: AppColors.surfaceBorder,
                height: AppSpacing.lg,
              ),
              _detailRow(
                'Community',
                widget.resolvedCity,
              ),
              const Divider(
                color: AppColors.surfaceBorder,
                height: AppSpacing.lg,
              ),
              _detailRow(
                'Rhythm Streak',
                (widget.profile?.rhythmWeeks ?? 0) > 0
                    ? '${widget.profile!.rhythmWeeks} ${widget.profile!.rhythmWeeks == 1 ? 'week' : 'weeks'}'
                    : 'Getting started',
              ),
            ],
          ),
        ),

        const SizedBox(height: AppSpacing.lg),

        // Edit Profile & Goals Button
        BouncyPressable(
          child: ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              minimumSize: const Size.fromHeight(AppSpacing.minTouchTarget),
              backgroundColor: AppColors.surfaceElevated,
              foregroundColor: AppColors.textPrimary,
              side: const BorderSide(color: AppColors.surfaceBorder),
            ),
            icon: const Icon(
              Icons.edit_note_rounded,
              size: 20,
              color: AppColors.primary,
            ),
            label: const Text('EDIT PROFILE & GOALS'),
            onPressed: () => _showEditProfileModal(
              context,
              widget.profile,
              widget.resolvedCity,
            ),
          ),
        ),

        const SizedBox(height: AppSpacing.lg),

        // Legal, Privacy & Physical Readiness Card
        Container(
          decoration: BoxDecoration(
            color: AppColors.surfaceElevated,
            borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
            border: Border.all(color: AppColors.surfaceBorder),
          ),
          child: Column(
            children: [
              ListTile(
                minTileHeight: AppSpacing.minTouchTarget,
                leading: const Icon(
                  Icons.policy_outlined,
                  color: AppColors.textSecondary,
                ),
                title: const Text(
                  'Privacy Policy & Terms',
                  style: AppTypography.bodyMedium,
                ),
                subtitle: const Text(
                  'Data privacy, legal terms & wellness disclaimer',
                  style: AppTypography.caption,
                ),
                trailing: const Icon(
                  Icons.chevron_right_rounded,
                  color: AppColors.textTertiary,
                ),
                onTap: () => _showLegalAndSafetySheet(context),
              ),
              const Divider(color: AppColors.surfaceBorder, height: 1),
              Padding(
                padding: AppSpacing.paddingMd,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.info_outline_rounded,
                      color: AppColors.textTertiary,
                      size: 16,
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Expanded(
                      child: Text(
                        'Blee is a general fitness companion and does not provide medical advice. Check with a healthcare professional if you have health concerns, and stop if you feel sharp pain or dizziness.',
                        style: AppTypography.caption.copyWith(
                          color: AppColors.textTertiary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),

        const SizedBox(height: AppSpacing.lg),

        // Sign Out Button (confirmation-gated with loading state)
        BouncyPressable(
          enabled: !_isSigningOut,
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.dangerText,
              side: const BorderSide(color: AppColors.dangerText),
              minimumSize: const Size.fromHeight(AppSpacing.minTouchTarget),
            ),
            icon: _isSigningOut
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: AppColors.dangerText,
                    ),
                  )
                : const Icon(Icons.logout_rounded, size: 20),
            label: Text(_isSigningOut ? 'SIGNING OUT...' : 'SIGN OUT'),
            onPressed: _isSigningOut
                ? null
                : () => _confirmAndSignOut(user, runHistory.pendingSyncCount),
          ),
        ),

        const SizedBox(height: AppSpacing.sm),

        // Delete Account Destructive Action
        TextButton.icon(
          style: TextButton.styleFrom(
            foregroundColor: AppColors.dangerText,
            minimumSize: const Size.fromHeight(AppSpacing.minTouchTarget),
          ),
          icon: const Icon(Icons.delete_forever_rounded, size: 20),
          label: const Text(
            'DELETE ACCOUNT',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
          onPressed: _isSigningOut
              ? null
              : () => _showDeleteAccountDialog(context, ref, user),
        ),

        const SizedBox(height: AppSpacing.lg),
      ],
    );
  }

  Widget _lifetimeStatTile({required String label, required String value}) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.xs,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: AppColors.surfaceBase,
        borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
        border: Border.all(color: AppColors.surfaceBorder),
      ),
      child: Column(
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              value,
              style: AppTypography.titleMedium.copyWith(
                color: AppColors.primary,
                fontWeight: FontWeight.w800,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
              maxLines: 1,
            ),
          ),
          const SizedBox(height: AppSpacing.xxxs),
          Text(
            label,
            style: AppTypography.caption,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  Widget _detailRow(String label, String value) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Flexible(
          child: Text(
            label,
            style: AppTypography.bodyMedium,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(width: AppSpacing.md),
        Flexible(
          child: Text(
            value,
            style: AppTypography.caption.copyWith(
              color: AppColors.textPrimary,
              fontWeight: FontWeight.w600,
            ),
            textAlign: TextAlign.end,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }
}

// ── Interactive Modal Bottom Sheets & Dialogs ────────────────────────────────

void _showAllRunsHistorySheet(BuildContext context) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.surfaceElevated,
    shape: const RoundedRectangleBorder(
      borderRadius:
          BorderRadius.vertical(top: Radius.circular(AppSpacing.radiusXl)),
    ),
    builder: (_) => const _AllRunsHistorySheet(),
  );
}

class _AllRunsHistorySheet extends ConsumerWidget {
  const _AllRunsHistorySheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final runs = ref.watch(runHistoryNotifierProvider).recentRuns;
    final sheetHeight = MediaQuery.sizeOf(context).height * 0.82;

    return SafeArea(
      child: SizedBox(
        height: sheetHeight,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.md,
            AppSpacing.md,
            AppSpacing.md,
            AppSpacing.md,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.surfaceBorderLight,
                    borderRadius: BorderRadius.circular(AppSpacing.radiusFull),
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'All Recorded Runs',
                          style: AppTypography.titleMedium,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          '${runs.length} ${runs.length == 1 ? 'run' : 'runs'} logged',
                          style: AppTypography.caption,
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    icon: const Icon(
                      Icons.close_rounded,
                      color: AppColors.textSecondary,
                    ),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              Expanded(
                child: runs.isEmpty
                    ? const Center(
                        child: Text(
                          'No runs recorded yet.',
                          style: AppTypography.bodyMedium,
                        ),
                      )
                    : ListView.builder(
                        itemCount: runs.length,
                        itemBuilder: (ctx, index) {
                          final run = runs[index];
                          return _RecentRunCard(
                            run: run,
                            onTap: () {
                              Navigator.of(ctx).pop();
                              context.push(Routes.activityDetail, extra: run);
                            },
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

void _showEventDetailsSheet(BuildContext context, CommunityEvent initialEvent) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.surfaceElevated,
    shape: const RoundedRectangleBorder(
      borderRadius:
          BorderRadius.vertical(top: Radius.circular(AppSpacing.radiusXl)),
    ),
    builder: (ctx) {
      return SafeArea(
        child: SingleChildScrollView(
          padding: AppSpacing.screenPadding,
          child: Consumer(
            builder: (consumerCtx, ref, _) {
              final events = ref.watch(communityEventsProvider);
              final event = events
                      .where((e) => e.id == initialEvent.id)
                      .firstOrNull ??
                  initialEvent;

              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: AppColors.surfaceBorderLight,
                        borderRadius:
                            BorderRadius.circular(AppSpacing.radiusFull),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              event.title,
                              style: AppTypography.titleMedium,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              'Organized by ${event.organizer}',
                              style: AppTypography.caption,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.sm,
                          vertical: AppSpacing.xxs,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.primaryMuted,
                          borderRadius:
                              BorderRadius.circular(AppSpacing.radiusSm),
                        ),
                        child: Text(
                          event.distance,
                          style: AppTypography.badge.copyWith(
                            color: AppColors.primary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.md),
                  Text(
                    '${event.dateSchedule} · ${event.location}',
                    style: AppTypography.bodyMedium.copyWith(
                      color: AppColors.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    "${event.attendeesCount} runners RSVP'd",
                    style: AppTypography.caption,
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    event.routeDescription,
                    style: AppTypography.bodyMedium.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  const Text('PACE GROUPS', style: AppTypography.sectionHeader),
                  const SizedBox(height: AppSpacing.xs),
                  Wrap(
                    spacing: AppSpacing.xs,
                    runSpacing: AppSpacing.xs,
                    children: event.paceGroups
                        .map(
                          (g) => Chip(
                            label: Text(g, style: const TextStyle(fontSize: 11)),
                            backgroundColor: AppColors.surfaceBase,
                            side: const BorderSide(
                              color: AppColors.surfaceBorder,
                            ),
                          ),
                        )
                        .toList(),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: event.isRsvp
                            ? AppColors.surfaceBase
                            : AppColors.primary,
                        foregroundColor: event.isRsvp
                            ? AppColors.dangerText
                            : AppColors.onPrimary,
                        side: event.isRsvp
                            ? const BorderSide(color: AppColors.dangerText)
                            : null,
                        minimumSize: const Size.fromHeight(
                          AppSpacing.minTouchTarget,
                        ),
                      ),
                      icon: Icon(
                        event.isRsvp ? Icons.close_rounded : Icons.check_rounded,
                      ),
                      label: Text(
                        event.isRsvp
                            ? 'CANCEL MY RSVP'
                            : 'CONFIRM RSVP FOR EVENT',
                      ),
                      onPressed: () {
                        Navigator.of(ctx).pop();
                        _toggleEventRsvpWithFeedback(
                          context: context,
                          ref: ref,
                          event: event,
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                ],
              );
            },
          ),
        ),
      );
    },
  );
}

void _showClubDetailsSheet(BuildContext context, ClubEntity initialClub) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.surfaceElevated,
    shape: const RoundedRectangleBorder(
      borderRadius:
          BorderRadius.vertical(top: Radius.circular(AppSpacing.radiusXl)),
    ),
    builder: (ctx) {
      return SafeArea(
        child: SingleChildScrollView(
          padding: AppSpacing.screenPadding,
          child: Consumer(
            builder: (consumerCtx, ref, _) {
              final clubs = ref.watch(clubsProvider);
              final club =
                  clubs.where((c) => c.id == initialClub.id).firstOrNull ??
                      initialClub;
              final clubEvents = ref
                  .watch(communityEventsProvider)
                  .where((e) => e.clubId == club.id)
                  .toList();

              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: AppColors.surfaceBorderLight,
                        borderRadius:
                            BorderRadius.circular(AppSpacing.radiusFull),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  Row(
                    children: [
                      CircleAvatar(
                        radius: 24,
                        backgroundColor: AppColors.surfaceBase,
                        child: Text(
                          club.icon,
                          style: const TextStyle(fontSize: 22),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              club.name,
                              style: AppTypography.titleMedium,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              club.neighborhood,
                              style: AppTypography.caption,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Close',
                        icon: const Icon(
                          Icons.close_rounded,
                          color: AppColors.textSecondary,
                        ),
                        onPressed: () => Navigator.of(ctx).pop(),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.md),
                  Row(
                    children: [
                      const Icon(
                        Icons.calendar_today_rounded,
                        color: AppColors.primary,
                        size: 16,
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      Expanded(
                        child: Text(
                          club.schedule,
                          style: AppTypography.bodyMedium.copyWith(
                            color: AppColors.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Row(
                    children: [
                      const Icon(
                        Icons.people_alt_rounded,
                        color: AppColors.textSecondary,
                        size: 16,
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      Text(
                        '${club.members} active runners',
                        style: AppTypography.caption,
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.md),
                  Text(
                    club.description,
                    style: AppTypography.bodyMedium.copyWith(
                      color: AppColors.textPrimary,
                    ),
                  ),
                  if (clubEvents.isNotEmpty) ...[
                    const SizedBox(height: AppSpacing.lg),
                    const Text(
                      'UPCOMING CLUB RUNS',
                      style: AppTypography.sectionHeader,
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    for (final event in clubEvents)
                      Container(
                        margin: const EdgeInsets.only(bottom: AppSpacing.xs),
                        decoration: BoxDecoration(
                          color: AppColors.surfaceBase,
                          borderRadius:
                              BorderRadius.circular(AppSpacing.radiusSm),
                          border: Border.all(color: AppColors.surfaceBorder),
                        ),
                        child: ListTile(
                          minTileHeight: AppSpacing.minTouchTarget,
                          title: Text(
                            event.title,
                            style: AppTypography.bodyMedium.copyWith(
                              color: AppColors.textPrimary,
                              fontWeight: FontWeight.w600,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${event.dateSchedule} · ${event.distance}',
                            style: AppTypography.caption,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: const Icon(
                            Icons.chevron_right_rounded,
                            color: AppColors.textTertiary,
                          ),
                          onTap: () {
                            Navigator.of(ctx).pop();
                            _showEventDetailsSheet(context, event);
                          },
                        ),
                      ),
                  ],
                  const SizedBox(height: AppSpacing.lg),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: club.isJoined
                            ? AppColors.surfaceBase
                            : AppColors.primary,
                        foregroundColor: club.isJoined
                            ? AppColors.dangerText
                            : AppColors.onPrimary,
                        side: club.isJoined
                            ? const BorderSide(color: AppColors.dangerText)
                            : null,
                        minimumSize: const Size.fromHeight(
                          AppSpacing.minTouchTarget,
                        ),
                      ),
                      icon: Icon(
                        club.isJoined
                            ? Icons.person_remove_rounded
                            : Icons.group_add_rounded,
                      ),
                      label: Text(
                        club.isJoined ? 'LEAVE CLUB' : 'JOIN ${club.name.toUpperCase()}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onPressed: () {
                        Navigator.of(ctx).pop();
                        _toggleClubJoinWithFeedback(
                          context: context,
                          ref: ref,
                          club: club,
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                ],
              );
            },
          ),
        ),
      );
    },
  );
}

void _showLegalAndSafetySheet(BuildContext context) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.surfaceElevated,
    shape: const RoundedRectangleBorder(
      borderRadius:
          BorderRadius.vertical(top: Radius.circular(AppSpacing.radiusXl)),
    ),
    builder: (ctx) {
      return SafeArea(
        child: SingleChildScrollView(
          padding: AppSpacing.screenPadding,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.surfaceBorderLight,
                    borderRadius: BorderRadius.circular(AppSpacing.radiusFull),
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Expanded(
                    child: Text(
                      'Privacy, Terms & Wellness',
                      style: AppTypography.titleMedium,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    icon: const Icon(
                      Icons.close_rounded,
                      color: AppColors.textSecondary,
                    ),
                    onPressed: () => Navigator.of(ctx).pop(),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              const Text('PRIVACY POLICY', style: AppTypography.sectionHeader),
              const SizedBox(height: AppSpacing.xs),
              Text(
                'Your GPS routes and run receipts belong to you. Blee never sells your location history, trims start/end coordinates on shared receipts by default, and lets you permanently delete your account and data at any time.',
                style: AppTypography.bodyMedium.copyWith(
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              _copyableLegalLinkRow(
                context: context,
                label: _kPrivacyUrl,
              ),
              const Divider(
                color: AppColors.surfaceBorder,
                height: AppSpacing.xl,
              ),
              const Text('TERMS OF SERVICE', style: AppTypography.sectionHeader),
              const SizedBox(height: AppSpacing.xs),
              Text(
                'By using Blee, you agree to respectful, effort-first community guidelines and safe outdoor running practices.',
                style: AppTypography.bodyMedium.copyWith(
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              _copyableLegalLinkRow(
                context: context,
                label: _kTermsUrl,
              ),
              const Divider(
                color: AppColors.surfaceBorder,
                height: AppSpacing.xl,
              ),
              const Text(
                'PHYSICAL READINESS & SAFETY',
                style: AppTypography.sectionHeader,
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                'Blee provides general fitness tracking and community motivation — it is not a medical device and does not constitute medical advice. Please consult a qualified healthcare professional before starting or significantly changing your running routine, stay aware of traffic and surroundings, and stop immediately if you feel pain, faintness, or shortness of breath.',
                style: AppTypography.bodyMedium.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    minimumSize:
                        const Size.fromHeight(AppSpacing.minTouchTarget),
                  ),
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('GOT IT'),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
            ],
          ),
        ),
      );
    },
  );
}

Widget _copyableLegalLinkRow({
  required BuildContext context,
  required String label,
}) {
  return Container(
    padding: const EdgeInsets.symmetric(
      horizontal: AppSpacing.sm,
      vertical: AppSpacing.xxs,
    ),
    decoration: BoxDecoration(
      color: AppColors.surfaceBase,
      borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
      border: Border.all(color: AppColors.surfaceBorder),
    ),
    child: Row(
      children: [
        const Icon(Icons.link_rounded, color: AppColors.primary, size: 16),
        const SizedBox(width: AppSpacing.xs),
        Expanded(
          child: Text(
            label,
            style: AppTypography.caption.copyWith(
              color: AppColors.primary,
              fontWeight: FontWeight.w600,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        TextButton(
          style: TextButton.styleFrom(
            foregroundColor: AppColors.textPrimary,
            minimumSize: const Size(
              AppSpacing.minTouchTarget,
              AppSpacing.minTouchTarget,
            ),
          ),
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: label));
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text('Copied $label'),
                  behavior: SnackBarBehavior.floating,
                ),
              );
            }
          },
          child: const Text('Copy', style: TextStyle(fontSize: 12)),
        ),
      ],
    ),
  );
}

void _showDeleteAccountDialog(
  BuildContext context,
  WidgetRef ref,
  UserEntity? user,
) {
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _DeleteAccountDialog(user: user),
  );
}

class _DeleteAccountDialog extends ConsumerStatefulWidget {
  final UserEntity? user;

  const _DeleteAccountDialog({required this.user});

  @override
  ConsumerState<_DeleteAccountDialog> createState() =>
      _DeleteAccountDialogState();
}

class _DeleteAccountDialogState extends ConsumerState<_DeleteAccountDialog> {
  final TextEditingController _passwordController = TextEditingController();
  bool _isDeleting = false;
  String? _errorText;

  bool get _hasEmailPasswordAccount =>
      widget.user != null &&
      !widget.user!.isAnonymous &&
      (widget.user!.email?.isNotEmpty ?? false);

  @override
  void dispose() {
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submitDelete() async {
    if (_isDeleting) return;
    setState(() {
      _isDeleting = true;
      _errorText = null;
    });

    final messenger = ScaffoldMessenger.of(context);
    final password = _passwordController.text.trim();

    try {
      await ref.read(authNotifierProvider.notifier).deleteAccount(
            currentPassword: password.isNotEmpty ? password : null,
          );
      if (!mounted) return;
      Navigator.of(context).pop();
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Your account has been permanently deleted.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } on AuthFailureException catch (e) {
      if (!mounted) return;
      setState(() {
        _isDeleting = false;
        _errorText = e.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isDeleting = false;
        _errorText =
            'Unable to delete your account right now. Please try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppColors.surfaceElevated,
      title: const Text(
        'Delete Account?',
        style: AppTypography.titleMedium,
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'This permanently deletes your Blee account, runner profile, and locally stored run data. This action cannot be undone.',
              style: AppTypography.bodyMedium.copyWith(
                color: AppColors.textPrimary,
              ),
            ),
            if (_hasEmailPasswordAccount) ...[
              const SizedBox(height: AppSpacing.md),
              TextField(
                controller: _passwordController,
                obscureText: true,
                enabled: !_isDeleting,
                decoration: const InputDecoration(
                  labelText: 'Current Password (optional)',
                  helperText: 'Required if you have not signed in recently',
                  prefixIcon: Icon(Icons.lock_outline_rounded),
                ),
                onChanged: (_) {
                  if (_errorText != null) {
                    setState(() => _errorText = null);
                  }
                },
              ),
            ],
            if (_errorText != null) ...[
              const SizedBox(height: AppSpacing.sm),
              Text(
                _errorText!,
                style: AppTypography.caption.copyWith(
                  color: AppColors.dangerText,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isDeleting ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        TextButton(
          style: TextButton.styleFrom(foregroundColor: AppColors.dangerText),
          onPressed: _isDeleting ? null : _submitDelete,
          child: _isDeleting
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: AppColors.dangerText,
                  ),
                )
              : const Text(
                  'Delete Permanently',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
        ),
      ],
    );
  }
}

void _showEditProfileModal(
  BuildContext context,
  ProfileEntity? profile,
  String currentCity,
) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.surfaceElevated,
    shape: const RoundedRectangleBorder(
      borderRadius:
          BorderRadius.vertical(top: Radius.circular(AppSpacing.radiusXl)),
    ),
    builder: (_) => _EditProfileSheet(
      profile: profile,
      initialCity: currentCity == _kDefaultCommunityLabel ? '' : currentCity,
    ),
  );
}

class _EditProfileSheet extends ConsumerStatefulWidget {
  final ProfileEntity? profile;
  final String initialCity;

  const _EditProfileSheet({
    required this.profile,
    required this.initialCity,
  });

  @override
  ConsumerState<_EditProfileSheet> createState() => _EditProfileSheetState();
}

class _EditProfileSheetState extends ConsumerState<_EditProfileSheet> {
  late final TextEditingController _nameController;
  late final TextEditingController _cityController;
  late String _selectedTier;
  late int _selectedTarget;
  late String _selectedMotivationKey;
  bool _isSaving = false;
  String? _errorText;

  static const _tiers = [
    (
      id: 'pacer',
      label: 'Pacer',
      subtitle: 'Steady rhythm & easy miles',
    ),
    (
      id: 'strider',
      label: 'Strider',
      subtitle: 'Consistent & building strength',
    ),
    (
      id: 'elite',
      label: 'Elite',
      subtitle: 'High-effort performance focus',
    ),
  ];

  @override
  void initState() {
    super.initState();
    _nameController =
        TextEditingController(text: widget.profile?.displayName ?? '');
    _cityController = TextEditingController(text: widget.initialCity);
    _selectedTier = widget.profile?.tier ?? 'pacer';
    _selectedTarget = (widget.profile?.weeklyRhythmTarget ?? 3).clamp(1, 6);
    _selectedMotivationKey =
        _resolveIdentityGoalKey(widget.profile?.identityGoal);
  }

  @override
  void dispose() {
    _nameController.dispose();
    _cityController.dispose();
    super.dispose();
  }

  Future<void> _saveProfile() async {
    final trimmedName = _nameController.text.trim();
    if (trimmedName.isEmpty) {
      setState(() => _errorText = 'Please enter a runner display name.');
      return;
    }

    final user = ref.read(authStateProvider).value;
    if (user == null) {
      setState(
        () => _errorText = 'You must be signed in to update your profile.',
      );
      return;
    }

    setState(() {
      _isSaving = true;
      _errorText = null;
    });

    final result = await ref.read(profileRepositoryProvider).updateProfile(
          uid: user.id,
          displayName: trimmedName,
          tier: _selectedTier,
          weeklyRhythmTarget: _selectedTarget,
          identityGoal: _selectedMotivationKey,
        );

    if (!mounted) return;

    await ref
        .read(_localCityOverrideProvider.notifier)
        .setCity(_cityController.text);

    if (!mounted) return;

    result.fold(
      onSuccess: (_) {
        ref.invalidate(currentProfileProvider);
        final messenger = ScaffoldMessenger.of(context);
        Navigator.of(context).pop();
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Profile & weekly rhythm updated! 🐝'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      },
      onFailure: (message) {
        setState(() {
          _isSaving = false;
          _errorText = message.isNotEmpty
              ? message
              : 'Could not save profile. Please try again.';
        });
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: AppSpacing.lg,
          right: AppSpacing.lg,
          top: AppSpacing.lg,
          bottom: MediaQuery.of(context).viewInsets.bottom + AppSpacing.lg,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Expanded(
                    child: Text(
                      'Edit Runner Profile & Goals',
                      style: AppTypography.titleMedium,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    icon: const Icon(
                      Icons.close_rounded,
                      color: AppColors.textSecondary,
                    ),
                    onPressed:
                        _isSaving ? null : () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              TextField(
                controller: _nameController,
                maxLength: 50,
                enabled: !_isSaving,
                decoration: const InputDecoration(
                  labelText: 'Runner Display Name',
                  prefixIcon: Icon(Icons.person_rounded),
                ),
                onChanged: (_) {
                  if (_errorText != null) {
                    setState(() => _errorText = null);
                  }
                },
              ),
              const SizedBox(height: AppSpacing.sm),
              TextField(
                controller: _cityController,
                maxLength: 60,
                enabled: !_isSaving,
                decoration: const InputDecoration(
                  labelText: 'City / Community',
                  hintText: 'e.g. Manila, Austin, Tokyo',
                  prefixIcon: Icon(Icons.location_city_rounded),
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              const Text('RUNNER IDENTITY', style: AppTypography.sectionHeader),
              const SizedBox(height: AppSpacing.xs),
              Column(
                children: _tiers.map((tier) {
                  final isSelected = _selectedTier == tier.id;
                  return Padding(
                    padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                      onTap: _isSaving
                          ? null
                          : () => setState(() => _selectedTier = tier.id),
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.md,
                          vertical: AppSpacing.sm,
                        ),
                        decoration: BoxDecoration(
                          color: isSelected
                              ? AppColors.primaryMuted
                              : AppColors.surfaceBase,
                          borderRadius:
                              BorderRadius.circular(AppSpacing.radiusMd),
                          border: Border.all(
                            color: isSelected
                                ? AppColors.primary
                                : AppColors.surfaceBorder,
                          ),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    tier.label,
                                    style: AppTypography.bodyLarge.copyWith(
                                      color: isSelected
                                          ? AppColors.primary
                                          : AppColors.textPrimary,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  Text(
                                    tier.subtitle,
                                    style: AppTypography.caption.copyWith(
                                      color: AppColors.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (isSelected)
                              const Icon(
                                Icons.check_circle_rounded,
                                color: AppColors.primary,
                                size: 20,
                              ),
                          ],
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: AppSpacing.md),
              Text(
                'WEEKLY RHYTHM GOAL ($_selectedTarget ${_selectedTarget == 1 ? 'RUN' : 'RUNS'}/WEEK)',
                style: AppTypography.sectionHeader,
              ),
              const SizedBox(height: AppSpacing.xs),
              Wrap(
                spacing: AppSpacing.xs,
                runSpacing: AppSpacing.xs,
                children: [1, 2, 3, 4, 5, 6].map((target) {
                  final isSelected = _selectedTarget == target;
                  return ChoiceChip(
                    label: Text('$target ${target == 1 ? 'run' : 'runs'}'),
                    selected: isSelected,
                    selectedColor: AppColors.primary,
                    labelStyle: TextStyle(
                      color: isSelected
                          ? AppColors.onPrimary
                          : AppColors.textPrimary,
                      fontWeight: FontWeight.w700,
                    ),
                    onSelected: _isSaving
                        ? null
                        : (_) => setState(() => _selectedTarget = target),
                  );
                }).toList(),
              ),
              if (_selectedTarget >= 5) ...[
                const SizedBox(height: AppSpacing.xs),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.self_improvement_rounded,
                      color: AppColors.electricCobaltText,
                      size: 16,
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Expanded(
                      child: Text(
                        'Rest days help your body adapt. Keep at least 1 recovery day and mix in easy efforts.',
                        style: AppTypography.caption.copyWith(
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: AppSpacing.lg),
              const Text(
                'MOTIVATION ANCHOR',
                style: AppTypography.sectionHeader,
              ),
              const SizedBox(height: AppSpacing.xs),
              Wrap(
                spacing: AppSpacing.xs,
                runSpacing: AppSpacing.xs,
                children: _kIdentityGoalLabels.entries.map((entry) {
                  final isSelected = _selectedMotivationKey == entry.key;
                  return ChoiceChip(
                    label: Text(
                      entry.value,
                      style: const TextStyle(fontSize: 12),
                    ),
                    selected: isSelected,
                    selectedColor: AppColors.primary,
                    labelStyle: TextStyle(
                      color: isSelected
                          ? AppColors.onPrimary
                          : AppColors.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                    onSelected: _isSaving
                        ? null
                        : (_) =>
                            setState(() => _selectedMotivationKey = entry.key),
                  );
                }).toList(),
              ),
              if (_errorText != null) ...[
                const SizedBox(height: AppSpacing.md),
                Text(
                  _errorText!,
                  style: AppTypography.bodyMedium.copyWith(
                    color: AppColors.dangerText,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.xl),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    minimumSize:
                        const Size.fromHeight(AppSpacing.minTouchTarget),
                  ),
                  onPressed: _isSaving ? null : _saveProfile,
                  child: _isSaving
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.5,
                            color: AppColors.onPrimary,
                          ),
                        )
                      : const Text('SAVE CHANGES'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
