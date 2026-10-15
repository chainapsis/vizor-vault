package com.chainapsis.seal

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

internal enum class TwoAppSigningProfile(
    val wireId: String?,
    val requestSchema: String,
    val readySchema: String,
    val handoffSchema: String,
) {
    ORDINARY(
        null,
        "vizor.offline-ordinary-request.v1",
        "vizor.offline-ordinary-signer-ready.v1",
        "vizor.offline-ordinary-handoff-complete.v1",
    ),
    MULTIPLE_RECIPIENT(
        "multiple_recipient_v1",
        "vizor.offline-multiple-recipient-request.v1",
        "vizor.offline-multiple-recipient-signer-ready.v1",
        "vizor.offline-multiple-recipient-handoff-complete.v1",
    ),
    INDEPENDENT_BATCH(
        "independent_transaction_batch_v1",
        "vizor.offline-independent-batch-request.v1",
        "vizor.offline-independent-batch-signer-ready.v1",
        "vizor.offline-independent-batch-handoff-complete.v1",
    ),
    MIXED_POOL(
        "mixed_pool_v1",
        "vizor.offline-mixed-pool-request.v1",
        "vizor.offline-mixed-pool-signer-ready.v1",
        "vizor.offline-mixed-pool-handoff-complete.v1",
    ),
    LINKED_TEX(
        "linked_tex_v1",
        "vizor.offline-linked-tex-request.v1",
        "vizor.offline-linked-tex-signer-ready.v1",
        "vizor.offline-linked-tex-handoff-complete.v1",
    ),
}

internal data class TwoAppRequest(val frames: List<String>)

internal object TwoAppResponseCaptureCycle {
    private val singleUrPattern = Regex("^ur:bytes/[a-z]+$")
    private val multipartUrPattern = Regex("^ur:bytes/([1-9][0-9]*)-([1-9][0-9]*)/[a-z]+$")

    fun acceptsDecodedFrame(frame: String, expectedIndex: Int, total: Int): Boolean {
        if (total !in 1..128 || expectedIndex !in 1..total || frame.length !in 1..4096) {
            return false
        }
        val positionMatches = if (total == 1) {
            singleUrPattern.matches(frame)
        } else {
            val match = multipartUrPattern.matchEntire(frame) ?: return false
            match.groupValues[1].toIntOrNull() == expectedIndex &&
                match.groupValues[2].toIntOrNull() == total
        }
        return positionMatches && CameraFramePolicy.fragmentError(frame) == null
    }
}

internal class TwoAppResultLifecycle {
    private var current: String? = null
    private val transitions = mapOf(
        null to setOf("awaiting_home"),
        "awaiting_home" to setOf("ready"),
        "ready" to setOf("request_accepted", "request_rejected"),
        "request_accepted" to setOf("review_ready"),
        "review_ready" to setOf("native_response"),
        "native_response" to setOf("signed_response"),
        "signed_response" to setOf("handoff_accepted", "handoff_rejected"),
        "handoff_accepted" to setOf("complete"),
    )

    fun requireNext(next: String) {
        require(next in transitions[current].orEmpty()) { "invalid_result_transition" }
    }

    fun commit(next: String) {
        requireNext(next)
        current = next
    }
}

/** Test-only file handoff for the excluded Android E2E application ID. */
internal class TwoAppSigningContract private constructor(
    internal val namespace: String,
    internal val profile: TwoAppSigningProfile,
    private val root: Path,
) {
    private val resultLifecycle = TwoAppResultLifecycle()
    private data class Snapshot(
        val device: Long,
        val inode: Long,
        val links: Long,
        val size: Long,
        val modifiedSeconds: Long,
    )

    companion object {
        private val namespacePattern = Regex("^[a-f0-9]{16}$")
        private val shaPattern = Regex("^[a-f0-9]{64}$")
        private val urPattern = Regex("^ur:bytes/(?:[0-9]+-[0-9]+/)?[a-z]+$")
        private val multipartUrPattern = Regex("^ur:bytes/([1-9][0-9]*)-([1-9][0-9]*)/[a-z]+$")
        private const val MAX_REQUEST_BYTES = 96 * 1024L
        private const val MAX_HANDOFF_BYTES = 4 * 1024L
        private const val MAX_MIXED_POOL_HANDOFF_BYTES = 96 * 1024L

        fun open(
            filesDirectory: Path,
            namespace: String,
            profile: TwoAppSigningProfile = TwoAppSigningProfile.ORDINARY,
        ): TwoAppSigningContract {
            require(namespacePattern.matches(namespace)) { "invalid_namespace" }
            requirePrivateDirectory(filesDirectory)
            val parent = filesDirectory.resolve("seal-two-app")
            createPrivateDirectory(parent)
            val root = parent.resolve(namespace)
            createPrivateDirectory(root)
            return TwoAppSigningContract(namespace, profile, root)
        }

        internal fun validateFrames(frames: List<String>): List<String> {
            require(frames.size in 1..128) { "invalid_frame_count" }
            frames.forEach { frame ->
                require(frame.length in 1..4096 && urPattern.matches(frame)) { "invalid_ur_frame" }
                require(CameraFramePolicy.fragmentError(frame) == null) { "invalid_ur_frame" }
            }
            return frames.toList()
        }

        internal fun validateRequestEnvelope(
            keys: Set<String>,
            schema: Any?,
            syntheticOnly: Any?,
            expectedNamespace: String,
            actualNamespace: Any?,
            frames: List<String>,
            actualProfile: Any? = null,
            profile: TwoAppSigningProfile = TwoAppSigningProfile.ORDINARY,
        ): TwoAppRequest {
            val expectedKeys = setOf("schema", "syntheticOnly", "namespace", "frames") +
                listOfNotNull(profile.wireId?.let { "profile" })
            require(keys == expectedKeys) {
                "invalid_request_fields"
            }
            require(schema == profile.requestSchema) { "invalid_request_schema" }
            require(syntheticOnly == true) { "invalid_synthetic_scope" }
            require(actualNamespace == expectedNamespace) { "wrong_namespace" }
            require(actualProfile == profile.wireId) { "wrong_profile" }
            return TwoAppRequest(validateFrames(frames))
        }

        internal fun validateHandoffNamespaceAndHash(
            expectedNamespace: String,
            actualNamespace: String,
            expectedSha256: String,
            actualSha256: String,
        ) {
            require(actualNamespace == expectedNamespace) { "wrong_namespace" }
            require(shaPattern.matches(actualSha256) && actualSha256 == expectedSha256) {
                "wrong_response_hash"
            }
        }

        internal fun validateHandoffEnvelope(
            keys: Set<String>,
            schema: Any?,
            syntheticOnly: Any?,
            expectedNamespace: String,
            actualNamespace: Any?,
            expectedSha256: String,
            actualSha256: Any?,
            actualProfile: Any? = null,
            profile: TwoAppSigningProfile = TwoAppSigningProfile.ORDINARY,
            source: Any? = null,
            screenshotSha256s: List<String>? = null,
            frames: List<String>? = null,
            expectedScreenshotSha256s: List<String>? = null,
            transactionId: Any? = null,
            finalizedReceiptSha256: Any? = null,
            fundingTransactionId: Any? = null,
            paymentTransactionId: Any? = null,
        ) {
            val independent = profile == TwoAppSigningProfile.INDEPENDENT_BATCH
            val mixedPool = profile == TwoAppSigningProfile.MIXED_POOL
            val linkedTex = profile == TwoAppSigningProfile.LINKED_TEX
            val expectedKeys = when {
                independent -> setOf(
                    "schema", "syntheticOnly", "namespace", "profile", "source",
                    "responseSha256", "screenshotSha256s", "frames",
                )
                mixedPool -> setOf(
                    "schema", "syntheticOnly", "namespace", "profile", "source",
                    "responseSha256", "screenshotSha256s", "frames", "transactionId",
                    "finalizedReceiptSha256",
                )
                linkedTex -> setOf(
                    "schema", "syntheticOnly", "namespace", "profile", "source",
                    "responseSha256", "screenshotSha256s", "frames", "fundingTransactionId",
                    "paymentTransactionId", "finalizedReceiptSha256",
                )
                else -> setOf("schema", "syntheticOnly", "namespace", "responseSha256") +
                    listOfNotNull(profile.wireId?.let { "profile" })
            }
            require(keys == expectedKeys) {
                "invalid_handoff_fields"
            }
            require(schema == profile.handoffSchema) {
                "invalid_handoff_schema"
            }
            require(actualProfile == profile.wireId) { "wrong_profile" }
            require(syntheticOnly == true) { "invalid_synthetic_scope" }
            if (independent) {
                require(source == "actual-signer-app-pixels") { "invalid_response_source" }
                validateIndependentResponseEvidence(screenshotSha256s, frames)
            }
            if (mixedPool || linkedTex) {
                require(source == "actual-haze-app-qr-pixels") { "invalid_response_source" }
                validateMixedPoolResponseEvidence(
                    screenshotSha256s,
                    frames,
                    expectedScreenshotSha256s,
                )
                if (linkedTex) {
                    require(fundingTransactionId is String && shaPattern.matches(fundingTransactionId) &&
                        paymentTransactionId is String && shaPattern.matches(paymentTransactionId) &&
                        fundingTransactionId != paymentTransactionId) { "invalid_linked_transaction_ids" }
                } else {
                    require(transactionId is String && shaPattern.matches(transactionId)) {
                        "invalid_transaction_id"
                    }
                }
                require(
                    finalizedReceiptSha256 is String && shaPattern.matches(finalizedReceiptSha256),
                ) { "invalid_finalized_receipt_hash" }
            }
            validateHandoffNamespaceAndHash(
                expectedNamespace,
                actualNamespace as? String ?: error("invalid_namespace"),
                expectedSha256,
                actualSha256 as? String ?: error("invalid_response_hash"),
            )
        }

        internal fun validateIndependentResponseEvidence(
            screenshotSha256s: List<String>?,
            frames: List<String>?,
        ) {
            val responseFrames = requireNotNull(frames) { "invalid_response_frame_count" }
            val hashes = requireNotNull(screenshotSha256s) { "invalid_response_frame_count" }
            require(responseFrames.size == 3 && hashes.size == responseFrames.size) {
                "invalid_response_frame_count"
            }
            require(hashes.toSet().size == 3) { "duplicate_screenshot_hash" }
            responseFrames.forEachIndexed { index, frame ->
                require(frame.length in 1..4096 && urPattern.matches(frame)) { "invalid_response_frame" }
                val match = multipartUrPattern.matchEntire(frame)
                    ?: error("invalid_response_frame")
                require(match.groupValues[1].toInt() == index + 1 && match.groupValues[2].toInt() == 3) {
                    "invalid_response_frame_order"
                }
                require(CameraFramePolicy.fragmentError(frame) == null) { "invalid_response_frame" }
                require(shaPattern.matches(hashes[index])) { "invalid_screenshot_hash" }
            }
        }

        internal fun validateMixedPoolResponseEvidence(
            screenshotSha256s: List<String>?,
            frames: List<String>?,
            expectedScreenshotSha256s: List<String>?,
        ) {
            val responseFrames = requireNotNull(frames) { "invalid_response_frame_count" }
            val hashes = requireNotNull(screenshotSha256s) { "invalid_response_frame_count" }
            val capturedHashes = requireNotNull(expectedScreenshotSha256s) {
                "missing_captured_response_evidence"
            }
            require(responseFrames.size in 1..6 && hashes.size == responseFrames.size) {
                "invalid_response_frame_count"
            }
            require(hashes == capturedHashes) { "wrong_screenshot_hashes" }
            require(hashes.toSet().size == hashes.size) { "duplicate_screenshot_hash" }
            responseFrames.forEachIndexed { index, frame ->
                require(TwoAppResponseCaptureCycle.acceptsDecodedFrame(frame, index + 1, responseFrames.size)) {
                    "invalid_response_frame_order"
                }
                require(shaPattern.matches(hashes[index])) { "invalid_screenshot_hash" }
            }
        }

        fun sha256(bytes: ByteArray): String =
            MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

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
        listOf(
            "request.json",
            "signer-ready.json",
            "result.json",
            "handoff-complete.json",
            "native-response.cbor",
            "response-captures.json",
            "response-frame-001.png",
            "response-frame-002.png",
            "response-frame-003.png",
            "response-frame-004.png",
            "response-frame-005.png",
            "response-frame-006.png",
        ).forEach {
            Files.deleteIfExists(root.resolve(it))
        }
    }

    fun publishReady(): Long = atomicJson(
        "signer-ready.json",
        JSONObject()
            .put("schema", profile.readySchema)
            .put("syntheticOnly", true)
            .put("namespace", namespace)
            .also { value -> profile.wireId?.let { value.put("profile", it) } },
    )

    fun readRequest(notBeforeSeconds: Long): TwoAppRequest {
        val bytes = stableRead("request.json", MAX_REQUEST_BYTES, notBeforeSeconds)
        val value = try {
            JSONObject(bytes.toString(Charsets.UTF_8))
        } finally {
            bytes.fill(0)
        }
        val array = value.get("frames") as? JSONArray ?: error("invalid_frames")
        val frames = (0 until array.length()).map { index ->
            array.get(index) as? String ?: error("invalid_frame")
        }
        return validateRequestEnvelope(
            value.keys().asSequence().toSet(),
            value.opt("schema"),
            value.opt("syntheticOnly"),
            namespace,
            value.opt("namespace"),
            frames,
            value.opt("profile").takeUnless { it == JSONObject.NULL },
            profile,
        )
    }

    fun readHandoff(
        notBeforeSeconds: Long,
        expectedSha256: String,
        expectedScreenshotSha256s: List<String>? = null,
    ) {
        val maxBytes = if (profile in setOf(TwoAppSigningProfile.MIXED_POOL, TwoAppSigningProfile.LINKED_TEX)) {
            MAX_MIXED_POOL_HANDOFF_BYTES
        } else {
            MAX_HANDOFF_BYTES
        }
        val bytes = stableRead("handoff-complete.json", maxBytes, notBeforeSeconds)
        val value = try {
            JSONObject(bytes.toString(Charsets.UTF_8))
        } finally {
            bytes.fill(0)
        }
        val screenshotSha256s = (value.opt("screenshotSha256s") as? JSONArray)?.let { array ->
            (0 until array.length()).map { array.get(it) as? String ?: error("invalid_screenshot_hash") }
        }
        val frames = (value.opt("frames") as? JSONArray)?.let { array ->
            (0 until array.length()).map { array.get(it) as? String ?: error("invalid_response_frame") }
        }
        validateHandoffEnvelope(
            value.keys().asSequence().toSet(),
            value.opt("schema"),
            value.opt("syntheticOnly"),
            namespace,
            value.opt("namespace"),
            expectedSha256,
            value.opt("responseSha256"),
            value.opt("profile").takeUnless { it == JSONObject.NULL },
            profile,
            value.opt("source").takeUnless { it == JSONObject.NULL },
            screenshotSha256s,
            frames,
            expectedScreenshotSha256s,
            value.opt("transactionId").takeUnless { it == JSONObject.NULL },
            value.opt("finalizedReceiptSha256").takeUnless { it == JSONObject.NULL },
            value.opt("fundingTransactionId").takeUnless { it == JSONObject.NULL },
            value.opt("paymentTransactionId").takeUnless { it == JSONObject.NULL },
        )
    }

    fun publishResponseCapture(index: Int, total: Int, png: ByteArray): String {
        val validCycle = when (profile) {
            TwoAppSigningProfile.INDEPENDENT_BATCH -> total == 3
            TwoAppSigningProfile.MIXED_POOL, TwoAppSigningProfile.LINKED_TEX -> total in 1..6
            else -> false
        }
        require(validCycle) { "unexpected_response_capture" }
        require(index in 1..total && png.size in 1..8 * 1024 * 1024) {
            "invalid_response_capture"
        }
        val hash = sha256(png)
        atomicBytes("response-frame-${index.toString().padStart(3, '0')}.png", png, replace = false)
        return hash
    }

    fun publishResponseCaptureManifest(screenshotSha256s: List<String>) {
        val schema = when (profile) {
            TwoAppSigningProfile.INDEPENDENT_BATCH -> {
                require(screenshotSha256s.size == 3) { "invalid_response_capture_manifest" }
                "seal.two-app.independent-response-captures.v1"
            }
            TwoAppSigningProfile.MIXED_POOL -> {
                require(screenshotSha256s.size in 1..6) { "invalid_response_capture_manifest" }
                "seal.two-app.mixed-pool-response-captures.v1"
            }
            TwoAppSigningProfile.LINKED_TEX -> {
                require(screenshotSha256s.size in 1..6) { "invalid_response_capture_manifest" }
                "seal.two-app.linked-tex-response-captures.v1"
            }
            else -> error("unexpected_response_capture_manifest")
        }
        require(screenshotSha256s.isNotEmpty()) {
            "invalid_response_capture_manifest"
        }
        require(screenshotSha256s.all(shaPattern::matches)) { "invalid_screenshot_hash" }
        require(screenshotSha256s.toSet().size == screenshotSha256s.size) { "duplicate_screenshot_hash" }
        atomicJson(
            "response-captures.json",
            JSONObject()
                .put("schema", schema)
                .put("syntheticOnly", true)
                .put("namespace", namespace)
                .put("profile", profile.wireId)
                .put("screenshotSha256s", JSONArray(screenshotSha256s)),
        )
    }

    fun publishNativeResponse(bytes: ByteArray) {
        require(bytes.size in 1..1536) { "invalid_native_response" }
        atomicBytes("native-response.cbor", bytes, replace = false)
    }

    fun retireNativeResponse(expectedSha256: String) {
        val bytes = stableRead("native-response.cbor", 1536, 0)
        try {
            require(shaPattern.matches(expectedSha256) && sha256(bytes) == expectedSha256) {
                "wrong_native_response"
            }
        } finally {
            bytes.fill(0)
        }
        Files.delete(root.resolve("native-response.cbor"))
    }

    fun publishResult(
        state: String,
        captures: JSONArray,
        protectedReads: Int,
        nativeCreations: Int,
        nativeResponseBytes: Int? = null,
        nativeResponseSha256: String? = null,
        failure: String? = null,
    ): Long {
        require(
            state in setOf(
                "ready",
                "awaiting_home",
                "request_accepted",
                "request_rejected",
                "review_ready",
                "native_response",
                "signed_response",
                "handoff_accepted",
                "handoff_rejected",
                "complete",
            ),
        ) { "invalid_result_state" }
        require((nativeResponseBytes == null) == (nativeResponseSha256 == null)) { "incomplete_native_response" }
        val value = JSONObject()
            .put("schema", "seal.two-app.signer-result.v1")
            .put("syntheticOnly", true)
            .put("namespace", namespace)
            .put("state", state)
            .put("captures", JSONArray(captures.toString()))
            .put("protectedReads", protectedReads)
            .put("nativeCreations", nativeCreations)
        profile.wireId?.let { value.put("profile", it) }
        if (nativeResponseBytes != null) {
            require(nativeResponseBytes in 1..1536 && shaPattern.matches(nativeResponseSha256!!)) {
                "invalid_native_response"
            }
            value.put(
                "nativeResponse",
                JSONObject().put("bytes", nativeResponseBytes).put("sha256", nativeResponseSha256),
            )
        }
        failure?.let { value.put("failure", it.take(64)) }
        resultLifecycle.requireNext(state)
        val timestamp = atomicJson("result.json", value)
        resultLifecycle.commit(state)
        return timestamp
    }

    private fun stableRead(name: String, maximumBytes: Long, notBeforeSeconds: Long): ByteArray {
        val path = root.resolve(name)
        val before = snapshot(path)
        require(before.size in 1..maximumBytes && before.modifiedSeconds >= notBeforeSeconds) { "stale_or_oversized_$name" }
        fun readOnce(): ByteArray = Files.newInputStream(path, StandardOpenOption.READ).use { input ->
            val output = ByteArrayOutputStream(minOf(before.size, maximumBytes).toInt())
            val chunk = ByteArray(4096)
            while (true) {
                val count = input.read(chunk)
                if (count < 0) break
                require(output.size().toLong() + count <= maximumBytes) { "oversized_$name" }
                output.write(chunk, 0, count)
            }
            chunk.fill(0)
            output.toByteArray()
        }
        val first = readOnce()
        val middle = snapshot(path)
        val second = readOnce()
        val after = snapshot(path)
        try {
            require(before == middle && middle == after && first.contentEquals(second)) { "changed_$name" }
            return first
        } catch (error: Throwable) {
            first.fill(0)
            throw error
        } finally {
            second.fill(0)
        }
    }

    fun requestExists(): Boolean = Files.exists(root.resolve("request.json"), java.nio.file.LinkOption.NOFOLLOW_LINKS)

    fun handoffExists(): Boolean =
        Files.exists(root.resolve("handoff-complete.json"), java.nio.file.LinkOption.NOFOLLOW_LINKS)

    private fun snapshot(path: Path): Snapshot {
        val stat = Os.lstat(path.toString())
        require(OsConstants.S_ISREG(stat.st_mode) && stat.st_nlink == 1L) { "unsafe_${path.fileName}" }
        return Snapshot(stat.st_dev, stat.st_ino, stat.st_nlink, stat.st_size, stat.st_mtime)
    }

    private fun atomicJson(name: String, value: JSONObject): Long {
        val bytes = (value.toString() + "\n").encodeToByteArray()
        try {
            return atomicBytes(name, bytes, replace = true)
        } finally {
            bytes.fill(0)
        }
    }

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
