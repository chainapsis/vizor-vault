plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.chainapsis.seal"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.chainapsis.seal"
        minSdk = 30
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        ndk {
            abiFilters += "arm64-v8a"
        }
    }

    buildTypes {
        release {
            // Prototype inspection only. A production signing identity is not
            // configured for this prototype.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

val buildSealMobileNative by tasks.registering(Exec::class) {
    group = "build"
    description = "Builds the arm64 Android seal_mobile native library."
    workingDir = rootProject.file("../..")
    commandLine(
        "bash",
        rootProject.file("../../scripts/build-mobile-native.sh").absolutePath,
        "android",
    )
    outputs.file(layout.projectDirectory.file("src/main/jniLibs/arm64-v8a/libseal_mobile.so"))
    // The script delegates incremental work to Cargo. Always execute it so a
    // changed Rust source cannot be hidden behind a stale copied .so output.
    outputs.upToDateWhen { false }
}

tasks.named("preBuild").configure {
    dependsOn(buildSealMobileNative)
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    implementation("androidx.camera:camera-core:1.6.2")
    implementation("androidx.camera:camera-camera2:1.6.2")
    implementation("androidx.camera:camera-lifecycle:1.6.2")
    implementation("androidx.camera:camera-view:1.6.2")
    implementation("com.google.zxing:core:3.5.4")
    testImplementation("junit:junit:4.13.2")
}
