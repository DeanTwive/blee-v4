import 'dart:convert';
import 'package:flutter/foundation.dart';
import '../../../core/utils/geo_math.dart';

DateTime _parseTimestamp(dynamic raw, {DateTime? fallback}) {
  if (raw is DateTime) return raw;
  if (raw is num && raw.isFinite) {
    return DateTime.fromMillisecondsSinceEpoch(raw.toInt());
  }
  if (raw is String && raw.isNotEmpty) {
    final parsed = DateTime.tryParse(raw);
    if (parsed != null) return parsed;
    final numeric = int.tryParse(raw);
    if (numeric != null) return DateTime.fromMillisecondsSinceEpoch(numeric);
  }
  return fallback ?? DateTime.now();
}

bool _parseBoolFlag(dynamic raw, {dynamic alt}) {
  final value = raw ?? alt;
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    final lower = value.toLowerCase();
    return lower == 'true' || lower == '1';
  }
  return false;
}

/// Immutable domain entity for a recorded raw telemetry breadcrumb point.
@immutable
class BreadcrumbPoint {
  final String runId;
  final int epochId;
  final double latitude;
  final double longitude;
  final double? altitude;
  final double accuracy;
  final double? speedMetersPerSec;
  final double? dopplerSpeed;
  final int? hardwareSteps;
  final int? monotonicMs;
  final DateTime timestamp;
  final bool isRejected;
  final String? rejectionReason;

  const BreadcrumbPoint({
    required this.runId,
    this.epochId = 0,
    required this.latitude,
    required this.longitude,
    this.altitude,
    required this.accuracy,
    this.speedMetersPerSec,
    this.dopplerSpeed,
    this.hardwareSteps,
    this.monotonicMs,
    required this.timestamp,
    this.isRejected = false,
    this.rejectionReason,
  });

  Map<String, dynamic> toMap() {
    return {
      'run_id': runId,
      'epoch_id': epochId,
      'latitude': latitude,
      'longitude': longitude,
      'altitude': altitude,
      'accuracy': accuracy,
      'doppler_speed': dopplerSpeed ?? speedMetersPerSec,
      'hardware_steps': hardwareSteps,
      'monotonic_ms': monotonicMs ?? 0,
      'timestamp': timestamp.millisecondsSinceEpoch,
      'is_rejected': isRejected ? 1 : 0,
      'rejection_reason': rejectionReason,
    };
  }

  factory BreadcrumbPoint.fromMap(Map<String, dynamic> map) {
    final rawLat = (map['latitude'] as num?)?.toDouble();
    final rawLng = (map['longitude'] as num?)?.toDouble();
    final safeLat = (rawLat != null && rawLat.isFinite) ? rawLat : 0.0;
    final safeLng = (rawLng != null && rawLng.isFinite) ? rawLng : 0.0;

    final rawAlt = (map['altitude'] as num?)?.toDouble();
    final safeAlt = (rawAlt != null && rawAlt.isFinite) ? rawAlt : null;

    final rawAcc = (map['accuracy'] as num?)?.toDouble();
    final safeAcc = (rawAcc != null && rawAcc.isFinite) ? rawAcc : 5.0;

    final rawSpeed = (map['speed_meters_per_sec'] as num?)?.toDouble() ??
        (map['doppler_speed'] as num?)?.toDouble();
    final safeSpeed = (rawSpeed != null && rawSpeed.isFinite) ? rawSpeed : null;

    final rawDoppler = (map['doppler_speed'] as num?)?.toDouble() ??
        (map['speed_meters_per_sec'] as num?)?.toDouble();
    final safeDoppler =
        (rawDoppler != null && rawDoppler.isFinite) ? rawDoppler : null;

    return BreadcrumbPoint(
      runId: (map['run_id'] as String?) ?? (map['runId'] as String?) ?? '',
      epochId: (map['epoch_id'] as num?)?.toInt() ??
          (map['epochId'] as num?)?.toInt() ??
          0,
      latitude: safeLat,
      longitude: safeLng,
      altitude: safeAlt,
      accuracy: safeAcc,
      speedMetersPerSec: safeSpeed,
      dopplerSpeed: safeDoppler,
      hardwareSteps: (map['hardware_steps'] as num?)?.toInt() ??
          (map['hardwareSteps'] as num?)?.toInt(),
      monotonicMs: (map['monotonic_ms'] as num?)?.toInt() ??
          (map['monotonicMs'] as num?)?.toInt(),
      timestamp: _parseTimestamp(map['timestamp']),
      isRejected: _parseBoolFlag(map['is_rejected'], alt: map['isRejected']),
      rejectionReason: (map['rejection_reason'] as String?) ??
          (map['rejectionReason'] as String?),
    );
  }

  /// Defensive parser that returns `null` if coordinates are missing or non-finite.
  static BreadcrumbPoint? tryFromMap(dynamic raw) {
    if (raw is! Map) return null;
    try {
      final map = Map<String, dynamic>.from(raw);
      final lat = (map['latitude'] as num?)?.toDouble();
      final lng = (map['longitude'] as num?)?.toDouble();
      if (lat == null || lng == null || !lat.isFinite || !lng.isFinite) {
        return null;
      }
      return BreadcrumbPoint.fromMap(map);
    } catch (_) {
      return null;
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is BreadcrumbPoint &&
        other.runId == runId &&
        other.epochId == epochId &&
        other.latitude == latitude &&
        other.longitude == longitude &&
        other.altitude == altitude &&
        other.accuracy == accuracy &&
        other.speedMetersPerSec == speedMetersPerSec &&
        other.dopplerSpeed == dopplerSpeed &&
        other.hardwareSteps == hardwareSteps &&
        other.monotonicMs == monotonicMs &&
        other.timestamp == timestamp &&
        other.isRejected == isRejected &&
        other.rejectionReason == rejectionReason;
  }

  @override
  int get hashCode => Object.hash(
        runId,
        epochId,
        latitude,
        longitude,
        altitude,
        accuracy,
        speedMetersPerSec,
        dopplerSpeed,
        hardwareSteps,
        monotonicMs,
        timestamp,
        isRejected,
        rejectionReason,
      );
}

/// Immutable record of a state transition or telemetry event.
@immutable
class RunEvent {
  final String runId;
  final int epochId;
  final String eventType; // 'manual_pause', 'manual_resume', 'auto_pause', 'auto_resume', 'split', 'paused_gap'
  final int monotonicMs;
  final DateTime timestamp;
  final String? extraJson;

  const RunEvent({
    required this.runId,
    required this.epochId,
    required this.eventType,
    required this.monotonicMs,
    required this.timestamp,
    this.extraJson,
  });

  Map<String, dynamic> toMap() {
    return {
      'run_id': runId,
      'epoch_id': epochId,
      'event_type': eventType,
      'monotonic_ms': monotonicMs,
      'timestamp': timestamp.millisecondsSinceEpoch,
      'extra_json': extraJson,
    };
  }

  factory RunEvent.fromMap(Map<String, dynamic> map) {
    return RunEvent(
      runId: (map['run_id'] as String?) ?? (map['runId'] as String?) ?? '',
      epochId: (map['epoch_id'] as num?)?.toInt() ??
          (map['epochId'] as num?)?.toInt() ??
          0,
      eventType:
          (map['event_type'] as String?) ?? (map['eventType'] as String?) ?? '',
      monotonicMs: (map['monotonic_ms'] as num?)?.toInt() ??
          (map['monotonicMs'] as num?)?.toInt() ??
          0,
      timestamp: _parseTimestamp(map['timestamp']),
      extraJson: (map['extra_json'] as String?) ?? (map['extraJson'] as String?),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is RunEvent &&
        other.runId == runId &&
        other.epochId == epochId &&
        other.eventType == eventType &&
        other.monotonicMs == monotonicMs &&
        other.timestamp == timestamp &&
        other.extraJson == extraJson;
  }

  @override
  int get hashCode => Object.hash(
        runId,
        epochId,
        eventType,
        monotonicMs,
        timestamp,
        extraJson,
      );
}

/// 1 km / 1 mile auto-split checkpoint record.
@immutable
class RunSplit {
  final int kilometer;
  final int splitDurationSeconds;
  final double averagePaceSecondsPerKm;
  final double? gapSecondsPerKm;
  final double elevationChangeMeters;
  final double? averageCadenceSpm;

  const RunSplit({
    required this.kilometer,
    required this.splitDurationSeconds,
    required this.averagePaceSecondsPerKm,
    this.gapSecondsPerKm,
    required this.elevationChangeMeters,
    this.averageCadenceSpm,
  });

  int get splitIndex => kilometer;
  double get paceSecondsPerKm => averagePaceSecondsPerKm;
  double get elevationDeltaMeters => elevationChangeMeters;

  Map<String, dynamic> toMap() {
    return {
      'kilometer': kilometer,
      'split_duration_seconds': splitDurationSeconds,
      'avg_pace_seconds_per_km': averagePaceSecondsPerKm,
      'gap_seconds_per_km': gapSecondsPerKm,
      'elevation_change_meters': elevationChangeMeters,
      'avg_cadence_spm': averageCadenceSpm,
    };
  }

  factory RunSplit.fromMap(Map<String, dynamic> map) {
    return RunSplit(
      kilometer: (map['kilometer'] as num?)?.toInt() ?? 0,
      splitDurationSeconds:
          (map['split_duration_seconds'] as num?)?.toInt() ??
              (map['splitDurationSeconds'] as num?)?.toInt() ??
              0,
      averagePaceSecondsPerKm:
          (map['avg_pace_seconds_per_km'] as num?)?.toDouble() ??
              (map['averagePaceSecondsPerKm'] as num?)?.toDouble() ??
              0.0,
      gapSecondsPerKm: (map['gap_seconds_per_km'] as num?)?.toDouble() ??
          (map['gapSecondsPerKm'] as num?)?.toDouble(),
      elevationChangeMeters:
          (map['elevation_change_meters'] as num?)?.toDouble() ??
              (map['elevationChangeMeters'] as num?)?.toDouble() ??
              0.0,
      averageCadenceSpm: (map['avg_cadence_spm'] as num?)?.toDouble() ??
          (map['averageCadenceSpm'] as num?)?.toDouble(),
    );
  }

  /// Defensive parser that returns `null` if [raw] is not a valid split map.
  static RunSplit? tryFromMap(dynamic raw) {
    if (raw is! Map) return null;
    try {
      return RunSplit.fromMap(Map<String, dynamic>.from(raw));
    } catch (_) {
      return null;
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is RunSplit &&
        other.kilometer == kilometer &&
        other.splitDurationSeconds == splitDurationSeconds &&
        other.averagePaceSecondsPerKm == averagePaceSecondsPerKm &&
        other.gapSecondsPerKm == gapSecondsPerKm &&
        other.elevationChangeMeters == elevationChangeMeters &&
        other.averageCadenceSpm == averageCadenceSpm;
  }

  @override
  int get hashCode => Object.hash(
        kilometer,
        splitDurationSeconds,
        averagePaceSecondsPerKm,
        gapSecondsPerKm,
        elevationChangeMeters,
        averageCadenceSpm,
      );
}

/// Immutable domain entity for a completed run summary.
@immutable
class RunSummaryEntity {
  final String runId;
  final DateTime startedAt;
  final DateTime endedAt;
  final double distanceMeters;
  final int durationSeconds;
  final int movingSeconds;
  final double avgPaceSecondsPerKm;
  final double? peakKmPaceSecondsPerKm;
  final int? peakKmIndex;
  final double elevationGainMeters;
  final double elevationLossMeters;
  final int totalSteps;
  final double avgCadenceSpm;
  final double avgStepLengthMeters;
  final double estimatedCalories;
  final List<RunSplit> splits;
  final int? rpe;
  final String? bodyFeel; // 'good' | 'sore' | 'pain'
  final List<BreadcrumbPoint> breadcrumbs;
  final String? title;
  final String? imagePath;
  final Uint8List? imageBytes;

  const RunSummaryEntity({
    required this.runId,
    required this.startedAt,
    required this.endedAt,
    required this.distanceMeters,
    required this.durationSeconds,
    this.movingSeconds = 0,
    required this.avgPaceSecondsPerKm,
    this.peakKmPaceSecondsPerKm,
    this.peakKmIndex,
    this.elevationGainMeters = 0.0,
    this.elevationLossMeters = 0.0,
    this.totalSteps = 0,
    this.avgCadenceSpm = 0.0,
    this.avgStepLengthMeters = 0.0,
    this.estimatedCalories = 0.0,
    this.splits = const [],
    this.rpe,
    this.bodyFeel,
    required this.breadcrumbs,
    this.title,
    this.imagePath,
    this.imageBytes,
  });

  double get distanceKm => distanceMeters / 1000.0;

  String get defaultTitle {
    final hour = startedAt.toLocal().hour;
    if (hour >= 5 && hour < 11) return 'Morning Run';
    if (hour >= 11 && hour < 14) return 'Lunch Run';
    if (hour >= 14 && hour < 18) return 'Afternoon Run';
    if (hour >= 18 && hour < 22) return 'Evening Run';
    return 'Night Run';
  }

  String get displayTitle =>
      (title != null && title!.trim().isNotEmpty) ? title!.trim() : defaultTitle;
  bool get hasImage =>
      (imageBytes != null && imageBytes!.isNotEmpty) ||
      (imagePath != null && imagePath!.isNotEmpty);

  /// Returns the runner's actual recorded GPS breadcrumb points for drawing the route polyline.
  /// Never synthesizes fake dummy loops or mock coordinates.
  List<BreadcrumbPoint> get effectiveBreadcrumbs {
    return breadcrumbs.where((p) => !p.isRejected).toList();
  }

  /// Human-readable location description dynamically resolved from the runner's real GPS coordinates.
  /// Finds the first non-rejected valid breadcrumb in a single pass with zero intermediate allocation.
  String get displayLocation {
    for (final p in breadcrumbs) {
      if (!p.isRejected && p.latitude.isFinite && p.longitude.isFinite) {
        return GeoMath.resolveApproximateLocation(p.latitude, p.longitude);
      }
    }
    return 'Location Unavailable';
  }

  RunSummaryEntity copyWith({
    int? rpe,
    String? bodyFeel,
    bool clearBodyFeel = false,
    String? title,
    String? imagePath,
    Uint8List? imageBytes,
    List<BreadcrumbPoint>? breadcrumbs,
    bool clearImage = false,
  }) {
    return RunSummaryEntity(
      runId: runId,
      startedAt: startedAt,
      endedAt: endedAt,
      distanceMeters: distanceMeters,
      durationSeconds: durationSeconds,
      movingSeconds: movingSeconds,
      avgPaceSecondsPerKm: avgPaceSecondsPerKm,
      peakKmPaceSecondsPerKm: peakKmPaceSecondsPerKm,
      peakKmIndex: peakKmIndex,
      elevationGainMeters: elevationGainMeters,
      elevationLossMeters: elevationLossMeters,
      totalSteps: totalSteps,
      avgCadenceSpm: avgCadenceSpm,
      avgStepLengthMeters: avgStepLengthMeters,
      estimatedCalories: estimatedCalories,
      splits: splits,
      rpe: rpe ?? this.rpe,
      bodyFeel: clearBodyFeel ? null : (bodyFeel ?? this.bodyFeel),
      breadcrumbs: breadcrumbs ?? this.breadcrumbs,
      title: title ?? this.title,
      imagePath: clearImage ? null : (imagePath ?? this.imagePath),
      imageBytes: clearImage ? null : (imageBytes ?? this.imageBytes),
    );
  }

  Map<String, dynamic> toMap({bool includeImageBytes = true}) {
    return {
      'runId': runId,
      'startedAt': startedAt.millisecondsSinceEpoch,
      'endedAt': endedAt.millisecondsSinceEpoch,
      'distanceMeters': distanceMeters,
      'durationSeconds': durationSeconds,
      'movingSeconds': movingSeconds,
      'avgPaceSecondsPerKm': avgPaceSecondsPerKm,
      'peakKmPaceSecondsPerKm': peakKmPaceSecondsPerKm,
      'peakKmIndex': peakKmIndex,
      'elevationGainMeters': elevationGainMeters,
      'elevationLossMeters': elevationLossMeters,
      'totalSteps': totalSteps,
      'avgCadenceSpm': avgCadenceSpm,
      'avgStepLengthMeters': avgStepLengthMeters,
      'estimatedCalories': estimatedCalories,
      'splits': splits.map((s) => s.toMap()).toList(),
      'rpe': rpe,
      'bodyFeel': bodyFeel,
      'breadcrumbs': breadcrumbs.map((b) => b.toMap()).toList(),
      'title': title,
      'imagePath': imagePath,
      if (includeImageBytes && imageBytes != null && imageBytes!.isNotEmpty)
        'imageBase64': base64Encode(imageBytes!),
    };
  }

  factory RunSummaryEntity.fromMap(Map<String, dynamic> map) {
    Uint8List? decodedBytes;
    if (map['imageBase64'] is String && (map['imageBase64'] as String).isNotEmpty) {
      try {
        decodedBytes = base64Decode(map['imageBase64'] as String);
      } catch (e) {
        if (kDebugMode) {
          debugPrint('[RunSummaryEntity] Failed to decode imageBase64: $e');
        }
      }
    }

    final parsedSplits = <RunSplit>[];
    final rawSplits = map['splits'];
    if (rawSplits is List) {
      for (final item in rawSplits) {
        final split = RunSplit.tryFromMap(item);
        if (split != null) parsedSplits.add(split);
      }
    }

    final parsedBreadcrumbs = <BreadcrumbPoint>[];
    final rawBreadcrumbs = map['breadcrumbs'];
    if (rawBreadcrumbs is List) {
      for (final item in rawBreadcrumbs) {
        final point = BreadcrumbPoint.tryFromMap(item);
        if (point != null) parsedBreadcrumbs.add(point);
      }
    }

    final elapsedMsFallback = (map['elapsed_ms'] as num?)?.toInt();
    final movingMsFallback = (map['moving_ms'] as num?)?.toInt();

    return RunSummaryEntity(
      runId: (map['runId'] as String?) ?? (map['run_id'] as String?) ?? '',
      startedAt: _parseTimestamp(map['startedAt'] ?? map['started_at']),
      endedAt: _parseTimestamp(map['endedAt'] ?? map['ended_at']),
      distanceMeters: (map['distanceMeters'] as num?)?.toDouble() ??
          (map['distance_meters'] as num?)?.toDouble() ??
          0.0,
      durationSeconds: (map['durationSeconds'] as num?)?.toInt() ??
          (map['duration_seconds'] as num?)?.toInt() ??
          (elapsedMsFallback != null ? elapsedMsFallback ~/ 1000 : 0),
      movingSeconds: (map['movingSeconds'] as num?)?.toInt() ??
          (map['moving_seconds'] as num?)?.toInt() ??
          (movingMsFallback != null ? movingMsFallback ~/ 1000 : 0),
      avgPaceSecondsPerKm: (map['avgPaceSecondsPerKm'] as num?)?.toDouble() ??
          (map['avg_pace_seconds_per_km'] as num?)?.toDouble() ??
          0.0,
      peakKmPaceSecondsPerKm:
          (map['peakKmPaceSecondsPerKm'] as num?)?.toDouble(),
      peakKmIndex: (map['peakKmIndex'] as num?)?.toInt(),
      elevationGainMeters:
          (map['elevationGainMeters'] as num?)?.toDouble() ?? 0.0,
      elevationLossMeters:
          (map['elevationLossMeters'] as num?)?.toDouble() ?? 0.0,
      totalSteps: (map['totalSteps'] as num?)?.toInt() ??
          (map['total_steps'] as num?)?.toInt() ??
          0,
      avgCadenceSpm: (map['avgCadenceSpm'] as num?)?.toDouble() ??
          (map['avg_cadence_spm'] as num?)?.toDouble() ??
          0.0,
      avgStepLengthMeters:
          (map['avgStepLengthMeters'] as num?)?.toDouble() ?? 0.0,
      estimatedCalories:
          (map['estimatedCalories'] as num?)?.toDouble() ?? 0.0,
      splits: parsedSplits,
      rpe: (map['rpe'] as num?)?.toInt(),
      bodyFeel: (map['bodyFeel'] as String?) ?? (map['body_feel'] as String?),
      breadcrumbs: parsedBreadcrumbs,
      title: map['title'] as String?,
      imagePath: map['imagePath'] as String?,
      imageBytes: decodedBytes,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is RunSummaryEntity &&
        other.runId == runId &&
        other.startedAt == startedAt &&
        other.endedAt == endedAt &&
        other.distanceMeters == distanceMeters &&
        other.durationSeconds == durationSeconds &&
        other.movingSeconds == movingSeconds &&
        other.avgPaceSecondsPerKm == avgPaceSecondsPerKm &&
        other.peakKmPaceSecondsPerKm == peakKmPaceSecondsPerKm &&
        other.peakKmIndex == peakKmIndex &&
        other.elevationGainMeters == elevationGainMeters &&
        other.elevationLossMeters == elevationLossMeters &&
        other.totalSteps == totalSteps &&
        other.avgCadenceSpm == avgCadenceSpm &&
        other.avgStepLengthMeters == avgStepLengthMeters &&
        other.estimatedCalories == estimatedCalories &&
        listEquals(other.splits, splits) &&
        other.rpe == rpe &&
        other.bodyFeel == bodyFeel &&
        listEquals(other.breadcrumbs, breadcrumbs) &&
        other.title == title &&
        other.imagePath == imagePath &&
        listEquals(other.imageBytes, imageBytes);
  }

  @override
  int get hashCode => Object.hashAll([
        runId,
        startedAt,
        endedAt,
        distanceMeters,
        durationSeconds,
        movingSeconds,
        avgPaceSecondsPerKm,
        peakKmPaceSecondsPerKm,
        peakKmIndex,
        elevationGainMeters,
        elevationLossMeters,
        totalSteps,
        avgCadenceSpm,
        avgStepLengthMeters,
        estimatedCalories,
        Object.hashAll(splits),
        rpe,
        bodyFeel,
        Object.hashAll(breadcrumbs),
        title,
        imagePath,
        imageBytes != null ? Object.hashAll(imageBytes!) : null,
      ]);
}

/// Live in-run tracking state.
enum TrackingStatus { idle, acquiring, running, paused, stopped }

@immutable
class TrackingState {
  final TrackingStatus status;
  final String? runId;
  final int epochId;

  // Distances & Durations
  final double distanceMeters;
  final int elapsedSeconds;
  final int movingSeconds;

  // Pacing & Splits
  final double currentPaceSecondsPerKm;
  final double currentSplitPaceSecondsPerKm;
  final double averagePaceSecondsPerKm;
  final double currentGapSecondsPerKm;
  final List<RunSplit> splits;

  // Kinematics & Health
  final int totalSteps;
  final double currentCadenceSpm;
  final double averageCadenceSpm;
  final double estimatedStepLengthMeters;
  final double estimatedCalories;
  final bool isStepBuffered;

  // Topography
  final double? currentAltitude;
  final double elevationGainMeters;
  final double elevationLossMeters;

  // Quality & Controls
  final double? currentAccuracyMeters;
  final String gpsConfidence; // 'High', 'Medium', 'Poor'
  final bool isAutoPaused;
  final List<BreadcrumbPoint> breadcrumbs;
  final String? errorMessage;
  final Map<String, dynamic>? unfinishedRun;
  final bool isCheckingRecovery;
  final double? lastKnownLatitude;
  final double? lastKnownLongitude;

  const TrackingState({
    this.status = TrackingStatus.idle,
    this.runId,
    this.epochId = 0,
    this.distanceMeters = 0,
    this.elapsedSeconds = 0,
    this.movingSeconds = 0,
    this.currentPaceSecondsPerKm = 0,
    this.currentSplitPaceSecondsPerKm = 0,
    this.averagePaceSecondsPerKm = 0,
    this.currentGapSecondsPerKm = 0,
    this.splits = const [],
    this.totalSteps = 0,
    this.currentCadenceSpm = 0,
    this.averageCadenceSpm = 0,
    this.estimatedStepLengthMeters = 0,
    this.estimatedCalories = 0,
    this.isStepBuffered = false,
    this.currentAltitude,
    this.elevationGainMeters = 0,
    this.elevationLossMeters = 0,
    this.currentAccuracyMeters,
    this.gpsConfidence = 'High',
    this.isAutoPaused = false,
    this.breadcrumbs = const [],
    this.errorMessage,
    this.unfinishedRun,
    this.isCheckingRecovery = false,
    this.lastKnownLatitude,
    this.lastKnownLongitude,
  });

  double get distanceKm => distanceMeters / 1000;
  bool get isActive =>
      status == TrackingStatus.running || status == TrackingStatus.paused;
  double? get currentLatitude =>
      breadcrumbs.isNotEmpty ? breadcrumbs.last.latitude : lastKnownLatitude;
  double? get currentLongitude =>
      breadcrumbs.isNotEmpty ? breadcrumbs.last.longitude : lastKnownLongitude;

  TrackingState copyWith({
    TrackingStatus? status,
    String? runId,
    int? epochId,
    double? distanceMeters,
    int? elapsedSeconds,
    int? movingSeconds,
    double? currentPaceSecondsPerKm,
    double? currentSplitPaceSecondsPerKm,
    double? averagePaceSecondsPerKm,
    double? currentGapSecondsPerKm,
    List<RunSplit>? splits,
    int? totalSteps,
    double? currentCadenceSpm,
    double? averageCadenceSpm,
    double? estimatedStepLengthMeters,
    double? estimatedCalories,
    bool? isStepBuffered,
    double? currentAltitude,
    double? elevationGainMeters,
    double? elevationLossMeters,
    double? currentAccuracyMeters,
    String? gpsConfidence,
    bool? isAutoPaused,
    List<BreadcrumbPoint>? breadcrumbs,
    String? errorMessage,
    bool clearError = false,
    Map<String, dynamic>? unfinishedRun,
    bool clearUnfinishedRun = false,
    bool? isCheckingRecovery,
    double? lastKnownLatitude,
    double? lastKnownLongitude,
  }) {
    return TrackingState(
      status: status ?? this.status,
      runId: runId ?? this.runId,
      epochId: epochId ?? this.epochId,
      distanceMeters: distanceMeters ?? this.distanceMeters,
      elapsedSeconds: elapsedSeconds ?? this.elapsedSeconds,
      movingSeconds: movingSeconds ?? this.movingSeconds,
      currentPaceSecondsPerKm:
          currentPaceSecondsPerKm ?? this.currentPaceSecondsPerKm,
      currentSplitPaceSecondsPerKm:
          currentSplitPaceSecondsPerKm ?? this.currentSplitPaceSecondsPerKm,
      averagePaceSecondsPerKm:
          averagePaceSecondsPerKm ?? this.averagePaceSecondsPerKm,
      currentGapSecondsPerKm:
          currentGapSecondsPerKm ?? this.currentGapSecondsPerKm,
      splits: splits ?? this.splits,
      totalSteps: totalSteps ?? this.totalSteps,
      currentCadenceSpm: currentCadenceSpm ?? this.currentCadenceSpm,
      averageCadenceSpm: averageCadenceSpm ?? this.averageCadenceSpm,
      estimatedStepLengthMeters:
          estimatedStepLengthMeters ?? this.estimatedStepLengthMeters,
      estimatedCalories: estimatedCalories ?? this.estimatedCalories,
      isStepBuffered: isStepBuffered ?? this.isStepBuffered,
      currentAltitude: currentAltitude ?? this.currentAltitude,
      elevationGainMeters: elevationGainMeters ?? this.elevationGainMeters,
      elevationLossMeters: elevationLossMeters ?? this.elevationLossMeters,
      currentAccuracyMeters:
          currentAccuracyMeters ?? this.currentAccuracyMeters,
      gpsConfidence: gpsConfidence ?? this.gpsConfidence,
      isAutoPaused: isAutoPaused ?? this.isAutoPaused,
      breadcrumbs: breadcrumbs ?? this.breadcrumbs,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      unfinishedRun:
          clearUnfinishedRun ? null : (unfinishedRun ?? this.unfinishedRun),
      isCheckingRecovery: isCheckingRecovery ?? this.isCheckingRecovery,
      lastKnownLatitude: lastKnownLatitude ?? this.lastKnownLatitude,
      lastKnownLongitude: lastKnownLongitude ?? this.lastKnownLongitude,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is TrackingState &&
        other.status == status &&
        other.runId == runId &&
        other.epochId == epochId &&
        other.distanceMeters == distanceMeters &&
        other.elapsedSeconds == elapsedSeconds &&
        other.movingSeconds == movingSeconds &&
        other.currentPaceSecondsPerKm == currentPaceSecondsPerKm &&
        other.currentSplitPaceSecondsPerKm == currentSplitPaceSecondsPerKm &&
        other.averagePaceSecondsPerKm == averagePaceSecondsPerKm &&
        other.currentGapSecondsPerKm == currentGapSecondsPerKm &&
        listEquals(other.splits, splits) &&
        other.totalSteps == totalSteps &&
        other.currentCadenceSpm == currentCadenceSpm &&
        other.averageCadenceSpm == averageCadenceSpm &&
        other.estimatedStepLengthMeters == estimatedStepLengthMeters &&
        other.estimatedCalories == estimatedCalories &&
        other.isStepBuffered == isStepBuffered &&
        other.currentAltitude == currentAltitude &&
        other.elevationGainMeters == elevationGainMeters &&
        other.elevationLossMeters == elevationLossMeters &&
        other.currentAccuracyMeters == currentAccuracyMeters &&
        other.gpsConfidence == gpsConfidence &&
        other.isAutoPaused == isAutoPaused &&
        listEquals(other.breadcrumbs, breadcrumbs) &&
        other.errorMessage == errorMessage &&
        mapEquals(other.unfinishedRun, unfinishedRun) &&
        other.isCheckingRecovery == isCheckingRecovery &&
        other.lastKnownLatitude == lastKnownLatitude &&
        other.lastKnownLongitude == lastKnownLongitude;
  }

  @override
  int get hashCode => Object.hashAll([
        status,
        runId,
        epochId,
        distanceMeters,
        elapsedSeconds,
        movingSeconds,
        currentPaceSecondsPerKm,
        currentSplitPaceSecondsPerKm,
        averagePaceSecondsPerKm,
        currentGapSecondsPerKm,
        Object.hashAll(splits),
        totalSteps,
        currentCadenceSpm,
        averageCadenceSpm,
        estimatedStepLengthMeters,
        estimatedCalories,
        isStepBuffered,
        currentAltitude,
        elevationGainMeters,
        elevationLossMeters,
        currentAccuracyMeters,
        gpsConfidence,
        isAutoPaused,
        Object.hashAll(breadcrumbs),
        errorMessage,
        unfinishedRun != null ? Object.hashAllUnordered(unfinishedRun!.entries.map((e) => Object.hash(e.key, e.value))) : null,
        isCheckingRecovery,
        lastKnownLatitude,
        lastKnownLongitude,
      ]);
}
