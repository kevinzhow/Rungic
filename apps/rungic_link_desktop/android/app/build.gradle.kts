plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
    id("com.google.gms.google-services")
}

android {
    namespace = "com.rungic.link"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.rungic.link"
        // RemoteSurface's floor (its android/app/build.gradle.kts at ef31d89): WinPR in
        // librdpbridge.so needs API 29.
        minSdk = 29
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // The remote desktop's native libraries (librdpbridge.so and what it needs) come from
    // RemoteSurface's native/build-android.sh, staged into src/main/jniLibs/<abi>/ by
    // tool/build-android.sh (gitignored). Packaged as RemoteSurface's app packages them: the
    // default jniLibs source set and AGP's default packaging, no extra settings.

    buildTypes {
        release {
            // Signed with the debug key for now (no release key for Rungic Link yet): installable
            // for testing, not for a store. Replace with a real signing config before publishing.
            signingConfig = signingConfigs.getByName("debug")
            // R8 must keep what librdpbridge.so reaches by JNI name (RemoteSurface's rules).
            proguardFiles("proguard-rules.pro")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    // FileProvider for revealFile (androidx.core is already in the app through Flutter's embedding).
    implementation("androidx.core:core:1.13.1")
    // The phone's calls in Android's call system (TelecomCalls): self-managed calls through
    // CallsManager (https://developer.android.com/develop/connectivity/telecom/voip-app/telecom).
    implementation("androidx.core:core-telecom:1.1.0")
    // Dispatchers.Main for TelecomCalls' coroutines (core-telecom brings coroutines-core only).
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
    // FCM (LinkPush): Firebase's own SDK through its BoM (https://firebase.google.com/docs/cloud-messaging/android/client).
    implementation(platform("com.google.firebase:firebase-bom:35.3.0"))
    implementation("com.google.firebase:firebase-messaging")
    testImplementation("junit:junit:4.13.2")
    // JSONObject for PushMessages on the JVM (android.jar's is a stub there).
    testImplementation("org.json:json:20240303")
}

flutter {
    source = "../.."
}
