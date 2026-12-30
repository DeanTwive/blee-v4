import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'core/router/app_router.dart';
import 'core/theme/app_theme.dart';
import 'core/utils/crash_reporter.dart';
import 'firebase_options.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Initialize Firebase BEFORE wiring Crashlytics error handlers.
  var firebaseInitialized = false;
  try {
    await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
    firebaseInitialized = true;
  } catch (e, stack) {
    if (kDebugMode) {
      debugPrint('[main] Firebase initialization error: $e');
      debugPrint(stack.toString());
    }
  }

  if (firebaseInitialized) {
    try {
      FirebaseFirestore.instance.settings = const Settings(
        persistenceEnabled: true,
      );
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[main] Firestore persistence config failed: $e');
      }
    }
  }

  if (firebaseInitialized &&
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS)) {
    try {
      await FirebaseCrashlytics.instance
          .setCrashlyticsCollectionEnabled(!kDebugMode);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[main] Crashlytics collection config failed: $e');
      }
    }
  }

  // Route all Flutter framework and platform errors through AppCrashReporter.
  FlutterError.onError = AppCrashReporter.recordFlutterFatalError;
  PlatformDispatcher.instance.onError = (error, stack) {
    AppCrashReporter.recordError(error, stack, fatal: true);
    return true;
  };

  // Supabase — only initialize when valid non-placeholder credentials are provided.
  const supabaseUrl = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: '',
  );
  const supabaseAnonKey = String.fromEnvironment(
    'SUPABASE_ANON_KEY',
    defaultValue: '',
  );
  final hasValidSupabaseConfig = supabaseUrl.isNotEmpty &&
      supabaseAnonKey.isNotEmpty &&
      !supabaseUrl.contains('your-project.supabase.co') &&
      supabaseAnonKey != 'your-anon-key';

  if (hasValidSupabaseConfig) {
    try {
      await Supabase.initialize(
        url: supabaseUrl,
        publishableKey: supabaseAnonKey,
        accessToken: () async {
          if (Firebase.apps.isEmpty) return null;
          try {
            return await FirebaseAuth.instance.currentUser?.getIdToken();
          } catch (e) {
            if (kDebugMode) {
              debugPrint(
                '[main] Firebase getIdToken failed (possibly offline): $e',
              );
            }
            return null;
          }
        },
      );
    } catch (e, stack) {
      AppCrashReporter.recordError(
        e,
        stack,
        reason: 'Supabase initialization failed',
      );
    }
  } else if (kDebugMode) {
    debugPrint(
      '[main] Skipping Supabase.initialize: missing or placeholder credentials.',
    );
  }

  runApp(const ProviderScope(child: BleeApp()));
}

class BleeApp extends ConsumerWidget {
  const BleeApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(appRouterProvider);
    return MaterialApp.router(
      title: 'Blee',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.darkTheme,
      routerConfig: router,
    );
  }
}
