import java.security.MessageDigest

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// The 本机服务 the helper starts under 无线授权: Rungic's APK with com.rungic.services.Launcher
// (docs/126 §4), built by job "services" (android/build-apk.sh). `-Prungic.servicesApk=PATH`;
// the helper carries it as an asset and puts it on the phone where the wired host puts it.
val servicesApk: File? = providers.gradleProperty("rungic.servicesApk").orNull?.let { file(it) }
val servicesApkBytes: ByteArray? = servicesApk?.readBytes()
val servicesApkSha256: String = servicesApkBytes?.let { bytes ->
    MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
} ?: ""
val servicesAssets: File = layout.buildDirectory.dir("generated/rungic-services").get().asFile
val stageServicesApk by tasks.registering(Sync::class) {
    servicesApk?.let { from(it) { rename { "rungic-services.apk" } } }
    into(servicesAssets)
}

android {
    namespace = "com.rungic.helper"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        buildConfig = true
        // BoringSSL's static library for SPAKE2 (src/main/cpp) comes as a prefab package.
        prefab = true
    }

    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
            version = "3.22.1"
        }
    }

    defaultConfig {
        applicationId = "com.rungic.helper"
        // Wireless debugging and its pairing codes came with Android 11.
        minSdk = 30
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // Phones only, as Rungic Link ships (tool/build-android.sh): Conscrypt's and SPAKE2's
        // native libraries for other ABIs would add about 8 MB.
        ndk { abiFilters += "arm64-v8a" }
        // Empty when built without the services APK: the helper then says it cannot start them.
        buildConfigField("String", "SERVICES_APK_SHA256", "\"$servicesApkSha256\"")
        buildConfigField("long", "SERVICES_APK_SIZE", "${servicesApkBytes?.size ?: 0}L")
    }

    sourceSets.getByName("main").assets.srcDir(servicesAssets)

    packaging {
        // Bouncy Castle's multi-release jars carry OSGi manifests the APK does not need.
        resources.excludes += "META-INF/versions/9/OSGI-INF/MANIFEST.MF"
        // Phones only (above): the Flutter plugin adds its own ABIs to abiFilters, so drop the
        // other ABIs' Conscrypt and SPAKE2 libraries here.
        jniLibs.excludes += listOf("lib/armeabi-v7a/**", "lib/x86/**", "lib/x86_64/**")
    }

    // Flutter's profile build type starts as a copy of debug (debuggable, debug key) with the
    // Dart code compiled ahead of time: about a fifth of the debug APK, which is what goes to the
    // test phone over the wired host's slow link. It carries the debug-only checks (src/debug) too.
    sourceSets.getByName("profile") {
        manifest.srcFile("src/debug/AndroidManifest.xml")
        java.srcDir("src/debug/kotlin")
        res.srcDir("src/debug/res")
    }

    buildTypes {
        release {
            // No release key for Rungic 助手 yet: signed with the debug key, installable for testing only.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

tasks.named("preBuild") { dependsOn(stageServicesApk) }

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    // The adb client: wireless-debugging pairing (SPAKE2 over TLS), the TLS connection to adbd,
    // and mDNS discovery of this phone's own ports through NsdManager. Apache-2.0 (dual with
    // GPL-3.0-or-later, COPYING); brings Bouncy Castle (MIT). Its SPAKE2, spake2-android
    // (LGPL-3.0), is left out: Spake2Context.kt keeps its API on BoringSSL's SPAKE2.
    implementation("com.github.MuntashirAkon:libadb-android:3.1.1") {
        exclude(group = "com.github.MuntashirAkon.spake2-java", module = "spake2-android")
    }
    // BoringSSL as a static prefab library (OpenSSL and ISC licences, POM), the one Shizuku
    // pairs with; only its SPAKE2 is linked (src/main/cpp).
    implementation("io.github.vvb2060.ndk:boringssl:20251124")
    // The self-signed certificate adbd's TLS asks for (HelperIdentity); the same Bouncy Castle
    // release libadb-android already brings.
    implementation("org.bouncycastle:bcpkix-jdk15to18:1.87")
    // TLS 1.3 keying-material export for pairing. libadb-android otherwise reflects into the
    // platform's hidden com.android.org.conscrypt.Conscrypt, which Android 17 (X70) does not
    // expose (NoSuchMethodException); with this present it uses org.conscrypt. Apache-2.0.
    implementation("org.conscrypt:conscrypt-android:2.10.0")
    testImplementation("junit:junit:4.13.2")
    // JSONObject for the launcher's status line on the JVM (android.jar's is a stub there).
    testImplementation("org.json:json:20240303")
}

flutter {
    source = "../.."
}
