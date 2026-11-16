package com.chainapsis.seal

import android.graphics.Bitmap
import android.os.Handler
import android.os.Looper
import android.os.Bundle
import androidx.camera.view.PreviewView
import java.nio.file.Files
import java.nio.file.Path
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.file.StandardCopyOption
import java.nio.file.StandardOpenOption
import java.util.concurrent.Executors
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import javax.crypto.spec.SecretKeySpec

// This entire source set is excluded from production Release. Its bounded system-
// Keystore lane may admit an emulator's observed software key only after asserting
// that the unchanged product policy rejects it; it makes no hardware claim. R3 also
// permits native-only ephemeral Created drafts; their randomly generated words must
// never leave native memory.
internal data class E2ECameraRuntimeObservation(
    val lastFragment: String?,
    val closed: Boolean,
    val analyzing: Boolean,
    val runtime: org.json.JSONObject,
)

internal enum class AppFaultScenario(val wireName: String, val fixtureName: String) {
    VALID_A_REVIEW_CANCEL("valid_a_review_cancel", "valid-current-request"),
    WRONG_ACCOUNT("wrong_account_request", "wrong-account-request"),
    WRONG_NETWORK("wrong_network_request", "wrong-network-request"),
    MALFORMED_INPUT("malformed_input", "malformed-envelope");

    companion object {
        fun parse(value: String?): AppFaultScenario? = value?.let { requested ->
            entries.singleOrNull { it.wireName == requested }
                ?: error("Unsupported app-fault scenario")
        }
    }
}

internal enum class SourcePartBoundaryScenario(val wireName: String, val fixtureName: String) {
    AT_SOURCE_LIMIT("at_source_limit", "at-source-limit"),
    OVER_SOURCE_LIMIT("over_source_limit", "over-source-limit"),
    RECOVERY_REQUEST("recovery_request", "recovery-request");

    companion object {
        fun parse(value: String?): SourcePartBoundaryScenario? = value?.let { requested ->
            entries.singleOrNull { it.wireName == requested }
                ?: error("Unsupported source-part boundary scenario")
        }
    }
}

internal enum class SigningFaultScenario(val wireName: String) {
    CAMERA_PERMISSION_DENIED("camera_permission_denied"),
    REVIEW_AUTH_DENIED("review_auth_denied"),
    SIGN_AUTH_DENIED("sign_auth_denied"),
    BACKGROUND_HELD_SIGN_COMPLETION("background_held_sign_completion"),
    EXPIRED_HELD_SIGN_COMPLETION("expired_held_sign_completion"),
    CUSTODY_MISSING_AT_SIGN("custody_missing_at_sign"),
    CUSTODY_CORRUPT_AT_SIGN("custody_corrupt_at_sign"),
    RESPONSE_RENDER_REJECTED("response_render_rejected"),
    CONSUMED_LEASE_REPLAY("consumed_lease_replay");

    companion object {
        fun parse(value: String?): SigningFaultScenario? = value?.let { requested ->
            entries.singleOrNull { it.wireName == requested }
                ?: error("Unsupported signing-fault scenario")
        }
    }
}

internal enum class E2EProtectedStage { REVIEW, SIGN }

internal class E2ESigningFaultControl {
    val reviewKeyLoadAttempts = AtomicInteger()
    val signKeyLoadAttempts = AtomicInteger()
    val reviewSeedReadsSucceeded = AtomicInteger()
    val signSeedReadsSucceeded = AtomicInteger()
    val reviewNativeCalls = AtomicInteger()
    val reviewNativeSuccesses = AtomicInteger()
    val signNativeCalls = AtomicInteger()
    val signNativeSuccesses = AtomicInteger()
    val finishResponsesHeld = AtomicInteger()
    val finishResponsesReleased = AtomicInteger()
    val finishResponsesDiscardedLate = AtomicInteger()
    val renderFaultsInjected = AtomicInteger()
    val oldCompletionDispatched = AtomicInteger()
    private val stage = AtomicReference<E2EProtectedStage?>()
    private val finishReturned = CountDownLatch(1)
    private val releaseFinish = CountDownLatch(1)
    private val finishDeliveryPending = AtomicBoolean()
    private val events = mutableListOf<String>()
    @Volatile var replayStatus: Int? = null
    @Volatile var replayResponseBytes: Int? = null
    @Volatile var heldPhase: Int? = null
    @Volatile var heldNativeRemainingMs: Int? = null
    @Volatile var heldAtElapsedMs: Long? = null
    @Volatile var releasedAtElapsedMs: Long? = null

    @Synchronized fun record(event: String) { events.add(event) }
    @Synchronized fun eventSnapshot(): org.json.JSONArray = org.json.JSONArray(events.toList())

    fun setStage(value: E2EProtectedStage) {
        stage.set(value)
        record(if (value == E2EProtectedStage.REVIEW) "reviewStage" else "signStage")
    }

    fun keyLoadAttempt() {
        when (checkNotNull(stage.get()) { "Protected stage was not selected" }) {
            E2EProtectedStage.REVIEW -> reviewKeyLoadAttempts.incrementAndGet()
            E2EProtectedStage.SIGN -> signKeyLoadAttempts.incrementAndGet()
        }
        record(if (stage.get() == E2EProtectedStage.REVIEW) "reviewKeyLoadAttempt" else "signKeyLoadAttempt")
    }

    fun reviewNative(packet: ByteArray) {
        reviewSeedReadsSucceeded.incrementAndGet()
        reviewNativeCalls.incrementAndGet()
        val success = packet.size > 4 && ByteBuffer.wrap(packet).int == 0
        if (success) reviewNativeSuccesses.incrementAndGet()
        record(if (success) "reviewNativeSuccess" else "reviewNativeFailure")
    }

    fun signNative(packet: ByteArray) {
        signNativeCalls.incrementAndGet()
        val success = packet.size > 4 && ByteBuffer.wrap(packet).int == 0
        if (success) signNativeSuccesses.incrementAndGet()
        record(if (success) "signNativeSuccess" else "signNativeFailure")
    }

    fun firstSignSeedRead() {
        check(signSeedReadsSucceeded.compareAndSet(0, 1))
        record("signSeedReadSucceeded")
    }

    fun holdSuccessfulFinish(lease: ByteArray) {
        val phasePacket = NativeBridge.spendPhase(lease)
        try {
            check(phasePacket.size == 12 && ByteBuffer.wrap(phasePacket).int == 0)
            val source = ByteBuffer.wrap(phasePacket)
            source.int
            heldPhase = source.int
            heldNativeRemainingMs = source.int
            check(heldPhase == 8 && checkNotNull(heldNativeRemainingMs) > 0)
        } finally { phasePacket.fill(0) }
        heldAtElapsedMs = android.os.SystemClock.elapsedRealtime()
        finishResponsesHeld.incrementAndGet()
        record("finishResponseHeld")
        finishReturned.countDown()
        check(releaseFinish.await(170, TimeUnit.SECONDS)) { "Signing-fault hold release timed out" }
        releasedAtElapsedMs = android.os.SystemClock.elapsedRealtime()
        finishResponsesReleased.incrementAndGet()
        record("finishResponseReleased")
        check(finishDeliveryPending.compareAndSet(false, true))
    }

    fun awaitFinishHeld(timeoutMs: Long): Boolean = finishReturned.await(timeoutMs, TimeUnit.MILLISECONDS)
    fun releaseHeldFinish() = releaseFinish.countDown()
    fun markLateDiscardAtDelivery(): Boolean {
        if (!finishDeliveryPending.compareAndSet(true, false)) return false
        finishResponsesDiscardedLate.incrementAndGet()
        record("finishResponseDiscardedLate")
        return true
    }

    fun snapshot(): org.json.JSONObject = org.json.JSONObject()
        .put("reviewKeyLoadAttempts", reviewKeyLoadAttempts.get())
        .put("signKeyLoadAttempts", signKeyLoadAttempts.get())
        .put("reviewSeedReadsSucceeded", reviewSeedReadsSucceeded.get())
        .put("signSeedReadsSucceeded", signSeedReadsSucceeded.get())
        .put("reviewNativeCalls", reviewNativeCalls.get())
        .put("reviewNativeSuccesses", reviewNativeSuccesses.get())
        .put("signNativeCalls", signNativeCalls.get())
        .put("signNativeSuccesses", signNativeSuccesses.get())
        .put("finishResponsesHeld", finishResponsesHeld.get())
        .put("finishResponsesReleased", finishResponsesReleased.get())
        .put("finishResponsesDiscardedLate", finishResponsesDiscardedLate.get())
        .put("renderFaultsInjected", renderFaultsInjected.get())
        .put("oldCompletionDispatched", oldCompletionDispatched.get())
        .put("replayStatus", replayStatus ?: org.json.JSONObject.NULL)
        .put("replayResponseBytes", replayResponseBytes ?: org.json.JSONObject.NULL)
        .put("heldPhase", heldPhase ?: org.json.JSONObject.NULL)
        .put("heldNativeRemainingMs", heldNativeRemainingMs ?: org.json.JSONObject.NULL)
        .put("heldElapsedMs", heldAtElapsedMs?.let { start ->
            (releasedAtElapsedMs ?: android.os.SystemClock.elapsedRealtime()) - start
        } ?: org.json.JSONObject.NULL)
        .put("events", eventSnapshot())
}

internal class E2EAppFaultCounters {
    val cameraStarts = AtomicInteger()
    val cameraStops = AtomicInteger()
    val deliveredFrames = AtomicInteger()
    val reviewNativeCalls = AtomicInteger()
    val reviewProtectedReads = AtomicInteger()
    val signProtectedReads = AtomicInteger()
    val finishCalls = AtomicInteger()
    val renderCalls = AtomicInteger()

    fun reset() {
        listOf(
            cameraStarts, cameraStops, deliveredFrames, reviewNativeCalls, reviewProtectedReads,
            signProtectedReads, finishCalls, renderCalls,
        ).forEach { it.set(0) }
    }
}

internal class E2EVaultKeys(
    private val path: Path,
    private val onProtectedRead: () -> Unit = {},
) : MultiWalletRootKeys {
    var cleanupNoop = false
    @Volatile var beforeRemoval: (() -> Unit)? = null
    private val observation = VaultKeyObservation(
        apiLevel = 36,
        securityLevel = 2,
        keySize = 256,
        purposes = 3,
        blockModes = setOf("GCM"),
        encryptionPaddings = setOf("NoPadding"),
        generated = true,
        nonExportable = true,
        authenticationRequired = false,
        authenticationTypes = 0,
        authenticationValiditySeconds = -1,
        hardwareAuthentication = false,
        onBodyReuse = false,
    )
    override fun contains() = Files.exists(path)
    override fun observationForInventory(): VaultKeyObservation { check(contains()); return observation }
    override fun observationForInventory(form: AndroidVaultStorageForm): VaultKeyObservation {
        check(containsExactly(form))
        return observation
    }
    private fun key() = VaultWrappingKey(SecretKeySpec(ByteArray(32) { 0x35 }, "AES"), observation)
    override fun load(): VaultWrappingKey {
        protectedReads.incrementAndGet()
        onProtectedRead()
        check(contains())
        return key()
    }
    override fun generate(profile: AndroidVaultProfile): VaultWrappingKey {
        check(profile == AndroidVaultProfile.STRONGBOX && !contains())
        Files.createDirectories(path.parent)
        Files.write(path, byteArrayOf(1))
        creations.incrementAndGet()
        return key()
    }
    override fun deleteCreated(key: VaultWrappingKey) { if (!cleanupNoop) Files.deleteIfExists(path) }
    override fun deleteFixed() {
        beforeRemoval?.invoke()
        Files.deleteIfExists(path)
        syncVaultDirectory(path.parent)
        removals.incrementAndGet()
    }
    override fun requireAbsent() {
        try {
            Files.readAttributes(path, java.nio.file.attribute.BasicFileAttributes::class.java, java.nio.file.LinkOption.NOFOLLOW_LINKS)
            error("Synthetic key remains")
        } catch (_: java.nio.file.NoSuchFileException) { }
    }
    companion object {
        val protectedReads = java.util.concurrent.atomic.AtomicInteger()
        val removals = java.util.concurrent.atomic.AtomicInteger()
        val creations = java.util.concurrent.atomic.AtomicInteger()
    }
}

/** Test-only presenter for the production PIN overlay. It observes only lifecycle
 * events; the public fixture PIN is entered by instrumentation through real keys. */
internal class E2EWalletPasscodePresenter(private val activity: E2EMainActivity) : WalletPasscodePresenter {
    var overlay: WalletPasscodeOverlay? = null
        private set
    private var sequence = 0
    private val events = mutableListOf<org.json.JSONObject>()
    private var savedSigningSuccess: (() -> Unit)? = null
    @Synchronized fun snapshot() = org.json.JSONArray(events.map { org.json.JSONObject(it.toString()) })
    @Synchronized fun resetEvidence() { sequence = 0; events.clear(); savedSigningSuccess = null }
    @Synchronized private fun record(sequence: Int, event: String, source: String? = null) {
        val value = org.json.JSONObject().put("sequence", sequence).put("event", event)
        if (source != null) value.put("source", source)
        events.add(value)
    }
    override fun present(
        attempt: (ByteArray, (Result<ByteArray?>) -> Unit) -> Unit,
        completed: (Result<ByteArray?>) -> Unit,
    ): AutoCloseable {
        val current = synchronized(this) { ++sequence }
        record(current, "presented")
        lateinit var exact: WalletPasscodeOverlay
        exact = WalletPasscodeOverlay(
            activity = activity,
            purpose = WalletPasscodePurpose.REAUTHORIZE,
            attempt = attempt,
            cancelAccepted = { done -> done(Result.success(Unit)) },
            completed = { result ->
                record(current, "resolved", if (result.isSuccess) "passcode" else "cancel")
                if (overlay === exact) overlay = null
                val deliver = { completed(result) }
                if (result.isSuccess &&
                    activity.signingFaultScenario == SigningFaultScenario.BACKGROUND_HELD_SIGN_COMPLETION) {
                    synchronized(this) {
                        check(savedSigningSuccess == null)
                        savedSigningSuccess = deliver
                    }
                } else deliver()
            },
        )
        overlay = exact
        exact.present(activity.findViewById(android.R.id.content))
        return AutoCloseable {
            exact.close()
            if (overlay === exact && !exact.isShown) overlay = null
        }
    }

    fun dispatchSavedSigningSuccess(): Boolean {
        val callback = synchronized(this) { savedSigningSuccess.also { savedSigningSuccess = null } }
            ?: return false
        callback()
        activity.signingFaultControl.oldCompletionDispatched.incrementAndGet()
        activity.signingFaultControl.record("oldSigningCompletionDispatched")
        return true
    }
}

private class E2EVaultScheduler(private val activity: E2EMainActivity) : VaultScheduler {
    private val handler = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    override fun now() = android.os.SystemClock.elapsedRealtime()
    override fun requireMain() { check(Looper.myLooper() == Looper.getMainLooper()) }
    override fun worker(body: () -> Unit) { worker.execute(body) }
    override fun main(body: () -> Unit) { handler.post {
        body()
        activity.signingFaultControl.markLateDiscardAtDelivery()
    } }
    override fun timeout(milliseconds: Long, body: () -> Unit): AutoCloseable {
        val runnable = Runnable(body)
        handler.postDelayed(runnable, milliseconds)
        return AutoCloseable { handler.removeCallbacks(runnable) }
    }
}

internal class E2EPairingBoundaryDiagnostic {
    private var exportStatus: Int? = null
    private var exportLength: Int? = null
    private var renderStatus: Int? = null
    private var renderLength: Int? = null
    private var displayDtoValid: Boolean? = null
    private var failureCode: VaultFailureCode? = null
    private var failureType: String? = null
    private var failureStage: String? = null

    private fun status(packet: ByteArray): Int? =
        packet.takeIf { it.size >= Int.SIZE_BYTES }?.let { ByteBuffer.wrap(it, 0, Int.SIZE_BYTES).int }

    private fun packetFailure(packet: ByteArray, display: Boolean): VaultFailureCode? {
        val maximum = if (display) 4 + 96 * 1024 else 4 + 70 * 1024
        if (packet.size !in 4..maximum) return VaultFailureCode.NATIVE
        return when (status(packet)) {
            0 -> if (packet.size == 4) VaultFailureCode.NATIVE else null
            5 -> VaultFailureCode.EXPIRED
            11, 12 -> if (display) VaultFailureCode.NATIVE else VaultFailureCode.NETWORK_MISMATCH
            else -> VaultFailureCode.NATIVE
        }
    }

    private fun recordFailure(stage: String, error: Throwable) {
        failureCode = (error as? VaultFailure)?.code ?: VaultFailureCode.NATIVE
        failureType = error.javaClass.simpleName.take(80)
        failureStage = stage
    }

    private fun recordPacketFailure(stage: String, code: VaultFailureCode) {
        failureCode = code
        failureType = VaultFailure::class.java.simpleName
        failureStage = stage
    }

    @Synchronized fun exportPacket(packet: ByteArray) {
        exportStatus = status(packet)
        exportLength = packet.size
        renderStatus = null
        renderLength = null
        displayDtoValid = null
        failureCode = null
        failureType = null
        failureStage = null
        packetFailure(packet, display = false)?.let { recordPacketFailure("export_packet", it) }
    }

    @Synchronized fun exportFailure(error: Throwable) {
        exportStatus = null
        exportLength = null
        renderStatus = null
        renderLength = null
        displayDtoValid = null
        recordFailure("export_jni", error)
    }

    @Synchronized fun renderPacket(packet: ByteArray) {
        renderStatus = status(packet)
        renderLength = packet.size
        val packetFailure = packetFailure(packet, display = true)
        if (packetFailure != null) {
            displayDtoValid = null
            recordPacketFailure("render_packet", packetFailure)
            return
        }
        var display: ByteArray? = null
        try {
            display = consumeNativeAccountDisplayPacket(packet.copyOf())
            displayDtoValid = true
        } catch (error: Throwable) {
            displayDtoValid = false
            recordFailure("display_dto", error)
        } finally { display?.fill(0) }
    }

    @Synchronized fun renderFailure(error: Throwable) {
        renderStatus = null
        renderLength = null
        displayDtoValid = null
        recordFailure("render_jni", error)
    }

    @Synchronized fun report(instrumentationStage: String, error: Throwable): org.json.JSONObject =
        org.json.JSONObject()
            .put("schema", "seal.android-pairing-boundary-diagnostic.v1")
            .put("exportPacketStatus", exportStatus ?: org.json.JSONObject.NULL)
            .put("exportPacketLength", exportLength ?: org.json.JSONObject.NULL)
            .put("renderPacketStatus", renderStatus ?: org.json.JSONObject.NULL)
            .put("renderPacketLength", renderLength ?: org.json.JSONObject.NULL)
            .put("displayDtoValid", displayDtoValid ?: org.json.JSONObject.NULL)
            .put("boundaryFailureCode", failureCode?.name ?: org.json.JSONObject.NULL)
            .put("boundaryFailureType", failureType ?: org.json.JSONObject.NULL)
            .put("boundaryFailureStage", failureStage ?: org.json.JSONObject.NULL)
            .put("instrumentationFailureCode", (error as? VaultFailure)?.code?.name ?: org.json.JSONObject.NULL)
            .put("instrumentationFailureType", error.javaClass.simpleName.take(80))
            .put("instrumentationFailureStage", instrumentationStage.substringBefore(" / expected=").take(160))
}

/**
 * Test-source-only relay for one unfunded, randomly generated dice wallet.
 * It retains only native word indices in this isolated app process so the UI
 * can answer the backup challenge and later re-enter the same words. Nothing
 * is returned through a channel, logged, serialized, captured or persisted.
 */
internal class E2EDirectDiceWordRelay {
    private var words: ByteArray? = null
    private var dictionary: List<String>? = null
    var nativeDiceCreates = 0
        private set
    var nativeWordPackets = 0
        private set
    var matchingRestores = 0
        private set
    var generatedCreates = 0
        private set
    val backupChecks = mutableListOf<Pair<Int, Int>>()

    fun wrap(direct: RecoveryNative, observeBackup: Boolean = false): RecoveryNative = object : RecoveryNative by direct {
        override fun dictionary(): ByteArray = direct.dictionary().also(::captureDictionary)

        override fun create(): ByteArray {
            if (observeBackup) clear()
            return direct.create().also { packet ->
                if (observeBackup && isSuccessPacket(packet, 32)) generatedCreates++
            }
        }

        override fun checkConfirmation(token: ByteArray, answers: ByteArray): Long =
            direct.checkConfirmation(token, answers).also { result ->
                if (observeBackup) {
                    val status = (result ushr 32).toInt()
                    backupChecks.add(status to (result and 0xffffffffL).toInt())
                    if (status == 25) clear()
                }
            }

        override fun createDice(): ByteArray = direct.createDice().also { packet ->
            if (isSuccessPacket(packet, 32)) nativeDiceCreates++
        }

        override fun words(token: ByteArray): ByteArray = direct.words(token).also { packet ->
            if (!isSuccessPacket(packet, 48)) return@also
            val captured = packet.copyOfRange(4, packet.size)
            words?.fill(0)
            words = captured
            nativeWordPackets++
        }

        override fun restore(indices: ByteArray): ByteArray {
            if (observeBackup) {
                clear()
                return direct.restore(indices)
            }
            val retained = words ?: error("Dice recovery words are unavailable")
            check(indices.contentEquals(retained))
            return direct.restore(indices).also { packet ->
                if (isSuccessPacket(packet, 32)) matchingRestores++
            }
        }

        override fun abort(token: ByteArray): Int = try { direct.abort(token) }
            finally { if (observeBackup) clear() }

        override fun reset(): Boolean = try { direct.reset() }
            finally { if (observeBackup) clear() }
    }

    fun withWordAt(position: Int, action: (String) -> Unit) {
        withWordAt(position, false, action)
    }

    fun withWordAt(position: Int, wrong: Boolean, action: (String) -> Unit) {
        val retained = words ?: error("Dice recovery words are unavailable")
        val publicDictionary = dictionary ?: error("Dictionary is unavailable")
        check(position in 0 until 24 && retained.size == 48)
        val offset = position * 2
        val index = ((retained[offset].toInt() and 255) shl 8) or (retained[offset + 1].toInt() and 255)
        check(index in publicDictionary.indices)
        action(publicDictionary[if (wrong) (index + 1) % 2048 else index])
    }

    fun hasWords(): Boolean = words?.size == 48

    fun clear() {
        words?.fill(0)
        words = null
    }

    private fun captureDictionary(packet: ByteArray) {
        if (dictionary != null || packet.size !in 5..(4 + 20 * 1024) || ByteBuffer.wrap(packet).int != 0) return
        val publicWords = packet.copyOfRange(4, packet.size).toString(Charsets.US_ASCII)
            .trimEnd('\n').split('\n')
        check(publicWords.size == 2048)
        dictionary = publicWords
    }

    private fun isSuccessPacket(packet: ByteArray, expected: Int): Boolean =
        packet.size == 4 + expected && ByteBuffer.wrap(packet).int == 0
}

class E2EMainActivity : MainActivity() {
    internal val flowMotionMode by lazy { intent.getBooleanExtra("vaultFlowMotionCapture", false) }
    private var flowMotionCreates = 0
    internal val creationMode by lazy { intent.getBooleanExtra("vaultCreationMode", false) }
    internal val multiWalletStoreMode by lazy {
        intent.getBooleanExtra("vaultMultiWalletStoreMode", false)
    }
    internal val actualSystemStoreMode by lazy {
        intent.getBooleanExtra("vaultActualSystemStoreMode", false)
    }
    private val actualSystemAlias by lazy {
        val namespace = checkNotNull(intent.getStringExtra("vaultE2ERootNamespace"))
        require(namespace.matches(Regex("[a-z0-9-]{1,80}")))
        "com.chainapsis.seal.e2e.$namespace"
    }
    internal val actualSystemKeys by lazy {
        check(actualSystemStoreMode)
        SystemVaultKeys(actualSystemAlias)
    }
    internal val directDiceLane by lazy { intent.getBooleanExtra("vaultDirectDiceLane", false) }
    internal val walkthroughR3 by lazy { intent.getBooleanExtra("vaultWalkthroughR3", false) }
    private val directDiceRelay = E2EDirectDiceWordRelay()
    internal val creationModeLaunches = AtomicInteger()
    internal val nativePublicDraftRestores = AtomicInteger()
    internal val nativeProductionCreates = AtomicInteger()
    internal val creationModeStoreCommits = AtomicInteger()
    private val multiWalletCommandEvents = java.util.Collections.synchronizedList(
        mutableListOf<String>()
    )
    internal fun multiWalletCommandSnapshot(): List<String> = synchronized(multiWalletCommandEvents) {
        multiWalletCommandEvents.toList()
    }
    internal val appFaultScenario by lazy { AppFaultScenario.parse(intent.getStringExtra("vaultAppFaultScenario")) }
    internal val sourcePartBoundaryScenario by lazy {
        SourcePartBoundaryScenario.parse(intent.getStringExtra("vaultSourcePartBoundaryScenario"))
    }
    internal val intakeBudgetInput by lazy {
        intent.getStringExtra("vaultIntakeBudgetScenario")?.let { E2EIntakeBudgetInput.parse(assets, it) }
    }
    internal val intakeBudgetCapture by lazy { intakeBudgetInput?.let(::E2EIntakeBudgetCapture) }
    internal val byteBoundaryInput by lazy {
        intent.getStringExtra("vaultByteBoundaryScenario")?.let { E2EByteBoundaryInput.parse(assets, it) }
    }
    internal val byteBoundaryCapture by lazy { byteBoundaryInput?.let(::E2EByteBoundaryCapture) }
    internal val hasBoundaryDiagnostics get() =
        appFaultScenario != null || sourcePartBoundaryScenario != null || intakeBudgetInput != null || byteBoundaryInput != null
    internal val signingFaultScenario by lazy {
        SigningFaultScenario.parse(intent.getStringExtra("vaultSigningFaultScenario"))
    }
    internal val signingFaultControl = E2ESigningFaultControl()
    internal val appFaultCounters = E2EAppFaultCounters()
    internal val requestCaptures = E2EReviewCaptures()
    internal val previewHandoffEvidence = E2EPreviewHandoffEvidence()
    internal val addressCaptures = E2EAddressCaptures()
    internal val sharedSpendStops = E2ESharedSpendStops()
    internal val pairingBoundaryDiagnostic = E2EPairingBoundaryDiagnostic()
    internal val productionCameraFactorySelected = AtomicBoolean()
    internal val productionCameraViewCount = AtomicInteger()
    private val productionCameraHandles = mutableListOf<String>()
    private var productionCameraView: io.flutter.plugin.platform.PlatformView? = null
    private val productionCameraEvents = mutableListOf<org.json.JSONObject>()
    private var productionCameraEventOrdinal = 0
    private var productionCameraStateSource: androidx.lifecycle.LiveData<androidx.camera.core.CameraState>? = null
    private var productionCameraStateObserver: androidx.lifecycle.Observer<androidx.camera.core.CameraState>? = null
    private var productionStreamSource: androidx.lifecycle.LiveData<PreviewView.StreamState>? = null
    private var productionStreamObserver: androidx.lifecycle.Observer<PreviewView.StreamState>? = null
    private var productionHostObserverAttached = false
    private var productionTransitionSampling = false
    private val productionCameraMain = Handler(Looper.getMainLooper())
    private val appFaultCameraLock = Any()
    private var appFaultRetiredCamera: Pair<CameraAdmission, String>? = null
    private var appFaultReplacementCamera: CameraAdmission? = null
    private val appFaultPauseReplacementFrames = AtomicBoolean()
    @Volatile internal var recoveryNativeOverride: RecoveryNative? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        appFaultScenario
        sourcePartBoundaryScenario
        intakeBudgetInput
        signingFaultScenario
        if (creationMode) creationModeLaunches.incrementAndGet()
        super.onCreate(savedInstanceState)
    }

    override fun onDestroy() {
        productionCameraMain.removeCallbacks(productionTransitionSampler)
        productionCameraStateObserver?.let { productionCameraStateSource?.removeObserver(it) }
        productionStreamObserver?.let { productionStreamSource?.removeObserver(it) }
        directDiceRelay.clear()
        super.onDestroy()
    }

    override fun onStop() {
        super.onStop()
        if (walkthroughR3) directDiceRelay.clear()
    }

    internal override fun createRecoveryNative(resetIfOwned: () -> Boolean): RecoveryNative {
        if (flowMotionMode) {
            check(!walkthroughR3 && !creationMode && !directDiceLane)
            val direct = DirectRecoveryNative(resetIfOwned)
            // Review-video fixture only. The CREATE UI uses a publicly known
            // restored draft; generated-backup correctness is not asserted.
            var expected = intArrayOf(0, 0, 102)
            return object : RecoveryNative by direct {
                override fun create(): ByteArray {
                    val second = flowMotionCreates++ > 0
                    val checksum = java.security.MessageDigest.getInstance("SHA-256")
                        .digest(ByteArray(32) { if (second) 0xff.toByte() else 0 })[0].toInt() and 255
                    val last = (if (second) 7 shl 8 else 0) or checksum
                    expected = intArrayOf(if (second) 2047 else 0, if (second) 2047 else 0, last)
                    val words = ByteArray(48)
                    java.nio.ByteBuffer.wrap(words).also { out ->
                        repeat(23) { out.putShort((if (second) 2047 else 0).toShort()) }
                        out.putShort(last.toShort())
                    }
                    return try { direct.restore(words) } finally { words.fill(0) }
                }
                override fun challenge(token: ByteArray) = byteArrayOf(0, 0, 0, 0, 0, 11, 23)
                override fun checkConfirmation(token: ByteArray, answers: ByteArray): Long {
                    check(answers.size == 6)
                    val input = java.nio.ByteBuffer.wrap(answers)
                    return if (expected.all { input.short.toInt() and 65535 == it }) 2L else (24L shl 32) or 2L
                }
            }
        }
        if (walkthroughR3) check(recoveryNativeOverride == null && !creationMode && !directDiceLane)
        recoveryNativeOverride?.let { return it }
        val direct = DirectRecoveryNative(resetIfOwned)
        if (walkthroughR3) return directDiceRelay.wrap(direct, observeBackup = true)
        if (directDiceLane) return directDiceRelay.wrap(direct)
        if (!creationMode) return direct
        return object : RecoveryNative by direct {
            override fun create(): ByteArray {
                nativePublicDraftRestores.incrementAndGet()
                val publicMnemonicIndices = ByteArray(48).also { it[it.lastIndex] = 102 }
                return try {
                    direct.restore(publicMnemonicIndices)
                } finally {
                    publicMnemonicIndices.fill(0)
                }
            }
        }
    }

    internal fun answerDirectDiceConfirmation(): Int {
        check(directDiceLane && directDiceRelay.hasWords())
        val title = e2eViews(window.decorView).filterIsInstance<android.widget.TextView>()
            .single { it.id == R.id.vault_native_recovery_title }.text.toString()
        check(title.matches(Regex("Enter word [0-9]+")))
        val position = title.substringAfterLast(' ').toInt() - 1
        directDiceRelay.withWordAt(position, ::enterDirectDiceWord)
        return position + 1
    }

    internal fun enterDirectDiceRestoreWord(position: Int) {
        check(directDiceLane && directDiceRelay.hasWords())
        val title = e2eViews(window.decorView).filterIsInstance<android.widget.TextView>()
            .single { it.id == R.id.vault_native_recovery_title }.text.toString()
        check(title.matches(Regex("Enter word [0-9]+ of 24")))
        check(title == "Enter word ${position + 1} of 24")
        directDiceRelay.withWordAt(position, ::enterDirectDiceWord)
    }

    internal fun clearDirectDiceWords() = directDiceRelay.clear()
    internal fun hasDirectDiceWords() = directDiceRelay.hasWords()
    internal fun directDiceCounters() = intArrayOf(
        directDiceRelay.nativeDiceCreates,
        directDiceRelay.nativeWordPackets,
        directDiceRelay.matchingRestores,
    )

    // The callback stays in this native test process. Never serialize its word.
    internal fun answerWalkthroughConfirmation(wrong: Boolean, enter: (String) -> Unit) {
        check(walkthroughR3 && directDiceRelay.hasWords())
        val overlay = e2eViews(window.decorView).filterIsInstance<AndroidRecoveryOverlay>()
            .single { it.isShown }
        val title = e2eViews(overlay).filterIsInstance<android.widget.TextView>()
            .single { it.isShown && it.id == R.id.vault_native_recovery_title &&
                it.text.toString().matches(Regex("Enter word [0-9]+")) }.text.toString()
        directDiceRelay.withWordAt(title.substringAfterLast(' ').toInt() - 1, wrong, enter)
    }

    internal fun walkthroughBackupChecks(): List<Pair<Int, Int>> = directDiceRelay.backupChecks.toList()
    internal fun walkthroughGeneratedCreates(): Int = directDiceRelay.generatedCreates

    // Metadata only: never inspect a word, token, cipher, payload or callback value.
    internal fun walkthroughRecoveryDiagnostic(): org.json.JSONObject {
        check(walkthroughR3 && Looper.myLooper() == Looper.getMainLooper())
        val overlays = e2eViews(window.decorView).filterIsInstance<AndroidRecoveryOverlay>().toList()
        val authDelegate = walkthroughField(this, E2EMainActivity::class.java, "testAuth\$delegate") as Lazy<*>
        val auth = if (authDelegate.isInitialized()) authDelegate.value as E2EWalletPasscodePresenter else null
        val state = org.json.JSONObject().put("overlayCount", overlays.size)
            .put("syntheticAuthInitialized", auth != null)
            .put("passcodeOverlayShowing", auth?.overlay?.isShown == true)
            .put("processCleanupFault", AndroidVaultStorageGate.process.hasCleanupFault)
            .put("activityRecoveryFault", walkthroughField(this, MainActivity::class.java, "recoveryFault") as Boolean)
            .put("activityWindowFocus", hasWindowFocus())
            .put("nativeForeground", walkthroughField(this, MainActivity::class.java, "isForeground") as Boolean)
        val events = auth?.snapshot() ?: org.json.JSONArray()
        val safeEvents = org.json.JSONArray()
        repeat(minOf(events.length(), 8)) { index ->
            val event = events.getJSONObject(index)
            val name = event.optString("event")
            val source = event.optString("source")
            val sequence = event.optInt("sequence", -1)
            safeEvents.put(org.json.JSONObject()
                .put("sequence", if (sequence in 1..128) sequence else org.json.JSONObject.NULL)
                .put("event", if (name in setOf("presented", "resolved", "lateIgnored")) name else "unrecognized")
                .put("source", if (!event.has("source")) org.json.JSONObject.NULL
                    else if (source in setOf("allow", "delayedAllow", "deny", "cancel", "background")) source else "unrecognized"))
        }
        state.put("syntheticAuthEvents", safeEvents).put("syntheticAuthEventCount", events.length())
            .put("syntheticAuthEventsTruncated", events.length() > 8)
        val recovery = recoveryResult
        state.put("recoveryResultKind", if (recovery == null) "not_observed" else if (recovery.isSuccess) "success" else "failure")
            .put("recoveryFailureCode", (recovery?.exceptionOrNull() as? VaultFailure)?.code?.name ?: org.json.JSONObject.NULL)
        val overlay = overlays.singleOrNull()
        state.put("overlayMetadataCollected", overlay != null)
        if (overlay != null) {
            val session = walkthroughField(overlay, AndroidRecoveryOverlay::class.java, "session") as AndroidRecoverySession
            val submission = checkNotNull(walkthroughField(overlay, AndroidRecoveryOverlay::class.java, "submission"))
            state.put("overlayClosed", walkthroughField(overlay, AndroidRecoveryOverlay::class.java, "closed") as Boolean)
                .put("sessionPhase", session.phase.name)
                .put("retryActionPresent", walkthroughField(overlay, AndroidRecoveryOverlay::class.java, "authenticationRetryAction") != null)
                .put("retryReason", (walkthroughField(overlay, AndroidRecoveryOverlay::class.java, "authenticationRetryReason") as? VaultFailureCode)?.name ?: org.json.JSONObject.NULL)
                .put("submissionOwnsCustody", walkthroughField(submission, AndroidRecoverySubmission::class.java, "ownsCustody") as Boolean)
                .put("submissionClosing", walkthroughField(submission, AndroidRecoverySubmission::class.java, "closing") as Boolean)
                .put("submissionDelivered", walkthroughField(submission, AndroidRecoverySubmission::class.java, "delivered") as Boolean)
        }
        val coordinatorDelegate = walkthroughField(this, MainActivity::class.java, "nativeVault\$delegate") as Lazy<*>
        state.put("nativeCoordinatorInitialized", coordinatorDelegate.isInitialized())
        if (!coordinatorDelegate.isInitialized()) return state
        val coordinator = coordinatorDelegate.value as AndroidVaultCoordinator
        state.put("nativeBusy", coordinator.isBusy).put("nativeCleanupFault", coordinator.hasCleanupFault)
        val operation = walkthroughField(coordinator, AndroidVaultCoordinator::class.java, "operation")
        state.put("operationPresent", operation != null)
        if (operation != null) {
            state.put("operationPhase", (walkthroughField(operation, operation.javaClass, "phase") as Enum<*>).name)
                .put("promptPresent", walkthroughField(operation, operation.javaClass, "prompt") != null)
        }
        state.put("phoneCredentialHandoffPresent", false)
        val sharedDelegate = walkthroughField(this, MainActivity::class.java, "sharedSpends\$delegate") as Lazy<*>
        state.put("sharedSpendInitialized", sharedDelegate.isInitialized())
        if (sharedDelegate.isInitialized()) {
            val shared = sharedDelegate.value as AndroidSharedSpendCoordinator
            val round = signingRoundRuntimeDiagnostic()
            state.put("sharedSpendOwnerPresent", shared.hasOwner)
                .put("sharedSpendCleanupFault", shared.hasCleanupFault)
            for (name in listOf("ownerPresent", "stagePresent", "reviewPresent", "responsePresent")) {
                state.put("round_" + name, round.getBoolean(name))
            }
        }
        return state
    }

    internal fun walkthroughPostCleanupReady(): Boolean {
        check(walkthroughR3 && Looper.myLooper() == Looper.getMainLooper())
        val coordinatorDelegate = walkthroughField(this, MainActivity::class.java, "nativeVault\$delegate") as Lazy<*>
        if (!coordinatorDelegate.isInitialized()) return false
        val coordinator = coordinatorDelegate.value as AndroidVaultCoordinator
        return e2eViews(window.decorView).none { it is AndroidRecoveryOverlay || it is NativeSecretWordCell } &&
            !hasDirectDiceWords() && !coordinator.isBusy && !coordinator.hasCleanupFault &&
            !AndroidVaultStorageGate.process.hasCleanupFault &&
            AndroidVaultStorageGate.process.observationTicket() != null &&
            !(walkthroughField(this, MainActivity::class.java, "recoveryFault") as Boolean)
    }

    private fun walkthroughField(owner: Any, type: Class<*>, name: String): Any? =
        type.getDeclaredField(name).apply { isAccessible = true }.get(owner)

    private fun enterDirectDiceWord(word: String) {
        check(word.isNotEmpty() && word.all { it in 'a'..'z' })
        word.forEach { letter -> check(e2eTestOnlyKeyboardKey(letter).performClick()) }
        val suggestion = e2eViews(window.decorView).filterIsInstance<android.widget.Button>()
            .single { it.id == R.id.vault_native_recovery_suggestion_0 }
        check(suggestion.text.toString() == word)
        check(suggestion.isEnabled && suggestion.performClick())
    }

    // Production recovery uses the OS IME. This excluded legacy harness keeps
    // a closed expectation for its retired app-owned key controls so a missing
    // control fails instead of falling back to visible text.
    private fun e2eTestOnlyKeyboardKey(letter: Char): android.view.View {
        val id = when (letter) {
            'a' -> R.id.vault_test_recovery_key_a
            'b' -> R.id.vault_test_recovery_key_b
            'c' -> R.id.vault_test_recovery_key_c
            'd' -> R.id.vault_test_recovery_key_d
            'e' -> R.id.vault_test_recovery_key_e
            'f' -> R.id.vault_test_recovery_key_f
            'g' -> R.id.vault_test_recovery_key_g
            'h' -> R.id.vault_test_recovery_key_h
            'i' -> R.id.vault_test_recovery_key_i
            'j' -> R.id.vault_test_recovery_key_j
            'k' -> R.id.vault_test_recovery_key_k
            'l' -> R.id.vault_test_recovery_key_l
            'm' -> R.id.vault_test_recovery_key_m
            'n' -> R.id.vault_test_recovery_key_n
            'o' -> R.id.vault_test_recovery_key_o
            'p' -> R.id.vault_test_recovery_key_p
            'q' -> R.id.vault_test_recovery_key_q
            'r' -> R.id.vault_test_recovery_key_r
            's' -> R.id.vault_test_recovery_key_s
            't' -> R.id.vault_test_recovery_key_t
            'u' -> R.id.vault_test_recovery_key_u
            'v' -> R.id.vault_test_recovery_key_v
            'w' -> R.id.vault_test_recovery_key_w
            'x' -> R.id.vault_test_recovery_key_x
            'y' -> R.id.vault_test_recovery_key_y
            'z' -> R.id.vault_test_recovery_key_z
            else -> error("Recovery test keys are limited to lowercase ASCII")
        }
        return e2eViews(window.decorView).single { it.id == id }.also { key ->
            check(key.isClickable && key.isEnabled && key is android.widget.TextView)
            check((key as android.widget.TextView).text.toString() == letter.toString())
        }
    }

    private fun e2eViews(root: android.view.View): Sequence<android.view.View> = sequence {
        yield(root)
        if (root is android.view.ViewGroup) repeat(root.childCount) { yieldAll(e2eViews(root.getChildAt(it))) }
    }
    internal override fun createQrCameraViewFactory(
        messenger: io.flutter.plugin.common.BinaryMessenger,
    ): io.flutter.plugin.platform.PlatformViewFactory {
        if (!intent.getBooleanExtra("vaultCameraPath", false)) {
            return E2EReviewQrViewFactory(this, messenger, requestCaptures)
        }
        productionCameraFactorySelected.set(true)
        val production = super.createQrCameraViewFactory(messenger)
        return object : io.flutter.plugin.platform.PlatformViewFactory(
            io.flutter.plugin.common.StandardMessageCodec.INSTANCE,
        ) {
            override fun create(context: android.content.Context, viewId: Int, args: Any?): io.flutter.plugin.platform.PlatformView {
                val values = args as? Map<*, *> ?: error("Missing production camera arguments")
                val handle = values["handle"] as? String ?: error("Missing production camera handle")
                check(values.size == 1 && handle.length == 64 && handle.all { it in '0'..'9' || it in 'a'..'f' })
                synchronized(productionCameraHandles) {
                    check(productionCameraHandles.isEmpty())
                    productionCameraHandles += handle
                }
                productionCameraViewCount.incrementAndGet()
                return production.create(context, viewId, args).also { delegated ->
                    synchronized(productionCameraHandles) {
                        check(productionCameraView == null)
                        productionCameraView = delegated
                    }
                    observeProductionCamera(delegated)
                }
            }
        }
    }

    internal fun productionCameraHandle(): String = synchronized(productionCameraHandles) {
        productionCameraHandles.single()
    }

    internal fun registerAppFaultCamera(admission: CameraAdmission, fixtureFrame: String) {
        check(appFaultScenario != null)
        synchronized(appFaultCameraLock) {
            val retired = appFaultRetiredCamera
            if (retired == null) {
                check(!appFaultPauseReplacementFrames.get())
                appFaultRetiredCamera = admission to fixtureFrame
            } else {
                check(appFaultPauseReplacementFrames.get())
                check(appFaultReplacementCamera == null)
                check(admission.token != retired.first.token && admission.handle != retired.first.handle)
                check(!isCameraActive(retired.first))
                appFaultReplacementCamera = admission
            }
        }
    }

    internal fun pauseAppFaultReplacementFrames() {
        check(appFaultScenario != null)
        synchronized(appFaultCameraLock) {
            check(appFaultRetiredCamera != null && appFaultReplacementCamera == null)
            appFaultPauseReplacementFrames.set(true)
        }
    }

    internal fun shouldPauseAppFaultFrames(): Boolean = appFaultPauseReplacementFrames.get()

    internal fun hasActiveAppFaultReplacementCamera(): Boolean = synchronized(appFaultCameraLock) {
        appFaultReplacementCamera?.let(::isCameraActive) == true
    }

    internal fun dispatchRetiredAppFaultCameraFrame(): org.json.JSONObject {
        val (retired, fixtureFrame, replacement) = synchronized(appFaultCameraLock) {
            val old = checkNotNull(appFaultRetiredCamera)
            Triple(old.first, old.second, checkNotNull(appFaultReplacementCamera))
        }
        val before = appFaultRuntimeDiagnostic()
        val replacementWasActive = isCameraActive(replacement) &&
            replacement.handle != retired.handle &&
            before.getInt("requestOwnersAfter") == 1 && before.getInt("cameraOwnersAfter") == 1
        check(!isCameraActive(retired))
        val payload = checkNotNull(
            CameraFramePolicy.nativePayload(retired.purpose, retired.handle, fixtureFrame),
        )
        val response = try {
            dispatchCameraFrame(retired, payload)
        } finally {
            payload.fill(0)
        }
        val staleCallbackAccepted = response != null
        response?.fill(0)
        val after = appFaultRuntimeDiagnostic()
        val replacementOwnerPreserved = replacementWasActive &&
            isCameraActive(replacement) &&
            after.getInt("requestOwnersAfter") == 1 && after.getInt("cameraOwnersAfter") == 1
        return org.json.JSONObject()
            .put("callbackKind", "native_camera_frame")
            .put("staleCallbackAccepted", staleCallbackAccepted)
            .put("replacementOwnerPreserved", replacementOwnerPreserved)
    }

    private fun productionCameraField(delegated: io.flutter.plugin.platform.PlatformView, name: String) =
        delegated.javaClass.getDeclaredField(name).apply { isAccessible = true }

    private fun recordProductionCameraEvent(name: String, detail: String? = null) {
        synchronized(productionCameraHandles) {
            if (productionCameraEvents.any { it.getString("name") == name }) return
            productionCameraEventOrdinal++
            productionCameraEvents += org.json.JSONObject()
                .put("ordinal", productionCameraEventOrdinal)
                .put("name", name)
                .put("detail", detail ?: org.json.JSONObject.NULL)
        }
    }

    private fun observeProductionCamera(delegated: io.flutter.plugin.platform.PlatformView) {
        check(Looper.myLooper() == Looper.getMainLooper())
        val previewView = productionCameraField(delegated, "previewView").get(delegated) as PreviewView
        if (!productionHostObserverAttached) {
            (delegated.view as android.view.ViewGroup).setOnHierarchyChangeListener(
                object : android.view.ViewGroup.OnHierarchyChangeListener {
                    override fun onChildViewAdded(parent: android.view.View?, child: android.view.View?) = Unit
                    override fun onChildViewRemoved(parent: android.view.View?, child: android.view.View?) {
                        if (child === previewView) recordProductionCameraEvent("presentationHostReleased")
                    }
                },
            )
            productionHostObserverAttached = true
        }
        if (productionStreamSource == null) {
            val source = previewView.previewStreamState
            val observer = androidx.lifecycle.Observer<PreviewView.StreamState> { state ->
                if (state == PreviewView.StreamState.STREAMING) {
                    recordProductionCameraEvent("cameraXPreviewStreaming", state.name)
                }
            }
            productionStreamSource = source
            productionStreamObserver = observer
            source.observeForever(observer)
        }
        val camera = productionCameraField(delegated, "camera").get(delegated) as? androidx.camera.core.Camera
            ?: return
        val source = camera.cameraInfo.cameraState
        if (productionCameraStateSource == null) {
            val observer = androidx.lifecycle.Observer<androidx.camera.core.CameraState> { state ->
                when (state.type) {
                    androidx.camera.core.CameraState.Type.OPEN ->
                        recordProductionCameraEvent("cameraXOpen", state.type.name)
                    androidx.camera.core.CameraState.Type.CLOSING -> {
                        recordProductionCameraEvent("cameraXClosing", state.type.name)
                        beginProductionTransitionSampling()
                    }
                    androidx.camera.core.CameraState.Type.CLOSED -> {
                        recordProductionCameraEvent("cameraXClosed", state.type.name)
                        beginProductionTransitionSampling()
                    }
                    else -> Unit
                }
            }
            productionCameraStateSource = source
            productionCameraStateObserver = observer
            source.observeForever(observer)
        } else check(productionCameraStateSource === source)
    }

    private fun beginProductionTransitionSampling() {
        if (productionTransitionSampling) return
        productionTransitionSampling = true
        productionCameraMain.postAtFrontOfQueue(productionTransitionSampler)
    }

    private val productionTransitionSampler = object : Runnable {
        override fun run() {
            val delegated = synchronized(productionCameraHandles) { productionCameraView } ?: return
            val record = productionCameraField(delegated, "captureRecord").get(delegated) as? ScanCaptureRecord
                ?: return
            val gate = checkNotNull(ScanCaptureRecord::class.java.getDeclaredField("gate")
                .apply { isAccessible = true }.get(record))
            fun recordFlag(name: String): Boolean = synchronized(gate) {
                ScanCaptureRecord::class.java.getDeclaredField(name)
                    .apply { isAccessible = true }.getBoolean(record)
            }
            if (recordFlag("unbound")) recordProductionCameraEvent("captureRecordUnbound")
            if (recordFlag("cameraClosed")) recordProductionCameraEvent("captureRecordCameraClosed")
            if (recordFlag("channelRetired") && recordFlag("captureUseClosed") && record.closedAndDrained) {
                recordProductionCameraEvent("captureRecordAppWorkDrained")
            }
            if (record.presentationReleased) {
                recordProductionCameraEvent("captureRecordPresentationReleased")
                productionTransitionSampling = false
            } else productionCameraMain.postDelayed(this, 1)
        }
    }

    // CameraX 1.6.2 PreviewView exposes a read-only bitmap snapshot. The
    // excluded public-fixture lane uses it only for one bounded diagnostic.
    internal fun cameraPreviewSnapshot(): Bitmap? = synchronized(productionCameraHandles) {
        productionCameraView
    }?.let { delegated ->
        (productionCameraField(delegated, "previewView").get(delegated) as PreviewView).bitmap
    }

    internal fun cameraRuntimeObservation(): E2ECameraRuntimeObservation? = synchronized(productionCameraHandles) {
        productionCameraView
    }?.let { delegated ->
        observeProductionCamera(delegated)
        fun field(name: String) = productionCameraField(delegated, name)
        val analyzing = (field("analyzing").get(delegated) as AtomicBoolean).get()
        val view = field("previewView").get(delegated) as PreviewView
        val camera = field("camera").get(delegated) as? androidx.camera.core.Camera
        val admission = field("admission").get(delegated) as? CameraAdmission
        val runtime = org.json.JSONObject()
            .put("startRequested", field("startRequested").getBoolean(delegated))
            .put("admissionActive", admission?.let(::isCameraActive) ?: false)
            .put("providerBound", field("cameraProvider").get(delegated) != null)
            .put("previewBound", field("preview").get(delegated) != null)
            .put("analysisBound", field("analysis").get(delegated) != null)
            .put("cameraState", camera?.cameraInfo?.cameraState?.value?.type?.name ?: "ABSENT")
            .put("streamState", view.previewStreamState.value?.name ?: "ABSENT")
            .put("lifecycleState", lifecycle.currentState.name)
            .put("viewAttached", view.isAttachedToWindow)
            .put("viewShown", view.isShown)
            .put("viewWidth", view.width)
            .put("viewHeight", view.height)
            .put("viewVisibility", view.visibility)
            .put("windowVisibility", view.windowVisibility)
            .put("childType", view.getChildAt(0)?.javaClass?.simpleName ?: "ABSENT")
        E2ECameraRuntimeObservation(
            lastFragment = field("lastFragment").get(delegated) as? String,
            closed = field("closed").getBoolean(delegated),
            analyzing = analyzing,
            runtime = runtime,
        )
    }

    internal fun productionCameraTransferEvidence(): org.json.JSONObject {
        check(Looper.myLooper() == Looper.getMainLooper())
        val delegated = synchronized(productionCameraHandles) { productionCameraView }
            ?: return org.json.JSONObject().put("available", false)
        observeProductionCamera(delegated)
        fun field(name: String) = productionCameraField(delegated, name)
        val record = checkNotNull(field("captureRecord").get(delegated) as? ScanCaptureRecord)
        val source = record.source
        val binding = record.selectedBinding
        val gate = checkNotNull(ScanCaptureRecord::class.java.getDeclaredField("gate")
            .apply { isAccessible = true }.get(record))
        fun recordFlag(name: String) = synchronized(gate) {
            ScanCaptureRecord::class.java.getDeclaredField(name)
                .apply { isAccessible = true }.getBoolean(record)
        }
        val previewView = field("previewView").get(delegated) as PreviewView
        val host = delegated.view as android.view.ViewGroup
        val events = synchronized(productionCameraHandles) {
            org.json.JSONArray(productionCameraEvents.map { org.json.JSONObject(it.toString()) })
        }
        val debtValues = synchronized(gate) {
            (ScanCaptureRecord::class.java.getDeclaredField("debts")
                .apply { isAccessible = true }.get(record) as IntArray).copyOf()
        }
        val mailbox = record.selectedMailbox
        val mailboxStatus = if (binding == null) org.json.JSONObject.NULL else
            mailbox?.read(binding, android.os.SystemClock.elapsedRealtime())?.get("status")
                ?: org.json.JSONObject.NULL
        fun mailboxField(name: String): Any? = mailbox?.let { current -> synchronized(current) {
            current.javaClass.getDeclaredField(name).apply { isAccessible = true }.get(current)
        } }
        return org.json.JSONObject()
            .put("schema", "vizor.sm25.production-camera-x-transfer.v1")
            .put("provenance", "production-camera-x")
            .put("syntheticCameraEvidence", false)
            .put("available", true)
            .put("productionViewClass", delegated.javaClass.name)
            .put("viewCount", productionCameraViewCount.get())
            .put("sourcePurpose", source.admission.purpose.name)
            .put("sourceHandle", source.handle)
            .put("sourceToken", source.admission.token)
            .put("sourceViewId", source.admission.viewId)
            .put("sourceGeneration", source.admission.generation)
            .put("selectedHandle", binding?.handle ?: org.json.JSONObject.NULL)
            .put("selectedPurpose", binding?.purpose?.name ?: org.json.JSONObject.NULL)
            .put("selectedToken", binding?.captureToken ?: org.json.JSONObject.NULL)
            .put("selectedViewId", binding?.viewId ?: org.json.JSONObject.NULL)
            .put("selectedGeneration", binding?.captureGeneration ?: org.json.JSONObject.NULL)
            .put("samePhysicalCapture", binding != null &&
                binding.captureToken == source.admission.token && binding.viewId == source.admission.viewId &&
                binding.captureGeneration == source.admission.generation)
            .put("consumerEpoch", binding?.consumerEpoch ?: org.json.JSONObject.NULL)
            .put("cameraXEvents", events)
            .put("captureDebts", org.json.JSONObject().also { debt ->
                ScanCaptureDebt.entries.forEach { kind -> debt.put(kind.name, debtValues[kind.ordinal]) }
            })
            .put("selectedMailboxStatus", mailboxStatus)
            .put("selectedMailboxRevision", mailboxField("revision") ?: org.json.JSONObject.NULL)
            .put("selectedMailboxPhase", mailboxField("phase") ?: org.json.JSONObject.NULL)
            .put("selectedMailboxConsumed", mailboxField("consumed") ?: org.json.JSONObject.NULL)
            .put("selectedMailboxRetired", mailboxField("retired") ?: org.json.JSONObject.NULL)
            .put("admissionActive", isCameraActive(source.admission))
            .put("unboundObserved", recordFlag("unbound"))
            .put("cameraClosedObserved", recordFlag("cameraClosed"))
            .put("channelRetired", recordFlag("channelRetired"))
            .put("captureUseClosed", recordFlag("captureUseClosed"))
            .put("appWorkDrained", recordFlag("appDrainDispatched"))
            .put("closedAndDrained", record.closedAndDrained)
            .put("presentationReleased", record.presentationReleased)
            .put("providerBound", field("cameraProvider").get(delegated) != null)
            .put("previewBound", field("preview").get(delegated) != null)
            .put("analysisBound", field("analysis").get(delegated) != null)
            .put("hostChildCount", host.childCount)
            .put("streamState", previewView.previewStreamState.value?.name ?: "ABSENT")
    }

    // The production camera result is retained by MainActivity's native review
    // owner. This excluded adapter takes one bounded read-only copy so the
    // instrumentation can bind the sensor-decoded review to public fixtures.
    internal fun cameraReviewBindingSnapshot(): ByteArray? {
        val delegateField = MainActivity::class.java.getDeclaredField("reviewScans\$delegate").apply {
            isAccessible = true
        }
        val reviewScans = (delegateField.get(this) as Lazy<*>).value ?: return null
        val operationField = reviewScans.javaClass.getDeclaredField("operation").apply { isAccessible = true }
        val operation = operationField.get(reviewScans) ?: return null
        val bindingField = operation.javaClass.getDeclaredField("binding").apply { isAccessible = true }
        val binding = bindingField.get(operation) ?: return null
        val bytesField = binding.javaClass.getDeclaredField("bytes").apply { isAccessible = true }
        val bytes = bytesField.get(binding) as? ByteArray ?: return null
        return bytes.takeIf { it.size == 128 }?.copyOf()
    }

    internal fun hasCameraReviewOwner(): Boolean {
        val delegateField = MainActivity::class.java.getDeclaredField("reviewScans\$delegate").apply {
            isAccessible = true
        }
        val reviewScans = (delegateField.get(this) as Lazy<*>).value ?: return false
        return reviewScans.javaClass.getDeclaredField("operation").let {
            it.isAccessible = true
            it.get(reviewScans) != null
        }
    }

    internal fun sharedSpendFrameSnapshot(): org.json.JSONObject? {
        val delegate = MainActivity::class.java.getDeclaredField("sharedSpends\$delegate").apply {
            isAccessible = true
        }.get(this) as Lazy<*>
        val coordinator = delegate.value ?: return null
        val operation = coordinator.javaClass.getDeclaredField("operation").apply { isAccessible = true }
            .get(coordinator) ?: return null
        val frames = operation.javaClass.getDeclaredField("frames").apply { isAccessible = true }
            .get(operation) as? List<*> ?: return null
        return org.json.JSONObject().put("version", 1).put("frames", org.json.JSONArray(frames.map { frame ->
            checkNotNull(frame)
            fun value(name: String) = frame.javaClass.getDeclaredField(name).apply { isAccessible = true }.get(frame)
            org.json.JSONObject().put("index", value("index")).put("count", value("count"))
                .put("size", value("size")).put("modules", value("modules"))
        }))
    }

    internal fun signingRoundFrameSnapshot(completion: (Result<org.json.JSONObject?>) -> Unit) {
        try {
            val delegate = MainActivity::class.java.getDeclaredField("sharedSpends\$delegate").apply {
                isAccessible = true
            }.get(this) as Lazy<*>
            val coordinator = delegate.value ?: return completion(Result.success(null))
            val rounds = coordinator.javaClass.getDeclaredField("rounds").apply { isAccessible = true }
                .get(coordinator) as AndroidSigningRoundAdapter
            fun field(owner: Any, name: String): Any? = owner.javaClass.getDeclaredField(name)
                .apply { isAccessible = true }.get(owner)
            val operation = field(rounds, "operation") ?: return completion(Result.success(null))
            val response = field(operation, "response") ?: return completion(Result.success(null))
            val id = field(operation, "id") as String
            val display = field(response, "displayId") as? String ?: return completion(Result.success(null))
            val metadata = field(response, "metadata") as? RoundResponseMetadata ?: return completion(Result.success(null))
            check(metadata.frameCount in 1..32)
            val scopeField = MainActivity::class.java.getDeclaredField("nativeScope").apply { isAccessible = true }
            val scope = checkNotNull(scopeField.get(this))
            check(field(scope, "kind").toString() == "SHARED_SPEND" && field(scope, "id") == id)
            val owner = field(scope, "owner") as AndroidVaultStorageGate.Owner
            val frames = org.json.JSONArray()
            fun request(index: Int) {
                val use = try { owner.acquireUse() } catch (failure: Throwable) {
                    completion(Result.failure(failure)); return
                }
                rounds.frame(id, display, index, use, {
                    scopeField.get(this) === scope && field(scope, "id") == id && owner.isCurrent
                }) { outcome ->
                    val copied = outcome.mapCatching { frame ->
                        check(frame.index == index && frame.count == metadata.frameCount)
                        frames.put(org.json.JSONObject().put("index", frame.index).put("count", frame.count)
                            .put("size", frame.size).put("modules", frame.modules.toString(Charsets.US_ASCII)))
                    }
                    copied.onFailure { completion(Result.failure(it)) }.onSuccess {
                        // The production frame's Main callback must return and
                        // erase its borrowed matrix before requesting another.
                        Handler(Looper.getMainLooper()).post {
                            if (index + 1 == metadata.frameCount) {
                                completion(Result.success(org.json.JSONObject().put("version", 1).put("frames", frames)))
                            } else request(index + 1)
                        }
                    }
                }
            }
            request(0)
        } catch (failure: Throwable) { completion(Result.failure(failure)) }
    }

    /** Read only the already admitted review's public facts in this excluded lane. */
    internal fun signingRoundReviewSnapshot(): Map<String, Any?> {
        val delegate = MainActivity::class.java.getDeclaredField("sharedSpends\$delegate").apply {
            isAccessible = true
        }.get(this) as Lazy<*>
        val coordinator = delegate.value as AndroidSharedSpendCoordinator
        fun field(owner: Any, name: String): Any = owner.javaClass.getDeclaredField(name).apply {
            isAccessible = true
        }.get(owner) ?: error("Missing admitted signing-round $name")
        val rounds = field(coordinator, "rounds")
        val review = field(field(rounds, "operation"), "review")
        val handle = (field(review, "handle") as ByteArray).copyOf()
        val binding = (field(review, "binding") as ByteArray).copyOf()
        try {
            val packet = NativeBridge.vaultRoundReview(handle)
            try {
                check(packet.size in 77..(256 * 1024 + 76))
                val header = ByteBuffer.wrap(packet)
                check(header.int == 0)
                check(ByteArray(32).also(header::get).contentEquals(handle))
                check(ByteArray(32).also(header::get).contentEquals(binding))
                val now = android.os.SystemClock.elapsedRealtime()
                val lifetime = field(review, "lifetime") as AndroidQrLifetime
                check(lifetime.failure(now) == null)
                check(lifetime.tightened(header.int, header.int, now) != null)
                fun decoded(value: Any?): Any? = when (value) {
                    org.json.JSONObject.NULL -> null
                    is org.json.JSONObject -> value.keys().asSequence().associateWith { decoded(value.get(it)) }
                    is org.json.JSONArray -> List(value.length()) { decoded(value.get(it)) }
                    else -> value
                }
                val objectValue = org.json.JSONObject(packet.copyOfRange(76, packet.size).toString(Charsets.UTF_8))
                @Suppress("UNCHECKED_CAST")
                return decoded(objectValue) as Map<String, Any?>
            } finally { packet.fill(0) }
        } finally { handle.fill(0); binding.fill(0) }
    }

    internal fun signingRoundRuntimeDiagnostic(): org.json.JSONObject {
        val delegate = MainActivity::class.java.getDeclaredField("sharedSpends\$delegate").apply {
            isAccessible = true
        }.get(this) as Lazy<*>
        val coordinator = delegate.value as AndroidSharedSpendCoordinator
        val rounds = coordinator.javaClass.getDeclaredField("rounds").apply { isAccessible = true }
            .get(coordinator)
        val operation = rounds.javaClass.getDeclaredField("operation").apply { isAccessible = true }
            .get(rounds)
        fun field(owner: Any?, name: String): Any? = owner?.javaClass
            ?.getDeclaredField(name)?.apply { isAccessible = true }?.get(owner)
        val stage = field(operation, "stage")
        return org.json.JSONObject()
            .put("schema", "seal.android-signing-round-failure-runtime.v1")
            .put("ownerPresent", operation != null)
            .put("ownerPhase", field(operation, "phase")?.toString() ?: "none")
            .put("stagePresent", stage != null)
            .put("stagePhase", field(stage, "phase")?.toString() ?: "none")
            .put("reviewPresent", field(operation, "review") != null)
            .put("responsePresent", field(operation, "response") != null)
    }

    internal fun sharedSpendRuntimeDiagnostic(): org.json.JSONObject {
        val delegate = MainActivity::class.java.getDeclaredField("sharedSpends\$delegate").apply {
            isAccessible = true
        }.get(this) as Lazy<*>
        val coordinator = delegate.value as AndroidSharedSpendCoordinator
        val operation = coordinator.javaClass.getDeclaredField("operation").apply { isAccessible = true }
            .get(coordinator)
        val phase = operation?.javaClass?.getDeclaredField("phase")?.apply { isAccessible = true }
            ?.get(operation)?.toString()
        val authentication = testAuth.snapshot()
        var presented = 0
        var resolved = 0
        var lateIgnored = 0
        repeat(authentication.length()) { index ->
            when (authentication.getJSONObject(index).getString("event")) {
                "presented" -> presented++
                "resolved" -> resolved++
                "lateIgnored" -> lateIgnored++
            }
        }
        return org.json.JSONObject()
            .put("schema", "seal.android-shared-spend-failure-runtime.v1")
            .put("ownerCount", if (coordinator.hasOwner) 1 else 0)
            .put("ownerPhase", phase ?: "none")
            .put("cleanupFault", coordinator.hasCleanupFault)
            .put("authenticationEvents", authentication.length())
            .put("authenticationPresented", presented)
            .put("authenticationResolved", resolved)
            .put("authenticationLateIgnored", lateIgnored)
            .put("protectedReads", E2EVaultKeys.protectedReads.get())
            .put("scanCaptures", requestCaptures.snapshot().length())
            .put("scanResponses", requestCaptures.snapshot())
            .put("cameraStops", sharedSpendStops.snapshot().length())
            .put("reviewPacketPresent", sharedSpendReviewPacket != null)
            .put("reviewStatus", sharedSpendReviewStatus ?: org.json.JSONObject.NULL)
            .put("viewingStatusAfterReview", viewingStatusAfterReview ?: org.json.JSONObject.NULL)
            .put("vaultBusyAtSharedPreflight", vaultBusyAtSharedPreflight ?: org.json.JSONObject.NULL)
            .put("vaultBusyAfterSharedCameraStop", vaultBusyAfterSharedCameraStop ?: org.json.JSONObject.NULL)
            .put("afterCameraStop", sharedSpendAfterCameraStop ?: org.json.JSONObject.NULL)
            .put("responsePresent", sharedSpendResponse != null)
    }

    internal fun appFaultRuntimeDiagnostic(): org.json.JSONObject {
        val shared = sharedSpendRuntimeDiagnostic()
        val cameraAdmissions = MainActivity::class.java.getDeclaredField("cameraAdmissions").apply {
            isAccessible = true
        }.get(this) as CameraAdmissionRegistry
        return org.json.JSONObject()
            .put("requestOwnersAfter", shared.getInt("ownerCount"))
            .put("cameraOwnersAfter", if (cameraAdmissions.hasOwner) 1 else 0)
            .put("reviewProtectedReads", appFaultCounters.reviewProtectedReads.get())
            .put("signProtectedReads", appFaultCounters.signProtectedReads.get())
            .put("finishCalls", appFaultCounters.finishCalls.get())
            .put("renderCalls", appFaultCounters.renderCalls.get())
            .put("cameraStarts", appFaultCounters.cameraStarts.get())
            .put("cameraStops", appFaultCounters.cameraStops.get())
            .put("deliveredFrames", appFaultCounters.deliveredFrames.get())
            .put("reviewNativeCalls", appFaultCounters.reviewNativeCalls.get())
            .put("responseRetained", sharedSpendResponse != null)
            .put("frameRetained", shared.getInt("ownerCount") != 0)
            .put("cleanupFault", shared.getBoolean("cleanupFault"))
    }

    internal fun signingFaultRuntimeDiagnostic(): org.json.JSONObject {
        val shared = sharedSpendRuntimeDiagnostic()
        val cameraAdmissions = MainActivity::class.java.getDeclaredField("cameraAdmissions").apply {
            isAccessible = true
        }.get(this) as CameraAdmissionRegistry
        return signingFaultControl.snapshot()
            .put("requestOwnersAfter", shared.getInt("ownerCount"))
            .put("cameraOwnersAfter", if (cameraAdmissions.hasOwner) 1 else 0)
            .put("nativeVaultBusyAfter", nativeVault.isBusy)
            .put("ownerPhase", shared.getString("ownerPhase"))
            .put("responseRetained", sharedSpendResponse != null || signedFixtureResponse != null)
            .put("frameRetained", shared.getInt("ownerCount") != 0)
            .put("cleanupFault", shared.getBoolean("cleanupFault"))
            .put("authenticationEvents", testAuth.snapshot())
    }

    internal val testRoot by lazy {
        val base = noBackupFilesDir.toPath().resolve("e2e-recovery")
        val namespace = intent.getStringExtra("vaultE2ERootNamespace")
        val root = if (namespace == null) base else {
            require(namespace.matches(Regex("[a-z0-9-]{1,80}")))
            base.resolve(namespace)
        }
        root.also {
        Files.createDirectories(it)
        syncVaultDirectory(noBackupFilesDir.toPath())
        }
    }
    internal val testAuth by lazy { E2EWalletPasscodePresenter(this) }
    internal val testKeys by lazy {
        E2EVaultKeys(testRoot.resolve("key-marker")) {
            if (signingFaultScenario != null) signingFaultControl.keyLoadAttempt()
        }
    }
    private val multiWalletKeys: MultiWalletRootKeys
        get() = if (actualSystemStoreMode) actualSystemKeys else testKeys

    internal fun actualSystemKeyObservation(): VaultKeyObservation {
        check(actualSystemStoreMode)
        return actualSystemKeys.observationForInventory(
            AndroidVaultStorageForm.bound(AndroidVaultProfile.TEE, VaultNetwork.MAINNET),
        )
    }

    internal fun removeActualSystemKey() {
        if (!actualSystemStoreMode) return
        actualSystemKeys.deleteFixed()
        actualSystemKeys.requireAbsent()
    }
    internal var recoveryResult: Result<Unit>? = null
    internal var fileFailure: String? = null
    internal val inventoryReads = java.util.concurrent.atomic.AtomicInteger()
    /** Successful command-5 JNI replies that returned the selected 80-byte material. */
    internal val selectedPayloadReads = java.util.concurrent.atomic.AtomicInteger()
    @Volatile internal var signedFixtureResponse: ByteArray? = null
    @Volatile internal var sharedSpendReviewPacket: ByteArray? = null
    @Volatile internal var sharedSpendReviewStatus: Int? = null
    @Volatile internal var viewingStatusAfterReview: Int? = null
    @Volatile internal var vaultBusyAtSharedPreflight: Boolean? = null
    @Volatile internal var vaultBusyAfterSharedCameraStop: Boolean? = null
    @Volatile internal var sharedSpendAfterCameraStop: org.json.JSONObject? = null
    @Volatile internal var sharedSpendResponse: ByteArray? = null
    @Volatile internal var pairingContextExport: ByteArray? = null
    internal val unifiedCaptures = E2EUnifiedCaptures()
    internal var unifiedAddressFixture: String? = null

    internal fun unifiedOperationForObservation(): Any? {
        check(android.os.Looper.myLooper() == android.os.Looper.getMainLooper())
        val lazy = MainActivity::class.java.getDeclaredField("unifiedScans\$delegate")
            .apply { isAccessible = true }.get(this) as Lazy<*>
        val coordinator = checkNotNull(lazy.value)
        return coordinator.javaClass.getDeclaredField("operation").apply { isAccessible = true }.get(coordinator)
    }

    internal fun previewHandoffRuntimeDiagnostic(): org.json.JSONObject {
        check(android.os.Looper.myLooper() == android.os.Looper.getMainLooper())
        return unifiedCaptures.runtimeSnapshot()
            .put("publicRaster", previewHandoffEvidence.snapshot())
    }

    internal fun unifiedRuntimeDiagnostic(): org.json.JSONObject {
        val operation = unifiedOperationForObservation()
        val selection = operation?.javaClass?.getDeclaredField("selection")
            ?.apply { isAccessible = true }?.get(operation)
        val addressLazy = MainActivity::class.java.getDeclaredField("addressScans\$delegate")
            .apply { isAccessible = true }.get(this) as Lazy<*>
        val address = checkNotNull(addressLazy.value) as AndroidVaultAddressScan
        return org.json.JSONObject().put("ownerPresent", operation != null)
            .put("passivePresent", selection != null).put("addressOwnerPresent", address.hasOwner)
            .put("capture", unifiedCaptures.runtimeSnapshot())
    }

    internal fun unifiedRequestPresentationConfirmed(): Boolean =
        unifiedCaptures.requestPresentationConfirmed()

    internal fun allUnifiedCapturesReleased(): Boolean = unifiedCaptures.allReleased()

    @Volatile internal var twoAppRequestFrames: List<String>? = null
    @Volatile internal var lastInventoryState: VaultInventoryState? = null

    internal override fun createRetirementRemoval(): AndroidVaultRemoval {
        val directory = testRoot.resolve("vault")
        val keys = testKeys
        return AndroidVaultRemoval(AndroidVaultStorageGate.process, keys) { NativeVaultRemovalFiles.open(directory) }
    }

    internal override fun inspectNativeInventory(): AndroidVaultInventory {
        inventoryReads.incrementAndGet()
        if (multiWalletStoreMode) {
            return AndroidMultiWalletStore.inventory(
                AndroidVaultStorageGate.process,
                AndroidWalletFiles(testRoot.resolve("multi-wallet")),
                multiWalletKeys,
                WalletNative,
            ).also { lastInventoryState = it.state }
        }
        val path = testRoot.resolve("vault/vault.bin")
        return inspectVaultInventory(testKeys, FileVaultExpectations(path.parent), { Files.exists(path, java.nio.file.LinkOption.NOFOLLOW_LINKS) }, { inspectAndroidVaultHeader(path) }).also { lastInventoryState = it.state }
    }

    internal override fun inspectOwnedNativeInventory(owner: AndroidVaultStorageGate.Owner): AndroidVaultInventory {
        if (!multiWalletStoreMode) return owner.acquireUse().use { inspectNativeInventory() }
        inventoryReads.incrementAndGet()
        return AndroidMultiWalletStore.inventoryForOwner(
            owner,
            AndroidWalletFiles(testRoot.resolve("multi-wallet")),
            multiWalletKeys,
            WalletNative,
        ).also { lastInventoryState = it.state }
    }

    internal override fun inspectCapabilities(): Map<String, Any> = if (actualSystemStoreMode &&
        intent.getBooleanExtra("vaultActualSystemSetupAdmission", false)) {
        // Excluded test APK only: admit the UI to the same TEE-tagged real-store
        // execution seam. The kept lane records actual KeyInfo software level0
        // and verifies product refusal separately; this is not hardware evidence.
        mapOf("platform" to "android", "status" to "available", "physicalValidation" to false,
            "details" to listOf("Test-only software-key admission for ordinary setup."),
            "profiles" to listOf(mapOf("id" to "android-tee", "status" to "available",
                "securityLevel" to "trusted_environment", "hardwareAuthentication" to false,
                "reason" to "Test UI admission only; actual KeyInfo is measured separately.")))
    } else if (actualSystemStoreMode) {
        mapOf(
            "platform" to "android", "status" to "unavailable", "physicalValidation" to false,
            "details" to listOf(
                "Test APK uses the actual AndroidKeyStore, but this emulator exposes a software key rejected by product policy.",
            ),
            "profiles" to listOf(mapOf(
                "id" to "android-tee", "status" to "unavailable",
                "securityLevel" to "software", "hardwareAuthentication" to false,
                "reason" to "Test-only storage execution; not product hardware admission.",
            )),
        )
    } else mapOf(
        "platform" to "android", "status" to "available", "physicalValidation" to false,
        "details" to listOf("Synthetic test adapter. No Keystore or authentication evidence."),
        "profiles" to listOf(mapOf("id" to "android-strongbox", "status" to "available",
            "securityLevel" to "strongbox", "hardwareAuthentication" to true,
            "reason" to "Synthetic test adapter only.")),
    )

    internal var componentOwner: AndroidVaultStorageGate.Owner? = null
    internal override fun createNativeVault(admission: AndroidRustAdmission,
        owner: () -> AndroidVaultStorageGate.Owner, onAdmission: () -> Unit): AndroidVaultCoordinator {
        val exactOwner = { componentOwner ?: owner() }
        val native = object : VaultNativeAccess {
            override fun confirm(token: ByteArray, answers: ByteArray) = NativeBridge.vaultConfirm(token, answers).also {
                if (walkthroughR3 && it.size >= 4 && ByteBuffer.wrap(it).int == 0) directDiceRelay.clear()
            }
            override fun completeRestore(token: ByteArray) = NativeBridge.vaultCompleteRestore(token).also {
                if (walkthroughR3 && it.size >= 4 && ByteBuffer.wrap(it).int == 0) directDiceRelay.clear()
            }
            override fun validate(payload: ByteArray) = NativeBridge.vaultValidate(payload)
            override fun networkStatus(payload: ByteArray) = NativeBridge.vaultNetworkStatus(payload)
            override fun networkPrepare(token: ByteArray, payload: ByteArray) = NativeBridge.networkSwitchPrepare(token, payload)
            override fun beginReviewScan() = NativeBridge.vaultBeginReviewScan()
            override fun beginMultipleRecipientReviewScan() =
                NativeBridge.vaultBeginMultipleRecipientReviewScan()
            override fun beginIndependentBatchReviewScan() =
                NativeBridge.vaultBeginIndependentBatchReviewScan()
            override fun classifyAddressCandidate(address: ByteArray) = NativeBridge.classifyAddressCandidate(address)
            override fun verifyAddress(handle: ByteArray, address: ByteArray) =
                NativeBridge.verifyVaultAddress(handle, address)
            override fun revealPhrase(handle: ByteArray, payload: ByteArray) = NativeBridge.revealVaultPhrase(handle, payload)
            override fun spendReview(handle: ByteArray): ByteArray {
                appFaultCounters.reviewNativeCalls.incrementAndGet()
                val packet = NativeBridge.vaultSpendReview(handle)
                sharedSpendReviewStatus = packet.takeIf { it.size >= 4 }
                    ?.let { ByteBuffer.wrap(it).int }
                viewingStatusAfterReview = NativeBridge.viewingStatus()
                if (signingFaultScenario != null) signingFaultControl.reviewNative(packet)
                if (packet.size > 4 && ByteBuffer.wrap(packet).int == 0) {
                    sharedSpendReviewPacket?.fill(0)
                    sharedSpendReviewPacket = packet.copyOfRange(4, packet.size)
                }
                return packet
            }
            override fun spendFinish(lease: ByteArray, payload: ByteBuffer): ByteArray {
                if (signingFaultScenario == null) {
                    appFaultCounters.signProtectedReads.incrementAndGet()
                    appFaultCounters.finishCalls.incrementAndGet()
                }
                if (signingFaultScenario != null) signingFaultControl.firstSignSeedRead()
                val packet = NativeBridge.vaultSpendFinish(lease, payload)
                if (signingFaultScenario != null) signingFaultControl.signNative(packet)
                if (signingFaultScenario == SigningFaultScenario.CONSUMED_LEASE_REPLAY) {
                    val replay = NativeBridge.vaultSpendFinish(lease, payload)
                    try {
                        signingFaultControl.signNative(replay)
                        signingFaultControl.replayStatus = replay.takeIf { it.size >= 4 }
                            ?.let { ByteBuffer.wrap(it).int }
                        signingFaultControl.replayResponseBytes = (replay.size - 4).coerceAtLeast(0)
                        signingFaultControl.record("consumedLeaseReplayed")
                    } finally { replay.fill(0) }
                }
                if (packet.size > 4 && ByteBuffer.wrap(packet).int == 0 &&
                    signingFaultScenario in setOf(
                        SigningFaultScenario.BACKGROUND_HELD_SIGN_COMPLETION,
                        SigningFaultScenario.EXPIRED_HELD_SIGN_COMPLETION,
                    )) {
                    signingFaultControl.holdSuccessfulFinish(lease)
                }
                if (packet.size > 4 && ByteBuffer.wrap(packet).int == 0 &&
                    signingFaultScenario == SigningFaultScenario.RESPONSE_RENDER_REJECTED) {
                    packet[4] = (packet[4].toInt() xor 1).toByte()
                    signingFaultControl.renderFaultsInjected.incrementAndGet()
                    signingFaultControl.record("responseConversionFaultInjected")
                }
                if (packet.size > 4 && ByteBuffer.wrap(packet).int == 0 && signingFaultScenario == null) {
                    sharedSpendResponse?.fill(0)
                    sharedSpendResponse = packet.copyOfRange(4, packet.size)
                }
                return packet
            }
            override fun roundFinish(
                lease: ByteArray,
                terminal: ByteArray,
                payload: ByteBuffer,
            ): ByteArray {
                appFaultCounters.signProtectedReads.incrementAndGet()
                appFaultCounters.finishCalls.incrementAndGet()
                return NativeBridge.vaultRoundFinish(lease, terminal, payload)
            }
            override fun roundConceal(requestRetire: ByteArray) =
                NativeBridge.roundConcealRequest(requestRetire)
            override fun roundTerminate(terminal: ByteArray) =
                NativeBridge.roundTerminalCancel(terminal)
            override fun viewingInstallBegin() = NativeBridge.viewingInstallBegin()
            override fun viewingInstallPrepare(token: ByteArray, payload: ByteBuffer) =
                NativeBridge.vaultViewingInstallPrepare(token, payload)
            override fun viewingInstallCommit(token: ByteArray) = NativeBridge.viewingInstallCommit(token)
            override fun viewingInstallCancel(token: ByteArray) = NativeBridge.viewingInstallCancel(token)
            override fun viewingInvalidate() = NativeBridge.viewingInvalidate()
            override fun viewingStatus() = NativeBridge.viewingStatus()
            override fun passphrasePrepare(token: ByteArray, payload: ByteBuffer) =
                NativeBridge.passphrasePrepare(token, payload)
            override fun cancelHandle(handle: ByteArray) = NativeBridge.cancelNativeHandle(handle)
            override fun finish(lease: ByteArray, payload: ByteArray) = NativeBridge.finishNativeOperation(lease, payload)
        }
        val sessions = object : VaultNativeSessions {
            override fun beginPhrase() = consumeNativeBeginPacket(NativeBridge.beginPhraseReveal())
            override fun begin(binding: ByteArray): ByteArray {
                val packet = NativeBridge.beginNativeOperation(binding)
                try {
                    check(packet.size == 36 && java.nio.ByteBuffer.wrap(packet).int == 0)
                    return packet.copyOfRange(4, 36)
                } finally { packet.fill(0) }
            }
            override fun beginIndependentBatch(binding: ByteArray): ByteArray {
                val packet = NativeBridge.beginIndependentBatchOperation(binding)
                try {
                    check(packet.size == 36 && java.nio.ByteBuffer.wrap(packet).int == 0)
                    return packet.copyOfRange(4, 36)
                } finally { packet.fill(0) }
            }
            override fun status(lease: ByteArray) = NativeBridge.nativeOperationStatus(lease)
            override fun renderResponse(lease: ByteArray, response: ByteArray): ByteArray {
                if (hasBoundaryDiagnostics) {
                    appFaultCounters.renderCalls.incrementAndGet()
                }
                if (signingFaultScenario == null) {
                    signedFixtureResponse?.fill(0)
                    signedFixtureResponse = response.copyOf()
                }
                return NativeBridge.renderNativeResponse(lease, response)
            }
            override fun renderAccount(account: ByteArray): ByteArray = try {
                NativeBridge.vaultRenderAccount(account).also(pairingBoundaryDiagnostic::renderPacket)
            } catch (error: Throwable) {
                pairingBoundaryDiagnostic.renderFailure(error)
                throw error
            }
            override fun finishAccountExport(token: ByteArray): ByteArray = try {
                NativeBridge.vaultExportFinish(token).also { packet ->
                    pairingBoundaryDiagnostic.exportPacket(packet)
                    if (packet.size > 4 && ByteBuffer.wrap(packet).int == 0) {
                        pairingContextExport?.fill(0)
                        pairingContextExport = packet.copyOfRange(4, packet.size)
                    }
                }
            } catch (error: Throwable) {
                pairingBoundaryDiagnostic.exportFailure(error)
                throw error
            }
            override fun beginAccountExport(kind: Int, intent: ByteArray) =
                NativeBridge.vaultExportBegin(kind, intent)
            override fun cancelAccountExport(token: ByteArray) = NativeBridge.vaultExportCancel(token)
            override fun beginPassphrase() = consumeNativeBeginPacket(NativeBridge.passphraseBegin())
            override fun submitPassphrase(
                token: ByteArray,
                first: ByteBuffer,
                firstLength: Int,
                confirmation: ByteBuffer,
                confirmationLength: Int,
            ) = NativeBridge.passphraseSubmit(
                token,
                first,
                firstLength,
                confirmation,
                confirmationLength,
            )
            override fun commitPassphrase(token: ByteArray) = NativeBridge.passphraseCommit(token)
            override fun cancelPassphrase(token: ByteArray) = NativeBridge.passphraseCancel(token)
            override fun beginPassphraseClose() = NativeBridge.passphraseCloseBegin()
            override fun commitPassphraseClose(token: ByteArray) = NativeBridge.passphraseCloseCommit(token)
            override fun passphraseStatus() = NativeBridge.passphraseStatus()
            override fun abortSigning(lease: ByteArray, reason: Int) = NativeBridge.abortNativeOperation(lease, reason)
            override fun abortDraft(token: ByteArray) = NativeBridge.vaultAbort(token)
            override fun cancelHandle(handle: ByteArray) = NativeBridge.cancelNativeHandle(handle)
            override fun reset() = NativeBridge.resetOwner()
        }
        if (multiWalletStoreMode) {
            val observedWallet = object : WalletNativeClient {
                override fun call(command: Int, vararg supplied: ByteArray): WalletReply {
                    when {
                        command == 2 && supplied.getOrNull(7)?.singleOrNull() == 6.toByte() ->
                            multiWalletCommandEvents.add("duplicate-check-6")
                        command == 14 -> multiWalletCommandEvents.add("draft-14")
                        command == 4 -> multiWalletCommandEvents.add("ack-4")
                    }
                    // Normalize only the review-video public CREATE fixture to
                    // its real restored-draft proof at the excluded test seam.
                    // The product store/keys/PIN transaction remains unchanged.
                    val fields = if (flowMotionMode && command == 14) supplied.map { it.copyOf() }.toTypedArray()
                        .also { it[3].fill(0); it[3] = ByteArray(0); it[7][0] = 2 } else supplied
                    val outcome = try { WalletNative.call(command, *fields) }
                        finally { if (fields !== supplied) fields.forEach { it.fill(0) } }
                    return outcome.also { reply ->
                        if (flowMotionMode) multiWalletCommandEvents.add("call-$command-result-${reply.outcome}")
                        if (command == 5 && reply.outcome == 0 && reply.extra.size == 80) {
                            selectedPayloadReads.incrementAndGet()
                        }
                    }
                }

                override fun clock(context: android.content.Context): ByteArray =
                    WalletNative.clock(context)

                override fun cancel(token: ByteArray, originalDocument: ByteArray?): Boolean =
                    WalletNative.cancel(token, originalDocument)

                override fun lock(): Boolean = WalletNative.lock()
            }
            return AndroidVaultCoordinator(
                { storageOwner ->
                    AndroidMultiWalletStore(
                        applicationContext,
                        storageOwner,
                        multiWalletKeys,
                        AndroidWalletFiles(testRoot.resolve("multi-wallet")),
                        native = native,
                        wallet = observedWallet,
                    )
                },
                admission,
                E2EVaultScheduler(this),
                sessions,
                exactOwner,
                onAdmission,
                nativeAccess = native,
                passcodePresenter = testAuth,
            )
        }
        return AndroidVaultCoordinator({ storageOwner ->
            val disk = FileVaultBlobs(testRoot.resolve("vault"), ::publishAndroidVaultFile, ::syncVaultDirectory)
            val blobs = object : VaultBlobs {
                override fun contains() = disk.contains()
                override fun read() = disk.read()
                override fun commitNew(record: ByteArray) {
                    try {
                        disk.commitNew(record)
                        if (creationMode) creationModeStoreCommits.incrementAndGet()
                    }
                    catch (error: Exception) {
                        val frame = error.stackTrace.firstOrNull { it.className.startsWith("com.chainapsis.seal") }
                        fileFailure = "${error.javaClass.simpleName}/${frame?.methodName}:${frame?.lineNumber}"
                        throw error
                    }
                }
            }
            AndroidVaultStore(testKeys, blobs, native, FileVaultExpectations(testRoot.resolve("vault")), storageOwner).coordinatorFixture()
        }, admission, E2EVaultScheduler(this), sessions, exactOwner, onAdmission,
            nativeAccess = native,
            passcodePresenter = testAuth)
    }

    internal fun beginRestore() {
        recoveryResult = null
        presentRecovery(
            AndroidRecoverySession.Mode.RESTORE,
            if (actualSystemStoreMode) AndroidVaultProfile.TEE else AndroidVaultProfile.STRONGBOX,
        ) { recoveryResult = it }
    }

    internal fun presentActualSystemUnlock(
        completion: (Result<Unit>) -> Unit,
    ) {
        check(actualSystemStoreMode && componentOwner == null)
        componentOwner = AndroidVaultStorageGate.process.reserveOwner()
        val worker = Executors.newSingleThreadExecutor()
        val flow = AndroidWalletFlow(this, nativeVault, worker, 1) { result ->
            worker.shutdown()
            componentOwner?.close()
            componentOwner = null
            completion(result)
        }
        flow.present()
    }

    internal fun presentActualSystemRemoval(completion: (Result<Unit>) -> Unit) {
        check(actualSystemStoreMode && componentOwner == null)
        componentOwner = AndroidVaultStorageGate.process.reserveOwner()
        val worker = Executors.newSingleThreadExecutor()
        val flow = AndroidWalletFlow(this, nativeVault, worker, 5) { result ->
            worker.shutdown()
            componentOwner?.close()
            componentOwner = null
            completion(result)
        }
        flow.present()
    }

    internal fun beginCreate() {
        recoveryResult = null
        presentRecovery(AndroidRecoverySession.Mode.CREATE, AndroidVaultProfile.STRONGBOX) { recoveryResult = it }
    }

    internal fun beginCreateDice() {
        recoveryResult = null
        presentRecovery(AndroidRecoverySession.Mode.CREATE_DICE, AndroidVaultProfile.STRONGBOX) {
            recoveryResult = it
        }
    }

    internal fun setSigningFaultStage(stage: E2EProtectedStage) {
        check(signingFaultScenario != null)
        signingFaultControl.setStage(stage)
    }

    internal fun mutateSigningCustody(scenario: SigningFaultScenario) {
        check(scenario == signingFaultScenario)
        when (scenario) {
            SigningFaultScenario.CUSTODY_MISSING_AT_SIGN -> {
                Files.delete(testRoot.resolve("key-marker"))
                syncVaultDirectory(testRoot)
                signingFaultControl.record("custodyKeyMarkerDeleted")
            }
            SigningFaultScenario.CUSTODY_CORRUPT_AT_SIGN -> {
                val directory = testRoot.resolve("vault")
                val target = directory.resolve("vault.bin")
                val bytes = Files.readAllBytes(target)
                check(bytes.size > 64)
                bytes[bytes.lastIndex] = (bytes.last().toInt() xor 1).toByte()
                val temporary = directory.resolve("vault.bin.signing-fault-${android.os.Process.myPid()}")
                try {
                    Files.write(
                        temporary,
                        bytes,
                        StandardOpenOption.CREATE_NEW,
                        StandardOpenOption.WRITE,
                    )
                    android.system.Os.chmod(temporary.toString(), 0x180)
                    FileChannel.open(temporary, StandardOpenOption.WRITE).use { it.force(true) }
                    Files.move(
                        temporary,
                        target,
                        StandardCopyOption.ATOMIC_MOVE,
                        StandardCopyOption.REPLACE_EXISTING,
                    )
                    syncVaultDirectory(directory)
                    signingFaultControl.record("custodyCiphertextCorrupted")
                } finally {
                    bytes.fill(0)
                    Files.deleteIfExists(temporary)
                }
            }
            else -> error("Scenario does not mutate custody")
        }
    }
}

/** Existing single-record storage fixtures exercise generic coordinator ownership only.
 * This adapter is excluded from the production APK; it cannot provide multi-wallet auth. */
private fun AndroidVaultStore.coordinatorFixture():VaultProtectedStore {
    val record=this
    return object:VaultProtectedStore {
        override fun prepareCreation(profile:AndroidVaultProfile,passcode:ByteArray)=record.prepareCreation(profile)
        override fun preparePhraseReveal(handle:ByteArray)=record.preparePhraseReveal(handle)
        override fun prepareSigning(operation:ByteArray,begin:()->ByteArray)=record.prepareSigning(begin())
        override fun prepareSharedSpendSigning(lease:ByteArray)=record.prepareSharedSpendSigning(lease)
        override fun prepareIndependentBatchSigning(lease:ByteArray)=record.prepareIndependentBatchSigning(lease)
        override fun prepareFrozenIndependentBatchSigning(operation:ByteArray,begin:()->ByteArray)=record.prepareIndependentBatchSigning(begin())
        override fun prepareRoundSigning(lease:ByteArray,terminal:ByteArray,onPublished:()->Unit)=record.prepareRoundSigning(lease,terminal,onPublished)
        override fun prepareNetworkEntry(token:ByteArray)=record.prepareNetworkEntry(token)
        override fun preparePassphraseOpen(token:ByteArray)=record.preparePassphraseOpen(token)
        override fun preparePresentation(name:ByteArray,avatar:Int,session:ByteArray):VaultProtectedRead=error("No multi-wallet operation in single-record fixture")
        override fun prepareWalletAction(kind:Int,passcode:ByteArray,authorization:ByteArray):VaultProtectedRead=error("No multi-wallet operation in single-record fixture")
    }
}
