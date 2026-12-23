import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_spacing.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/router/app_router.dart';
import '../../../core/utils/geo_math.dart';
import '../../../core/utils/result.dart';
import '../../../core/widgets/bouncy_pressable.dart';
import '../../auth/domain/profile_entity.dart';
import '../../auth/presentation/auth_providers.dart';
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
  'weight_loss': 'Weight & Energy',
  'habit': 'Build a Habit',
};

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
  if (lower.contains('weight') || lower.contains('energy')) {
    return 'weight_loss';
  }
  if (lower.contains('habit')) {
    return 'habit';
  }
  return 'health';
}

void _launchTrackerSafely(BuildContext context, WidgetRef ref) {
  final trackingState = ref.read(trackingNotifierProvider);
  if (!trackingState.isActive &&
      trackingState.status != TrackingStatus.acquiring &&
      trackingState.unfinishedRun == null) {
    ref.read(trackingNotifierProvider.notifier).startRun();
  }
  context.push(Routes.tracking);
}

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
    final profile = ref.watch(currentProfileProvider).value;

    final displayName = profile?.displayName ??
        user?.displayName ??
        (user?.isAnonymous == true ? 'Guest Runner' : 'Runner');

    final tierLabel = profile?.tierLabel ?? 'PACER';
    final tierColor = switch (profile?.tier ?? 'pacer') {
      'strider' => AppColors.primary,
      'elite' => AppColors.safetyOrange,
      _ => AppColors.electricCobaltText,
    };

    const titles = ['Dashboard', 'Track', 'Clubs', 'Profile'];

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
        actions: [
          if (_selectedIndex == 3)
            IconButton(
              tooltip: 'Sign Out',
              icon: const Icon(Icons.logout_rounded, color: AppColors.textSecondary),
              onPressed: () async {
                await ref.read(authNotifierProvider.notifier).signOut();
              },
            ),
        ],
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
              onNavigateToProfile: () => setState(() => _selectedIndex = 3),
            ),
            _TrackTab(
              tierLabel: tierLabel,
              tierColor: tierColor,
            ),
            const _ClubsTab(),
            _ProfileTab(
              displayName: displayName,
              tierLabel: tierLabel,
              tierColor: tierColor,
              profile: profile,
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

// ── Tab 0: Dashboard ──────────────────────────────────────────────────────────

class _DashboardTab extends ConsumerWidget {
  final String displayName;
  final String tierLabel;
  final Color tierColor;
  final ProfileEntity? profile;
  final VoidCallback onNavigateToProfile;

  const _DashboardTab({
    required this.displayName,
    required this.tierLabel,
    required this.tierColor,
    required this.profile,
    required this.onNavigateToProfile,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final runHistory = ref.watch(runHistoryNotifierProvider);
    final events = ref.watch(communityEventsProvider);
    final nextEvent = events.firstOrNull;

    final weeklyKm = runHistory.weeklyDistanceKm;
    final weeklyRunsCount = runHistory.weeklyRunsCount;
    final rhythmTarget = profile?.weeklyRhythmTarget ?? 3;
    final rhythmProgress = rhythmTarget > 0
        ? (weeklyRunsCount / rhythmTarget).clamp(0.0, 1.0)
        : 0.0;

    return ListView(
      padding: AppSpacing.screenPadding,
      children: [
        // Offline / Pending Sync Pill
        if (runHistory.pendingSyncCount > 0) ...[
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.xs,
            ),
            decoration: BoxDecoration(
              color: AppColors.warning.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
              border: Border.all(color: AppColors.warning.withValues(alpha: 0.45)),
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
                    padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
                  ),
                  onPressed: () {
                    ref.read(runHistoryNotifierProvider.notifier).syncPending();
                  },
                  child: const Text(
                    'Sync Now',
                    style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.md),
        ],

        // Runner Identity Card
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
                                  borderRadius:
                                      BorderRadius.circular(AppSpacing.radiusSm),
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
                                  '• ${profile?.city ?? 'BGC Cluster'}',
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
                if (profile != null) ...[
                  const SizedBox(height: AppSpacing.md),
                  const Divider(color: AppColors.surfaceBorder, height: 1),
                  const SizedBox(height: AppSpacing.sm),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Weekly Rhythm', style: AppTypography.bodyMedium),
                      const SizedBox(width: AppSpacing.xs),
                      Flexible(
                        child: Text(
                          '$weeklyRunsCount of $rhythmTarget runs this week',
                          style: AppTypography.caption.copyWith(
                            color: AppColors.primary,
                            fontWeight: FontWeight.w700,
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
                        rhythmProgress >= 1.0 ? AppColors.success : AppColors.primary,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),

        const SizedBox(height: AppSpacing.lg),

        // Start Run CTA Card (Live Distance from Run History)
        Container(
          padding: AppSpacing.paddingXl,
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [AppColors.surfaceHeroStart, AppColors.surfaceBase],
            ),
            borderRadius: BorderRadius.circular(AppSpacing.radiusXl),
            border: Border.all(color: AppColors.surfaceBorder),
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
              Text(
                "THIS WEEK'S VOLUME",
                style: AppTypography.caption.copyWith(
                  color: AppColors.textSecondary,
                  letterSpacing: 1.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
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
              const SizedBox(height: AppSpacing.xl),
              BouncyPressable(
                child: ElevatedButton.icon(
                  icon: const Icon(Icons.play_arrow_rounded, size: 28),
                  label: const Text('START RUN'),
                  onPressed: () => _launchTrackerSafely(context, ref),
                ),
              ),
            ],
          ),
        ),

        // Community Event Card (Interactive RSVP & Details)
        if (nextEvent != null) ...[
          const SizedBox(height: AppSpacing.lg),
          BouncyPressable(
            onTap: () => _showEventDetailsSheet(context, nextEvent, ref),
            child: Container(
              padding: AppSpacing.paddingMd,
              decoration: BoxDecoration(
                color: AppColors.surfaceElevated,
                borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                border: Border.all(
                  color: nextEvent.isRsvp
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
                      Row(
                        children: [
                          const Icon(
                            Icons.groups_rounded,
                            color: AppColors.primary,
                            size: 20,
                          ),
                          const SizedBox(width: AppSpacing.xs),
                          Text(
                            'COMMUNITY EVENT',
                            style: AppTypography.caption.copyWith(
                              color: AppColors.primary,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ],
                      ),
                      if (nextEvent.isRsvp)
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
                        ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    nextEvent.title,
                    style: AppTypography.titleMedium,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: AppSpacing.xxs),
                  Text(
                    '${nextEvent.dateSchedule} · ${nextEvent.location}',
                    style: AppTypography.bodyMedium,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: AppSpacing.md),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          "${nextEvent.attendeesCount} Runners RSVP'd",
                          style: AppTypography.caption,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      BouncyPressable(
                        child: nextEvent.isRsvp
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
                                onPressed: () {
                                  ref
                                      .read(communityEventsProvider.notifier)
                                      .toggleRsvp(nextEvent.id);
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        'RSVP cancelled for ${nextEvent.title}',
                                      ),
                                      behavior: SnackBarBehavior.floating,
                                    ),
                                  );
                                },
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
                                onPressed: () {
                                  ref
                                      .read(communityEventsProvider.notifier)
                                      .toggleRsvp(nextEvent.id);
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        'RSVP confirmed for ${nextEvent.title}! 🐝',
                                      ),
                                      behavior: SnackBarBehavior.floating,
                                    ),
                                  );
                                },
                                child: const Text(
                                  'RSVP',
                                  style: TextStyle(fontSize: 13),
                                ),
                              ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],

        // Recent Activity Feed or Empty State
        const SizedBox(height: AppSpacing.lg),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text('RECENT ACTIVITIES', style: AppTypography.sectionHeader),
            if (runHistory.runs.isNotEmpty)
              Text(
                '${runHistory.runs.length} Total Runs',
                style: AppTypography.caption.copyWith(color: AppColors.primary),
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        if (runHistory.recentRuns.isNotEmpty) ...[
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
                    label: const Text(
                      'START YOUR FIRST RUN',
                      style: TextStyle(fontWeight: FontWeight.w800),
                    ),
                    onPressed: () => _launchTrackerSafely(context, ref),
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
                        Flexible(
                          child: Text(
                            '${run.distanceKm.toStringAsFixed(2)} km',
                            style: AppTypography.titleMedium.copyWith(
                              fontSize: 16,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: AppSpacing.xs),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.xs,
                            vertical: AppSpacing.xxxs,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.surfaceBorder,
                            borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                          ),
                          child: Text(
                            'RPE ${run.rpe ?? 5}',
                            style: AppTypography.caption.copyWith(
                              fontSize: 10,
                              color: AppColors.textPrimary,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.xxxs),
                    Text(
                      '${GeoMath.formatDuration(run.durationSeconds)} · $paceText',
                      style: AppTypography.caption.copyWith(
                        color: AppColors.textSecondary,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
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

// ── Tab 1: Track Launchpad ────────────────────────────────────────────────────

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

    return ListView(
      padding: AppSpacing.screenPadding,
      children: [
        Container(
          padding: AppSpacing.paddingXl,
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [AppColors.surfaceElevated, AppColors.surfaceBase],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(AppSpacing.radiusXl),
            border: Border.all(color: AppColors.surfaceBorder),
          ),
          child: Column(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.sm,
                  vertical: AppSpacing.xxs,
                ),
                decoration: BoxDecoration(
                  color: AppColors.success.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.gps_fixed_rounded,
                      color: AppColors.success,
                      size: 16,
                    ),
                    const SizedBox(width: AppSpacing.xxs),
                    Text(
                      'GPS TRACKER READY',
                      style: AppTypography.badge.copyWith(color: AppColors.success),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.xl),
              const Text('RECORD ACTIVITY', style: AppTypography.titleLarge),
              const SizedBox(height: AppSpacing.xs),
              Text(
                'Identity > Telemetry. Hit start whenever you are ready.',
                textAlign: TextAlign.center,
                style: AppTypography.bodyMedium.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: AppSpacing.xxl),
              BouncyPressable(
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    minimumSize: const Size.fromHeight(56),
                    backgroundColor: AppColors.primary,
                    foregroundColor: AppColors.onPrimary,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
                    ),
                  ),
                  icon: const Icon(Icons.play_arrow_rounded, size: 32),
                  label: const Text(
                    'LAUNCH GPS TRACKER',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900),
                  ),
                  onPressed: () => _launchTrackerSafely(context, ref),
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
              const Text('TRACKING PREFERENCES', style: AppTypography.sectionHeader),
              const SizedBox(height: AppSpacing.md),
              _preferenceRow(
                icon: Icons.speed_rounded,
                title: 'Pace Tier',
                value: tierLabel,
                valueColor: tierColor,
              ),
              const Divider(color: AppColors.surfaceBorder, height: AppSpacing.lg),
              Row(
                children: [
                  const Icon(
                    Icons.pause_circle_outline_rounded,
                    color: AppColors.textSecondary,
                    size: 20,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Auto-Pause', style: AppTypography.bodyMedium),
                        Text(
                          'Stops clock when speed < 0.8 m/s',
                          style: AppTypography.caption,
                        ),
                      ],
                    ),
                  ),
                  Switch.adaptive(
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
              const Divider(color: AppColors.surfaceBorder, height: AppSpacing.lg),
              Row(
                children: [
                  const Icon(
                    Icons.shield_rounded,
                    color: AppColors.textTertiary,
                    size: 20,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Flexible(
                              child: Text(
                                'Live Beacon Safety',
                                style: AppTypography.bodyMedium,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: AppSpacing.xs),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.xs,
                                vertical: AppSpacing.xxxs,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.surfaceBase,
                                borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                                border: Border.all(color: AppColors.surfaceBorder),
                              ),
                              child: Text(
                                'COMING SOON',
                                style: AppTypography.badge.copyWith(
                                  color: AppColors.textSecondary,
                                  fontSize: 9,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.xxxs),
                        const Text(
                          'Share real-time coordinates with trusted contacts (Not an emergency service — in an emergency, call 911)',
                          style: AppTypography.caption,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  const Switch.adaptive(
                    value: false,
                    onChanged: null,
                  ),
                ],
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

// ── Tab 2: Clubs & Community ──────────────────────────────────────────────────

class _ClubsTab extends ConsumerWidget {
  const _ClubsTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final clubs = ref.watch(clubsProvider);

    return ListView(
      padding: AppSpacing.screenPadding,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Local Clubs',
                    style: AppTypography.titleLarge,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    'Taguig & BGC Community',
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
                color: AppColors.electricCobalt.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
              ),
              child: Text(
                'LOCAL CLUBS',
                style: AppTypography.badge.copyWith(
                  color: AppColors.electricCobaltText,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),
        for (final club in clubs) ...[
          Container(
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
                      child: Text(club.icon, style: const TextStyle(fontSize: 18)),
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
                    BouncyPressable(
                      child: club.isJoined
                          ? OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                backgroundColor: AppColors.primaryMuted,
                                foregroundColor: AppColors.primary,
                                side: BorderSide(
                                  color: AppColors.primary.withValues(alpha: 0.55),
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
                              onPressed: () {
                                ref.read(clubsProvider.notifier).toggleJoin(club.id);
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text('Left ${club.name}'),
                                    behavior: SnackBarBehavior.floating,
                                  ),
                                );
                              },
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
                              onPressed: () {
                                ref.read(clubsProvider.notifier).toggleJoin(club.id);
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text('Joined ${club.name}! 🐝'),
                                    behavior: SnackBarBehavior.floating,
                                  ),
                                );
                              },
                              child: const Text(
                                'JOIN',
                                style: TextStyle(fontSize: 12),
                              ),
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
                        club.schedule,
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
          const SizedBox(height: AppSpacing.md),
        ],
      ],
    );
  }
}

// ── Tab 3: Runner Profile ─────────────────────────────────────────────────────

class _ProfileTab extends ConsumerWidget {
  final String displayName;
  final String tierLabel;
  final Color tierColor;
  final ProfileEntity? profile;

  const _ProfileTab({
    required this.displayName,
    required this.tierLabel,
    required this.tierColor,
    required this.profile,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authStateProvider).value;

    return ListView(
      padding: AppSpacing.screenPadding,
      children: [
        // Profile Header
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
                displayName,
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
                  color: tierColor.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                  border: Border.all(color: tierColor.withValues(alpha: 0.4)),
                ),
                child: Text(
                  tierLabel,
                  style: AppTypography.badge.copyWith(
                    color: tierColor,
                    fontSize: 13,
                  ),
                ),
              ),
            ],
          ),
        ),

        const SizedBox(height: AppSpacing.xl),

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
              const Text('IDENTITY COMMITMENT', style: AppTypography.sectionHeader),
              const SizedBox(height: AppSpacing.md),
              _detailRow(
                'Motivation Anchor',
                _formatIdentityGoal(profile?.identityGoal),
              ),
              const Divider(color: AppColors.surfaceBorder, height: AppSpacing.lg),
              _detailRow(
                'Weekly Rhythm Target',
                '${profile?.weeklyRhythmTarget ?? 3} runs per week',
              ),
              const Divider(color: AppColors.surfaceBorder, height: AppSpacing.lg),
              _detailRow(
                'Community Cluster',
                profile?.city ?? 'Bonifacio Global City (BGC)',
              ),
              const Divider(color: AppColors.surfaceBorder, height: AppSpacing.lg),
              _detailRow('Onboarding Status', 'Complete ✓'),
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
            onPressed: () => _showEditProfileModal(context, profile),
          ),
        ),

        const SizedBox(height: AppSpacing.md),

        // Sign Out Button
        BouncyPressable(
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.dangerText,
              side: const BorderSide(color: AppColors.dangerText),
              minimumSize: const Size.fromHeight(AppSpacing.minTouchTarget),
            ),
            icon: const Icon(Icons.logout_rounded, size: 20),
            label: const Text('SIGN OUT'),
            onPressed: () async {
              await ref.read(authNotifierProvider.notifier).signOut();
            },
          ),
        ),
      ],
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

// ── Interactive Modal Bottom Sheets ───────────────────────────────────────────

void _showEventDetailsSheet(
  BuildContext context,
  CommunityEvent event,
  WidgetRef ref,
) {
  showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surfaceElevated,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(AppSpacing.radiusXl)),
    ),
    builder: (ctx) {
      return Padding(
        padding: AppSpacing.screenPadding,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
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
                    borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                  ),
                  child: Text(
                    event.distance,
                    style: AppTypography.badge.copyWith(color: AppColors.primary),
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
                      side: const BorderSide(color: AppColors.surfaceBorder),
                    ),
                  )
                  .toList(),
            ),
            const SizedBox(height: AppSpacing.lg),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor:
                      event.isRsvp ? AppColors.surfaceBase : AppColors.primary,
                  foregroundColor:
                      event.isRsvp ? AppColors.dangerText : AppColors.onPrimary,
                  side: event.isRsvp
                      ? const BorderSide(color: AppColors.dangerText)
                      : null,
                  minimumSize: const Size.fromHeight(AppSpacing.minTouchTarget),
                ),
                icon: Icon(event.isRsvp ? Icons.close_rounded : Icons.check_rounded),
                label: Text(
                  event.isRsvp ? 'CANCEL MY RSVP' : 'CONFIRM RSVP FOR EVENT',
                ),
                onPressed: () {
                  ref.read(communityEventsProvider.notifier).toggleRsvp(event.id);
                  Navigator.pop(ctx);
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        !event.isRsvp
                            ? 'RSVP confirmed! See you at ${event.location}! 🐝'
                            : 'RSVP removed for ${event.title}',
                      ),
                      behavior: SnackBarBehavior.floating,
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: AppSpacing.md),
          ],
        ),
      );
    },
  );
}

void _showEditProfileModal(BuildContext context, ProfileEntity? profile) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.surfaceElevated,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(AppSpacing.radiusXl)),
    ),
    builder: (_) => _EditProfileSheet(profile: profile),
  );
}

class _EditProfileSheet extends ConsumerStatefulWidget {
  final ProfileEntity? profile;

  const _EditProfileSheet({required this.profile});

  @override
  ConsumerState<_EditProfileSheet> createState() => _EditProfileSheetState();
}

class _EditProfileSheetState extends ConsumerState<_EditProfileSheet> {
  late final TextEditingController _nameController;
  late String _selectedTier;
  late int _selectedTarget;
  late String _selectedMotivationKey;
  bool _isSaving = false;
  String? _errorText;

  static const _tiers = [
    (id: 'pacer', label: 'Pacer'),
    (id: 'strider', label: 'Strider'),
    (id: 'elite', label: 'Elite'),
  ];

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.profile?.displayName ?? '');
    _selectedTier = widget.profile?.tier ?? 'pacer';
    _selectedTarget = widget.profile?.weeklyRhythmTarget ?? 3;
    _selectedMotivationKey = _resolveIdentityGoalKey(widget.profile?.identityGoal);
  }

  @override
  void dispose() {
    _nameController.dispose();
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
      setState(() => _errorText = 'You must be signed in to update your profile.');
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

    result.fold(
      onSuccess: (_) {
        final messenger = ScaffoldMessenger.of(context);
        Navigator.of(context).pop();
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Profile & weekly rhythm target updated! 🐝'),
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
    return Padding(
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
                  icon: const Icon(Icons.close_rounded, color: AppColors.textSecondary),
                  onPressed: _isSaving ? null : () => Navigator.of(context).pop(),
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
            const SizedBox(height: AppSpacing.md),
            const Text('IDENTITY TIER', style: AppTypography.sectionHeader),
            const SizedBox(height: AppSpacing.xs),
            Wrap(
              spacing: AppSpacing.xs,
              runSpacing: AppSpacing.xs,
              children: _tiers.map((tier) {
                final isSelected = _selectedTier == tier.id;
                return ChoiceChip(
                  label: Text(tier.label),
                  selected: isSelected,
                  selectedColor: AppColors.primary,
                  labelStyle: TextStyle(
                    color: isSelected ? AppColors.onPrimary : AppColors.textPrimary,
                    fontWeight: FontWeight.w700,
                  ),
                  onSelected: _isSaving
                      ? null
                      : (_) => setState(() => _selectedTier = tier.id),
                );
              }).toList(),
            ),
            const SizedBox(height: AppSpacing.lg),
            Text(
              'WEEKLY RHYTHM GOAL ($_selectedTarget RUNS/WEEK)',
              style: AppTypography.sectionHeader,
            ),
            const SizedBox(height: AppSpacing.xs),
            Wrap(
              spacing: AppSpacing.xs,
              runSpacing: AppSpacing.xs,
              children: [2, 3, 4, 5, 6].map((target) {
                final isSelected = _selectedTarget == target;
                return ChoiceChip(
                  label: Text('$target runs'),
                  selected: isSelected,
                  selectedColor: AppColors.primary,
                  labelStyle: TextStyle(
                    color: isSelected ? AppColors.onPrimary : AppColors.textPrimary,
                    fontWeight: FontWeight.w700,
                  ),
                  onSelected: _isSaving
                      ? null
                      : (_) => setState(() => _selectedTarget = target),
                );
              }).toList(),
            ),
            const SizedBox(height: AppSpacing.lg),
            const Text('MOTIVATION ANCHOR', style: AppTypography.sectionHeader),
            const SizedBox(height: AppSpacing.xs),
            Wrap(
              spacing: AppSpacing.xs,
              runSpacing: AppSpacing.xs,
              children: _kIdentityGoalLabels.entries.map((entry) {
                final isSelected = _selectedMotivationKey == entry.key;
                return ChoiceChip(
                  label: Text(entry.value, style: const TextStyle(fontSize: 12)),
                  selected: isSelected,
                  selectedColor: AppColors.primary,
                  labelStyle: TextStyle(
                    color: isSelected ? AppColors.onPrimary : AppColors.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                  onSelected: _isSaving
                      ? null
                      : (_) => setState(() => _selectedMotivationKey = entry.key),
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
                  minimumSize: const Size.fromHeight(AppSpacing.minTouchTarget),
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
    );
  }
}
