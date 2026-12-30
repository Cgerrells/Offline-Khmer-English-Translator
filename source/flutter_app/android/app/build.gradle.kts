plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.example.khmer_translator"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.example.khmer_translator"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // AAudio needs Android 8; on Android 7 the library doesn't load and SpeakerOut says so.
        externalNativeBuild { cmake { arguments += "-DANDROID_PLATFORM=android-26" } }
    }

    externalNativeBuild {
        cmake { path = file("src/main/cpp/CMakeLists.txt") }
    }

    // Permanent signing key: the build server decodes it from a secret and passes
    // KEYSTORE_PATH and KEYSTORE_PASSWORD. Never commit the key or its password.
    val keystorePath: String? = System.getenv("KEYSTORE_PATH")
    val hasReleaseKey = keystorePath != null && File(keystorePath).exists()
    signingConfigs {
        if (hasReleaseKey) {
            create("release") {
                storeFile = File(keystorePath!!)
                storePassword = System.getenv("KEYSTORE_PASSWORD")
                keyAlias = "khmer"
                keyPassword = System.getenv("KEYSTORE_PASSWORD")
            }
        }
    }

    // The public downloads are for 64-bit ARM only. Flutter's --target-platform leaves the
    // plugins' libraries for other processors in, so they are taken out here.
    if (System.getenv("ARM64_ONLY") == "1") {
        packaging {
            jniLibs.excludes += listOf("lib/x86_64/**", "lib/x86/**", "lib/armeabi-v7a/**")
        }
    }

    buildTypes {
        release {
            // The permanent key when the build has it (GitHub secrets), otherwise the debug
            // key so `flutter run --release` still works on a developer PC.
            signingConfig = if (hasReleaseKey) signingConfigs.getByName("release")
            else signingConfigs.getByName("debug")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

// sherpa_onnx 1.13.4 was made for exactly this version of ONNX Runtime; with another one the
// native libraries refuse to load together. ../build.gradle.kts leaves out sherpa's own copy.
configurations.all {
    resolutionStrategy.force("com.microsoft.onnxruntime:onnxruntime-android:1.27.0")
}

flutter {
    source = "../.."
}
