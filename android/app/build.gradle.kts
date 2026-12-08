plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.weberq.cashiflow"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_11.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.weberq.cashiflow"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        // Tara Core's client SDK needs 26. AICore wants 31, but that is a
        // runtime-optional backend, so it is allowed through by
        // tools:overrideLibrary in the manifest and gated on API level in
        // LocalAiBridge rather than costing every user below 31 the install.
        minSdk = 26
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

dependencies {
    // Runs the content gate's pattern lists on a real JVM. The lists are built
    // at class-load, so an expression java.util.regex rejects kills the
    // listener at runtime rather than at compile time; see NotificationGateTest.
    testImplementation("junit:junit:4.13.2")

    // On-device inference through Tara Core, over its AIDL contract. Binding needs
    // dev.taracore.permission.BIND_INFERENCE, declared in our manifest; the SDK's
    // own manifest supplies the <queries> entry for package visibility.
    implementation("dev.taracore:client-sdk:1.0.0")

    // Google's on-device Gemini Nano, via AICore. Experimental and Pixel-only;
    // the bridge reports it unavailable rather than failing when the device or
    // the AICore build cannot serve it.
    implementation("com.google.ai.edge.aicore:aicore:0.0.1-exp01")

    // Runs the daily data copy while the phone is idle, and survives reboot.
    implementation("androidx.work:work-runtime-ktx:2.9.1")

    // Writing the daily copy into a folder the user picked, which is the only
    // way to put it somewhere an uninstall will not take with it.
    implementation("androidx.documentfile:documentfile:1.0.1")
}

flutter {
    source = "../.."
}
