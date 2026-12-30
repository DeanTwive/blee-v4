import org.gradle.api.GradleException
import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
    id("com.google.gms.google-services")
}

// Release signing configuration loaded from android/key.properties (gitignored).
// For production / CI release builds, provide android/key.properties containing:
//   storePassword=...
//   keyPassword=...
//   keyAlias=...
//   storeFile=...
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val hasReleaseKeystore = keystorePropertiesFile.exists()
if (hasReleaseKeystore) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}
val requireReleaseSigning =
    (project.findProperty("requireReleaseSigning")?.toString()?.toBoolean() == true) ||
        gradle.startParameter.taskNames.any { it.contains("bundleRelease", ignoreCase = true) }

android {
    namespace = "com.blee.blee"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        // Application ID matches Firebase App Registration
        applicationId = "com.blee.blee"
        // Firebase Auth requires minSdk 23
        minSdk = maxOf(flutter.minSdkVersion, 23)
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                storeFile = keystoreProperties.getProperty("storeFile")?.let { file(it) }
                storePassword = keystoreProperties.getProperty("storePassword")
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
            if (hasReleaseKeystore) {
                signingConfig = signingConfigs.getByName("release")
            } else if (requireReleaseSigning) {
                throw GradleException(
                    "Release signing is required when running bundleRelease or with " +
                        "-PrequireReleaseSigning=true, but android/key.properties was not found. " +
                        "Provide android/key.properties (storePassword, keyPassword, keyAlias, " +
                        "storeFile) before building a production release."
                )
            } else {
                logger.warn(
                    "WARNING: android/key.properties not found. Falling back to debug signing " +
                        "for local development builds. Configure android/key.properties (or CI " +
                        "release signing secrets) before publishing a production release."
                )
                signingConfig = signingConfigs.getByName("debug")
            }
        }
    }
}

flutter {
    source = "../.."
}
