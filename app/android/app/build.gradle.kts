import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val nativeE2e = providers.gradleProperty("sealNativeE2e").map { it == "true" }.orElse(false)

val releaseSigningPropertiesFile = rootProject.file("key.properties")
val releaseSigningProperties = Properties().apply {
    if (releaseSigningPropertiesFile.isFile) {
        releaseSigningPropertiesFile.inputStream().use { load(it) }
    }
}
val releaseSigningKeys = listOf("storeFile", "storePassword", "keyAlias", "keyPassword")
val releaseSigningValues = releaseSigningKeys.associateWith {
    releaseSigningProperties.getProperty(it).orEmpty()
}
val releaseStoreFile = releaseSigningValues.getValue("storeFile")
    .takeIf(String::isNotEmpty)
    ?.let(rootProject::file)
val releaseSigningInputsComplete =
    releaseSigningValues.values.all(String::isNotEmpty) && releaseStoreFile?.isFile == true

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

    signingConfigs {
        if (releaseSigningInputsComplete) {
            create("release") {
                storeFile = releaseStoreFile
                storePassword = releaseSigningValues.getValue("storePassword")
                keyAlias = releaseSigningValues.getValue("keyAlias")
                keyPassword = releaseSigningValues.getValue("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            // Production release never falls back to the Android debug identity.
            signingConfig = if (releaseSigningInputsComplete) {
                signingConfigs.getByName("release")
            } else {
                null
            }
        }
        create("inspection") {
            initWith(getByName("release"))
            // Artifact-only parity lane. It is intentionally unsigned and uses
            // an identity that cannot be mistaken for the production package.
            signingConfig = null
            applicationIdSuffix = ".inspection"
            versionNameSuffix = "-inspection"
            matchingFallbacks += listOf("release")
        }
        create("e2e") {
            initWith(getByName("release"))
            // Installable synthetic test lane, isolated from production signing.
            signingConfig = signingConfigs.getByName("debug")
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

val requireProductionSigning by tasks.registering {
    group = "verification"
    description = "Fails production Release tasks when external signing inputs are unavailable."
    doLast {
        if (!releaseSigningInputsComplete) {
            throw GradleException(
                "Production release signing inputs are unavailable. " +
                    "Provide the ignored app/android/key.properties file and its external keystore."
            )
        }
    }
}
tasks.matching { it.name == "preReleaseBuild" }.configureEach {
    dependsOn(requireProductionSigning)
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
    @get:InputDirectory abstract val mixedPoolSource: DirectoryProperty
    @get:InputDirectory abstract val linkedTexSource: DirectoryProperty
    @get:InputDirectory abstract val advancedAccountSource: DirectoryProperty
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
        files.sync {
            from(mixedPoolSource) {
                include("account-export.cbor", "request.cbor", "review.json", "request-frames.json", "manifest.json")
            }
            into(output.dir("native-vault-mixed-pool"))
        }
        files.sync {
            from(advancedAccountSource) { include("account-export-advanced.cbor") }
            into(output.dir("native-vault-advanced-account"))
        }
        files.sync {
            from(linkedTexSource) {
                include("request.cbor", "review.json", "request-frames.json", "manifest.json")
            }
            into(output.dir("linked-tex-native-vault"))
        }
    }
}

val e2eRequestQr = layout.buildDirectory.dir("generated/e2eRequestQr")
val generateE2eRequestQr by tasks.registering(Exec::class) {
    workingDir = rootProject.file("../..")
    commandLine("cargo", "run", "--locked", "-p", "haze-test-host", "--",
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
    multipleRecipientSource.set(rootProject.file("../../crates/haze-mobile/test-fixtures/multiple-recipient-native-vault"))
    independentBatchSource.set(rootProject.file("../../crates/haze-mobile/test-fixtures/independent-batch-native-vault"))
    mixedPoolSource.set(rootProject.file("../../fixtures/native-vault-mixed-pool"))
    linkedTexSource.set(rootProject.file("../../crates/haze-mobile/test-fixtures/linked-tex-native-vault"))
    advancedAccountSource.set(rootProject.file("../../fixtures/native-vault-advanced-account"))
    requestQr.set(e2eRequestQr)
    output.set(layout.buildDirectory.dir("generated/e2eAssets"))
}
androidComponents.onVariants(androidComponents.selector().withBuildType("e2e")) { variant ->
    variant.sources.assets?.addGeneratedSourceDirectory(prepareE2eFixtures, GenerateE2eAssets::output)
}

val buildHazeMobileNative by tasks.registering(Exec::class) {
    group = "build"
    description = "Builds the arm64 Android haze_mobile native library."
    workingDir = rootProject.file("../..")
    commandLine(
        "bash",
        rootProject.file("../../scripts/build-mobile-native.sh").absolutePath,
        "android",
    )
    outputs.file(layout.projectDirectory.file("src/main/jniLibs/arm64-v8a/libhaze_mobile.so"))
    // The script delegates incremental work to Cargo. Always execute it so a
    // changed Rust source cannot be hidden behind a stale copied .so output.
    outputs.upToDateWhen { false }
}

tasks.named("preBuild").configure {
    dependsOn(buildHazeMobileNative)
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
    implementation("androidx.camera:camera-core") { version { strictly("1.6.2") } }
    implementation("androidx.camera:camera-camera2") { version { strictly("1.6.2") } }
    implementation("androidx.camera:camera-lifecycle") { version { strictly("1.6.2") } }
    implementation("androidx.camera:camera-view") { version { strictly("1.6.2") } }
    implementation("com.google.zxing:core") { version { strictly("3.5.4") } }
    testImplementation("junit:junit:4.13.2")
}
