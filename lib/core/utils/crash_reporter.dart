import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';

/// Centralized crash and error reporting.
/// Safely routes errors to Firebase Crashlytics on mobile (iOS/Android)
/// when Firebase is initialized, and falls back to debug console logging.
class AppCrashReporter {
  static bool get _isCrashlyticsAvailable =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS) &&
      Firebase.apps.isNotEmpty;

  static void recordError(
    Object error,
    StackTrace? stack, {
    String? reason,
    bool fatal = false,
  }) {
    if (_isCrashlyticsAvailable) {
      try {
        FirebaseCrashlytics.instance.recordError(
          error,
          stack,
          reason: reason,
          fatal: fatal,
        );
        return;
      } catch (e) {
        if (kDebugMode) {
          debugPrint('[AppCrashReporter] Crashlytics recordError failed: $e');
        }
      }
    }

    if (kDebugMode) {
      debugPrint('[AppCrashReporter] ${reason ?? 'Error'}: $error');
      if (stack != null) debugPrint(stack.toString());
    }
  }

  static void recordFlutterFatalError(FlutterErrorDetails details) {
    if (_isCrashlyticsAvailable) {
      try {
        FirebaseCrashlytics.instance.recordFlutterFatalError(details);
        return;
      } catch (e) {
        if (kDebugMode) {
          debugPrint(
            '[AppCrashReporter] Crashlytics recordFlutterFatalError failed: $e',
          );
        }
      }
    }

    if (kDebugMode) {
      FlutterError.dumpErrorToConsole(details);
    }
  }
}
