plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val nativeE2e = providers.gradleProperty("sealNativeE2e").map { it == "true" }.orElse(false)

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
        if (nativeE2e.get()) testInstrumentationRunner = "com.chainapsis.seal.RecoveryInstrumentation"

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
        create("e2e") {
            initWith(getByName("release"))
            // Cross-APK instrumentation calls native controls directly. Keep
            // those test-only entry points stable without changing Release.
            isDebuggable = true
            isMinifyEnabled = false
            isShrinkResources = false
            applicationIdSuffix = ".e2e"
            versionNameSuffix = "-e2e"
            matchingFallbacks += listOf("debug")
        }
    }
    if (nativeE2e.get()) {
        testBuildType = "e2e"
        sourceSets.getByName("androidTest").java.srcDir("src/nativeE2eTest/kotlin")
    }
}

// Flutter registers engine coordinates before custom build-type configuration.
// Keep this debuggable lane's engine and Dart compilation in the same mode.
configurations.named("e2eApi") {
    withDependencies {
        filterIsInstance<org.gradle.api.artifacts.ExternalModuleDependency>()
            .filter { it.group == "io.flutter" && it.name.endsWith("_release") }
            .forEach { engine ->
                remove(engine)
                add(project.dependencies.create(
                    "${engine.group}:${engine.name.removeSuffix("_release")}_debug:${engine.version}"
                ))
            }
    }
}

abstract class GenerateE2eAssets : DefaultTask() {
    @get:InputDirectory abstract val source: DirectoryProperty
    @get:InputDirectory abstract val multipleRecipientSource: DirectoryProperty
    @get:InputDirectory abstract val independentBatchSource: DirectoryProperty
    @get:InputDirectory abstract val requestQr: DirectoryProperty
    @get:OutputDirectory abstract val output: DirectoryProperty
    @get:Inject abstract val files: FileSystemOperations

    @TaskAction fun generate() {
        files.sync {
            from(source) { include("account-export.cbor", "request.cbor", "review.json", "receive-addresses.json") }
            from(requestQr) { include("frames.json"); rename("frames.json", "request-frames.json") }
            from(requestQr) { include("receive-qr-decoded.json") }
            into(output.dir("native-vault"))
        }
        files.sync {
            from(multipleRecipientSource) {
                include("account-export.cbor", "request.cbor", "review.json", "request-frames.json")
            }
            into(output.dir("multiple-recipient-native-vault"))
        }
        files.sync {
            from(independentBatchSource) {
                include("account-export.cbor", "request.cbor", "review.json", "request-frames.json")
            }
            into(output.dir("independent-batch-native-vault"))
        }
    }
}

val e2eRequestQr = layout.buildDirectory.dir("generated/e2eRequestQr")
val generateE2eRequestQr by tasks.registering(Exec::class) {
    workingDir = rootProject.file("../..")
    commandLine("cargo", "run", "--locked", "-p", "seal-test-host", "--",
        "vault-request-qr-fixture", e2eRequestQr.get().asFile.absolutePath)
    outputs.dir(e2eRequestQr)
    outputs.upToDateWhen { false }
}

val generateE2eReceiveQr by tasks.registering(Exec::class) {
    dependsOn(generateE2eRequestQr)
    workingDir = rootProject.file("../..")
    commandLine("swift", rootProject.file("../../scripts/receive-address-qr.swift").absolutePath,
        e2eRequestQr.get().asFile.absolutePath)
    inputs.files(rootProject.file("../../scripts/receive-address-qr.swift"),
        rootProject.file("../../fixtures/native-vault/receive-addresses.json"))
    outputs.file(e2eRequestQr.map { it.file("receive-qr-decoded.json") })
}

val prepareE2eFixtures by tasks.registering(GenerateE2eAssets::class) {
    dependsOn(generateE2eReceiveQr)
    source.set(rootProject.file("../../fixtures/native-vault"))
    multipleRecipientSource.set(rootProject.file("../../crates/seal-mobile/test-fixtures/multiple-recipient-native-vault"))
    independentBatchSource.set(rootProject.file("../../crates/seal-mobile/test-fixtures/independent-batch-native-vault"))
    requestQr.set(e2eRequestQr)
    output.set(layout.buildDirectory.dir("generated/e2eAssets"))
}
androidComponents.onVariants(androidComponents.selector().withBuildType("e2e")) { variant ->
    variant.sources.assets?.addGeneratedSourceDirectory(prepareE2eFixtures, GenerateE2eAssets::output)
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
