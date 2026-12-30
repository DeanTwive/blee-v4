import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart';
import '../../../core/utils/crash_reporter.dart';
import 'local_run_db.dart';
import '../domain/run_summary_entity.dart';

abstract class IGpsRepository {
  Future<bool> checkPermission();
  Future<LocationPermission> checkPermissionStatus();
  Future<bool> isPreciseLocationEnabled();
  Future<bool> requestPermission();
  Future<bool> isLocationServiceEnabled();
  Future<bool> openLocationSettings();
  Future<bool> openAppSettings();
  Future<Position?> getLastKnownPosition();
  Future<Position?> getCurrentPosition();
  Stream<Position> getPositionStream({LocationSettings? settings});
  Future<void> saveBreadcrumb(BreadcrumbPoint point);
  Future<void> saveBreadcrumbBatch(List<BreadcrumbPoint> points);
  Future<void> checkpointBatch({
    required String runId,
    required List<BreadcrumbPoint> points,
    required String status,
    required double distanceMeters,
    required int movingMs,
    required int totalSteps,
    DateTime? startedAt,
    int? elapsedMs,
    String userId = 'guest',
    int? lastEpochId,
  });
  Future<void> logEvent(RunEvent event);
  Future<void> updateRunRecord({
    required String runId,
    required String status,
    required DateTime startedAt,
    DateTime? endedAt,
    int elapsedMs = 0,
    int movingMs = 0,
    double distanceMeters = 0.0,
    int totalSteps = 0,
    String userId = 'guest',
    int? lastEpochId,
  });
  Future<Map<String, dynamic>?> getRunRecord(String runId);
  Future<Map<String, dynamic>?> getUnfinishedRun({String? userId});
  Future<List<BreadcrumbPoint>> getBreadcrumbs(String runId);
  Future<List<RunEvent>> getEvents(String runId);
  Future<void> deleteBreadcrumbs(String runId);
  Future<void> dispose();
}

class GpsRepository implements IGpsRepository {
  final LocalRunDb _db;

  GpsRepository({LocalRunDb? db}) : _db = db ?? LocalRunDb();

  @override
  Future<bool> isLocationServiceEnabled() async {
    try {
      return await Geolocator.isLocationServiceEnabled();
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[GpsRepository] isLocationServiceEnabled error: $e');
      }
      AppCrashReporter.recordError(
        e,
        st,
        reason: 'is_location_service_enabled_error',
      );
      return false;
    }
  }

  @override
  Future<bool> openLocationSettings() async {
    if (kIsWeb) return false;
    try {
      return await Geolocator.openLocationSettings();
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[GpsRepository] openLocationSettings error: $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'open_location_settings_error');
      return false;
    }
  }

  @override
  Future<bool> openAppSettings() async {
    if (kIsWeb) return false;
    try {
      return await Geolocator.openAppSettings();
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[GpsRepository] openAppSettings error: $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'open_app_settings_error');
      return false;
    }
  }

  @override
  Future<LocationPermission> checkPermissionStatus() async {
    try {
      return await Geolocator.checkPermission();
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[GpsRepository] checkPermissionStatus error: $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'check_permission_status_error');
      return LocationPermission.denied;
    }
  }

  @override
  Future<bool> isPreciseLocationEnabled() async {
    if (kIsWeb) return true;
    try {
      final accuracy = await Geolocator.getLocationAccuracy();
      return accuracy == LocationAccuracyStatus.precise;
    } on UnsupportedError {
      // Legacy platforms without approximate-location toggle default to precise.
      return true;
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[GpsRepository] isPreciseLocationEnabled error: $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'is_precise_location_error');
      return false;
    }
  }

  @override
  Future<bool> checkPermission() async {
    final permission = await checkPermissionStatus();
    return permission == LocationPermission.always ||
        permission == LocationPermission.whileInUse;
  }

  @override
  Future<bool> requestPermission() async {
    // 1. On Android 13+ (API 33+), ensure notification permission is requested
    // so foreground notifications display reliably and do not crash the FGS
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        final notifStatus = await Permission.notification.status;
        if (!notifStatus.isGranted) {
          await Permission.notification.request();
        }
      } catch (e, st) {
        if (kDebugMode) {
          debugPrint('[GpsRepository] Notification permission request error: $e');
        }
        AppCrashReporter.recordError(e, st, reason: 'notification_permission_error');
      }
    }

    // 2. Request Location permission
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    return permission == LocationPermission.always ||
        permission == LocationPermission.whileInUse;
  }

  @override
  Future<Position?> getLastKnownPosition() async {
    if (kIsWeb) return null;
    try {
      return await Geolocator.getLastKnownPosition();
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[GpsRepository] getLastKnownPosition failed: $e');
      }
      AppCrashReporter.recordError(e, st, reason: 'get_last_known_position_error');
      return null;
    }
  }

  @override
  Future<Position?> getCurrentPosition() async {
    try {
      return await Geolocator.getCurrentPosition(
        locationSettings: kIsWeb
            ? const LocationSettings(accuracy: LocationAccuracy.high)
            : const LocationSettings(accuracy: LocationAccuracy.bestForNavigation),
      ).timeout(const Duration(seconds: 4));
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('[GpsRepository] getCurrentPosition failed: $e');
      }
      if (e is! TimeoutException) {
        AppCrashReporter.recordError(e, st, reason: 'get_current_position_error');
      }
      return null;
    }
  }

  @override
  Stream<Position> getPositionStream({LocationSettings? settings}) {
    final LocationSettings resolvedSettings;
    if (settings != null) {
      resolvedSettings = settings;
    } else if (kIsWeb) {
      resolvedSettings = const LocationSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 0,
      );
    } else if (defaultTargetPlatform == TargetPlatform.android) {
      resolvedSettings = AndroidSettings(
        accuracy: LocationAccuracy.bestForNavigation,
        distanceFilter: 2,
        intervalDuration: const Duration(seconds: 1),
        foregroundNotificationConfig: const ForegroundNotificationConfig(
          notificationTitle: 'Blee Running Tracker',
          notificationText: 'Tracking your run in the background',
          enableWakeLock: false,
          setOngoing: true,
        ),
      );
    } else if (defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.macOS) {
      resolvedSettings = AppleSettings(
        accuracy: LocationAccuracy.bestForNavigation,
        distanceFilter: 3,
        activityType: ActivityType.fitness,
        pauseLocationUpdatesAutomatically: false,
        allowBackgroundLocationUpdates: true,
        showBackgroundLocationIndicator: true,
      );
    } else {
      resolvedSettings = const LocationSettings(
        accuracy: LocationAccuracy.bestForNavigation,
        distanceFilter: 0,
      );
    }

    return Geolocator.getPositionStream(locationSettings: resolvedSettings);
  }

  @override
  Future<void> saveBreadcrumb(BreadcrumbPoint point) {
    return _db.insertPoint(point);
  }

  @override
  Future<void> saveBreadcrumbBatch(List<BreadcrumbPoint> points) {
    return _db.insertTelemetryBatch(points);
  }

  @override
  Future<void> checkpointBatch({
    required String runId,
    required List<BreadcrumbPoint> points,
    required String status,
    required double distanceMeters,
    required int movingMs,
    required int totalSteps,
    DateTime? startedAt,
    int? elapsedMs,
    String userId = 'guest',
    int? lastEpochId,
  }) {
    return _db.checkpointBatch(
      runId: runId,
      points: points,
      status: status,
      distanceMeters: distanceMeters,
      movingMs: movingMs,
      totalSteps: totalSteps,
      startedAt: startedAt,
      elapsedMs: elapsedMs,
      userId: userId,
      lastEpochId: lastEpochId,
    );
  }

  @override
  Future<void> logEvent(RunEvent event) {
    return _db.logEvent(event);
  }

  @override
  Future<void> updateRunRecord({
    required String runId,
    required String status,
    required DateTime startedAt,
    DateTime? endedAt,
    int elapsedMs = 0,
    int movingMs = 0,
    double distanceMeters = 0.0,
    int totalSteps = 0,
    String userId = 'guest',
    int? lastEpochId,
  }) {
    return _db.updateRunRecord(
      runId: runId,
      status: status,
      startedAt: startedAt,
      endedAt: endedAt,
      elapsedMs: elapsedMs,
      movingMs: movingMs,
      distanceMeters: distanceMeters,
      totalSteps: totalSteps,
      userId: userId,
      lastEpochId: lastEpochId,
    );
  }

  @override
  Future<Map<String, dynamic>?> getRunRecord(String runId) {
    return _db.getRunRecord(runId);
  }

  @override
  Future<Map<String, dynamic>?> getUnfinishedRun({String? userId}) {
    return _db.getUnfinishedRun(userId: userId);
  }

  @override
  Future<List<BreadcrumbPoint>> getBreadcrumbs(String runId) {
    return _db.getPointsForRun(runId);
  }

  @override
  Future<List<RunEvent>> getEvents(String runId) {
    return _db.getEventsForRun(runId);
  }

  @override
  Future<void> deleteBreadcrumbs(String runId) {
    return _db.deleteRun(runId);
  }

  @override
  Future<void> dispose() {
    return _db.close();
  }
}

final gpsRepositoryProvider = Provider<IGpsRepository>((ref) {
  final repo = GpsRepository();
  ref.onDispose(() {
    unawaited(repo.dispose());
  });
  return repo;
});
