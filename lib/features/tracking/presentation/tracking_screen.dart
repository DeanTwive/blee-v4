import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_spacing.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/router/app_router.dart';
import '../../../core/services/privacy_zone_service.dart';
import '../../../core/utils/geo_math.dart';
import '../../../core/widgets/bouncy_pressable.dart';
import '../data/gps_repository.dart';
import '../domain/run_summary_entity.dart';
import 'tracking_notifier.dart';
import 'widgets/strava_run_map.dart';

class TrackingScreen extends ConsumerStatefulWidget {
  final bool autoStart;
  const TrackingScreen({super.key, this.autoStart = true});

  @override
  ConsumerState<TrackingScreen> createState() => _TrackingScreenState();
}

class _TrackingScreenState extends ConsumerState<TrackingScreen> {
  bool _cancelled = false;
  bool _isAutoStarting = false;
  bool _isStopOrDiscardInFlight = false;
  bool _isRecoveryActionInFlight = false;

  @override
  void initState() {
    super.initState();
    if (widget.autoStart) {
      _isAutoStarting = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _cancelled) return;
        final state = ref.read(trackingNotifierProvider);
        if (state.status == TrackingStatus.idle &&
            state.unfinishedRun == null &&
            state.errorMessage == null) {
          ref.read(trackingNotifierProvider.notifier).startRun();
        }
        if (mounted) {
          setState(() => _isAutoStarting = false);
        }
      });
    }
  }

  void _navigateBackSafely() {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go(Routes.home);
    }
  }

  void _handleCancel() {
    setState(() {
      _cancelled = true;
      _isAutoStarting = false;
    });
    ref.read(trackingNotifierProvider.notifier).cancelAcquisition();
    _navigateBackSafely();
  }

  void _handleResetFromStopped() {
    ref.read(trackingNotifierProvider.notifier).resetToIdle();
    context.go(Routes.home);
  }

  Future<void> _handleStopRun() async {
    if (_isStopOrDiscardInFlight) return;
    setState(() => _isStopOrDiscardInFlight = true);
    try {
      final summary = await ref.read(trackingNotifierProvider.notifier).stopRun();
      if (!mounted) return;
      if (summary != null) {
        context.pushReplacement(Routes.postRun, extra: summary);
      } else {
        context.go(Routes.home);
      }
    } finally {
      if (mounted) {
        setState(() => _isStopOrDiscardInFlight = false);
      }
    }
  }

  Future<void> _handleDiscardRun() async {
    if (_isStopOrDiscardInFlight) return;
    setState(() => _isStopOrDiscardInFlight = true);
    try {
      await ref.read(trackingNotifierProvider.notifier).discardCurrentRun();
      if (!mounted) return;
      context.go(Routes.home);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Run discarded'),
          duration: Duration(seconds: 2),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _isStopOrDiscardInFlight = false);
      }
    }
  }

  Future<void> _handleResumeUnfinished(String runId) async {
    if (_isRecoveryActionInFlight) return;
    setState(() => _isRecoveryActionInFlight = true);
    try {
      await ref.read(trackingNotifierProvider.notifier).resumeInterruptedRun(runId);
    } finally {
      if (mounted) setState(() => _isRecoveryActionInFlight = false);
    }
  }

  Future<void> _handleSaveUnfinished(String runId) async {
    if (_isRecoveryActionInFlight) return;
    setState(() => _isRecoveryActionInFlight = true);
    try {
      final summary = await ref
          .read(trackingNotifierProvider.notifier)
          .recoverAndFinishRun(runId);
      if (summary != null && mounted) {
        context.pushReplacement(Routes.postRun, extra: summary);
      }
    } finally {
      if (mounted) setState(() => _isRecoveryActionInFlight = false);
    }
  }

  Future<void> _handleDiscardUnfinished(String runId) async {
    if (_isRecoveryActionInFlight) return;
    setState(() => _isRecoveryActionInFlight = true);
    try {
      await ref.read(trackingNotifierProvider.notifier).discardUnfinishedRun(runId);
    } finally {
      if (mounted) setState(() => _isRecoveryActionInFlight = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Scope root TrackingScreen rebuilds to coarse status transitions rather than 1Hz telemetry ticks.
    final status = ref.watch(trackingNotifierProvider.select((s) => s.status));
    final hasUnfinished = ref.watch(
      trackingNotifierProvider.select((s) => s.unfinishedRun != null),
    );
    final hasError = ref.watch(
      trackingNotifierProvider.select((s) => s.errorMessage != null),
    );

    final effectiveStatus = (_isAutoStarting &&
            !_cancelled &&
            status == TrackingStatus.idle &&
            !hasUnfinished &&
            !hasError)
        ? TrackingStatus.acquiring
        : status;

    return Scaffold(
      backgroundColor: AppColors.surfaceBackground,
      body: SafeArea(
        child: switch (effectiveStatus) {
          TrackingStatus.idle => _IdleView(
              isRecoveryBusy: _isRecoveryActionInFlight,
              onStart: () {
                setState(() => _cancelled = false);
                ref.read(trackingNotifierProvider.notifier).startRun();
              },
              onSimulate: kDebugMode
                  ? () => ref.read(trackingNotifierProvider.notifier).startDemoRun()
                  : null,
              onBack: _navigateBackSafely,
              onResumeUnfinished: _handleResumeUnfinished,
              onSaveUnfinished: _handleSaveUnfinished,
              onDiscardUnfinished: _handleDiscardUnfinished,
            ),
          TrackingStatus.stopped => _FinishingRunView(
              onReturnHome: _handleResetFromStopped,
            ),
          TrackingStatus.acquiring => _AcquiringView(onCancel: _handleCancel),
          TrackingStatus.running || TrackingStatus.paused => _RunningHud(
              isActionBusy: _isStopOrDiscardInFlight,
              onStopRun: _handleStopRun,
              onDiscardRun: _handleDiscardRun,
            ),
        },
      ),
    );
  }
}

class _FinishingRunView extends StatefulWidget {
  final VoidCallback onReturnHome;

  const _FinishingRunView({required this.onReturnHome});

  @override
  State<_FinishingRunView> createState() => _FinishingRunViewState();
}

class _FinishingRunViewState extends State<_FinishingRunView> {
  Timer? _fallbackTimer;
  bool _showReturnHome = false;

  @override
  void initState() {
    super.initState();
    // Hide "Return to Home" for the first 5 seconds so impatient taps don't abort saving.
    _fallbackTimer = Timer(const Duration(seconds: 5), () {
      if (mounted) {
        setState(() => _showReturnHome = true);
      }
    });
  }

  @override
  void dispose() {
    _fallbackTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: AppSpacing.screenPadding,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 80,
              height: 80,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: AppColors.primaryMuted,
                border: Border.all(
                  color: AppColors.primary.withValues(alpha: 0.4),
                  width: 2,
                ),
              ),
              alignment: Alignment.center,
              child: const Text('🐝', style: TextStyle(fontSize: 40)),
            ),
            const SizedBox(height: AppSpacing.lg),
            const Text(
              'Finalizing Workout...',
              style: AppTypography.titleMedium,
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              'Saving route telemetry & calculating splits...',
              style: AppTypography.caption.copyWith(color: AppColors.textSecondary),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: AppSpacing.lg),
            const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(
                strokeWidth: 2.5,
                color: AppColors.primary,
              ),
            ),
            if (_showReturnHome) ...[
              const SizedBox(height: AppSpacing.xl),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(160, AppSpacing.minTouchTarget),
                  side: const BorderSide(color: AppColors.surfaceBorder),
                ),
                onPressed: widget.onReturnHome,
                child: const Text('Return to Home'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ── Idle State ─────────────────────────────────────────────────────────────────

class _IdleView extends ConsumerWidget {
  final bool isRecoveryBusy;
  final VoidCallback onStart;
  final VoidCallback? onSimulate;
  final VoidCallback onBack;
  final ValueChanged<String>? onResumeUnfinished;
  final ValueChanged<String>? onSaveUnfinished;
  final ValueChanged<String>? onDiscardUnfinished;

  const _IdleView({
    required this.isRecoveryBusy,
    required this.onStart,
    this.onSimulate,
    required this.onBack,
    this.onResumeUnfinished,
    this.onSaveUnfinished,
    this.onDiscardUnfinished,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final errorMessage = ref.watch(
      trackingNotifierProvider.select((s) => s.errorMessage),
    );
    final unfinishedRun = ref.watch(
      trackingNotifierProvider.select((s) => s.unfinishedRun),
    );
    final latitude = ref.watch(
      trackingNotifierProvider.select(
        (s) => s.currentLatitude ?? s.lastKnownLatitude,
      ),
    );
    final longitude = ref.watch(
      trackingNotifierProvider.select(
        (s) => s.currentLongitude ?? s.lastKnownLongitude,
      ),
    );

    final locationLabel = (latitude != null && longitude != null)
        ? GeoMath.resolveApproximateLocation(latitude, longitude)
        : (errorMessage != null ? 'Location unavailable' : 'Locating...');

    return Center(
      child: SingleChildScrollView(
        padding: AppSpacing.screenPadding,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (errorMessage != null) ...[
              _ErrorBanner(message: errorMessage),
              const SizedBox(height: AppSpacing.lg),
            ],
            if (unfinishedRun != null) ...[
              _InterruptedRunCard(
                runData: unfinishedRun,
                isBusy: isRecoveryBusy,
                onResume: () =>
                    onResumeUnfinished?.call(unfinishedRun['id'] as String),
                onSave: () =>
                    onSaveUnfinished?.call(unfinishedRun['id'] as String),
                onDiscard: () =>
                    onDiscardUnfinished?.call(unfinishedRun['id'] as String),
              ),
              const SizedBox(height: AppSpacing.lg),
            ],
            Container(
              width: 100,
              height: 100,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: AppColors.primaryMuted,
                border: Border.all(
                  color: AppColors.primary.withValues(alpha: 0.4),
                  width: 2,
                ),
                boxShadow: [
                  BoxShadow(
                    color: AppColors.primary.withValues(alpha: 0.2),
                    blurRadius: 24,
                    spreadRadius: 2,
                  ),
                ],
              ),
              alignment: Alignment.center,
              child: const Text('🐝', style: TextStyle(fontSize: 48)),
            ),
            const SizedBox(height: AppSpacing.xl),
            const Text(
              'Ready to Run',
              style: AppTypography.titleLarge,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: AppSpacing.xs),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  latitude != null && longitude != null
                      ? Icons.location_on_rounded
                      : Icons.location_searching_rounded,
                  color: AppColors.primary,
                  size: 16,
                ),
                const SizedBox(width: AppSpacing.xxs),
                Flexible(
                  child: Text(
                    locationLabel,
                    style: AppTypography.bodyMedium,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xxl),
            BouncyPressable(
              child: ElevatedButton.icon(
                icon: const Icon(Icons.play_arrow_rounded, size: 28),
                label: const Text('START RUN'),
                onPressed: onStart,
              ),
            ),
            if (kDebugMode && onSimulate != null) ...[
              const SizedBox(height: AppSpacing.sm),
              BouncyPressable(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(AppSpacing.minTouchTarget),
                    side: BorderSide(color: AppColors.primary.withValues(alpha: 0.5)),
                  ),
                  icon: const Icon(
                    Icons.fast_forward_rounded,
                    size: 18,
                    color: AppColors.primary,
                  ),
                  label: const Text(
                    'SIMULATE RUN (BGC 5K TELEMETRY DEMO)',
                    style: TextStyle(
                      color: AppColors.primary,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  onPressed: onSimulate,
                ),
              ),
            ],
            const SizedBox(height: AppSpacing.md),
            TextButton(
              style: TextButton.styleFrom(
                minimumSize: const Size(120, AppSpacing.minTouchTarget),
              ),
              onPressed: onBack,
              child: const Text('Back to Home'),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Acquiring GPS Signal ───────────────────────────────────────────────────────

class _AcquiringView extends ConsumerStatefulWidget {
  final VoidCallback? onCancel;
  const _AcquiringView({this.onCancel});

  @override
  ConsumerState<_AcquiringView> createState() => _AcquiringViewState();
}

class _AcquiringViewState extends ConsumerState<_AcquiringView>
    with TickerProviderStateMixin {
  late final AnimationController _pulseController;
  late final CurvedAnimation _pulseCurve;
  late final Animation<double> _pulse;
  late final AnimationController _countdownController;
  late final CurvedAnimation _progressCurve;
  late final Animation<double> _progress;
  Timer? _waitTimer;
  int _elapsedWaitSeconds = 0;
  bool _initialCalibrationDone = false;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1000),
    );
    _pulseCurve = CurvedAnimation(
      parent: _pulseController,
      curve: Curves.easeInOut,
    );
    _pulse = Tween<double>(begin: 0.9, end: 1.1).animate(_pulseCurve);

    // Short visual calibration bar (~1.5s) while GPS initializes
    _countdownController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    );
    _progressCurve = CurvedAnimation(
      parent: _countdownController,
      curve: Curves.easeInOut,
    );
    _progress = Tween<double>(begin: 0.0, end: 1.0).animate(_progressCurve);

    _waitTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _elapsedWaitSeconds++);
    });

    _countdownController.forward().then((_) {
      if (!mounted) return;
      setState(() => _initialCalibrationDone = true);
      final currentState = ref.read(trackingNotifierProvider);
      if (currentState.status == TrackingStatus.acquiring &&
          currentState.errorMessage == null &&
          (currentState.elapsedSeconds > 0 || currentState.breadcrumbs.isNotEmpty)) {
        ref.read(trackingNotifierProvider.notifier).completeAcquisitionAndRun();
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final animationsDisabled = MediaQuery.disableAnimationsOf(context);
    if (animationsDisabled) {
      if (_pulseController.isAnimating) {
        _pulseController.stop();
      }
      _pulseController.value = 0.5;
    } else {
      if (!_pulseController.isAnimating) {
        _pulseController.repeat(reverse: true);
      }
    }
  }

  @override
  void dispose() {
    _waitTimer?.cancel();
    _pulseCurve.dispose();
    _progressCurve.dispose();
    _pulseController.dispose();
    _countdownController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final showSlowLockActions = _elapsedWaitSeconds >= 5;

    return Center(
      child: SingleChildScrollView(
        padding: AppSpacing.screenPadding,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            // Status Badge
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.xs,
              ),
              decoration: BoxDecoration(
                color: AppColors.primary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(AppSpacing.radiusFull),
                border: Border.all(
                  color: AppColors.primary.withValues(alpha: 0.35),
                  width: 1,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: const BoxDecoration(
                      color: AppColors.primary,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Text(
                    'GPS CALIBRATION',
                    style: AppTypography.badge.copyWith(
                      color: AppColors.primary,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.2,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.xxl),

            // Concentric Glowing Radar / GPS Lock Target
            Stack(
              alignment: Alignment.center,
              children: [
                ScaleTransition(
                  scale: _pulse,
                  child: Container(
                    width: 130,
                    height: 130,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: AppColors.primary.withValues(alpha: 0.06),
                      border: Border.all(
                        color: AppColors.primary.withValues(alpha: 0.2),
                        width: 1.5,
                      ),
                    ),
                  ),
                ),
                ScaleTransition(
                  scale: _pulse,
                  child: Container(
                    width: 104,
                    height: 104,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: AppColors.primary.withValues(alpha: 0.12),
                      border: Border.all(
                        color: AppColors.primary.withValues(alpha: 0.4),
                        width: 2,
                      ),
                    ),
                  ),
                ),
                Container(
                  width: 76,
                  height: 76,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: AppColors.surfaceElevated,
                    border: Border.all(color: AppColors.primary, width: 2.5),
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.primary.withValues(alpha: 0.35),
                        blurRadius: 20,
                        spreadRadius: 2,
                      ),
                    ],
                  ),
                  alignment: Alignment.center,
                  child: const Icon(
                    Icons.gps_fixed_rounded,
                    color: AppColors.primary,
                    size: 36,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xl),

            const Text(
              'Acquiring GPS Signal',
              style: AppTypography.titleLarge,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: AppSpacing.sm),

            // Animated Calibration Progress Bar (switches to indeterminate after 1.5s)
            AnimatedBuilder(
              animation: _progress,
              builder: (context, _) {
                final pct = (_progress.value * 100).toInt();
                final indeterminate = _initialCalibrationDone;
                return Column(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(AppSpacing.radiusFull),
                      child: SizedBox(
                        width: 220,
                        height: 6,
                        child: LinearProgressIndicator(
                          value: indeterminate ? null : _progress.value,
                          backgroundColor: AppColors.surfaceBorder,
                          valueColor: const AlwaysStoppedAnimation<Color>(
                            AppColors.primary,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      indeterminate
                          ? 'Waiting for GPS lock (${_elapsedWaitSeconds}s)...'
                          : 'Starting telemetry ($pct%)',
                      style: AppTypography.caption.copyWith(
                        color: AppColors.textSecondary,
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                );
              },
            ),
            const SizedBox(height: AppSpacing.md),

            Text(
              kIsWeb
                  ? 'Desktop browsers use Wi-Fi location (no satellite GPS)'
                  : 'Move outdoors with clear sky view for fastest lock',
              style: AppTypography.bodyMedium.copyWith(
                color: AppColors.textSecondary,
              ),
              textAlign: TextAlign.center,
            ),

            if (showSlowLockActions) ...[
              const SizedBox(height: AppSpacing.lg),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: AppColors.onPrimary,
                    minimumSize: const Size.fromHeight(AppSpacing.minTouchTarget),
                  ),
                  icon: const Icon(Icons.directions_run_rounded, size: 20),
                  label: const Text(
                    'Start Indoor / Without GPS',
                    style: TextStyle(fontWeight: FontWeight.w800),
                  ),
                  onPressed: () {
                    ref
                        .read(trackingNotifierProvider.notifier)
                        .completeAcquisitionAndRun();
                  },
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.textPrimary,
                    side: const BorderSide(color: AppColors.surfaceBorderLight),
                    minimumSize: const Size.fromHeight(AppSpacing.minTouchTarget),
                  ),
                  icon: const Icon(Icons.settings_rounded, size: 18),
                  label: const Text(
                    'Open Location Settings',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  onPressed: () {
                    ref.read(gpsRepositoryProvider).openLocationSettings();
                  },
                ),
              ),
            ],

            const SizedBox(height: AppSpacing.lg),

            if (kDebugMode && kIsWeb) ...[
              OutlinedButton.icon(
                icon: const Icon(
                  Icons.fast_forward_rounded,
                  size: 16,
                  color: AppColors.primary,
                ),
                label: const Text(
                  'Simulate 5K Run (Instant Test)',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                    color: AppColors.primary,
                  ),
                ),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(180, AppSpacing.minTouchTarget),
                  side: BorderSide(color: AppColors.primary.withValues(alpha: 0.4)),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppSpacing.radiusFull),
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                    vertical: AppSpacing.xs,
                  ),
                ),
                onPressed: () =>
                    ref.read(trackingNotifierProvider.notifier).startDemoRun(),
              ),
              const SizedBox(height: AppSpacing.sm),
            ],

            TextButton(
              style: TextButton.styleFrom(
                minimumSize: const Size(120, AppSpacing.minTouchTarget),
              ),
              onPressed: widget.onCancel ??
                  () {
                    ref.read(trackingNotifierProvider.notifier).cancelAcquisition();
                    if (context.canPop()) {
                      context.pop();
                    } else {
                      context.go(Routes.home);
                    }
                  },
              child: const Text(
                'Cancel',
                style: TextStyle(color: AppColors.textSecondary, fontSize: 14),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Live Run HUD (3-Tier Architecture) ─────────────────────────────────────────

class _RunningHud extends ConsumerStatefulWidget {
  final bool isActionBusy;
  final VoidCallback onStopRun;
  final VoidCallback onDiscardRun;

  const _RunningHud({
    required this.isActionBusy,
    required this.onStopRun,
    required this.onDiscardRun,
  });

  @override
  ConsumerState<_RunningHud> createState() => _RunningHudState();
}

class _RunningHudState extends ConsumerState<_RunningHud> {
  final PageController _pageController = PageController();
  int _currentCardIndex = 0;
  bool _showMap = false;
  int _paceDisplayMode = 0; // 0: Live Pace, 1: Split Avg, 2: Overall Avg Pace

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  void _cyclePaceDisplayMode() {
    HapticFeedback.selectionClick();
    setState(() {
      _paceDisplayMode = (_paceDisplayMode + 1) % 3;
    });
  }

  void _resumeRun() {
    ref.read(trackingNotifierProvider.notifier).resumeRun();
  }

  void _pauseRun() {
    ref.read(trackingNotifierProvider.notifier).pauseRun();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(trackingNotifierProvider);
    final isPaused = state.status == TrackingStatus.paused;
    final distanceKm = state.distanceKm.toStringAsFixed(2);
    final movingDuration = GeoMath.formatDuration(
      state.movingSeconds > 0 ? state.movingSeconds : state.elapsedSeconds,
    );
    final accuracy = state.currentAccuracyMeters;

    String paceValue;
    String paceLabel;
    String topPaceLabel;
    switch (_paceDisplayMode) {
      case 1:
        final splitPace = state.currentSplitPaceSecondsPerKm > 0
            ? state.currentSplitPaceSecondsPerKm
            : state.averagePaceSecondsPerKm;
        paceValue = GeoMath.formatPace(splitPace);
        paceLabel = 'SPLIT AVG (/KM)';
        topPaceLabel = 'SPLIT';
        break;
      case 2:
        paceValue = GeoMath.formatPace(state.averagePaceSecondsPerKm);
        paceLabel = 'AVG PACE';
        topPaceLabel = 'AVG';
        break;
      case 0:
      default:
        paceValue = GeoMath.formatPace(state.currentPaceSecondsPerKm);
        paceLabel = 'PACE /KM';
        topPaceLabel = 'PACE';
        break;
    }

    // Mount StravaRunMap ONLY when _showMap == true to eliminate dual-map GPU/tile overhead.
    if (_showMap) {
      return Stack(
        children: [
          Positioned.fill(
            child: StravaRunMap(
              breadcrumbs: state.breadcrumbs,
              currentLatitude: state.currentLatitude,
              currentLongitude: state.currentLongitude,
              isInteractive: true,
              showLivePuck: true,
              actionButtonsPadding: const EdgeInsets.only(
                right: AppSpacing.md,
                bottom: 140,
              ),
            ),
          ),

          // Floating Top Stats Bar + Compact Status Banners
          Positioned(
            top: AppSpacing.sm,
            left: AppSpacing.md,
            right: AppSpacing.md,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                    vertical: AppSpacing.xs,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceBackground.withValues(alpha: 0.94),
                    borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
                    border: Border.all(color: AppColors.surfaceBorderLight),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.45),
                        blurRadius: 16,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(child: _MiniStat(label: 'KM', value: distanceKm)),
                      Container(
                        width: 1,
                        height: 30,
                        color: AppColors.surfaceBorder,
                      ),
                      Flexible(
                        child: Semantics(
                          button: true,
                          label: 'Switch pace mode ($topPaceLabel)',
                          child: InkWell(
                            onTap: _cyclePaceDisplayMode,
                            borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                minWidth: AppSpacing.minTouchTarget,
                                minHeight: AppSpacing.minTouchTarget,
                              ),
                              child: Center(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: AppSpacing.xxs,
                                  ),
                                  child: _MiniStat(
                                    label: topPaceLabel,
                                    value: paceValue,
                                    showSwapIcon: true,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      Container(
                        width: 1,
                        height: 30,
                        color: AppColors.surfaceBorder,
                      ),
                      Flexible(
                        child: _MiniStat(label: 'TIME', value: movingDuration),
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      // Back to stats toggle (>= 48 dp touch target)
                      Semantics(
                        button: true,
                        label: 'Switch to stats view',
                        child: InkWell(
                          onTap: () => setState(() => _showMap = false),
                          borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              minHeight: AppSpacing.minTouchTarget,
                              minWidth: AppSpacing.minTouchTarget,
                            ),
                            child: Center(
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: AppSpacing.sm,
                                  vertical: AppSpacing.xs,
                                ),
                                decoration: BoxDecoration(
                                  color: AppColors.primary,
                                  borderRadius:
                                      BorderRadius.circular(AppSpacing.radiusSm),
                                ),
                                child: const Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.bar_chart_rounded,
                                      size: 14,
                                      color: AppColors.onPrimary,
                                    ),
                                    SizedBox(width: AppSpacing.xxs),
                                    Text(
                                      'STATS',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w900,
                                        color: AppColors.onPrimary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                if (state.isAutoPaused || isPaused) ...[
                  const SizedBox(height: AppSpacing.xs),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                    child: _PauseStatusBanner(
                      isAutoPaused: state.isAutoPaused,
                    ),
                  ),
                ],
                if (accuracy != null && accuracy > 15) ...[
                  const SizedBox(height: AppSpacing.xs),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                    child: _AccuracyBanner(accuracyMeters: accuracy),
                  ),
                ],
                if (state.errorMessage != null) ...[
                  const SizedBox(height: AppSpacing.xs),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                    child: _ErrorBanner(message: state.errorMessage!),
                  ),
                ],
              ],
            ),
          ),

          // Floating Bottom Controls
          Positioned(
            bottom: AppSpacing.lg,
            left: AppSpacing.lg,
            right: AppSpacing.lg,
            child: Container(
              padding: const EdgeInsets.symmetric(
                vertical: AppSpacing.sm,
                horizontal: AppSpacing.md,
              ),
              decoration: BoxDecoration(
                color: AppColors.surfaceBackground.withValues(alpha: 0.94),
                borderRadius: BorderRadius.circular(AppSpacing.radiusXl),
                border: Border.all(color: AppColors.surfaceBorderLight),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.5),
                    blurRadius: 20,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _LabeledControl(
                    caption: isPaused ? 'Resume' : 'Pause',
                    child: _CircleButton(
                      icon: isPaused
                          ? Icons.play_arrow_rounded
                          : Icons.pause_rounded,
                      label: isPaused ? 'Resume run' : 'Pause run',
                      hint: isPaused
                          ? 'Double tap to resume tracking'
                          : 'Double tap to pause tracking',
                      color: AppColors.surfaceElevated,
                      iconColor: AppColors.primary,
                      size: 64,
                      onTap: isPaused ? _resumeRun : _pauseRun,
                    ),
                  ),
                  _HoldToStopButton(
                    isPaused: isPaused,
                    isBusy: widget.isActionBusy,
                    onResume: _resumeRun,
                    onStopped: widget.onStopRun,
                    onDiscard: widget.onDiscardRun,
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    }

    // ── Mode 0: Primary Hero Metrics Mode ───────────────────────────────────
    return LayoutBuilder(
      builder: (context, constraints) {
        final showRoutePreview = constraints.maxHeight >= 680;

        return Column(
          children: [
            // ── Top Bar: GPS Quality & Mode Switcher ──────────────────────────
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.xxs,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Flexible(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.sm,
                            vertical: AppSpacing.xxs,
                          ),
                          decoration: BoxDecoration(
                            color: state.gpsConfidence == 'High'
                                ? AppColors.primaryMuted
                                : AppColors.warning.withValues(alpha: 0.15),
                            borderRadius:
                                BorderRadius.circular(AppSpacing.radiusFull),
                            border: Border.all(
                              color: state.gpsConfidence == 'High'
                                  ? AppColors.primary.withValues(alpha: 0.4)
                                  : AppColors.warning.withValues(alpha: 0.5),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.circle,
                                size: 8,
                                color: state.gpsConfidence == 'High'
                                    ? AppColors.primary
                                    : AppColors.warning,
                              ),
                              const SizedBox(width: AppSpacing.xxs),
                              Text(
                                'GPS: ${state.gpsConfidence}',
                                style: AppTypography.caption.copyWith(
                                  color: state.gpsConfidence == 'High'
                                      ? AppColors.primary
                                      : AppColors.warning,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (state.currentLatitude != null &&
                            state.currentLongitude != null) ...[
                          const SizedBox(width: AppSpacing.xs),
                          Flexible(
                            child: Text(
                              GeoMath.resolveApproximateLocation(
                                state.currentLatitude!,
                                state.currentLongitude!,
                              ),
                              style: const TextStyle(
                                color: AppColors.textSecondary,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  // Segmented Mode Switcher (STATS / MAP)
                  Container(
                    decoration: BoxDecoration(
                      color: AppColors.surfaceElevated,
                      borderRadius: BorderRadius.circular(AppSpacing.radiusFull),
                      border: Border.all(color: AppColors.surfaceBorder),
                    ),
                    padding: const EdgeInsets.all(AppSpacing.xxxs),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _HudModeTab(
                          label: 'STATS',
                          icon: Icons.bar_chart_rounded,
                          isSelected: !_showMap,
                          onTap: () => setState(() => _showMap = false),
                        ),
                        _HudModeTab(
                          label: 'MAP',
                          icon: Icons.map_rounded,
                          isSelected: _showMap,
                          onTap: () => setState(() => _showMap = true),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            // Full-width Pause Banner (moved out of top bar for clarity & zero crowding)
            if (state.isAutoPaused || isPaused)
              _PauseStatusBanner(isAutoPaused: state.isAutoPaused),

            // Accuracy warning banner if weak
            if (accuracy != null && accuracy > 15)
              _AccuracyBanner(accuracyMeters: accuracy),

            if (state.errorMessage != null)
              _ErrorBanner(message: state.errorMessage!),

            const Spacer(),

            // ── TIER 1: Primary Hero Metrics ──────────────────────────────────
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
              child: Column(
                children: [
                  RepaintBoundary(
                    child: Column(
                      children: [
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            distanceKm,
                            style: AppTypography.metricLarge.copyWith(
                              fontSize: 72,
                              height: 1.0,
                            ),
                          ),
                        ),
                        const SizedBox(height: AppSpacing.xxs),
                        Text(
                          'KILOMETERS',
                          style: AppTypography.caption.copyWith(
                            color: AppColors.primary,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 2,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),

                  // Secondary Row: Live Pace & Moving Time
                  RepaintBoundary(
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        Flexible(
                          child: _MetricColumn(
                            value: paceValue,
                            label: paceLabel,
                            onTap: _cyclePaceDisplayMode,
                            toggleHint: 'toggle',
                          ),
                        ),
                        Container(
                          width: 1,
                          height: 38,
                          color: AppColors.surfaceBorder,
                        ),
                        Flexible(
                          child: _MetricColumn(
                            value: movingDuration,
                            label: 'MOVING TIME',
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            // ── LIGHTWEIGHT CUSTOMPAINT LIVE ROUTE PREVIEW (hidden on short viewports < 680dp)
            if (showRoutePreview) ...[
              const SizedBox(height: AppSpacing.sm),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.xxs,
                ),
                child: _LiveRoutePreviewCard(
                  breadcrumbs: state.breadcrumbs,
                  onExpand: () => setState(() => _showMap = true),
                ),
              ),
            ],

            const Spacer(),

            // ── TIER 2: Swipeable Horizon Cards ───────────────────────────────
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 90, maxHeight: 112),
              child: PageView(
                controller: _pageController,
                onPageChanged: (idx) => setState(() => _currentCardIndex = idx),
                children: [
                  // Card 1: Kinematics (Cadence & Steps)
                  _SwipeCard(
                    children: [
                      _SubMetric(
                        label: 'CADENCE',
                        value: state.currentCadenceSpm > 0
                            ? '${state.currentCadenceSpm.round()} SPM'
                            : '--',
                      ),
                      _SubMetric(
                        label: 'EST. STEP',
                        value: state.estimatedStepLengthMeters > 0
                            ? '${state.estimatedStepLengthMeters.toStringAsFixed(2)} m'
                            : '--',
                      ),
                      _SubMetric(
                        label: 'STEPS',
                        value: '${state.totalSteps}',
                      ),
                    ],
                  ),

                  // Card 2: Topography (Elevation & Grade-Adjusted Pace)
                  _SwipeCard(
                    children: [
                      _SubMetric(
                        label: 'ELEV GAIN',
                        value: '+${state.elevationGainMeters.round()} m',
                      ),
                      _SubMetric(
                        label: 'GRADE-ADJ. PACE',
                        value: state.currentGapSecondsPerKm > 0
                            ? GeoMath.formatPace(state.currentGapSecondsPerKm)
                            : '--:--',
                      ),
                      _SubMetric(
                        label: 'ALTITUDE',
                        value: state.currentAltitude != null
                            ? '${state.currentAltitude!.round()} m'
                            : '--',
                      ),
                    ],
                  ),

                  // Card 3: Energy & Splits
                  _SwipeCard(
                    children: [
                      _SubMetric(
                        label: 'ENERGY (EST)',
                        value: '~${state.estimatedCalories.round()} kcal',
                      ),
                      _SubMetric(
                        label: 'AVG PACE',
                        value: GeoMath.formatPace(state.averagePaceSecondsPerKm),
                      ),
                      _SubMetric(
                        label: 'SPLITS',
                        value: '${state.splits.length} km',
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.xs),

            // Dots indicator for Swipeable Cards
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: List.generate(3, (idx) {
                final isSelected = idx == _currentCardIndex;
                return Container(
                  margin: const EdgeInsets.symmetric(horizontal: 3),
                  width: isSelected ? 16 : 6,
                  height: 6,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(AppSpacing.radiusFull),
                    color:
                        isSelected ? AppColors.primary : AppColors.surfaceBorder,
                  ),
                );
              }),
            ),

            const Spacer(),

            // ── Controls: Pause / Resume & Hold to Finish ─────────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.xl,
                AppSpacing.sm,
                AppSpacing.xl,
                AppSpacing.lg,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _LabeledControl(
                    caption: isPaused ? 'Resume' : 'Pause',
                    child: _CircleButton(
                      icon: isPaused
                          ? Icons.play_arrow_rounded
                          : Icons.pause_rounded,
                      label: isPaused ? 'Resume run' : 'Pause run',
                      hint: isPaused
                          ? 'Double tap to resume tracking'
                          : 'Double tap to pause tracking',
                      color: AppColors.surfaceElevated,
                      iconColor: AppColors.primary,
                      size: 64,
                      onTap: isPaused ? _resumeRun : _pauseRun,
                    ),
                  ),
                  _HoldToStopButton(
                    isPaused: isPaused,
                    isBusy: widget.isActionBusy,
                    onResume: _resumeRun,
                    onStopped: widget.onStopRun,
                    onDiscard: widget.onDiscardRun,
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Lightweight CustomPaint live route preview card for Mode 0 (Stats).
/// Avoids mounting a second FlutterMap instance while giving instant visual route feedback.
class _LiveRoutePreviewCard extends StatelessWidget {
  final List<BreadcrumbPoint> breadcrumbs;
  final VoidCallback onExpand;

  const _LiveRoutePreviewCard({
    required this.breadcrumbs,
    required this.onExpand,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Expand live GPS route map',
      child: InkWell(
        onTap: onExpand,
        borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
        child: Container(
          height: 112,
          width: double.infinity,
          decoration: BoxDecoration(
            color: AppColors.surfaceBase,
            borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
            border: Border.all(color: AppColors.surfaceBorderLight),
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            children: [
              Positioned.fill(
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: _LiveRoutePreviewPainter(
                      breadcrumbs: breadcrumbs,
                      strokeColor: AppColors.primary,
                    ),
                  ),
                ),
              ),
              Positioned(
                top: AppSpacing.xs,
                left: AppSpacing.xs,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.xs,
                    vertical: AppSpacing.xxs,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceBackground.withValues(alpha: 0.85),
                    borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                    border: Border.all(color: AppColors.surfaceBorder),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.route_rounded,
                        color: AppColors.primary,
                        size: 13,
                      ),
                      SizedBox(width: AppSpacing.xxs),
                      Text(
                        'LIVE GPS ROUTE',
                        style: TextStyle(
                          color: AppColors.primary,
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Positioned(
                bottom: AppSpacing.xs,
                right: AppSpacing.xs,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm,
                    vertical: AppSpacing.xxs,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceElevated.withValues(alpha: 0.92),
                    borderRadius: BorderRadius.circular(AppSpacing.radiusFull),
                    border: Border.all(color: AppColors.surfaceBorderLight),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.fullscreen_rounded,
                        color: AppColors.textPrimary,
                        size: 14,
                      ),
                      SizedBox(width: AppSpacing.xxs),
                      Text(
                        'MAP',
                        style: TextStyle(
                          color: AppColors.textPrimary,
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LiveRoutePreviewPainter extends CustomPainter {
  final List<BreadcrumbPoint> breadcrumbs;
  final Color strokeColor;

  static final Paint _gridPaint = Paint()
    ..color = AppColors.surfaceBorder.withValues(alpha: 0.4)
    ..strokeWidth = 1.0;

  static final Paint _startPaint = Paint()
    ..color = AppColors.success
    ..style = PaintingStyle.fill;

  static final Paint _puckBorderPaint = Paint()
    ..color = AppColors.onPrimary
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2.0;

  _LiveRoutePreviewPainter({
    required this.breadcrumbs,
    required this.strokeColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    // Subtle dark tactical grid lines
    const gridSpacing = 24.0;
    for (double x = gridSpacing; x < size.width; x += gridSpacing) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), _gridPaint);
    }
    for (double y = gridSpacing; y < size.height; y += gridSpacing) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), _gridPaint);
    }

    final segments = PrivacyZoneService.segmentByGaps(breadcrumbs);
    if (segments.isEmpty) {
      final center = Offset(size.width / 2, size.height / 2);
      canvas.drawCircle(
        center,
        10,
        Paint()..color = strokeColor.withValues(alpha: 0.18),
      );
      canvas.drawCircle(center, 4, Paint()..color = strokeColor);
      return;
    }

    double minLat = double.infinity;
    double maxLat = -double.infinity;
    double minLng = double.infinity;
    double maxLng = -double.infinity;
    int totalPoints = 0;

    for (final seg in segments) {
      for (final p in seg) {
        if (p.latitude < minLat) minLat = p.latitude;
        if (p.latitude > maxLat) maxLat = p.latitude;
        if (p.longitude < minLng) minLng = p.longitude;
        if (p.longitude > maxLng) maxLng = p.longitude;
        totalPoints++;
      }
    }

    const pad = 20.0;
    final availW = math.max(1.0, size.width - pad * 2);
    final availH = math.max(1.0, size.height - pad * 2);
    final dLat = maxLat - minLat;
    final dLng = maxLng - minLng;

    if (totalPoints < 2 || (dLat == 0 && dLng == 0)) {
      final center = Offset(size.width / 2, size.height / 2);
      canvas.drawCircle(
        center,
        10,
        Paint()..color = strokeColor.withValues(alpha: 0.25),
      );
      canvas.drawCircle(center, 5, Paint()..color = strokeColor);
      canvas.drawCircle(center, 5, _puckBorderPaint);
      return;
    }

    final scaleX = dLng > 0 ? availW / dLng : double.infinity;
    final scaleY = dLat > 0 ? availH / dLat : double.infinity;
    final scale = math.min(scaleX, scaleY);
    final offsetX = pad + (availW - dLng * scale) / 2;
    final offsetY = pad + (availH - dLat * scale) / 2;

    Offset project(BreadcrumbPoint p) => Offset(
          offsetX + (p.longitude - minLng) * scale,
          offsetY + (maxLat - p.latitude) * scale,
        );

    final path = Path();
    Offset? firstOffset;
    Offset? lastOffset;

    for (final seg in segments) {
      if (seg.isEmpty) continue;
      final first = project(seg.first);
      firstOffset ??= first;
      lastOffset = first;
      path.moveTo(first.dx, first.dy);
      for (int i = 1; i < seg.length; i++) {
        final pt = project(seg[i]);
        path.lineTo(pt.dx, pt.dy);
        lastOffset = pt;
      }
    }

    final haloPaint = Paint()
      ..color = strokeColor.withValues(alpha: 0.28)
      ..strokeWidth = 7.0
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    final corePaint = Paint()
      ..color = strokeColor
      ..strokeWidth = 3.0
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    canvas.drawPath(path, haloPaint);
    canvas.drawPath(path, corePaint);

    if (firstOffset != null) {
      canvas.drawCircle(firstOffset, 4.0, _startPaint);
    }
    if (lastOffset != null) {
      canvas.drawCircle(
        lastOffset,
        9.0,
        Paint()..color = strokeColor.withValues(alpha: 0.3),
      );
      canvas.drawCircle(lastOffset, 5.0, Paint()..color = strokeColor);
      canvas.drawCircle(lastOffset, 5.0, _puckBorderPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _LiveRoutePreviewPainter oldDelegate) {
    return oldDelegate.breadcrumbs.length != breadcrumbs.length ||
        !identical(oldDelegate.breadcrumbs, breadcrumbs) ||
        oldDelegate.strokeColor != strokeColor;
  }
}

class _SwipeCard extends StatelessWidget {
  final List<Widget> children;
  const _SwipeCard({required this.children});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 90),
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.xs,
          ),
          decoration: BoxDecoration(
            color: AppColors.surfaceBase,
            borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
            border: Border.all(color: AppColors.surfaceBorder),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: children,
          ),
        ),
      ),
    );
  }
}

class _SubMetric extends StatelessWidget {
  final String label;
  final String value;
  const _SubMetric({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Flexible(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xxs),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              label,
              style: AppTypography.caption.copyWith(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: AppColors.textSecondary,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: AppSpacing.xxs),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                value,
                style: AppTypography.titleMedium.copyWith(
                  fontWeight: FontWeight.w800,
                  fontSize: 18,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MetricColumn extends StatelessWidget {
  final String value;
  final String label;
  final VoidCallback? onTap;
  final String? toggleHint;

  const _MetricColumn({
    required this.value,
    required this.label,
    this.onTap,
    this.toggleHint,
  });

  @override
  Widget build(BuildContext context) {
    final content = Column(
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(value, style: AppTypography.metricMedium),
        ),
        const SizedBox(height: AppSpacing.xxs),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                label,
                style: AppTypography.caption.copyWith(
                  letterSpacing: 1,
                  fontSize: 12,
                  color: AppColors.textSecondary,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (toggleHint != null) ...[
              const SizedBox(width: AppSpacing.xxs),
              const Icon(
                Icons.swap_vert_rounded,
                size: 14,
                color: AppColors.primary,
              ),
            ],
          ],
        ),
      ],
    );

    if (onTap != null) {
      return Semantics(
        button: true,
        label: 'Cycle pace display mode',
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minWidth: AppSpacing.minTouchTarget,
              minHeight: AppSpacing.minTouchTarget,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.xs,
                vertical: AppSpacing.xxs,
              ),
              child: content,
            ),
          ),
        ),
      );
    }
    return content;
  }
}

class _LabeledControl extends StatelessWidget {
  final String caption;
  final Color captionColor;
  final Widget child;

  const _LabeledControl({
    required this.caption,
    this.captionColor = AppColors.textSecondary,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: 80,
          child: Center(child: child),
        ),
        const SizedBox(height: AppSpacing.xxs),
        Text(
          caption,
          style: TextStyle(
            color: captionColor,
            fontSize: 12,
            fontWeight: FontWeight.w700,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
  }
}

class _CircleButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final String? hint;
  final Color color;
  final Color iconColor;
  final double size;
  final VoidCallback onTap;

  const _CircleButton({
    required this.icon,
    required this.label,
    this.hint,
    required this.color,
    required this.iconColor,
    required this.size,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      hint: hint,
      child: BouncyPressable(
        onTap: onTap,
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: color,
            border: Border.all(color: AppColors.surfaceBorderLight),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.2),
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Icon(icon, color: iconColor, size: size * 0.45),
        ),
      ),
    );
  }
}

/// Immediate-response Hold-to-stop (when running) or Tap-to-Finish (when paused) control.
/// Starts the progress ring immediately on [onTapDown] with zero 500ms dead zone.
class _HoldToStopButton extends StatefulWidget {
  final bool isPaused;
  final bool isBusy;
  final VoidCallback onResume;
  final VoidCallback onStopped;
  final VoidCallback? onDiscard;

  const _HoldToStopButton({
    required this.isPaused,
    required this.isBusy,
    required this.onResume,
    required this.onStopped,
    this.onDiscard,
  });

  @override
  State<_HoldToStopButton> createState() => _HoldToStopButtonState();
}

class _HoldToStopButtonState extends State<_HoldToStopButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  Timer? _hintTimer;
  bool _showHoldHint = false;
  bool _completedTriggered = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    );
    _controller.addStatusListener((status) {
      if (status == AnimationStatus.completed && !_completedTriggered) {
        _completedTriggered = true;
        HapticFeedback.heavyImpact();
        widget.onStopped();
      }
    });
  }

  @override
  void dispose() {
    _hintTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _handleHoldDown() {
    if (widget.isBusy || _completedTriggered) return;
    _hintTimer?.cancel();
    if (_showHoldHint) {
      setState(() => _showHoldHint = false);
    }
    HapticFeedback.mediumImpact();
    _controller.forward();
  }

  void _handleHoldEarlyRelease() {
    if (_completedTriggered || _controller.status == AnimationStatus.completed) {
      return;
    }
    if (_controller.value > 0) {
      _controller.reverse();
    }
    _hintTimer?.cancel();
    setState(() => _showHoldHint = true);
    _hintTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) {
        setState(() => _showHoldHint = false);
      }
    });
  }

  void _showFinishConfirmationDialog(BuildContext context) {
    if (widget.isBusy) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surfaceElevated,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(AppSpacing.radiusXl)),
      ),
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
            const Text(
              'Finish Run?',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w900,
                color: AppColors.textPrimary,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: AppSpacing.xs),
            const Text(
              'Save your route, cadence, and splits to your activity feed.',
              style: TextStyle(
                fontSize: 13,
                color: AppColors.textSecondary,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: AppSpacing.lg),
            ElevatedButton.icon(
              onPressed: () {
                Navigator.of(ctx).pop();
                widget.onStopped();
              },
              icon: const Icon(Icons.check_circle_rounded, size: 20),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: AppColors.onPrimary,
                minimumSize: const Size.fromHeight(AppSpacing.minTouchTarget),
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                ),
              ),
              label: const Text(
                'FINISH & SAVE RUN',
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 14,
                  letterSpacing: 1,
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            OutlinedButton.icon(
              onPressed: () {
                Navigator.of(ctx).pop();
                if (widget.isPaused) {
                  widget.onResume();
                }
              },
              icon: const Icon(Icons.play_arrow_rounded, size: 20),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.textPrimary,
                side: const BorderSide(color: AppColors.surfaceBorderLight),
                minimumSize: const Size.fromHeight(AppSpacing.minTouchTarget),
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                ),
              ),
              label: const Text(
                'RESUME RUN',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            OutlinedButton.icon(
              onPressed: () {
                Navigator.of(ctx).pop();
                _showDiscardConfirmationDialog(context);
              },
              icon: const Icon(
                Icons.delete_outline_rounded,
                color: AppColors.dangerText,
                size: 18,
              ),
              label: const Text(
                'DISCARD RUN',
                style: TextStyle(
                  color: AppColors.dangerText,
                  fontWeight: FontWeight.w800,
                  fontSize: 14,
                  letterSpacing: 0.5,
                ),
              ),
              style: OutlinedButton.styleFrom(
                side: BorderSide(
                  color: AppColors.dangerFill.withValues(alpha: 0.7),
                ),
                minimumSize: const Size.fromHeight(AppSpacing.minTouchTarget),
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
          ],
        ),
      ),
      ),
    );
  }

  void _showDiscardConfirmationDialog(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: AppColors.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
          side: const BorderSide(color: AppColors.surfaceBorder),
        ),
        title: const Text(
          'Discard Run?',
          style: TextStyle(
            color: AppColors.textPrimary,
            fontWeight: FontWeight.w900,
            fontSize: 18,
          ),
        ),
        content: const Text(
          'Are you sure you want to discard this run? All telemetry and GPS route data for this session will be permanently deleted.',
          style: TextStyle(
            color: AppColors.textSecondary,
            fontSize: 14,
          ),
        ),
        actions: [
          TextButton(
            style: TextButton.styleFrom(
              minimumSize: const Size(112, AppSpacing.minTouchTarget),
            ),
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: const Text(
              'KEEP RUNNING',
              style: TextStyle(
                color: AppColors.textSecondary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.of(dialogCtx).pop();
              widget.onDiscard?.call();
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.dangerFill,
              foregroundColor: Colors.white,
              minimumSize: const Size(112, AppSpacing.minTouchTarget),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
              ),
            ),
            child: const Text(
              'DISCARD',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.isPaused) {
      return _LabeledControl(
        caption: 'Finish',
        captionColor: AppColors.primary,
        child: Semantics(
          button: true,
          label: 'Finish run',
          hint: 'Double tap to save, resume, or discard this run',
          child: BouncyPressable(
            onTap: widget.isBusy
                ? null
                : () => _showFinishConfirmationDialog(context),
            child: Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: AppColors.primary,
                boxShadow: [
                  BoxShadow(
                    color: AppColors.primary.withValues(alpha: 0.35),
                    blurRadius: 16,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: const Center(
                child: Icon(
                  Icons.stop_rounded,
                  color: AppColors.onPrimary,
                  size: 34,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return _LabeledControl(
      caption: _showHoldHint ? 'Hold to stop' : 'Hold',
      captionColor: _showHoldHint ? AppColors.dangerText : AppColors.textSecondary,
      child: Semantics(
        button: true,
        label: 'Hold to stop run',
        hint: 'Press and hold for 1.2 seconds to finish your run',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => _handleHoldDown(),
          onTapUp: (_) => _handleHoldEarlyRelease(),
          onTapCancel: _handleHoldEarlyRelease,
          child: AnimatedBuilder(
            animation: _controller,
            builder: (context, child) => Stack(
              alignment: Alignment.center,
              children: [
                SizedBox(
                  width: 80,
                  height: 80,
                  child: CircularProgressIndicator(
                    value: _controller.value,
                    strokeWidth: 4.5,
                    backgroundColor:
                        AppColors.dangerText.withValues(alpha: 0.25),
                    valueColor: const AlwaysStoppedAnimation<Color>(
                      AppColors.dangerText,
                    ),
                  ),
                ),
                Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: AppColors.surfaceElevated,
                    border: Border.all(
                      color: AppColors.dangerText.withValues(
                        alpha: _controller.value > 0 ? 0.95 : 0.55,
                      ),
                      width: 1.5,
                    ),
                  ),
                  child: const Icon(
                    Icons.stop_rounded,
                    color: AppColors.dangerText,
                    size: 28,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _MiniStat extends StatelessWidget {
  final String label;
  final String value;
  final bool showSwapIcon;

  const _MiniStat({
    required this.label,
    required this.value,
    this.showSwapIcon = false,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                label,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textSecondary,
                  letterSpacing: 0.6,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (showSwapIcon) ...[
              const SizedBox(width: 2),
              const Icon(
                Icons.swap_vert_rounded,
                size: 13,
                color: AppColors.primary,
              ),
            ],
          ],
        ),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            value,
            style: const TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w900,
              color: AppColors.textPrimary,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}

// ── Banners ────────────────────────────────────────────────────────────────────

class _PauseStatusBanner extends StatelessWidget {
  final bool isAutoPaused;
  const _PauseStatusBanner({required this.isAutoPaused});

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.xs,
        ),
        color: AppColors.warning.withValues(alpha: 0.18),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(
              Icons.pause_circle_filled_rounded,
              color: AppColors.warning,
              size: 16,
            ),
            const SizedBox(width: AppSpacing.xs),
            Flexible(
              child: Text(
                isAutoPaused
                    ? 'AUTO-PAUSED — Resume moving to continue'
                    : 'MANUAL PAUSE — Tap Resume or Finish',
                style: AppTypography.caption.copyWith(
                  color: AppColors.warning,
                  fontWeight: FontWeight.w800,
                  fontSize: 12,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AccuracyBanner extends StatelessWidget {
  final double accuracyMeters;
  const _AccuracyBanner({required this.accuracyMeters});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.xs,
      ),
      color: AppColors.warning.withValues(alpha: 0.15),
      child: Row(
        children: [
          const Icon(
            Icons.gps_not_fixed_rounded,
            color: AppColors.warning,
            size: 16,
          ),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: Text(
              'Weak signal (±${accuracyMeters.toStringAsFixed(0)}m) — tall buildings nearby',
              style: AppTypography.caption.copyWith(
                color: AppColors.warning,
                fontSize: 12,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  final String message;
  const _ErrorBanner({required this.message});

  @override
  Widget build(BuildContext context) {
    final isSettingsActionable = message.toLowerCase().contains('settings') ||
        message.toLowerCase().contains('disabled');

    return Semantics(
      liveRegion: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.xs,
        ),
        color: AppColors.dangerFill.withValues(alpha: 0.18),
        child: Row(
          children: [
            Expanded(
              child: Text(
                message,
                style: AppTypography.caption.copyWith(
                  color: AppColors.dangerText,
                  fontWeight: FontWeight.w600,
                  fontSize: 12,
                ),
              ),
            ),
            if (isSettingsActionable)
              Consumer(
                builder: (context, ref, _) => TextButton(
                  onPressed: () {
                    final gpsRepo = ref.read(gpsRepositoryProvider);
                    if (message.toLowerCase().contains('disabled')) {
                      gpsRepo.openLocationSettings();
                    } else {
                      gpsRepo.openAppSettings();
                    }
                  },
                  style: TextButton.styleFrom(
                    minimumSize: const Size(
                      AppSpacing.minTouchTarget,
                      AppSpacing.minTouchTarget,
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.sm,
                    ),
                  ),
                  child: const Text(
                    'SETTINGS',
                    style: TextStyle(
                      color: AppColors.dangerText,
                      fontWeight: FontWeight.w800,
                      fontSize: 12,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _InterruptedRunCard extends StatelessWidget {
  final Map<String, dynamic> runData;
  final bool isBusy;
  final VoidCallback onResume;
  final VoidCallback onSave;
  final VoidCallback onDiscard;

  const _InterruptedRunCard({
    required this.runData,
    required this.isBusy,
    required this.onResume,
    required this.onSave,
    required this.onDiscard,
  });

  void _confirmDiscardInterrupted(BuildContext context) {
    if (isBusy) return;
    showDialog<void>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: AppColors.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
          side: const BorderSide(color: AppColors.surfaceBorder),
        ),
        title: const Text(
          'Discard Interrupted Run?',
          style: TextStyle(
            color: AppColors.textPrimary,
            fontWeight: FontWeight.w900,
            fontSize: 18,
          ),
        ),
        content: const Text(
          'This will permanently delete the saved telemetry from your interrupted session.',
          style: TextStyle(
            color: AppColors.textSecondary,
            fontSize: 14,
          ),
        ),
        actions: [
          TextButton(
            style: TextButton.styleFrom(
              minimumSize: const Size(112, AppSpacing.minTouchTarget),
            ),
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: const Text(
              'KEEP',
              style: TextStyle(
                color: AppColors.textSecondary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.dangerFill,
              foregroundColor: Colors.white,
              minimumSize: const Size(112, AppSpacing.minTouchTarget),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
              ),
            ),
            onPressed: () {
              Navigator.of(dialogCtx).pop();
              onDiscard();
            },
            child: const Text(
              'DISCARD',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final distKm =
        ((runData['distance_meters'] as num?)?.toDouble() ?? 0.0) / 1000.0;
    final movingSec = ((runData['moving_ms'] as int?) ?? 0) ~/ 1000;

    return Container(
      padding: AppSpacing.paddingMd,
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated,
        borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
        border: Border.all(color: AppColors.warning.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.history_toggle_off_rounded,
                color: AppColors.warning,
                size: 20,
              ),
              const SizedBox(width: AppSpacing.xs),
              const Expanded(
                child: Text(
                  'Interrupted Run Detected',
                  style: TextStyle(
                    color: AppColors.warning,
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                  ),
                ),
              ),
              IconButton(
                icon: const Icon(
                  Icons.delete_outline_rounded,
                  color: AppColors.dangerText,
                  size: 22,
                ),
                tooltip: 'Discard Interrupted Run',
                onPressed: isBusy ? null : () => _confirmDiscardInterrupted(context),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xxs),
          Text(
            '${distKm.toStringAsFixed(2)} km · ${GeoMath.formatDuration(movingSec)} · Saved safely on this device',
            style: AppTypography.caption.copyWith(
              color: AppColors.textSecondary,
              fontSize: 12,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: [
              Expanded(
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: AppColors.onPrimary,
                    minimumSize: const Size.fromHeight(AppSpacing.minTouchTarget),
                    padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
                  ),
                  onPressed: isBusy ? null : onResume,
                  child: const Text(
                    'RESUME RUN',
                    style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: AppColors.primary),
                    minimumSize: const Size.fromHeight(AppSpacing.minTouchTarget),
                    padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
                  ),
                  onPressed: isBusy ? null : onSave,
                  child: const Text(
                    'FINISH & SAVE',
                    style: TextStyle(
                      color: AppColors.primary,
                      fontWeight: FontWeight.w800,
                      fontSize: 12,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _HudModeTab extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool isSelected;
  final VoidCallback onTap;

  const _HudModeTab({
    required this.label,
    required this.icon,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: isSelected,
      label: label,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppSpacing.radiusFull),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: AppSpacing.minTouchTarget,
            minWidth: AppSpacing.minTouchTarget,
          ),
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: AppSpacing.xs,
              ),
              decoration: BoxDecoration(
                color: isSelected ? AppColors.primary : Colors.transparent,
                borderRadius: BorderRadius.circular(AppSpacing.radiusFull),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    icon,
                    size: 14,
                    color: isSelected
                        ? AppColors.onPrimary
                        : AppColors.textSecondary,
                  ),
                  const SizedBox(width: AppSpacing.xxs),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w900,
                      color: isSelected
                          ? AppColors.onPrimary
                          : AppColors.textSecondary,
                      letterSpacing: 0.5,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
