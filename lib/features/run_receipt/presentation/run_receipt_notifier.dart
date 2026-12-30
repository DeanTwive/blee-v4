import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:screenshot/screenshot.dart';
import 'package:share_plus/share_plus.dart';
import '../../../core/analytics/analytics_service.dart';
import '../../../core/utils/crash_reporter.dart';
import '../../auth/presentation/auth_providers.dart';
import '../../tracking/domain/run_summary_entity.dart';
import '../data/cloudflare_r2_repository.dart';

// ── State ──────────────────────────────────────────────────────────────────────

@immutable
class RunReceiptState {
  final bool isSharing;
  final String? errorMessage;
  final int? lastExportDurationMs;

  const RunReceiptState({
    this.isSharing = false,
    this.errorMessage,
    this.lastExportDurationMs,
  });

  RunReceiptState copyWith({
    bool? isSharing,
    String? errorMessage,
    bool clearError = false,
    int? lastExportDurationMs,
  }) {
    return RunReceiptState(
      isSharing: isSharing ?? this.isSharing,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      lastExportDurationMs: lastExportDurationMs ?? this.lastExportDurationMs,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is RunReceiptState &&
        other.isSharing == isSharing &&
        other.errorMessage == errorMessage &&
        other.lastExportDurationMs == lastExportDurationMs;
  }

  @override
  int get hashCode =>
      Object.hash(isSharing, errorMessage, lastExportDurationMs);
}

// ── Notifier ───────────────────────────────────────────────────────────────────

class RunReceiptNotifier extends Notifier<RunReceiptState> {
  final _screenshotController = ScreenshotController();
  ScreenshotController get screenshotController => _screenshotController;

  ICloudflareR2Repository get _r2Repo => ref.read(cloudflareR2RepositoryProvider);
  IAnalyticsService get _analytics => ref.read(analyticsServiceProvider);

  @override
  RunReceiptState build() => const RunReceiptState();

  /// Captures the receipt widget as PNG at 2.5x density and shares it via native share sheet.
  /// Local shares stay private on-device (no silent background cloud upload).
  Future<void> shareReceipt(
    RunSummaryEntity summary, {
    ScreenshotController? controller,
  }) async {
    if (state.isSharing) return;

    state = state.copyWith(isSharing: true, clearError: true);
    unawaited(
      _analytics.logEvent(
        'receipt_share_tapped',
        parameters: {
          'run_id': summary.runId,
          'distance_km': double.parse(summary.distanceKm.toStringAsFixed(2)),
        },
      ),
    );

    final stopwatch = Stopwatch()..start();
    final activeController = controller ?? _screenshotController;

    try {
      final Uint8List? imageBytes =
          await activeController.capture(pixelRatio: 2.5);
      stopwatch.stop();
      if (!ref.mounted) return;

      final elapsedMs = stopwatch.elapsedMilliseconds;
      if (kDebugMode && elapsedMs > 400) {
        debugPrint('[RunReceipt] Export took ${elapsedMs}ms (> 400ms target)');
      }

      if (imageBytes == null) {
        throw Exception('Screenshot capture returned null');
      }

      state = state.copyWith(lastExportDurationMs: elapsedMs);

      final shortId =
          summary.runId.length >= 8 ? summary.runId.substring(0, 8) : summary.runId;
      final xFile = XFile.fromData(
        imageBytes,
        name: 'blee_run_$shortId.png',
        mimeType: 'image/png',
      );

      final profile = ref.read(currentProfileProvider).value;
      final name = profile?.displayName ?? 'a Blee Runner';
      final rawUsername = profile?.username.trim() ?? '';
      final shareUrl = rawUsername.isNotEmpty
          ? 'https://blee.run/r/$shortId?ref=${Uri.encodeQueryComponent(rawUsername)}'
          : 'https://blee.run/r/$shortId';

      final distanceKm = summary.distanceKm.toStringAsFixed(2);
      final locationText = summary.displayLocation != 'Location Unavailable'
          ? ' in ${summary.displayLocation}'
          : '';
      final effortText =
          summary.rpe != null ? ' (Effort: ${summary.rpe}/10)' : '';

      final result = await SharePlus.instance.share(
        ShareParams(
          files: [xFile],
          text: '🐝 $name just ran ${distanceKm}km$locationText$effortText — powered by Blee. '
              'Identity > Telemetry. $shareUrl',
        ),
      );

      if (!ref.mounted) return;

      if (result.status == ShareResultStatus.success) {
        unawaited(
          _analytics.logEvent(
            'receipt_share_completed',
            parameters: {
              'run_id': summary.runId,
              'share_url': shareUrl,
              'export_ms': elapsedMs,
            },
          ),
        );
      }

      state = state.copyWith(isSharing: false);
    } catch (e, st) {
      AppCrashReporter.recordError(e, st, reason: 'shareReceipt');
      if (!ref.mounted) return;
      state = state.copyWith(
        isSharing: false,
        errorMessage: 'Failed to share. Please try again.',
      );
    }
  }

  /// Explicit opt-in upload of a rendered receipt image to cloud storage.
  /// Strictly gated on an authenticated, non-anonymous user account.
  Future<String?> uploadReceiptToCloud(
    RunSummaryEntity summary, {
    Uint8List? imageBytes,
    ScreenshotController? controller,
  }) async {
    final user = ref.read(authStateProvider).value;
    if (user == null || user.isAnonymous) {
      if (kDebugMode) {
        debugPrint(
          '[RunReceiptNotifier] Skipping cloud receipt upload for unauthenticated/anonymous user.',
        );
      }
      return null;
    }

    try {
      final bytes = imageBytes ??
          await (controller ?? _screenshotController).capture(pixelRatio: 2.5);
      if (bytes == null || bytes.isEmpty || !ref.mounted) return null;

      return await _r2Repo.uploadReceiptImage(
        userId: user.id,
        runId: summary.runId,
        imageBytes: bytes,
        isAnonymous: user.isAnonymous,
      );
    } catch (e, st) {
      AppCrashReporter.recordError(e, st, reason: 'uploadReceiptToCloud');
      return null;
    }
  }
}

final runReceiptNotifierProvider =
    NotifierProvider<RunReceiptNotifier, RunReceiptState>(
  RunReceiptNotifier.new,
);
