import java.util.Base64

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

/// GOOGLE_MAPS_API_KEY from the build's --dart-define values (Flutter passes
/// them base64-encoded in the `dart-defines` property), else from the
/// environment; empty when neither has it.
fun googleMapsApiKey(): String {
    val defines = (project.findProperty("dart-defines") as String?) ?: ""
    for (encoded in defines.split(",")) {
        if (encoded.isBlank()) continue
        val define = String(Base64.getDecoder().decode(encoded))
        if (define.startsWith("GOOGLE_MAPS_API_KEY=")) {
            return define.substringAfter("=")
        }
    }
    return System.getenv("GOOGLE_MAPS_API_KEY") ?: ""
}

android {
    namespace = "com.dineqr.delivery"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        // flutter_local_notifications needs Java 8+ APIs on older Android.
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // Separate from the customer (com.dineqr.customer) and staff
        // (com.dineqr.admin) apps: all three can be installed side by side.
        applicationId = "com.dineqr.delivery"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        // Android 9+ blocks plain http://. Release builds use https:// unless
        // a build asks otherwise (-PdineqrCleartext=true or DINEQR_CLEARTEXT),
        // which is only for testing a release build against a local API.
        manifestPlaceholders["dineqrCleartext"] =
            (project.findProperty("dineqrCleartext") as String?)
                ?: System.getenv("DINEQR_CLEARTEXT")
                ?: "false"

        // Google Maps for the delivery map: `flutter build apk
        // --dart-define=GOOGLE_MAPS_API_KEY=...` (the app reads the same
        // define to know a map can be shown), or the environment variable.
        manifestPlaceholders["googleMapsApiKey"] = googleMapsApiKey()
    }

    buildTypes {
        debug {
            manifestPlaceholders["dineqrCleartext"] = "true"
        }
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
