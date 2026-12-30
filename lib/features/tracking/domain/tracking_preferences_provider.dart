import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../auth/domain/user_entity.dart';
import '../../auth/presentation/auth_providers.dart';

@immutable
class TrackingPreferences {
  final bool autoPauseEnabled;
  final bool liveBeaconEnabled;
  final double autoPauseThresholdMetersPerSec;

  const TrackingPreferences({
    this.autoPauseEnabled = true,
    this.liveBeaconEnabled = false,
    this.autoPauseThresholdMetersPerSec = 0.8,
  });

  TrackingPreferences copyWith({
    bool? autoPauseEnabled,
    bool? liveBeaconEnabled,
    double? autoPauseThresholdMetersPerSec,
  }) {
    return TrackingPreferences(
      autoPauseEnabled: autoPauseEnabled ?? this.autoPauseEnabled,
      liveBeaconEnabled: liveBeaconEnabled ?? this.liveBeaconEnabled,
      autoPauseThresholdMetersPerSec:
          autoPauseThresholdMetersPerSec ?? this.autoPauseThresholdMetersPerSec,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is TrackingPreferences &&
        other.autoPauseEnabled == autoPauseEnabled &&
        other.liveBeaconEnabled == liveBeaconEnabled &&
        other.autoPauseThresholdMetersPerSec == autoPauseThresholdMetersPerSec;
  }

  @override
  int get hashCode => Object.hash(
        autoPauseEnabled,
        liveBeaconEnabled,
        autoPauseThresholdMetersPerSec,
      );
}

class TrackingPreferencesNotifier extends Notifier<TrackingPreferences> {
  static const String _autoPauseEnabledPrefix = 'blee_auto_pause_enabled_v1_';
  static const String _autoPauseThresholdPrefix =
      'blee_auto_pause_threshold_v1_';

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
  TrackingPreferences build() {
    _activeNamespace = _namespaceFor(ref.read(authStateProvider).value?.id);
    final initialGen = _generation;

    Future.microtask(() {
      if (!ref.mounted) return;
      unawaited(_loadForNamespace(_activeNamespace, expectedGen: initialGen));
    });

    ref.listen<AsyncValue<UserEntity?>>(authStateProvider, (prev, next) {
      if (next.isLoading) return;
      final nextNamespace = _namespaceFor(next.value?.id);
      if (nextNamespace == _activeNamespace) return;

      _activeNamespace = nextNamespace;
      _generation++;
      final gen = _generation;
      state = const TrackingPreferences();
      unawaited(_loadForNamespace(nextNamespace, expectedGen: gen));
    });

    return const TrackingPreferences();
  }

  Future<void> _loadForNamespace(
    String namespace, {
    required int expectedGen,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!ref.mounted ||
          _activeNamespace != namespace ||
          _generation != expectedGen) {
        return;
      }

      final enabled = prefs.getBool('$_autoPauseEnabledPrefix$namespace');
      final threshold = prefs.getDouble('$_autoPauseThresholdPrefix$namespace');

      if (enabled != null || threshold != null) {
        state = state.copyWith(
          autoPauseEnabled: enabled ?? state.autoPauseEnabled,
          autoPauseThresholdMetersPerSec:
              threshold ?? state.autoPauseThresholdMetersPerSec,
        );
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[TrackingPreferencesNotifier] Prefs load skipped: $e');
      }
    }
  }

  Future<void> _persist(TrackingPreferences prefsState, String namespace) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(
        '$_autoPauseEnabledPrefix$namespace',
        prefsState.autoPauseEnabled,
      );
      await prefs.setDouble(
        '$_autoPauseThresholdPrefix$namespace',
        prefsState.autoPauseThresholdMetersPerSec,
      );
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[TrackingPreferencesNotifier] Prefs save skipped: $e');
      }
    }
  }

  void toggleAutoPause(bool enabled) {
    _generation++;
    state = state.copyWith(autoPauseEnabled: enabled);
    unawaited(_persist(state, _activeNamespace));
  }

  void setAutoPauseThreshold(double thresholdMetersPerSec) {
    final safeThreshold = thresholdMetersPerSec.clamp(0.3, 2.5).toDouble();
    _generation++;
    state = state.copyWith(autoPauseThresholdMetersPerSec: safeThreshold);
    unawaited(_persist(state, _activeNamespace));
  }

  void toggleLiveBeacon(bool enabled) {
    _generation++;
    state = state.copyWith(liveBeaconEnabled: enabled);
  }
}

final trackingPreferencesProvider =
    NotifierProvider<TrackingPreferencesNotifier, TrackingPreferences>(
  TrackingPreferencesNotifier.new,
);
