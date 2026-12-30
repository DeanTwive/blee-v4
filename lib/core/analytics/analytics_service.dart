import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Abstraction for product analytics so business logic and UI never depend
/// directly on Firebase SDK singletons and remain trivially testable.
abstract class IAnalyticsService {
  Future<void> logEvent(String name, {Map<String, Object>? parameters});
  Future<void> setUserId(String? uid);
}

/// Firebase Analytics implementation that fails safe when Firebase is not
/// initialized, offline, or running on unsupported desktop/test targets.
class FirebaseAnalyticsService implements IAnalyticsService {
  bool get _isAvailable {
    if (Firebase.apps.isEmpty) return false;
    if (!kIsWeb &&
        defaultTargetPlatform != TargetPlatform.android &&
        defaultTargetPlatform != TargetPlatform.iOS &&
        defaultTargetPlatform != TargetPlatform.macOS) {
      return false;
    }
    return true;
  }

  @override
  Future<void> logEvent(
    String name, {
    Map<String, Object>? parameters,
  }) async {
    if (!_isAvailable) return;
    try {
      await FirebaseAnalytics.instance.logEvent(
        name: name,
        parameters: parameters,
      );
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[FirebaseAnalyticsService] logEvent($name) failed: $e');
      }
    }
  }

  @override
  Future<void> setUserId(String? uid) async {
    if (!_isAvailable) return;
    try {
      await FirebaseAnalytics.instance.setUserId(id: uid);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[FirebaseAnalyticsService] setUserId failed: $e');
      }
    }
  }
}

final analyticsServiceProvider = Provider<IAnalyticsService>(
  (ref) => FirebaseAnalyticsService(),
);
