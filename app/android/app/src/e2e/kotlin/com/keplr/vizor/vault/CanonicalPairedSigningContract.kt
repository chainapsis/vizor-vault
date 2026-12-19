package com.keplr.vizor.vault

import android.system.Os
import android.system.OsConstants
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.StandardCopyOption
import java.nio.file.StandardOpenOption
import java.security.MessageDigest
import java.util.UUID

internal data class CanonicalPairedSource(
    val network: String,
    val vaultCommit: String,
    val vaultTree: String,
    val companionCommit: String,
    val companionTree: String,
)

internal data class CanonicalPairedRequest(
    val frames: List<String>,
    val requestSha256: String,
    val requestBytes: Int,
    val runId: String,
    val ownerRequestId: String,
    val roundIndex: Int,
    val nativeExportReceiptSha256: String,
)

/** Closed test-only handoff for a Companion-owned canonical signing round. */
internal class CanonicalPairedSigningContract private constructor(
    internal val namespace: String,
    internal val source: CanonicalPairedSource,
    private val root: Path,
    private val profile: CanonicalPairedProfile,
    private val linkedCase: String? = null,
    private val linkedPhaseIndex: Int? = null,
) {
    private var linkedRunId: String? = null
    private var linkedOpen: JSONObject? = null
    private val completedLinkedPhases = mutableListOf<String>()
    private var activeLinkedPhase: Int? = null
    private var linkedPhasePublished = false

    val linkedPhase: String?
        get() = linkedPhaseIndex?.let { linkedPhases(checkNotNull(linkedCase))[it] }

    private data class Snapshot(
        val device: Long,
        val inode: Long,
        val links: Long,
        val size: Long,
        val modifiedSeconds: Long,
    )

    companion object {
        const val FRAGMENT_DATA_BYTES = 200
        private val namespacePattern = Regex("^[a-f0-9]{32}$")
        private val shaPattern = Regex("^[a-f0-9]{64}$")
        private val gitPattern = Regex("^(?:[a-f0-9]{40}|[a-f0-9]{64})$")
        private val multipartUrPattern = Regex("^ur:[a-z0-9-]+/([1-9][0-9]*)-([1-9][0-9]*)/[a-z]+$")
        private const val MAX_CONTROL_BYTES = 512 * 1024L
        private const val MAX_REQUEST_BYTES = 64 * 1024L

        fun open(
            filesDirectory: Path,
            namespace: String,
            source: CanonicalPairedSource,
            profile: CanonicalPairedProfile = CanonicalPairedProfile.ORDINARY,
            linkedCase: String? = null,
        ): CanonicalPairedSigningContract {
            require(namespacePattern.matches(namespace)) { "invalid_namespace" }
            validateSource(source)
            validateLinkedSelection(linkedCase, profile, source.network)
            requirePrivateDirectory(filesDirectory)
            val parent = filesDirectory.resolve("vault-canonical-paired")
            createPrivateDirectory(parent)
            val root = parent.resolve(namespace)
            createPrivateDirectory(root)
            return CanonicalPairedSigningContract(namespace, source, root, profile, linkedCase)
                .also { it.bindLinkedRun() }
        }

        internal fun linkedPhases(case: String): List<String> = when (case) {
            "linked-tex" -> listOf("original-send")
            "linked-tex-recovery" -> listOf("original-send", "recovery-resumed")
            else -> throw IllegalArgumentException("invalid_linked_case")
        }

        internal fun validateLinkedSelection(case: String?, profile: CanonicalPairedProfile, network: String) {
            if (case != null) {
                linkedPhases(case)
                require(profile == CanonicalPairedProfile.ORDINARY && network == "testnet") {
                    "conflicting_linked_case"
                }
            }
        }

        private fun exactInt(value: JSONObject, name: String, expected: Int) {
            val number = value.get(name)
            require((number is Int || number is Long) && (number as Number).toLong() == expected.toLong()) {
                "invalid_linked_$name"
            }
        }

        internal fun validateSource(source: CanonicalPairedSource) {
            require(source.network in setOf("mainnet", "testnet")) { "invalid_network" }
            require(listOf(
                source.vaultCommit,
                source.vaultTree,
                source.companionCommit,
                source.companionTree,
            ).all(gitPattern::matches)) { "invalid_source_identity" }
        }

        internal fun validateSelectedNetwork(source: CanonicalPairedSource, selectedNetwork: String) {
            require(source.network == selectedNetwork) { "wrong_selected_network" }
        }

        internal fun validateRequestSource(source: String, profile: CanonicalPairedProfile) {
            require(source == profile.requestSource) { "invalid_request_source" }
        }

        internal fun validatePrimaryCycle(frames: List<String>): List<String> {
            require(frames.size in 1..128) { "invalid_frame_count" }
            frames.forEachIndexed { index, frame ->
                require(frame.length in 1..4096) { "invalid_ur_frame" }
                val match = multipartUrPattern.matchEntire(frame) ?: error("invalid_ur_frame")
                require(match.groupValues[1].toIntOrNull() == index + 1) {
                    "invalid_ur_frame_order"
                }
                require(match.groupValues[2].toIntOrNull() == frames.size) {
                    "invalid_ur_frame_count"
                }
                require(E2ECameraFixturePolicy.fragmentError(frame) == null) { "invalid_ur_frame" }
            }
            require(frames.toSet().size == frames.size) { "duplicate_ur_frame" }
            return frames.toList()
        }

        fun sha256(bytes: ByteArray): String =
            MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

        fun frameCycleSha256(frames: List<String>): String = sha256(
            frames.joinToString(separator = "\n", postfix = "\n").encodeToByteArray(),
        )

        private fun createPrivateDirectory(path: Path) {
            runCatching { Files.createDirectory(path) }.onFailure { error ->
                if (!Files.isDirectory(path, java.nio.file.LinkOption.NOFOLLOW_LINKS)) throw error
            }
            requirePrivateDirectory(path)
        }

        private fun requirePrivateDirectory(path: Path) {
            val stat = Os.lstat(path.toString())
            require(OsConstants.S_ISDIR(stat.st_mode) && stat.st_nlink >= 1) { "unsafe_directory" }
        }
    }

    fun reset() {
        if (linkedCase != null) {
            require(linkedPhaseIndex == null && !exists("complete.json") &&
                !exists("linked-phase-complete.json") && !exists("recovery-resumed")) {
                "stale_linked_exchange"
            }
        }
        listOf(
            "pairing.cbor",
            "pairing-ready.json",
            "pairing-consumed.json",
            "request.cbor",
            "request.json",
            "response-ready.json",
            "response-consumed.json",
            "complete.json",
        ).forEach { Files.deleteIfExists(root.resolve(it)) }
    }

    private fun linkedHeaderKeys() = sourceKeys() + setOf("schema", "syntheticOnly", "namespace", "runId")

    private fun requireLinkedHeader(value: JSONObject, schema: String, fields: Set<String>) {
        require(value.keys().asSequence().toSet() == linkedHeaderKeys() + fields) { "invalid_linked_fields" }
        validateSourceJson(value, schema)
        require(value.get("syntheticOnly") == true && value.get("runId") is String &&
            shaPattern.matches(value.getString("runId"))) { "invalid_linked_run" }
        linkedRunId?.let { require(value.getString("runId") == it) { "foreign_linked_run" } }
    }

    private fun bindLinkedRun() {
        require(exists("linked-run.json") == (linkedCase != null)) { "missing_or_unexpected_linked_case" }
        if (linkedCase == null) return
        val marker = stableJson("linked-run.json", 0)
        requireLinkedHeader(marker, "vault.canonical-paired-android-linked-run.v1", setOf("case", "signedPhases"))
        require(marker.get("case") == linkedCase) { "conflicting_linked_case" }
        val phases = marker.get("signedPhases") as? JSONArray ?: error("invalid_linked_phases")
        require(List(phases.length()) { phases.get(it) } == linkedPhases(linkedCase)) { "invalid_linked_phases" }
        linkedRunId = marker.getString("runId")
    }

    fun linkedPhaseOpenExists(index: Int): Boolean {
        val phases = linkedPhases(checkNotNull(linkedCase))
        require(index in phases.indices) { "invalid_linked_phase_index" }
        return Files.exists((if (index == 0) root else root.resolve("recovery-resumed"))
            .resolve("linked-phase-open.json"), java.nio.file.LinkOption.NOFOLLOW_LINKS)
    }

    fun openLinkedPhase(index: Int, pairingSha256: String): CanonicalPairedSigningContract {
        val case = checkNotNull(linkedCase)
        val phases = linkedPhases(case)
        require(linkedPhaseIndex == null && activeLinkedPhase == null &&
            index == completedLinkedPhases.size && index in phases.indices) { "reordered_linked_phase" }
        val directory = if (index == 0) root else root.resolve("recovery-resumed").also(::createPrivateDirectory)
        val child = CanonicalPairedSigningContract(namespace, source, directory, profile, case, index)
        child.linkedRunId = checkNotNull(linkedRunId)
        val value = child.stableJson("linked-phase-open.json", 0)
        child.requireLinkedHeader(value, "vault.canonical-paired-android-linked-phase.v1", setOf(
            "case", "phase", "phaseIndex", "priorPhaseCompleteSha256", "pairingSha256",
            "ownerRequestId", "requestSha256", "nativeExportReceiptSha256",
        ))
        exactInt(value, "phaseIndex", index)
        require(value.get("case") == case && value.get("phase") == phases[index] &&
            value.get("pairingSha256") == pairingSha256) { "wrong_linked_phase" }
        for (name in listOf("requestSha256", "nativeExportReceiptSha256")) {
            require(value.get(name) is String && shaPattern.matches(value.getString(name))) { "invalid_linked_hash" }
        }
        require(value.get("ownerRequestId") is String && value.getString("ownerRequestId").length in 1..256) {
            "invalid_linked_owner"
        }
        if (index == 0) {
            require(value.get("priorPhaseCompleteSha256") === JSONObject.NULL) { "foreign_linked_prior" }
        } else {
            require(value.get("priorPhaseCompleteSha256") == completedLinkedPhases.last()) { "foreign_linked_prior" }
            val previous = stableJson("linked-phase-complete.json", 0)
            require(value.getString("ownerRequestId") == previous.getString("ownerRequestId")) { "foreign_linked_owner" }
        }
        child.linkedOpen = value
        activeLinkedPhase = index
        return child
    }

    fun finishLinkedPhase(child: CanonicalPairedSigningContract) {
        val index = checkNotNull(child.linkedPhaseIndex)
        val expectedRoot = if (index == 0) root else root.resolve("recovery-resumed")
        require(child.root == expectedRoot && child.namespace == namespace && child.source == source && child.linkedCase == linkedCase && child.linkedRunId == linkedRunId &&
            activeLinkedPhase == index && index == completedLinkedPhases.size && child.linkedPhasePublished) {
            "incomplete_linked_phase"
        }
        completedLinkedPhases += sha256(child.stableRead("linked-phase-complete.json", MAX_CONTROL_BYTES, 0))
        activeLinkedPhase = null
    }

    fun publishLinkedComplete(): String {
        val phases = linkedPhases(checkNotNull(linkedCase))
        require(linkedPhaseIndex == null && activeLinkedPhase == null && completedLinkedPhases.size == phases.size) {
            "incomplete_linked_exchange"
        }
        atomicJson("complete.json", sourceJson("vault.canonical-paired-android-linked-complete.v1")
            .put("runId", checkNotNull(linkedRunId)).put("case", linkedCase)
            .put("signedPhases", JSONArray(phases)).put("phaseCompleteReceiptSha256", JSONArray(completedLinkedPhases)))
        return sha256(stableRead("complete.json", MAX_CONTROL_BYTES, 0))
    }

    fun publishLinkedDiagnostic(name: String, value: JSONObject): JSONObject {
        require(linkedPhaseIndex != null && name in setOf(
            "response-native-matrices.json", "response-pre-decode-diagnostic.json",
        )) { "invalid_linked_diagnostic" }
        val bytes = value.toString().encodeToByteArray()
        try {
            require(bytes.size in 1..MAX_CONTROL_BYTES.toInt()) { "oversized_linked_diagnostic" }
            atomicBytes(name, bytes, replace = false)
            return JSONObject().put("path", root.resolve(name).toString())
                .put("bytes", bytes.size).put("sha256", sha256(bytes))
        } finally {
            bytes.fill(0)
        }
    }

    fun publishPairing(bytes: ByteArray): Long {
        require(bytes.size in 1..2048) { "invalid_pairing" }
        atomicBytes("pairing.cbor", bytes, replace = false)
        return atomicJson(
            "pairing-ready.json",
            sourceJson("vault.canonical-paired-android-pairing-ready.v1")
                .put("pairingSha256", sha256(bytes))
                .put("pairingBytes", bytes.size),
        )
    }

    fun pairingConsumedExists(): Boolean = exists("pairing-consumed.json")

    fun readPairingConsumed(notBeforeSeconds: Long, pairingSha256: String, pairingBytes: Int) {
        val value = stableJson("pairing-consumed.json", notBeforeSeconds)
        require(value.keys().asSequence().toSet() == sourceKeys() + setOf(
            "schema",
            "syntheticOnly",
            "namespace",
            "pairingSha256",
            "pairingBytes",
            "accountFrameCount",
            "accountTransportReceiptSha256",
            "captureReceiptSha256",
        )) { "invalid_pairing_consumed_fields" }
        validateSourceJson(value, "vault.canonical-paired-android-pairing-consumed.v1")
        require(value.getString("pairingSha256") == pairingSha256) { "wrong_pairing" }
        require(value.getInt("pairingBytes") == pairingBytes &&
            value.getInt("accountFrameCount") in 1..128 &&
            shaPattern.matches(value.getString("accountTransportReceiptSha256")) &&
            shaPattern.matches(value.getString("captureReceiptSha256"))) {
            "invalid_pairing_receipt"
        }
    }

    fun requestExists(): Boolean = exists("request.cbor") && exists("request.json")

    fun readRequest(notBeforeSeconds: Long, pairingSha256: String): CanonicalPairedRequest {
        val value = stableJson("request.json", notBeforeSeconds)
        require(value.keys().asSequence().toSet() == sourceKeys() + setOf(
            "schema",
            "syntheticOnly",
            "namespace",
            "runId",
            "source",
            "ownerRequestId",
            "roundIndex",
            "nativeExportReceiptSha256",
            "companionRequestArtifactPath",
            "pairingSha256",
            "requestSha256",
            "requestBytes",
            "requestFrameCount",
            "fragmentDataBytes",
            "requestTransportReceiptSha256",
            "frames",
        )) { "invalid_request_fields" }
        validateSourceJson(value, "vault.canonical-paired-android-request.v1")
        validateRequestSource(value.getString("source"), profile)
        require(value.getString("pairingSha256") == pairingSha256) { "wrong_pairing" }
        require(value.getInt("fragmentDataBytes") == FRAGMENT_DATA_BYTES) {
            "wrong_fragment_size"
        }
        val runId = value.getString("runId")
        val ownerRequestId = value.getString("ownerRequestId")
        val roundIndex = value.getInt("roundIndex")
        val nativeExportReceiptSha256 = value.getString("nativeExportReceiptSha256")
        val companionRequestArtifactPath = value.getString("companionRequestArtifactPath")
        val expectedSha256 = value.getString("requestSha256")
        linkedOpen?.let { phase ->
            require(runId == linkedRunId && roundIndex == 0 && ownerRequestId == phase.getString("ownerRequestId") &&
                expectedSha256 == phase.getString("requestSha256") &&
                nativeExportReceiptSha256 == phase.getString("nativeExportReceiptSha256")) { "cross_phase_request" }
        }
        require(shaPattern.matches(runId) && shaPattern.matches(expectedSha256) &&
            shaPattern.matches(nativeExportReceiptSha256) &&
            shaPattern.matches(value.getString("requestTransportReceiptSha256")) &&
            ownerRequestId.isNotEmpty() && ownerRequestId.length <= 256 &&
            roundIndex in 0..1024 &&
            companionRequestArtifactPath.isNotEmpty() && companionRequestArtifactPath.length <= 1024) {
            "invalid_request_identity"
        }
        val request = stableRead("request.cbor", MAX_REQUEST_BYTES, notBeforeSeconds)
        try {
            require(request.size == value.getInt("requestBytes")) { "wrong_request_size" }
            require(sha256(request) == expectedSha256) { "wrong_request_hash" }
        } finally {
            request.fill(0)
        }
        val values = value.get("frames") as? JSONArray ?: error("invalid_frames")
        val frames = List(values.length()) { index ->
            values.get(index) as? String ?: error("invalid_frame")
        }
        require(value.getInt("requestFrameCount") == frames.size) { "wrong_request_frame_count" }
        return CanonicalPairedRequest(
            frames = validatePrimaryCycle(frames),
            requestSha256 = expectedSha256,
            requestBytes = value.getInt("requestBytes"),
            runId = runId,
            ownerRequestId = ownerRequestId,
            roundIndex = roundIndex,
            nativeExportReceiptSha256 = nativeExportReceiptSha256,
        )
    }

    fun publishResponse(
        request: CanonicalPairedRequest,
        decodedFrames: JSONArray,
        pixelEvidence: JSONObject,
        protectedReadDelta: Int,
        authenticationEventDelta: Int,
    ): Long {
        val frames = List(decodedFrames.length()) { index -> decodedFrames.getString(index) }
        validatePrimaryCycle(frames)
        require(pixelEvidence.getInt("frameCount") == frames.size &&
            pixelEvidence.getBoolean("matchesNativeMatrixFragments")) { "invalid_pixel_evidence" }
        return atomicJson(
            "response-ready.json",
            sourceJson("vault.canonical-paired-android-response-ready.v1")
                .put("runId", request.runId)
                .put("ownerRequestId", request.ownerRequestId)
                .put("roundIndex", request.roundIndex)
                .put("nativeExportReceiptSha256", request.nativeExportReceiptSha256)
                .put("requestSha256", request.requestSha256)
                .put("requestFrameCount", request.frames.size)
                .put("canonicalCoordinatorAccepted", true)
                .put("protectedReadDelta", protectedReadDelta)
                .put("authenticationEventDelta", authenticationEventDelta)
                .put("responseFrameCount", frames.size)
                .put("responseFramesSha256", frameCycleSha256(frames))
                .put("frames", JSONArray(frames))
                .put("pixelEvidence", pixelEvidence),
        )
    }

    fun responseConsumedExists(): Boolean = exists("response-consumed.json")

    fun readResponseConsumed(
        notBeforeSeconds: Long,
        request: CanonicalPairedRequest,
        responseFramesSha256: String,
        responseFrameCount: Int,
    ): String {
        val value = stableJson("response-consumed.json", notBeforeSeconds)
        if (linkedPhase == "recovery-resumed") {
            requireLinkedHeader(value, "vault.canonical-paired-android-recovery-response-consumed.v1", setOf(
                "case", "phase", "ownerRequestId", "roundIndex", "requestSha256", "nativeExportReceiptSha256",
                "responseFramesSha256", "responseFrameCount", "responseSha256", "responseBytes",
                "responseTransportReceiptSha256", "companionNativeAccepted", "nativeAcceptedReceiptSha256",
                "nativeReceiptSha256", "transportReadyReceiptSha256",
            ))
            exactInt(value, "roundIndex", 0)
            exactInt(value, "responseFrameCount", responseFrameCount)
            val size = value.get("responseBytes")
            require((size is Int || size is Long) && (size as Number).toLong() in 1..MAX_REQUEST_BYTES) {
                "invalid_recovery_response_size"
            }
            require(value.get("case") == linkedCase && value.get("phase") == linkedPhase &&
                value.get("ownerRequestId") == request.ownerRequestId && value.get("requestSha256") == request.requestSha256 &&
                value.get("nativeExportReceiptSha256") == request.nativeExportReceiptSha256 &&
                value.get("responseFramesSha256") == responseFramesSha256 && value.get("companionNativeAccepted") == true) {
                "wrong_recovery_response_binding"
            }
            for (name in listOf("responseSha256", "responseTransportReceiptSha256", "nativeAcceptedReceiptSha256",
                "nativeReceiptSha256", "transportReadyReceiptSha256")) {
                require(value.get(name) is String && shaPattern.matches(value.getString(name))) { "invalid_recovery_receipt_hash" }
            }
            return value.getString("responseSha256")
        }
        require(value.keys().asSequence().toSet() == sourceKeys() + setOf(
            "schema",
            "syntheticOnly",
            "namespace",
            "runId",
            "ownerRequestId",
            "roundIndex",
            "requestSha256",
            "responseFramesSha256",
            "responseFrameCount",
            "responseSha256",
            "responseBytes",
            "responseTransportReceiptSha256",
            "companionNativeAccepted",
            "preparedOperationId",
            "checkpointOperationId",
            "nativeReceiptSha256",
        )) { "invalid_response_consumed_fields" }
        validateSourceJson(value, "vault.canonical-paired-android-response-consumed.v1")
        require(value.getString("runId") == request.runId &&
            value.getString("ownerRequestId") == request.ownerRequestId &&
            value.getInt("roundIndex") == request.roundIndex &&
            value.getString("requestSha256") == request.requestSha256 &&
            value.getString("responseFramesSha256") == responseFramesSha256) {
            "wrong_response_binding"
        }
        require(value.getBoolean("companionNativeAccepted")) { "response_not_accepted" }
        require(value.getInt("responseFrameCount") == responseFrameCount &&
            value.getInt("responseBytes") in 1..MAX_REQUEST_BYTES.toInt() &&
            shaPattern.matches(value.getString("responseSha256")) &&
            shaPattern.matches(value.getString("responseTransportReceiptSha256")) &&
            shaPattern.matches(value.getString("nativeReceiptSha256"))) {
            "invalid_response_receipt"
        }
        val prepared = value.getString("preparedOperationId")
        val checkpoint = value.getString("checkpointOperationId")
        require(prepared == request.ownerRequestId && checkpoint == prepared) {
            "wrong_checkpoint_operation"
        }
        return value.getString("responseSha256")
    }

    fun publishComplete(request: CanonicalPairedRequest, responseSha256: String) {
        require(linkedPhaseIndex == null) { "linked_phase_requires_exact_completion" }
        require(shaPattern.matches(responseSha256)) { "invalid_response_hash" }
        atomicJson(
            "complete.json",
            sourceJson("vault.canonical-paired-android-complete.v1")
                .put("runId", request.runId)
                .put("ownerRequestId", request.ownerRequestId)
                .put("roundIndex", request.roundIndex)
                .put("requestSha256", request.requestSha256)
                .put("responseSha256", responseSha256)
                .put("returnedHome", true),
        )
    }

    fun publishLinkedPhaseComplete(request: CanonicalPairedRequest, responseSha256: String,
                                   retainedOwnerPhase: String, retainedResponsePresent: Boolean) {
        val index = checkNotNull(linkedPhaseIndex)
        val phase = checkNotNull(linkedOpen)
        require(!linkedPhasePublished && retainedOwnerPhase == "RESPONSE" && retainedResponsePresent &&
            shaPattern.matches(responseSha256) && request.runId == linkedRunId && request.roundIndex == 0 &&
            request.ownerRequestId == phase.getString("ownerRequestId") &&
            request.requestSha256 == phase.getString("requestSha256") &&
            request.nativeExportReceiptSha256 == phase.getString("nativeExportReceiptSha256")) { "linked_phase_not_home" }
        atomicJson("linked-phase-complete.json", sourceJson("vault.canonical-paired-android-linked-phase-complete.v1")
            .put("runId", request.runId).put("case", linkedCase).put("phase", checkNotNull(linkedPhase))
            .put("phaseIndex", index).put("ownerRequestId", request.ownerRequestId).put("roundIndex", request.roundIndex)
            .put("requestSha256", request.requestSha256).put("nativeExportReceiptSha256", request.nativeExportReceiptSha256)
            .put("responseSha256", responseSha256).put("returnedHome", true)
            .put("retainedOwnerPhase", retainedOwnerPhase).put("retainedResponsePresent", retainedResponsePresent))
        linkedPhasePublished = true
    }

    private fun sourceKeys() = setOf(
        "network",
        "vaultCommit",
        "vaultTree",
        "companionCommit",
        "companionTree",
    )

    private fun sourceJson(schema: String) = JSONObject()
        .put("schema", schema)
        .put("syntheticOnly", true)
        .put("namespace", namespace)
        .put("network", source.network)
        .put("vaultCommit", source.vaultCommit)
        .put("vaultTree", source.vaultTree)
        .put("companionCommit", source.companionCommit)
        .put("companionTree", source.companionTree)

    private fun validateSourceJson(value: JSONObject, schema: String) {
        require(value.getString("schema") == schema && value.getBoolean("syntheticOnly") &&
            value.getString("namespace") == namespace &&
            value.getString("network") == source.network &&
            value.getString("vaultCommit") == source.vaultCommit &&
            value.getString("vaultTree") == source.vaultTree &&
            value.getString("companionCommit") == source.companionCommit &&
            value.getString("companionTree") == source.companionTree) { "wrong_source" }
    }

    private fun exists(name: String): Boolean =
        Files.exists(root.resolve(name), java.nio.file.LinkOption.NOFOLLOW_LINKS)

    private fun stableJson(name: String, notBeforeSeconds: Long): JSONObject {
        val bytes = stableRead(name, MAX_CONTROL_BYTES, notBeforeSeconds)
        return try {
            JSONObject(bytes.toString(Charsets.UTF_8))
        } finally {
            bytes.fill(0)
        }
    }

    private fun stableRead(name: String, maximumBytes: Long, notBeforeSeconds: Long): ByteArray {
        val path = root.resolve(name)
        val before = snapshot(path)
        require(before.size in 1..maximumBytes && before.modifiedSeconds >= notBeforeSeconds) {
            "stale_or_oversized_$name"
        }
        fun readOnce(): ByteArray = Files.newInputStream(path, StandardOpenOption.READ).use { input ->
            val output = ByteArrayOutputStream(minOf(before.size, maximumBytes).toInt())
            val chunk = ByteArray(4096)
            try {
                while (true) {
                    val count = input.read(chunk)
                    if (count < 0) break
                    require(output.size().toLong() + count <= maximumBytes) { "oversized_$name" }
                    output.write(chunk, 0, count)
                }
                output.toByteArray()
            } finally {
                chunk.fill(0)
            }
        }
        val first = readOnce()
        val middle = snapshot(path)
        val second = readOnce()
        val after = snapshot(path)
        try {
            require(before == middle && middle == after && first.contentEquals(second)) {
                "changed_$name"
            }
            return first
        } catch (error: Throwable) {
            first.fill(0)
            throw error
        } finally {
            second.fill(0)
        }
    }

    private fun snapshot(path: Path): Snapshot {
        val stat = Os.lstat(path.toString())
        require(OsConstants.S_ISREG(stat.st_mode) && stat.st_nlink == 1L) {
            "unsafe_${path.fileName}"
        }
        return Snapshot(stat.st_dev, stat.st_ino, stat.st_nlink, stat.st_size, stat.st_mtime)
    }

    private fun atomicJson(name: String, value: JSONObject): Long =
        atomicBytes(name, (value.toString() + "\n").encodeToByteArray(), replace = false)

    private fun atomicBytes(name: String, bytes: ByteArray, replace: Boolean): Long {
        val target = root.resolve(name)
        val temporary = root.resolve(".$name.${UUID.randomUUID()}.tmp")
        try {
            FileChannel.open(temporary, StandardOpenOption.CREATE_NEW, StandardOpenOption.WRITE).use { channel ->
                val buffer = ByteBuffer.wrap(bytes)
                while (buffer.hasRemaining()) channel.write(buffer)
                channel.force(true)
            }
            val options = if (replace) {
                arrayOf(StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
            } else {
                arrayOf(StandardCopyOption.ATOMIC_MOVE)
            }
            try {
                Files.move(temporary, target, *options)
            } catch (_: AtomicMoveNotSupportedException) {
                error("atomic_move_unavailable")
            }
            return snapshot(target).modifiedSeconds
        } finally {
            Files.deleteIfExists(temporary)
        }
    }
}
