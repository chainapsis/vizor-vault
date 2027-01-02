import java.io.File
import java.security.MessageDigest
import java.util.Base64
import java.util.Properties
import groovy.json.JsonSlurper
import org.gradle.api.artifacts.result.UnresolvedDependencyResult

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

dependencyLocking {
    lockMode.set(LockMode.STRICT)
}

// Lock every app and test variant, without resolving unused AGP tooling such as
// managed device providers. Detached Robolectric SDKs already use exact versions.
val lockedClasspaths = configurations.matching { configuration ->
    val name = configuration.name
    name.endsWith("CompileClasspath") || name.endsWith("RuntimeClasspath") ||
        name.endsWith("AnnotationProcessorClasspath") || name.endsWith("LintChecksClasspath") ||
        name == "kotlinCompilerClasspath" || name == "kotlinBuildToolsApiClasspath"
}
lockedClasspaths.configureEach {
    resolutionStrategy.activateDependencyLocking()
}

// Run :app:resolveLockedClasspaths --write-locks both with and without
// -PvaultNativeE2e=true, which switches the test variant from debug to e2e.
tasks.register("resolveLockedClasspaths") {
    group = "verification"
    description = "Resolve the Android app and test classpaths against gradle.lockfile."
    notCompatibleWithConfigurationCache("Resolves configurations at execution time")
    doLast {
        // Resolve the graph only. Android test configurations expose several
        // artifact types for the same component and have no default artifact.
        lockedClasspaths.filter { it.isCanBeResolved }.forEach { configuration ->
            configuration.incoming.resolutionResult.allDependencies
                .filterIsInstance<UnresolvedDependencyResult>()
                .forEach { throw it.failure }
        }
    }
}

// Flutter forwards each dart-define as base64. Dart reads this one switch to
// name Google Play (default) or the direct APK in update guidance. Dart treats
// any other spelling as false, so reject it here.
val vizorDegoogled = providers.gradleProperty("dart-defines").orNull.orEmpty().split(",")
    .filter { it.isNotBlank() }
    .map { String(Base64.getDecoder().decode(it.trim()), Charsets.UTF_8) }
    .lastOrNull { it.startsWith("VIZOR_DEGOOGLED=") }
    ?.substringAfter("=") ?: "false"
require(vizorDegoogled == "true" || vizorDegoogled == "false") {
    "VIZOR_DEGOOGLED must be true or false."
}

val nativeE2e = providers.gradleProperty("vaultNativeE2e").map { it == "true" }.orElse(false)
val qrDecoderE2e = providers.gradleProperty("vaultQrDecoderE2e")
    .map { it.toBooleanStrict() }.orElse(false)
require(!qrDecoderE2e.get() || nativeE2e.get()) {
    "QR decoder instrumentation requires the isolated native E2E source set."
}
val sourcePartBoundaryE2e = providers.gradleProperty("vaultSourcePartBoundaryE2e")
    .map { it.toBooleanStrict() }.orElse(false)
val intakeBudgetE2e = providers.gradleProperty("vaultIntakeBudgetE2e")
    .map { it.toBooleanStrict() }.orElse(false)
require(!intakeBudgetE2e.get() || nativeE2e.get()) {
    "Intake-budget instrumentation requires the isolated native E2E source set."
}
val byteBoundaryE2e = providers.gradleProperty("vaultByteBoundaryE2e")
    .map { it.toBooleanStrict() }.orElse(false)
require(!byteBoundaryE2e.get() || nativeE2e.get()) {
    "Byte-boundary instrumentation requires the isolated native E2E source set."
}
val multiWalletE2e = providers.gradleProperty("vaultMultiWalletE2e").map { it.toBooleanStrict() }.orElse(false)
require(!multiWalletE2e.get() || nativeE2e.get()) { "Multi-wallet instrumentation requires the isolated native E2E source set." }
val creationModeE2e = providers.gradleProperty("vaultCreationModeE2e")
    .map { it.toBooleanStrict() }.orElse(false)
require(!creationModeE2e.get() || nativeE2e.get()) {
    "Creation-mode instrumentation requires the isolated native E2E source set."
}
val biometricLifecycleE2e = providers.gradleProperty("vaultBiometricLifecycleE2e")
    .map { it.toBooleanStrict() }.orElse(false)
require(!biometricLifecycleE2e.get() || nativeE2e.get()) {
    "Biometric lifecycle instrumentation requires the isolated native E2E source set."
}
val settingsE2e = providers.gradleProperty("vaultSettingsE2e")
    .map { it.toBooleanStrict() }.orElse(false)
require(!settingsE2e.get() || nativeE2e.get()) {
    "Settings instrumentation requires the isolated native E2E source set."
}
require(!sourcePartBoundaryE2e.get() || nativeE2e.get()) {
    "Source-part boundary instrumentation requires the isolated native E2E source set."
}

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

// The Android versions the JVM tests run on, about 1.1 GB. Gradle downloads each one once per
// machine and checks it against verification-metadata.xml, like every other dependency.
// Each has its own configuration, because a shared one would keep only the newest version.
val robolectricAndroid = listOf(
    "11-robolectric-6757853",
    "12-robolectric-7732740",
    "12.1-robolectric-8229987",
    "13-robolectric-9030017",
    "14-robolectric-10818077",
    "15-robolectric-13954326",
    "16-robolectric-13921718",
).map { "org.robolectric:android-all-instrumented:$it-i7" }.associateWith {
    configurations.detachedConfiguration(dependencies.create(it)).apply { isTransitive = false }
}

// Tells Robolectric where each version is. It then never downloads one itself, and a test that
// asks for a version missing from the list fails.
val robolectricAndroidPaths by tasks.registering(WriteProperties::class) {
    destinationFile = layout.buildDirectory.file("robolectric-android.properties")
    robolectricAndroid.forEach { (name, files) ->
        property(name, files.elements.map { it.single().asFile.absolutePath })
    }
}

android {
    androidResources.noCompress += "flac"
    namespace = "com.keplr.vizor.vault"
    compileSdk = flutter.compileSdkVersion
    buildToolsVersion = "36.0.0"
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        buildConfig = true
    }

    testOptions {
        unitTests.isIncludeAndroidResources = true
        unitTests.all {
            // Robolectric SDK 36 accesses SharedSecrets from its test workers.
            it.jvmArgs("--add-exports=java.base/jdk.internal.access=ALL-UNNAMED")
            // Robolectric retains SDK/class-loader state between classes. Bound
            // each worker and recycle it before the full suite exhausts its heap.
            it.maxHeapSize = "2g"
            it.maxParallelForks = providers.gradleProperty("vaultTestMaxParallelForks")
                .map(String::toInt)
                .orElse((Runtime.getRuntime().availableProcessors() / 3).coerceIn(1, 4))
                .get()
            it.forkEvery = 40
            // Verification must execute tests, not adopt stale XML from a hit.
            it.outputs.upToDateWhen { false }
            val nu9Reviews = rootProject.file("../../fixtures/app/nu9")
            it.inputs.dir(nu9Reviews)
            it.systemProperty("vault.nu9Reviews", nu9Reviews.absolutePath)
            val contracts = rootProject.file("../../fixtures/hash-domains-v1/adapter-contracts")
            it.inputs.dir(contracts)
            it.systemProperty("vault.independentAdapterContracts", contracts.absolutePath)
            val nativeReviews = rootProject.file("../../fixtures/independent-native-reviews")
            it.inputs.dir(nativeReviews)
            it.systemProperty("vault.independentNativeReviews", nativeReviews.absolutePath)
            it.inputs.files(
                rootProject.file("../../fixtures/app/sapling-self-only-native-review.json"),
            )
            it.inputs.files(robolectricAndroidPaths)
            it.systemProperty(
                "robolectric-deps.properties",
                layout.buildDirectory.file("robolectric-android.properties").get().asFile.absolutePath,
            )
        }
    }

    defaultConfig {
        applicationId = "com.keplr.vizor.vault"
        minSdk = 30
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        if (nativeE2e.get()) {
            testInstrumentationRunner = when {
                qrDecoderE2e.get() -> "com.keplr.vizor.vault.QrDecoderInstrumentation"
                multiWalletE2e.get() -> "com.keplr.vizor.vault.MultiWalletInstrumentation"
                creationModeE2e.get() -> "com.keplr.vizor.vault.CreationModeInstrumentation"
                biometricLifecycleE2e.get() -> "com.keplr.vizor.vault.BiometricLifecycleInstrumentation"
                settingsE2e.get() -> "com.keplr.vizor.vault.S6cSettingsInstrumentation"
                else -> "com.keplr.vizor.vault.RecoveryInstrumentation"
            }
        }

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
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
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
    listOf("debug", "profile", "release", "inspection").forEach { variant ->
        sourceSets.getByName(variant).java.srcDir("src/production/kotlin")
        sourceSets.maybeCreate("test" + variant.replaceFirstChar { it.uppercase() })
            .java.srcDir("src/recoveryFixtures/kotlin")
    }
    sourceSets.getByName("e2e").java.srcDir("src/recoveryFixtures/kotlin")
    if (nativeE2e.get()) {
        testBuildType = "e2e"
        sourceSets.getByName("androidTest").java.srcDir("src/nativeE2eTest/kotlin")
        sourceSets.getByName("androidTest").java.srcDir("src/testE2e/device")
        sourceSets.getByName("androidTest").assets.srcDir(rootProject.file("../../fixtures/android-e2e"))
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
    @get:InputDirectory abstract val compiledAccountSource: DirectoryProperty
    @get:InputDirectory abstract val nativeProducerSource: DirectoryProperty
    @get:InputDirectory abstract val nativeProducerQrSource: DirectoryProperty
    @get:InputDirectory abstract val retainedProducerSource: DirectoryProperty
    @get:InputDirectory abstract val nativeCorpusQrSource: DirectoryProperty
    @get:InputDirectory abstract val nativeImmediateQrSource: DirectoryProperty
    @get:InputDirectory abstract val appFaultSource: DirectoryProperty
    @get:InputDirectory abstract val seededWalletSource: DirectoryProperty
    @get:InputDirectory abstract val signingRoundSource: DirectoryProperty
    @get:InputDirectory abstract val requestQr: DirectoryProperty
    @get:OutputDirectory abstract val output: DirectoryProperty
    @get:Inject abstract val files: FileSystemOperations

    @TaskAction fun generate() {
        val outputRoot = output.get().asFile
        files.delete { delete(outputRoot) }
        files.sync {
            from(source) { include("account-export.pb", "request.pb", "review.json", "receive-addresses.json") }
            from(compiledAccountSource) { include("compiled-account-export.pb") }
            from(requestQr) { include("frames.json"); rename("frames.json", "request-frames.json") }
            from(requestQr) { include("receive-qr-decoded.json") }
            into(output.dir("native-vault"))
        }
        listOf("maximum-no-change", "ordinary", "self-payment").forEach { profile ->
            files.sync {
                from(nativeProducerSource.dir("testnet-$profile")) {
                    include("account-export.pb", "request.pb")
                }
                from(retainedProducerSource.dir("testnet-$profile")) {
                    include("account-export.pb", "manifest.json")
                    rename("account-export.pb", "source-account-export.pb")
                }
                from(nativeProducerQrSource.dir(profile)) {
                    include("frames.json", "review.json")
                    rename("frames.json", "request-frames.json")
                }
                into(output.dir("native-vault-producer/$profile"))
            }
        }
        listOf(
            "testnet-maximum-no-change",
            "testnet-ordinary",
            "testnet-self-payment",
            "mainnet-maximum-no-change",
            "mainnet-ordinary",
            "mainnet-self-payment",
        ).forEach { case ->
            files.sync {
                from(retainedProducerSource.dir(case)) {
                    include("account-export.pb")
                    rename("account-export.pb", "source-account-export.pb")
                }
                from(nativeCorpusQrSource.dir(case)) {
                    include("account-export.pb", "request.pb", "expected-review.json",
                        "manifest.json", "source-manifest.json")
                }
                from(nativeCorpusQrSource.dir("$case/request-qr")) {
                    include("frames.json")
                    rename("frames.json", "request-frames.json")
                }
                into(output.dir("native-producer-roundtrip/$case"))
            }
        }
        listOf(
            "test-immediate-3",
            "test-immediate-17",
            "main-immediate-3",
            "main-immediate-17",
        ).forEach { case ->
            files.sync {
                from(nativeImmediateQrSource.dir(case)) {
                    include(
                        "account-export.pb",
                        "request.pb",
                        "expected-review.json",
                        "manifest.json",
                        "source-index.json",
                        "cases.json",
                    )
                }
                from(nativeImmediateQrSource.dir("$case/request-qr")) {
                    include("frames.json")
                    rename("frames.json", "request-frames.json")
                }
                into(output.dir("native-immediate-producer/$case"))
            }
        }
        appFaultSource.get().let { faultSource ->
            val appFaultRoot = faultSource.asFile
            val manifest = JsonSlurper().parse(appFaultRoot.resolve("manifest.json")) as Map<*, *>
            check(manifest.keys == setOf("schema", "synthetic", "publicTestMaterialOnly",
                "requestKind", "responseKind", "fragmentDataBytes", "cases"))
            check(manifest["schema"] == "vizor.signer-fault-fixtures.v1")
            check(manifest["synthetic"] == true && manifest["publicTestMaterialOnly"] == true)
            val requestType = 4
            val types = mapOf("account" to 1, "roundRequest" to requestType,
                "roundResponse" to 5)
            check(manifest["requestKind"] == requestType && manifest["responseKind"] == types["roundResponse"])
            check(manifest["fragmentDataBytes"] == 200)
            val signing = signingRoundSource.get().asFile
            check((JsonSlurper().parse(signing.resolve("index.json")) as Map<*, *>)["kinds"] == types)
            project.providers.environmentVariable("VAULT_PROTOCOL_V1_STAGED_ROOT").orNull?.let { staged ->
                val published = JsonSlurper().parse(project.file(staged).resolve("protocol-v1-manifest.json")) as Map<*, *>
                check(published["protocolNamespace"] == "vv" && published["kinds"] == types)
            }
            val selected = mapOf(
                "valid-current-request" to "accepted", "wrong-account-request" to "binding_mismatch",
                "wrong-network-request" to "network_mismatch", "malformed-envelope" to "invalid_input",
            )
            val cases = (manifest["cases"] as List<*>).map { it as Map<*, *> }
            check(cases.size == selected.size && cases.map { it["name"] }.toSet() == selected.keys)
            fun digest(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes)
                .joinToString("") { "%02x".format(it) }
            selected.forEach { (name, expected) ->
                val item = cases.single { it["name"] == name }
                check(item.keys == setOf("name", "expectation", "kind", "wireType", "payloadBytes",
                    "payloadSha256", "frameCount", "maximumFrameBytes", "framesJsonBytes", "framesSha256"))
                check(item["expectation"] == expected && item["kind"] == requestType)
                check(item["wireType"] == if (name == "malformed-envelope") "raw-envelope" else "SigningRoundRequest")
                val dir = appFaultRoot.resolve("signer/$name")
                val payload = dir.resolve("payload.pb")
                val frames = dir.resolve("frames.json")
                check(payload.length() in 1..70L * 1024 && frames.length() in 1..256L * 1024)
                val bytes = payload.readBytes()
                check(item["payloadBytes"] == bytes.size && item["payloadSha256"] == digest(bytes))
                if (name == "valid-current-request") {
                    check(bytes.contentEquals(signing.resolve("base-ordinary-ironwood/rounds/000-request.pb").readBytes()))
                }
                val encoded = frames.readBytes()
                check(item["framesJsonBytes"] == encoded.size && item["framesSha256"] == digest(encoded))
                val parts = (JsonSlurper().parse(encoded) as List<*>).map { it as List<*> }
                check(parts.size in 2..128 && parts.size == item["frameCount"])
                check(parts.maxOf { it.size } == item["maximumFrameBytes"])
                parts.forEach { part ->
                    check(part.size <= 1568 && part.all { it is Int && it in 0..255 })
                    check(part.take(4) == listOf(8, 1, 16, 4))
                }
            }
            files.sync {
                from(appFaultRoot) {
                    include("manifest.json")
                    selected.keys.forEach { include("signer/$it/frames.json") }
                }
                into(output.dir("app-faults"))
            }
        }
        files.sync {
            from(seededWalletSource)
            into(output.dir("preseeded-wallet"))
        }
        files.sync {
            from(signingRoundSource)
            into(output.dir("signing-round-v1"))
        }
    }
}

// Published protocol inputs replace producer actions only in the test lane.
// A supplied but invalid root is an error; it never falls back to regeneration.
val protocolStagedRoot = providers.environmentVariable("VAULT_PROTOCOL_V1_STAGED_ROOT").orNull?.let {
    require(it.isNotBlank()) { "VAULT_PROTOCOL_V1_STAGED_ROOT is empty" }
    file(it).canonicalFile.also { root ->
        require(root.isDirectory && root.resolve("protocol-v1-manifest.json").isFile) {
            "Published protocol input root or manifest is missing"
        }
    }
}

fun Task.usePublishedProtocolInput(family: String, suffix: String = "", destination: () -> File) {
    val root = protocolStagedRoot ?: return
    val manifestFile = root.resolve("protocol-v1-manifest.json")
    val manifest = JsonSlurper().parse(manifestFile) as? Map<*, *>
        ?: throw GradleException("Invalid published protocol manifest")
    require(manifest["schema"] == "vizor.vault-protocol-fixtures.v1")
    val generation = manifest["generation"] as? Map<*, *>
        ?: throw GradleException("Missing coordinated generation record")
    require(generation["coordinatedPass"] == true && generation["syntheticPublicMaterialOnly"] == true)
    val families = manifest["families"] as? Map<*, *> ?: throw GradleException("Missing protocol families")
    val runtime = families["runtimeInputs"] as? Map<*, *> ?: throw GradleException("Missing runtime inputs")
    val base = runtime[family] as? String ?: throw GradleException("Missing runtime family: $family")
    val relative = if (suffix.isEmpty()) base else "$base/$suffix"
    val source = root.resolve(relative).canonicalFile
    require(!File(relative).isAbsolute && source.toPath().startsWith(root.toPath()) && source.isDirectory) {
        "Invalid published runtime family path"
    }
    val records = (manifest["files"] as? List<*>)?.map {
        it as? Map<*, *> ?: throw GradleException("Invalid published file record")
    }?.filter { (it["path"] as? String)?.startsWith("$relative/") == true }
        ?: throw GradleException("Missing published file inventory")
    require(records.isNotEmpty()) { "Published runtime family is empty: $relative" }
    outputs.upToDateWhen { false }
    inputs.file(manifestFile)
    inputs.dir(source)
    // Replace Exec/doFirst producer actions instead of invoking any generator.
    actions.clear()
    doLast {
        val names = records.map { record ->
            val path = record["path"] as String
            val input = root.resolve(path).canonicalFile
            require(input.toPath().startsWith(source.toPath()) && input.isFile)
            require(input.length() == (record["bytes"] as Number).toLong()) { "Published input size mismatch: $path" }
            val digest = MessageDigest.getInstance("SHA-256").digest(input.readBytes())
                .joinToString("") { "%02x".format(it) }
            require(digest == record["sha256"]) { "Published input hash mismatch: $path" }
            input.relativeTo(source).invariantSeparatorsPath
        }
        project.sync { from(source) { include(names) }; into(destination()) }
        logger.lifecycle("Copied ${names.size} published protocol inputs for $family$suffix")
    }
}

val e2eRequestQr = layout.buildDirectory.dir("generated/e2eRequestQr")
val e2eCompiledAccount = layout.buildDirectory.dir("generated/e2eCompiledAccount")
val e2eNativeProducerQr = layout.buildDirectory.dir("generated/e2eNativeProducerQr")
val e2eNativeCorpusQr = layout.buildDirectory.dir("generated/e2eNativeCorpusQr")
val e2eNativeImmediateQr = layout.buildDirectory.dir("generated/e2eNativeImmediateQr")
val e2eAppFaults = layout.buildDirectory.dir("generated/e2eAppFaults")
val e2eSigningRound = layout.buildDirectory.dir("generated/e2eSigningRound")
val fixtureTarget = rootProject.file("../..").resolve(
    providers.environmentVariable("CARGO_TARGET_DIR").orNull?.takeIf { it.isNotEmpty() } ?: "target"
)
val fixtureHost = fixtureTarget.resolve("debug/vault-test-host")
val roundPackager = fixtureTarget.resolve("debug/package_signing_round_app_e2e")
val buildVaultTestHost by tasks.registering(Exec::class) {
    workingDir = rootProject.file("../..")
    commandLine("cargo", "build", "--locked", "-p", "vizor-vault-test-host",
        "--target-dir", fixtureTarget.absolutePath,
        "--bin", "vault-test-host", "--bin", "package_signing_round_app_e2e")
}

// Always let Cargo refresh the binaries once. Gradle fingerprints the actual
// executables as well as the source and fixture inputs used at runtime.
tasks.withType<Exec>().configureEach {
    if (name.startsWith("generateE2e") && name != "generateE2eReceiveQr") {
        if (protocolStagedRoot == null) {
            dependsOn(buildVaultTestHost)
            inputs.file(if (name == "generateE2eSigningRound") roundPackager else fixtureHost)
            inputs.files(rootProject.file("../../Cargo.toml"), rootProject.file("../../Cargo.lock"))
            // Runtime fixture inputs are declared by each generator below.
            listOf("vizor-vault-protocol", "vizor-vault-core", "vizor-vault-store", "vizor-vault-test-host").forEach { crate ->
                inputs.dir(rootProject.file("../../crates/$crate"))
            }
        }
        outputs.upToDateWhen {
            protocolStagedRoot == null && providers.gradleProperty("vaultForceRegenerateFixtures").orNull != "true"
        }
    }
}

val nativeProducerProfiles = listOf(
    "maximum-no-change",
    "ordinary",
    "self-payment",
)
val generateE2eNativeProducerQr = nativeProducerProfiles.map { profile ->
    tasks.register<Exec>("generateE2eNativeProducerQr" + profile.split('-').joinToString("") { part ->
        part.replaceFirstChar(Char::uppercaseChar)
    }) {
        workingDir = rootProject.file("../..")
        commandLine(
            fixtureHost.absolutePath,
            "native-producer-request-qr-fixture", profile,
            e2eNativeProducerQr.get().dir(profile).asFile.absolutePath,
        )
        inputs.files(
            rootProject.file("../../fixtures/hash-domains-v1/native-producer-roundtrip/testnet-$profile/account-export.pb"),
            rootProject.file("../../fixtures/native-producer-roundtrip/testnet-$profile/manifest.json"),
            rootProject.file("../../fixtures/hash-domains-v1/native-producer-roundtrip/testnet-$profile/request.pb"),
        )
        usePublishedProtocolInput("nativeProducerQr", profile) { e2eNativeProducerQr.get().dir(profile).asFile }
        outputs.dir(e2eNativeProducerQr.map { it.dir(profile) })
    }
}
val nativeCorpusCases = listOf(
    "testnet-maximum-no-change",
    "testnet-ordinary",
    "testnet-self-payment",
    "mainnet-maximum-no-change",
    "mainnet-ordinary",
    "mainnet-self-payment",
)
val generateE2eNativeCorpusQr = nativeCorpusCases.map { case ->
    tasks.register<Exec>("generateE2eNativeCorpusQr" + case.split('-').joinToString("") { part ->
        part.replaceFirstChar(Char::uppercaseChar)
    }) {
        workingDir = rootProject.file("../..")
        doFirst {
            project.delete(e2eNativeCorpusQr.get().dir(case))
        }
        commandLine(
            fixtureHost.absolutePath,
            "native-corpus-request-qr-fixture", case,
            e2eNativeCorpusQr.get().dir(case).asFile.absolutePath,
        )
        inputs.files(
            rootProject.file("../../fixtures/hash-domains-v1/native-producer-roundtrip/$case/account-export.pb"),
            rootProject.file("../../fixtures/hash-domains-v1/native-producer-roundtrip/$case/request.pb"),
            rootProject.file("../../fixtures/native-producer-roundtrip/$case/manifest.json"),
        )
        usePublishedProtocolInput("nativeCorpusQr", case) { e2eNativeCorpusQr.get().dir(case).asFile }
        outputs.dir(e2eNativeCorpusQr.map { it.dir(case) })
    }
}
val nativeImmediateCases = listOf(
    "test-immediate-3",
    "test-immediate-17",
    "main-immediate-3",
    "main-immediate-17",
)
val generateE2eNativeImmediateQr = nativeImmediateCases.map { case ->
    tasks.register<Exec>("generateE2eNativeImmediateQr" + case.split('-').joinToString("") { part ->
        part.replaceFirstChar(Char::uppercaseChar)
    }) {
        workingDir = rootProject.file("../..")
        doFirst {
            project.delete(e2eNativeImmediateQr.get().dir(case))
        }
        commandLine(
            fixtureHost.absolutePath,
            "immediate-corpus-request-qr-fixture", case,
            e2eNativeImmediateQr.get().dir(case).asFile.absolutePath,
        )
        inputs.files(
            rootProject.file("../../fixtures/hash-domains-v1/native-immediate-producer/$case/request.pb"),
            rootProject.file("../../fixtures/hash-domains-v1/native-immediate-producer/$case/response.pb"),
            rootProject.file("../../fixtures/native-immediate-producer/INDEX.json"),
            rootProject.file("../../fixtures/native-immediate-producer/cases.json"),
            rootProject.file("../../fixtures/native-immediate-producer/$case/original.pczt"),
            rootProject.file("../../fixtures/native-immediate-producer/$case/request.pb"),
            rootProject.file("../../fixtures/native-immediate-producer/$case/response.pb"),
            rootProject.file("../../fixtures/native-immediate-producer/$case/review.json"),
            rootProject.file("../../fixtures/native-immediate-producer/$case/transaction.bin"),
        )
        usePublishedProtocolInput("nativeImmediateQr", case) { e2eNativeImmediateQr.get().dir(case).asFile }
        outputs.dir(e2eNativeImmediateQr.map { it.dir(case) })
    }
}
val generateE2eCompiledAccount by tasks.registering(Exec::class) {
    workingDir = rootProject.file("../..")
    commandLine(fixtureHost.absolutePath,
        "vault-compiled-account-fixture", e2eCompiledAccount.get().asFile.absolutePath)
    outputs.file(e2eCompiledAccount.map { it.file("compiled-account-export.pb") })
    usePublishedProtocolInput("compiledAccount") { e2eCompiledAccount.get().asFile }
}

// A local package emits both families. A coordinated stage supplies them separately.
val stageE2eAppFaults = protocolStagedRoot?.let {
    tasks.register("stageE2eAppFaults") {
        outputs.dir(e2eAppFaults)
        usePublishedProtocolInput("appFaults") { e2eAppFaults.get().asFile }
    }
}

val generateE2eSigningRound by tasks.registering(Exec::class) {
    workingDir = rootProject.file("../..")
    doFirst { project.delete(e2eSigningRound, e2eAppFaults) }
    commandLine(
        roundPackager.absolutePath, e2eSigningRound.get().asFile.absolutePath,
        e2eAppFaults.get().asFile.absolutePath,
    )
    if (protocolStagedRoot == null) outputs.dir(e2eAppFaults)
    inputs.dir(rootProject.file("../../fixtures/governance-bip39-v1"))
    inputs.dir(rootProject.file("../../fixtures/sapling-self-only"))
    outputs.dir(e2eSigningRound)
    usePublishedProtocolInput("signingRound") { e2eSigningRound.get().asFile }
}

val generateE2eRequestQr by tasks.registering(Exec::class) {
    workingDir = rootProject.file("../..")
    commandLine(fixtureHost.absolutePath,
        "vault-request-qr-fixture", e2eRequestQr.get().asFile.absolutePath)
    inputs.file(rootProject.file("../../fixtures/hash-domains-v1/native-vault/request.pb"))
    outputs.dir(e2eRequestQr)
    usePublishedProtocolInput("requestQr") { e2eRequestQr.get().asFile }
}

val generateE2eReceiveQr by tasks.registering(Exec::class) {
    dependsOn(generateE2eRequestQr)
    workingDir = rootProject.file("../..")
    commandLine("swift", rootProject.file("../../scripts/receive-address-qr.swift").absolutePath,
        rootProject.file("../../fixtures/hash-domains-v1/native-vault/receive-addresses.json").absolutePath,
        e2eRequestQr.get().asFile.absolutePath)
    inputs.files(rootProject.file("../../scripts/receive-address-qr.swift"),
        rootProject.file("../../fixtures/hash-domains-v1/native-vault/receive-addresses.json"))
    outputs.file(e2eRequestQr.map { it.file("receive-qr-decoded.json") })
    usePublishedProtocolInput("requestQr") { e2eRequestQr.get().asFile }
}

val seededWallet = layout.buildDirectory.dir("generated/seededWallet")
val packagePublicWallet by tasks.registering(Exec::class) {
    dependsOn(buildVaultTestHost)
    workingDir = rootProject.file("../..")
    commandLine(fixtureHost.absolutePath, "preseeded-e2e-wallet-fixture", seededWallet.get().asFile.absolutePath)
    inputs.file(fixtureHost)
    outputs.dir(seededWallet)
    outputs.upToDateWhen { providers.gradleProperty("vaultForceRegenerateFixtures").orNull != "true" }
}

val prepareE2eFixtures by tasks.registering(GenerateE2eAssets::class) {
    dependsOn(
        generateE2eReceiveQr,
        generateE2eCompiledAccount,
        *generateE2eNativeProducerQr.toTypedArray(),
        *generateE2eNativeCorpusQr.toTypedArray(),
        *generateE2eNativeImmediateQr.toTypedArray(),
        generateE2eSigningRound,
    )
    source.set(rootProject.file("../../fixtures/hash-domains-v1/native-vault"))
    compiledAccountSource.set(e2eCompiledAccount)
    nativeProducerSource.set(rootProject.file("../../fixtures/hash-domains-v1/native-producer-roundtrip"))
    nativeProducerQrSource.set(e2eNativeProducerQr)
    retainedProducerSource.set(rootProject.file("../../fixtures/native-producer-roundtrip"))
    nativeCorpusQrSource.set(e2eNativeCorpusQr)
    nativeImmediateQrSource.set(e2eNativeImmediateQr)
    stageE2eAppFaults?.let { dependsOn(it) }
    appFaultSource.set(e2eAppFaults)
    dependsOn(packagePublicWallet)
    seededWalletSource.set(seededWallet)
    signingRoundSource.set(e2eSigningRound)
    requestQr.set(e2eRequestQr)
    output.set(layout.buildDirectory.dir("generated/e2eAssets"))
}
androidComponents.onVariants(androidComponents.selector().withBuildType("e2e")) { variant ->
    variant.sources.assets?.addGeneratedSourceDirectory(prepareE2eFixtures, GenerateE2eAssets::output)
}

tasks.withType<Test>().matching { it.name == "testE2eUnitTest" }.configureEach {
    dependsOn("assembleE2e")
    systemProperty("vault.camera.targetApk", layout.buildDirectory.file("outputs/apk/e2e/app-e2e.apk").get().asFile.absolutePath)
    systemProperty("vault.camera.fixtureRoot", rootProject.file("../../fixtures/hash-domains-v1/native-vault").absolutePath)
}

abstract class GenerateIntakeBudgetAssets : DefaultTask() {
    @get:OutputDirectory abstract val output: DirectoryProperty
    @get:Inject abstract val exec: ExecOperations
    @get:Inject abstract val files: FileSystemOperations
    @TaskAction fun generate() {
        val outputRoot = output.get().asFile
        files.delete { delete(outputRoot) }
        check(outputRoot.mkdirs())
        exec.exec {
            workingDir = project.rootProject.file("../..")
            commandLine("cargo", "run", "--locked", "-p", "vizor-vault-test-host", "--",
                "intake-budget-fixtures", outputRoot.resolve("intake-budgets").absolutePath)
        }
    }
}
if (intakeBudgetE2e.get()) {
    val generateIntakeBudgetAssets by tasks.registering(GenerateIntakeBudgetAssets::class) {
        inputs.files(rootProject.file("../../crates/vizor-vault-test-host/src/intake_budget_fixture.rs"))
        output.set(layout.buildDirectory.dir("generated/intakeBudgetAssets"))
        usePublishedProtocolInput("intakeBudgets") { output.get().asFile.resolve("intake-budgets") }
        outputs.upToDateWhen { false }
    }
    androidComponents.onVariants(androidComponents.selector().withBuildType("e2e")) { variant ->
        variant.sources.assets?.addGeneratedSourceDirectory(generateIntakeBudgetAssets, GenerateIntakeBudgetAssets::output)
    }
}

abstract class GenerateByteBoundaryAssets : DefaultTask() {
    @get:OutputDirectory abstract val output: DirectoryProperty
    @get:Inject abstract val exec: ExecOperations
    @get:Inject abstract val files: FileSystemOperations
    @TaskAction fun generate() {
        val outputRoot = output.get().asFile
        files.delete { delete(outputRoot) }
        check(outputRoot.mkdirs())
        exec.exec {
            workingDir = project.rootProject.file("../..")
            commandLine("cargo", "run", "--locked", "-p", "vizor-vault-test-host", "--",
                "byte-boundary-fixtures", outputRoot.resolve("byte-boundaries").absolutePath)
        }
    }
}
if (byteBoundaryE2e.get()) {
    val generateByteBoundaryAssets by tasks.registering(GenerateByteBoundaryAssets::class) {
        inputs.files(rootProject.file("../../crates/vizor-vault-test-host/src/byte_boundary_fixture.rs"))
        output.set(layout.buildDirectory.dir("generated/byteBoundaryAssets"))
        usePublishedProtocolInput("byteBoundaries") { output.get().asFile.resolve("byte-boundaries") }
        outputs.upToDateWhen { false }
    }
    androidComponents.onVariants(androidComponents.selector().withBuildType("e2e")) { variant ->
        variant.sources.assets?.addGeneratedSourceDirectory(generateByteBoundaryAssets, GenerateByteBoundaryAssets::output)
    }
}

abstract class GenerateSourcePartBoundaryAssets : DefaultTask() {
    @get:OutputDirectory abstract val output: DirectoryProperty
    @get:Inject abstract val exec: ExecOperations
    @get:Inject abstract val files: FileSystemOperations

    @TaskAction fun generate() {
        val outputRoot = output.get().asFile
        files.delete { delete(outputRoot) }
        check(outputRoot.mkdirs())
        val destination = outputRoot.resolve("source-part-boundary")
        exec.exec {
            workingDir = project.rootProject.file("../..")
            commandLine(
                "cargo", "run", "--locked", "-p", "vizor-vault-test-host", "--",
                "source-part-boundary-fixtures", destination.absolutePath,
            )
        }
    }
}

if (sourcePartBoundaryE2e.get()) {
    val generateSourcePartBoundaryAssets by tasks.registering(GenerateSourcePartBoundaryAssets::class) {
        inputs.files(
            rootProject.file("../../crates/vizor-vault-test-host/src/transport_boundary_fixture.rs"),
            rootProject.file("../../crates/vizor-vault-test-host/src/ufvk_round_measurement.rs"),
            rootProject.file("../../fixtures/signing-round-v1/testnet/base-owned-transparent-two-round/account-export.pb"),
        )
        output.set(layout.buildDirectory.dir("generated/sourcePartBoundaryAssets"))
        usePublishedProtocolInput("sourcePartBoundary") { output.get().asFile.resolve("source-part-boundary") }
        outputs.upToDateWhen { false }
    }
    androidComponents.onVariants(androidComponents.selector().withBuildType("e2e")) { variant ->
        variant.sources.assets?.addGeneratedSourceDirectory(
            generateSourcePartBoundaryAssets,
            GenerateSourcePartBoundaryAssets::output,
        )
    }
}

val buildVaultMobileNative by tasks.registering(Exec::class) {
    group = "build"
    description = "Builds the arm64 Android vault_mobile native library."
    workingDir = rootProject.file("../..")
    commandLine(
        "bash",
        rootProject.file("../../scripts/build-mobile-native.sh").absolutePath,
        "android",
    )
    outputs.file(layout.projectDirectory.file("src/main/jniLibs/arm64-v8a/libvault_mobile.so"))
    // The script delegates incremental work to Cargo. Always execute it so a
    // changed Rust source cannot be hidden behind a stale copied .so output.
    outputs.upToDateWhen { false }
}

// Resource-backed JVM tests consume the merged assets also written by Flutter.
tasks.matching { it.name == "packageDebugUnitTestForUnitTest" }.configureEach {
    dependsOn("copyFlutterAssetsDebug")
}
tasks.matching { it.name == "packageE2eUnitTestForUnitTest" }.configureEach {
    dependsOn("copyFlutterAssetsE2e")
}

tasks.named("preBuild").configure {
    dependsOn(buildVaultMobileNative)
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
    implementation("io.github.zxing-cpp:android") { version { strictly("3.1.1") } }
    if (nativeE2e.get()) androidTestImplementation("junit:junit:4.13.2")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.robolectric:robolectric:4.17")
}

// Filter the variant's private copy. Host builds can add other shader targets to the generated tree.
val sceneFilter = rootProject.file("../../scripts/filter-scene-assets.dart")
val flutterSdkPath = Properties().apply {
    rootProject.file("local.properties").inputStream().use { load(it) }
}.getProperty("flutter.sdk")
tasks.withType<com.flutter.gradle.tasks.CopyFlutterAssetsTask>().configureEach {
    inputs.file(sceneFilter)
    doLast {
        val assets = destinationDir.get().dir("flutter_assets").asFile
        val process = ProcessBuilder(
            "$flutterSdkPath/bin/cache/dart-sdk/bin/dart",
            "--packages=$flutterSdkPath/packages/flutter_tools/.dart_tool/package_config.json",
            sceneFilter.absolutePath, "android", assets.absolutePath,
        ).inheritIO().start()
        check(process.waitFor() == 0) { "Flutter asset filtering failed" }
    }
}
