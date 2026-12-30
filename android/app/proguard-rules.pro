# ==============================================================================
# Blee Android R8 / ProGuard Rules
# ==============================================================================

# Preserve source file and line numbers for Crashlytics symbolication
-keepattributes SourceFile,LineNumberTable
-keepattributes *Annotation*,Signature,InnerClasses,EnclosingMethod
-renamesourcefileattribute SourceFile

# Flutter engine, embedding, and plugin registrant
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.plugins.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.embedding.** { *; }
-keep class io.flutter.** { *; }
-dontwarn io.flutter.embedding.**

# Dart JNI bridge used by Flutter plugins
-keep class com.github.dart_lang.jni.** { *; }
-keep class com.github.dart_lang.jni_flutter.** { *; }
-dontwarn com.github.dart_lang.jni.**

# Firebase (Core, Auth, Firestore, Crashlytics, Analytics) & Google Play Services
-keep class com.google.firebase.** { *; }
-keep class com.google.android.gms.** { *; }
-keep class io.flutter.plugins.firebase.** { *; }
-keep public class * extends java.lang.Exception
-dontwarn com.google.firebase.**
-dontwarn com.google.android.gms.**

# Geolocator & Permission Handler (Baseflow)
-keep class com.baseflow.geolocator.** { *; }
-keep class com.baseflow.permissionhandler.** { *; }
-dontwarn com.baseflow.geolocator.**

# Pedometer step sensor plugin
-keep class com.example.pedometer.** { *; }
-dontwarn com.example.pedometer.**

# Sqflite local SQLite database plugin
-keep class com.tekartik.sqflite.** { *; }
-dontwarn com.tekartik.sqflite.**
