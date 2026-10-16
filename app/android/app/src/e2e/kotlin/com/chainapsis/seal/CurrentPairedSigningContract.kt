package com.chainapsis.seal

import android.system.Os
import android.system.OsConstants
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

internal data class CurrentPairedRequest(
    val frames: List<String>,
    val requestSha256: String,
    val expectedReviewSha256: String,
    val nativeReview: ByteArray,
)

internal data class CurrentPairedSourceShape(
    val keys: Set<String>,
    val schema: String,
    val syntheticOnly: Boolean,
    val namespace: String,
    val runId: String,
    val network: String,
    val profile: String,
    val sourceIdentities: List<String>,
)

internal data class CurrentPairedReviewInput(
    val pool: String,
    val actionIndex: Int,
    val valueZat: Long,
    val authorization: String,
)

internal data class CurrentPairedReviewOutput(
    val pool: String,
    val role: String,
    val addressKind: String,
    val receiverKind: String,
    val amountZat: Long,
    val memoKind: String,
)

internal data class CurrentPairedReviewShape(
    val schemaVersion: Int,
    val network: String,
    val transactionVersion: Int,
    val scopeKeys: Set<String>,
    val scopeKind: String,
    val bindings: List<String>,
    val inputs: List<CurrentPairedReviewInput>,
    val outputs: List<CurrentPairedReviewOutput>,
    val requiredSignatures: List<Pair<String, Int>>,
    val requiredSignatureCount: Int,
    val feeZat: Long,
    val conventionalFeeZat: Long,
    val feeOverpayZat: Long,
    val externalPaymentZat: Long,
    val externalDebitZat: Long,
)

/** Closed file handshake for the excluded current paired app lane. */
internal class CurrentPairedSigningContract private constructor(
    internal val namespace: String,
    private val root: Path,
    internal val profile: String,
    internal val immediateNoteCount: Int?,
) {
    private data class Snapshot(
        val device: Long,
        val inode: Long,
        val links: Long,
        val size: Long,
        val modifiedSeconds: Long,
    )

    companion object {
        const val PROFILE = "ordinary-public-sapling"
        internal val PROFILES = setOf(
            "ordinary",
            "ordinary-four-change",
            PROFILE,
            "self",
            "maximum",
            "immediate",
        )
        private val namespacePattern = Regex("^[a-f0-9]{32}$")
        private val shaPattern = Regex("^[a-f0-9]{64}$")
        private val gitPattern = Regex("^(?:[a-f0-9]{40}|[a-f0-9]{64})$")
        private const val MAX_CONTROL_BYTES = 128 * 1024L
        private const val MAX_REVIEW_BYTES = 128 * 1024L
        private const val MAX_RESPONSE_BYTES = 64 * 1024L

        fun open(
            filesDirectory: Path,
            namespace: String,
            profile: String = PROFILE,
            immediateNoteCount: Int? = null,
        ): CurrentPairedSigningContract {
            require(namespacePattern.matches(namespace)) { "invalid_namespace" }
            validateProfileSelection(profile, immediateNoteCount)
            requirePrivateDirectory(filesDirectory)
            val parent = filesDirectory.resolve("seal-current-paired")
            createPrivateDirectory(parent)
            val root = parent.resolve(namespace)
            createPrivateDirectory(root)
            return CurrentPairedSigningContract(namespace, root, profile, immediateNoteCount)
        }

        internal fun validateProfileSelection(profile: String, immediateNoteCount: Int?) {
            require(profile in PROFILES) { "invalid_current_profile" }
            require(
                if (profile == "immediate") immediateNoteCount in setOf(3, 17)
                else immediateNoteCount == null,
            ) { "invalid_immediate_note_count" }
        }

        internal fun validateImmediateNoteCountField(value: JSONObject, expected: Int?) {
            validateImmediateNoteCountRaw(
                hasField = value.has("immediateNoteCount"),
                raw = value.opt("immediateNoteCount"),
                expected = expected,
            )
        }

        internal fun validateImmediateNoteCountRaw(
            hasField: Boolean,
            raw: Any?,
            expected: Int?,
        ) {
            require(hasField) { "missing_immediate_note_count" }
            require(
                if (expected == null) raw === JSONObject.NULL
                else raw is Int && raw == expected,
            ) { "wrong_immediate_note_count" }
        }

        internal fun validateSource(
            value: JSONObject,
            schema: String,
            expectedProfile: String = PROFILE,
        ) {
            val expected = setOf(
                "schema", "syntheticOnly", "namespace", "runId", "network", "profile",
                "pocCommit", "pocTree", "companionCommit", "companionTree",
            )
            validateSourceShape(CurrentPairedSourceShape(
                keys = value.keys().asSequence().toSet(),
                schema = value.getString("schema"),
                syntheticOnly = value.getBoolean("syntheticOnly"),
                namespace = value.getString("namespace"),
                runId = value.getString("runId"),
                network = value.getString("network"),
                profile = value.getString("profile"),
                sourceIdentities = listOf(
                    value.getString("pocCommit"), value.getString("pocTree"),
                    value.getString("companionCommit"), value.getString("companionTree"),
                ),
            ), schema, expected, expectedProfile)
        }

        internal fun validateSourceShape(
            value: CurrentPairedSourceShape,
            schema: String,
            expectedKeys: Set<String> = setOf(
                "schema", "syntheticOnly", "namespace", "runId", "network", "profile",
                "pocCommit", "pocTree", "companionCommit", "companionTree",
            ),
            expectedProfile: String = PROFILE,
        ) {
            require(value.keys.containsAll(expectedKeys)) { "missing_source_fields" }
            require(value.schema == schema && value.syntheticOnly) {
                "invalid_source_schema"
            }
            require(namespacePattern.matches(value.namespace)) { "invalid_namespace" }
            require(shaPattern.matches(value.runId)) { "invalid_run_id" }
            require(value.network == "mainnet" && value.profile == expectedProfile &&
                expectedProfile in PROFILES) {
                "invalid_current_profile"
            }
            require(value.sourceIdentities.size == 4 && value.sourceIdentities.all {
                gitPattern.matches(it)
            }) {
                "invalid_source_identity"
            }
        }

        internal fun validateNativeReview(
            review: JSONObject,
            profile: String = PROFILE,
            immediateNoteCount: Int? = null,
        ) {
            validateProfileSelection(profile, immediateNoteCount)
            val expectedKeys = setOf(
                "account_commitment", "action_counts", "consensus_branch_id",
                "conventional_fee_zat", "effect_hash", "expiry_height", "external_debit_zat",
                "external_payment_zat", "fee_overpay_zat", "fee_zat", "inputs", "network",
                "outputs", "pool_balances", "request_digest", "request_id", "required_signatures",
                "resource_usage", "review_hash", "schema_version", "scope", "shielded_sighash",
                "transaction_version",
            )
            require(review.keys().asSequence().toSet() == expectedKeys) { "invalid_review_fields" }
            require(
                review.getInt("schema_version") == 2 &&
                    review.getString("network") == "mainnet" &&
                    review.getInt("transaction_version") == 6,
            ) {
                "invalid_review_schema"
            }
            require(review.getJSONObject("scope").let {
                it.keys().asSequence().toSet() == setOf("kind") && it.getString("kind") == "single"
            }) { "invalid_review_scope" }
            for (key in listOf(
                "account_commitment", "effect_hash", "request_digest", "request_id", "review_hash",
                "shielded_sighash",
            )) {
                require(shaPattern.matches(review.getString(key))) { "invalid_review_binding" }
            }
            val inputs = review.getJSONArray("inputs")
            val signatures = review.getJSONArray("required_signatures")
            val outputs = review.getJSONArray("outputs")
            validateReviewShape(CurrentPairedReviewShape(
                schemaVersion = review.getInt("schema_version"),
                network = review.getString("network"),
                transactionVersion = review.getInt("transaction_version"),
                scopeKeys = review.getJSONObject("scope").keys().asSequence().toSet(),
                scopeKind = review.getJSONObject("scope").getString("kind"),
                bindings = listOf(
                    review.getString("account_commitment"), review.getString("effect_hash"),
                    review.getString("request_digest"), review.getString("request_id"),
                    review.getString("review_hash"), review.getString("shielded_sighash"),
                ),
                inputs = (0 until inputs.length()).map { index ->
                    inputs.getJSONObject(index).let { input ->
                        CurrentPairedReviewInput(
                            input.getString("pool"), input.getInt("action_index"),
                            input.getLong("value_zat"), input.getString("authorization"),
                        )
                    }
                },
                outputs = (0 until outputs.length()).map { index ->
                    outputs.getJSONObject(index).let { output ->
                        require(output.getString("address").isNotEmpty() &&
                            output.getInt("action_index") >= 0) { "invalid_review_output" }
                        CurrentPairedReviewOutput(
                            output.getString("pool"), output.getString("role"),
                            output.getString("address_kind"), output.getString("receiver_kind"),
                            output.getLong("amount_zat"), output.getString("memo_kind"),
                        )
                    }
                },
                requiredSignatures = (0 until signatures.length()).map { index ->
                    signatures.getJSONObject(index).let { signature ->
                        require(signature.keys().asSequence().toSet() == setOf("pool", "action_index")) {
                            "invalid_required_signature"
                        }
                        signature.getString("pool") to signature.getInt("action_index")
                    }
                },
                requiredSignatureCount = review.getJSONObject("resource_usage")
                    .getInt("required_signatures"),
                feeZat = review.getLong("fee_zat"),
                conventionalFeeZat = review.getLong("conventional_fee_zat"),
                feeOverpayZat = review.getLong("fee_overpay_zat"),
                externalPaymentZat = review.getLong("external_payment_zat"),
                externalDebitZat = review.getLong("external_debit_zat"),
            ), profile, immediateNoteCount)
        }

        internal fun validateReviewShape(
            review: CurrentPairedReviewShape,
            profile: String = PROFILE,
            immediateNoteCount: Int? = null,
        ) {
            validateProfileSelection(profile, immediateNoteCount)
            require(review.schemaVersion == 2 && review.network == "mainnet" &&
                review.transactionVersion == 6) { "invalid_review_schema" }
            require(review.scopeKeys == setOf("kind") && review.scopeKind == "single") {
                "invalid_review_scope"
            }
            require(review.bindings.size == 6 && review.bindings.all { shaPattern.matches(it) }) {
                "invalid_review_binding"
            }
            val required = mutableSetOf<Pair<String, Int>>()
            val inputLocations = mutableSetOf<Pair<String, Int>>()
            review.inputs.forEach { input ->
                require(input.pool.isNotEmpty() && input.actionIndex >= 0 && input.valueZat >= 0) {
                    "invalid_input_value"
                }
                val location = input.pool to input.actionIndex
                require(inputLocations.add(location)) { "duplicate_input" }
                when (input.authorization) {
                    "required" -> {
                        require(required.add(location)) { "duplicate_required_input" }
                    }
                    "preauthorized_dummy" -> require(input.valueZat == 0L) { "positive_dummy_input" }
                    else -> error("invalid_input_authorization")
                }
            }
            require(required.isNotEmpty()) { "missing_required_input" }
            require(review.requiredSignatures.toSet().size == review.requiredSignatures.size) {
                "duplicate_required_signature"
            }
            require(review.requiredSignatures.toSet() == required) { "incomplete_required_signatures" }
            require(review.requiredSignatureCount == required.size) { "invalid_required_resource_count" }
            require(review.outputs.all { it.amountZat > 0 && it.memoKind == "empty" }) { "invalid_output" }
            require(review.outputs.all {
                it.role in setOf("external_payment", "owned_external_payment", "owned_internal")
            }) {
                "invalid_output_role"
            }
            require(review.feeZat >= 0 && review.conventionalFeeZat == review.feeZat &&
                review.feeOverpayZat == 0L) { "invalid_fee" }
            require(review.inputs.sumOf { it.valueZat } ==
                review.outputs.sumOf { it.amountZat } + review.feeZat) { "unbalanced_review" }

            val payments = review.outputs.filter { it.role != "owned_internal" }
            val external = payments.filter { it.role == "external_payment" }
            val ownedExternal = payments.filter { it.role == "owned_external_payment" }
            val internal = review.outputs.filter { it.role == "owned_internal" }
            val paymentTotal = payments.sumOf { it.amountZat }
            val externalTotal = external.sumOf { it.amountZat }

            when (profile) {
                PROFILE -> validatePublicSaplingShape(review, external, ownedExternal, internal)
                "ordinary-four-change" ->
                    validateFourChangeShape(review, external, ownedExternal, internal)
                "ordinary" -> validateOrdinaryShape(review, external, ownedExternal, internal)
                "self" -> require(
                    external.isEmpty() && ownedExternal.isNotEmpty() && paymentTotal > 0 &&
                        review.externalPaymentZat == paymentTotal &&
                        review.externalDebitZat == review.feeZat,
                ) { "invalid_self_review" }
                "maximum" -> require(
                    external.isNotEmpty() && ownedExternal.isEmpty() && internal.isEmpty() &&
                        review.externalPaymentZat == externalTotal &&
                        review.externalDebitZat == externalTotal + review.feeZat,
                ) { "invalid_maximum_review" }
                "immediate" -> {
                    val requiredInputs = review.inputs.filter { it.authorization == "required" }
                    require(
                        payments.isEmpty() && internal.size == 1 && internal.single().pool == "ironwood" &&
                            review.externalPaymentZat == 0L && review.externalDebitZat == review.feeZat &&
                            requiredInputs.size == immediateNoteCount &&
                            requiredInputs.all { it.pool == "orchard" && it.valueZat > 0 },
                    ) { "invalid_immediate_review" }
                }
            }
        }

        private fun validatePublicSaplingShape(
            review: CurrentPairedReviewShape,
            external: List<CurrentPairedReviewOutput>,
            ownedExternal: List<CurrentPairedReviewOutput>,
            internal: List<CurrentPairedReviewOutput>,
        ) {
            val positiveRequired = review.inputs.filter {
                it.authorization == "required" && it.valueZat > 0
            }.map { it.pool to it.valueZat }.sortedWith(
                compareBy<Pair<String, Long>> { it.first }.thenBy { it.second },
            )
            require(positiveRequired == listOf("ironwood" to 100_000L, "ironwood" to 100_000L)) {
                "invalid_positive_funding"
            }
            require(review.outputs.size == 2 && external.size == 1 &&
                ownedExternal.isEmpty() && internal.size == 1) { "invalid_output_count" }
            val payment = external.single()
            require(payment.pool == "sapling" && payment.addressKind == "sapling" &&
                payment.receiverKind == "sapling" && payment.amountZat == 150_000L) {
                "invalid_public_sapling_payment"
            }
            val change = internal.single()
            require(change.pool == "ironwood" && change.amountZat == 50_000L - review.feeZat) {
                "invalid_ironwood_change"
            }
            require(review.externalPaymentZat == 150_000L &&
                review.externalDebitZat == 150_000L + review.feeZat) { "invalid_fee_or_debit" }
        }

        private fun validateOrdinaryShape(
            review: CurrentPairedReviewShape,
            external: List<CurrentPairedReviewOutput>,
            ownedExternal: List<CurrentPairedReviewOutput>,
            internal: List<CurrentPairedReviewOutput>,
        ) {
            val positiveRequired = review.inputs.filter {
                it.authorization == "required" && it.valueZat > 0
            }
            require(review.inputs.all { it.pool == "ironwood" } &&
                positiveRequired.size == 2 && positiveRequired.all { it.valueZat == 100_000L } &&
                review.inputs.sumOf { it.valueZat } == 200_000L) { "invalid_ordinary_funding" }
            require(review.outputs.size == 2 && external.size == 1 &&
                ownedExternal.isEmpty() && internal.size == 1) { "invalid_ordinary_output_count" }
            val payment = external.single()
            val change = internal.single()
            require(payment.pool == "ironwood" && payment.addressKind == "unified" &&
                payment.receiverKind == "orchard" && payment.amountZat == 150_000L &&
                change.pool == "ironwood" && change.addressKind == "unified" &&
                change.receiverKind == "orchard" && change.amountZat == 40_000L &&
                review.feeZat == 10_000L && review.externalPaymentZat == 150_000L &&
                review.externalDebitZat == 160_000L) { "invalid_ordinary_review" }
        }

        private fun validateFourChangeShape(
            review: CurrentPairedReviewShape,
            external: List<CurrentPairedReviewOutput>,
            ownedExternal: List<CurrentPairedReviewOutput>,
            internal: List<CurrentPairedReviewOutput>,
        ) {
            val positiveRequired = review.inputs.filter {
                it.authorization == "required" && it.valueZat > 0
            }
            require(review.inputs.all { it.pool == "ironwood" } &&
                positiveRequired.size == 1 && positiveRequired.single().valueZat == 100_000_000L &&
                review.inputs.sumOf { it.valueZat } == 100_000_000L) {
                "invalid_four_change_funding"
            }
            require(review.outputs.size == 5 && external.size == 1 &&
                ownedExternal.isEmpty() && internal.size == 4) { "invalid_four_change_output_count" }
            val payment = external.single()
            require(payment.pool == "ironwood" && payment.receiverKind == "orchard" &&
                payment.amountZat == 10_000L && internal.all {
                    it.pool == "ironwood" && it.amountZat == 24_991_250L
                } && review.feeZat == 25_000L && review.externalPaymentZat == 10_000L &&
                review.externalDebitZat == 35_000L) { "invalid_four_change_review" }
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
            "pairing.cbor", "pairing-ready.json", "pairing-consumed.json", "request.json",
            "native-review.json", "review-ready.json", "response.cbor", "response-ready.json",
            "response-consumed.json", "complete.json",
        ).forEach { Files.deleteIfExists(root.resolve(it)) }
    }

    fun publishPairing(bytes: ByteArray): Long {
        require(bytes.size in 1..2048) { "invalid_pairing" }
        atomicBytes("pairing.cbor", bytes, replace = false)
        return atomicJson(
            "pairing-ready.json",
            JSONObject()
                .put("schema", "seal.current-paired-android-pairing-ready.v1")
                .put("syntheticOnly", true)
                .put("namespace", namespace)
                .put("profile", profile)
                .put("immediateNoteCount", immediateNoteCount ?: JSONObject.NULL)
                .put("pairingSha256", sha256(bytes))
                .put("pairingBytes", bytes.size),
        )
    }

    fun pairingConsumedExists(): Boolean = exists("pairing-consumed.json")

    fun readPairingConsumed(notBeforeSeconds: Long, expectedSha256: String) {
        val value = stableJson("pairing-consumed.json", notBeforeSeconds)
        require(value.keys().asSequence().toSet() == setOf(
            "schema", "syntheticOnly", "namespace", "profile", "immediateNoteCount",
            "pairingSha256", "captureReceiptSha256",
        )) { "invalid_pairing_consumed_fields" }
        require(value.getString("schema") == "seal.current-paired-android-pairing-consumed.v1" &&
            value.getBoolean("syntheticOnly") && value.getString("namespace") == namespace &&
            value.getString("profile") == profile && hasExpectedNoteCount(value) &&
            value.getString("pairingSha256") == expectedSha256 &&
            shaPattern.matches(value.getString("captureReceiptSha256"))) { "invalid_pairing_consumed" }
    }

    fun requestExists(): Boolean = exists("request.json") && exists("native-review.json")

    fun readRequest(notBeforeSeconds: Long): CurrentPairedRequest {
        val value = stableJson("request.json", notBeforeSeconds)
        validateSource(value, "seal.current-paired-android-request.v1", profile)
        require(value.getString("namespace") == namespace) { "wrong_namespace" }
        val expectedKeys = setOf(
            "schema", "syntheticOnly", "namespace", "runId", "network", "profile", "pocCommit",
            "pocTree", "companionCommit", "companionTree", "requestSha256", "expectedReviewSha256",
            "nativeReviewSha256", "frames", "immediateNoteCount",
        )
        require(value.keys().asSequence().toSet() == expectedKeys) { "invalid_request_fields" }
        require(hasExpectedNoteCount(value)) { "wrong_immediate_note_count" }
        val framesArray = value.getJSONArray("frames")
        val frames = (0 until framesArray.length()).map { framesArray.getString(it) }
        val nativeReview = stableRead("native-review.json", MAX_REVIEW_BYTES, notBeforeSeconds)
        require(sha256(nativeReview) == value.getString("nativeReviewSha256")) { "wrong_native_review" }
        validateNativeReview(JSONObject(nativeReview.toString(Charsets.UTF_8)), profile, immediateNoteCount)
        for (key in listOf("requestSha256", "expectedReviewSha256", "nativeReviewSha256")) {
            require(shaPattern.matches(value.getString(key))) { "invalid_request_hash" }
        }
        return CurrentPairedRequest(
            TwoAppSigningContract.validateFrames(frames),
            value.getString("requestSha256"),
            value.getString("expectedReviewSha256"),
            nativeReview,
        )
    }

    fun publishReviewReady(request: CurrentPairedRequest, nativeReviewSha256: String): Long {
        require(nativeReviewSha256 == sha256(request.nativeReview)) { "wrong_native_review" }
        return atomicJson(
            "review-ready.json",
            JSONObject()
                .put("schema", "seal.current-paired-android-review-ready.v1")
                .put("syntheticOnly", true)
                .put("namespace", namespace)
                .put("profile", profile)
                .put("immediateNoteCount", immediateNoteCount ?: JSONObject.NULL)
                .put("requestSha256", request.requestSha256)
                .put("expectedReviewSha256", request.expectedReviewSha256)
                .put("nativeReviewSha256", nativeReviewSha256),
        )
    }

    fun publishResponse(bytes: ByteArray, request: CurrentPairedRequest): Long {
        require(bytes.size in 1..MAX_RESPONSE_BYTES.toInt()) { "invalid_response" }
        atomicBytes("response.cbor", bytes, replace = false)
        return atomicJson(
            "response-ready.json",
            JSONObject()
                .put("schema", "seal.current-paired-android-response-ready.v1")
                .put("syntheticOnly", true)
                .put("namespace", namespace)
                .put("profile", profile)
                .put("immediateNoteCount", immediateNoteCount ?: JSONObject.NULL)
                .put("requestSha256", request.requestSha256)
                .put("responseSha256", sha256(bytes))
                .put("responseBytes", bytes.size),
        )
    }

    fun responseConsumedExists(): Boolean = exists("response-consumed.json")

    fun readResponseConsumed(notBeforeSeconds: Long, requestSha256: String, responseSha256: String) {
        val value = stableJson("response-consumed.json", notBeforeSeconds)
        require(value.keys().asSequence().toSet() == setOf(
            "schema", "syntheticOnly", "namespace", "profile", "immediateNoteCount",
            "requestSha256", "responseSha256", "nativeReceiptSha256", "captureReceiptSha256",
        )) { "invalid_response_consumed_fields" }
        require(value.getString("schema") == "seal.current-paired-android-response-consumed.v1" &&
            value.getBoolean("syntheticOnly") && value.getString("namespace") == namespace &&
            value.getString("profile") == profile && hasExpectedNoteCount(value) &&
            value.getString("requestSha256") == requestSha256 &&
            value.getString("responseSha256") == responseSha256 &&
            shaPattern.matches(value.getString("nativeReceiptSha256")) &&
            shaPattern.matches(value.getString("captureReceiptSha256"))) { "invalid_response_consumed" }
    }

    fun publishComplete(requestSha256: String, responseSha256: String) {
        atomicJson(
            "complete.json",
            JSONObject()
                .put("schema", "seal.current-paired-android-complete.v1")
                .put("syntheticOnly", true)
                .put("namespace", namespace)
                .put("profile", profile)
                .put("immediateNoteCount", immediateNoteCount ?: JSONObject.NULL)
                .put("requestSha256", requestSha256)
                .put("responseSha256", responseSha256)
                .put("returnedHome", true),
        )
    }

    private fun hasExpectedNoteCount(value: JSONObject): Boolean =
        runCatching {
            validateImmediateNoteCountField(value, immediateNoteCount)
        }.isSuccess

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

    private fun snapshot(path: Path): Snapshot {
        val stat = Os.lstat(path.toString())
        require(OsConstants.S_ISREG(stat.st_mode) && stat.st_nlink == 1L) { "unsafe_${path.fileName}" }
        return Snapshot(stat.st_dev, stat.st_ino, stat.st_nlink, stat.st_size, stat.st_mtime)
    }

    private fun atomicJson(name: String, value: JSONObject): Long =
        atomicBytes(name, (value.toString() + "\n").encodeToByteArray(), replace = true)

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
