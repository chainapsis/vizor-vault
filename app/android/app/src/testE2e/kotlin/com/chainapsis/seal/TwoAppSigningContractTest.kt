package com.chainapsis.seal

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class TwoAppSigningContractTest {
    @Test
    fun `linked handoff requires its exact profile both final ids and captured frame hashes`() {
        val profile = TwoAppSigningProfile.LINKED_TEX
        val namespace = "0123456789abcdef"
        val responseHash = "ab".repeat(32)
        val hashes = listOf("11".repeat(32), "22".repeat(32), "33".repeat(32))
        val frames = listOf("ur:bytes/1-3/lpadamcs", "ur:bytes/2-3/oeadgdst", "ur:bytes/3-3/axhdclao")
        val keys = setOf("schema", "syntheticOnly", "namespace", "profile", "source",
            "responseSha256", "screenshotSha256s", "frames", "fundingTransactionId",
            "paymentTransactionId", "finalizedReceiptSha256")
        fun validate(fields: Set<String> = keys, funding: Any? = "cc".repeat(32),
            payment: Any? = "dd".repeat(32), selected: TwoAppSigningProfile = profile,
            captured: List<String> = hashes) {
            TwoAppSigningContract.validateHandoffEnvelope(fields, profile.handoffSchema, true,
                namespace, namespace, responseHash, responseHash, profile.wireId, selected,
                "actual-haze-app-qr-pixels", hashes, frames, captured,
                finalizedReceiptSha256 = "ee".repeat(32), fundingTransactionId = funding,
                paymentTransactionId = payment)
        }
        validate()
        assertThrows(IllegalArgumentException::class.java) { validate(fields = keys - "paymentTransactionId") }
        assertThrows(IllegalArgumentException::class.java) { validate(fields = keys + "transactionId") }
        assertThrows(IllegalArgumentException::class.java) { validate(payment = "cc".repeat(32)) }
        assertThrows(IllegalArgumentException::class.java) { validate(payment = "not-a-txid") }
        assertThrows(IllegalArgumentException::class.java) { validate(funding = null) }
        assertThrows(IllegalArgumentException::class.java) { validate(selected = TwoAppSigningProfile.MIXED_POOL) }
        assertThrows(IllegalArgumentException::class.java) { validate(captured = hashes.reversed()) }
        TwoAppSigningContract.validateRequestEnvelope(setOf("schema", "syntheticOnly", "namespace", "profile", "frames"),
            profile.requestSchema, true, namespace, namespace, frames, profile.wireId, profile)
        assertThrows(IllegalArgumentException::class.java) {
            TwoAppSigningContract.validateRequestEnvelope(setOf("schema", "syntheticOnly", "namespace", "profile", "frames"),
                TwoAppSigningProfile.MIXED_POOL.requestSchema, true, namespace, namespace, frames, profile.wireId, profile)
        }
    }

    @Test
    fun `response capture admits only the expected multipart frame pixels`() {
        val frames = listOf(
            "ur:bytes/1-3/lpadamcs",
            "ur:bytes/2-3/oeadgdst",
            "ur:bytes/3-3/axhdclao",
        )

        assertFalse(TwoAppResponseCaptureCycle.acceptsDecodedFrame(frames[0], 2, 3))
        assertTrue(TwoAppResponseCaptureCycle.acceptsDecodedFrame(frames[1], 2, 3))
        assertFalse(TwoAppResponseCaptureCycle.acceptsDecodedFrame(frames[2], 2, 3))
        assertFalse(TwoAppResponseCaptureCycle.acceptsDecodedFrame("ur:bytes/2-4/oeadgdst", 2, 3))
        assertFalse(TwoAppResponseCaptureCycle.acceptsDecodedFrame("ur:bytes/2-3/UPPERCASE", 2, 3))
        assertFalse(TwoAppResponseCaptureCycle.acceptsDecodedFrame(frames[1], 0, 3))
        assertFalse(TwoAppResponseCaptureCycle.acceptsDecodedFrame("a".repeat(4097), 2, 3))
        assertTrue(TwoAppResponseCaptureCycle.acceptsDecodedFrame("ur:bytes/lpadamcs", 1, 1))
        assertFalse(TwoAppResponseCaptureCycle.acceptsDecodedFrame("ur:bytes/1-1/lpadamcs", 1, 1))
    }

    @Test
    fun `request frames require bounded byte UR values`() {
        val values = listOf("ur:bytes/1-2/lpadamcs", "ur:bytes/2-2/oeadgdst")

        assertEquals(values, TwoAppSigningContract.validateFrames(values))
        assertThrows(IllegalArgumentException::class.java) {
            TwoAppSigningContract.validateFrames(emptyList())
        }
        assertThrows(IllegalArgumentException::class.java) {
            TwoAppSigningContract.validateFrames(List(129) { "ur:bytes/lpadamcs" })
        }
        assertThrows(IllegalArgumentException::class.java) {
            TwoAppSigningContract.validateFrames(listOf("https://example.invalid/request"))
        }
        assertThrows(IllegalArgumentException::class.java) {
            TwoAppSigningContract.validateFrames(listOf("ur:bytes/UPPERCASE"))
        }
    }

    @Test
    fun `request envelope rejects expanded scope and wrong namespace`() {
        val fields = setOf("schema", "syntheticOnly", "namespace", "frames")
        val frames = listOf("ur:bytes/lpadamcs")

        assertEquals(
            frames,
            TwoAppSigningContract.validateRequestEnvelope(
                fields,
                "vizor.offline-ordinary-request.v1",
                true,
                "0123456789abcdef",
                "0123456789abcdef",
                frames,
            ).frames,
        )
        assertThrows(IllegalArgumentException::class.java) {
            TwoAppSigningContract.validateRequestEnvelope(
                fields + "account",
                "vizor.offline-ordinary-request.v1",
                true,
                "0123456789abcdef",
                "0123456789abcdef",
                frames,
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            TwoAppSigningContract.validateRequestEnvelope(
                fields,
                "vizor.offline-ordinary-request.v1",
                true,
                "0123456789abcdef",
                "fedcba9876543210",
                frames,
            )
        }
    }

    @Test
    fun `multiple recipient handoff requires its disjoint profile and schema`() {
        val namespace = "0123456789abcdef"
        val responseHash = "a5".repeat(32)
        val profile = TwoAppSigningProfile.MULTIPLE_RECIPIENT
        val frames = listOf("ur:bytes/lpadamcs")

        assertEquals(
            frames,
            TwoAppSigningContract.validateRequestEnvelope(
                setOf("schema", "syntheticOnly", "namespace", "profile", "frames"),
                profile.requestSchema,
                true,
                namespace,
                namespace,
                frames,
                profile.wireId,
                profile,
            ).frames,
        )
        TwoAppSigningContract.validateHandoffEnvelope(
            setOf("schema", "syntheticOnly", "namespace", "profile", "responseSha256"),
            profile.handoffSchema,
            true,
            namespace,
            namespace,
            responseHash,
            responseHash,
            profile.wireId,
            profile,
        )
        assertThrows(IllegalArgumentException::class.java) {
            TwoAppSigningContract.validateRequestEnvelope(
                setOf("schema", "syntheticOnly", "namespace", "profile", "frames"),
                "vizor.offline-ordinary-request.v1",
                true,
                namespace,
                namespace,
                frames,
                profile.wireId,
                profile,
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            TwoAppSigningContract.validateHandoffEnvelope(
                setOf("schema", "syntheticOnly", "namespace", "profile", "responseSha256"),
                profile.handoffSchema,
                true,
                namespace,
                namespace,
                responseHash,
                responseHash,
                "independent_transaction_batch_v1",
                profile,
            )
        }
    }

    @Test
    fun `independent batch requires exactly three ordered response frames and screenshot hashes`() {
        val namespace = "0123456789abcdef"
        val responseHash = "a5".repeat(32)
        val profile = TwoAppSigningProfile.INDEPENDENT_BATCH
        val frames = listOf(
            "ur:bytes/1-3/lpadamcs",
            "ur:bytes/2-3/oeadgdst",
            "ur:bytes/3-3/axhdclao",
        )
        val screenshotHashes = listOf("11".repeat(32), "22".repeat(32), "33".repeat(32))

        assertEquals(
            frames,
            TwoAppSigningContract.validateRequestEnvelope(
                setOf("schema", "syntheticOnly", "namespace", "profile", "frames"),
                profile.requestSchema,
                true,
                namespace,
                namespace,
                frames,
                profile.wireId,
                profile,
            ).frames,
        )
        val keys = setOf(
            "schema", "syntheticOnly", "namespace", "profile", "source",
            "responseSha256", "screenshotSha256s", "frames",
        )
        TwoAppSigningContract.validateHandoffEnvelope(
            keys, profile.handoffSchema, true, namespace, namespace, responseHash,
            responseHash, profile.wireId, profile, "actual-signer-app-pixels",
            screenshotHashes, frames,
        )
        assertThrows(IllegalArgumentException::class.java) {
            TwoAppSigningContract.validateHandoffEnvelope(
                keys, profile.handoffSchema, true, namespace, namespace, responseHash,
                responseHash, profile.wireId, profile, "actual-signer-app-pixels",
                screenshotHashes, listOf(frames[1], frames[0], frames[2]),
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            TwoAppSigningContract.validateHandoffEnvelope(
                keys, profile.handoffSchema, true, namespace, namespace, responseHash,
                responseHash, profile.wireId, profile, "actual-signer-app-pixels",
                screenshotHashes.dropLast(1), frames,
            )
        }
    }

    @Test
    fun `mixed pool request requires its exact schema profile and fields`() {
        val namespace = "0123456789abcdef"
        val profile = TwoAppSigningProfile.MIXED_POOL
        val frames = listOf("ur:bytes/lpadamcs")
        val keys = setOf("schema", "syntheticOnly", "namespace", "profile", "frames")

        assertEquals(
            frames,
            TwoAppSigningContract.validateRequestEnvelope(
                keys,
                profile.requestSchema,
                true,
                namespace,
                namespace,
                frames,
                profile.wireId,
                profile,
            ).frames,
        )
        assertThrows(IllegalArgumentException::class.java) {
            TwoAppSigningContract.validateRequestEnvelope(
                keys,
                "vizor.offline-independent-batch-request.v1",
                true,
                namespace,
                namespace,
                frames,
                profile.wireId,
                profile,
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            TwoAppSigningContract.validateRequestEnvelope(
                keys,
                profile.requestSchema,
                true,
                namespace,
                namespace,
                frames,
                "independent_transaction_batch_v1",
                profile,
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            TwoAppSigningContract.validateRequestEnvelope(
                keys + "account",
                profile.requestSchema,
                true,
                namespace,
                namespace,
                frames,
                profile.wireId,
                profile,
            )
        }
    }

    @Test
    fun `mixed pool handoff binds captured pixels semantic frames and finalized identity`() {
        val namespace = "0123456789abcdef"
        val responseHash = "a5".repeat(32)
        val transactionId = "b6".repeat(32)
        val finalizedReceiptHash = "c7".repeat(32)
        val profile = TwoAppSigningProfile.MIXED_POOL
        val frames = listOf(
            "ur:bytes/1-3/lpadamcs",
            "ur:bytes/2-3/oeadgdst",
            "ur:bytes/3-3/axhdclao",
        )
        val screenshotHashes = listOf("11".repeat(32), "22".repeat(32), "33".repeat(32))
        val keys = setOf(
            "schema", "syntheticOnly", "namespace", "profile", "source",
            "responseSha256", "screenshotSha256s", "frames", "transactionId",
            "finalizedReceiptSha256",
        )

        TwoAppSigningContract.validateHandoffEnvelope(
            keys, profile.handoffSchema, true, namespace, namespace, responseHash,
            responseHash, profile.wireId, profile, "actual-haze-app-qr-pixels",
            screenshotHashes, frames, screenshotHashes, transactionId, finalizedReceiptHash,
        )
        TwoAppSigningContract.validateHandoffEnvelope(
            keys, profile.handoffSchema, true, namespace, namespace, responseHash,
            responseHash, profile.wireId, profile, "actual-haze-app-qr-pixels",
            listOf(screenshotHashes[0]), listOf("ur:bytes/lpadamcs"),
            listOf(screenshotHashes[0]), transactionId, finalizedReceiptHash,
        )

        assertThrows(IllegalArgumentException::class.java) {
            TwoAppSigningContract.validateHandoffEnvelope(
                keys + "memo", profile.handoffSchema, true, namespace, namespace, responseHash,
                responseHash, profile.wireId, profile, "actual-haze-app-qr-pixels",
                screenshotHashes, frames, screenshotHashes, transactionId, finalizedReceiptHash,
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            TwoAppSigningContract.validateHandoffEnvelope(
                keys, "vizor.offline-independent-batch-handoff-complete.v1", true,
                namespace, namespace, responseHash, responseHash, profile.wireId, profile,
                "actual-haze-app-qr-pixels", screenshotHashes, frames, screenshotHashes,
                transactionId, finalizedReceiptHash,
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            TwoAppSigningContract.validateHandoffEnvelope(
                keys, profile.handoffSchema, true, namespace, namespace, responseHash,
                responseHash, "independent_transaction_batch_v1", profile,
                "actual-haze-app-qr-pixels", screenshotHashes, frames, screenshotHashes,
                transactionId, finalizedReceiptHash,
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            TwoAppSigningContract.validateHandoffEnvelope(
                keys, profile.handoffSchema, true, namespace, namespace, responseHash,
                responseHash, profile.wireId, profile, "actual-signer-app-pixels",
                screenshotHashes, frames, screenshotHashes, transactionId, finalizedReceiptHash,
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            TwoAppSigningContract.validateHandoffEnvelope(
                keys, profile.handoffSchema, true, namespace, namespace, responseHash,
                responseHash, profile.wireId, profile, "actual-haze-app-qr-pixels",
                screenshotHashes, frames, listOf("44".repeat(32), "55".repeat(32), "66".repeat(32)),
                transactionId, finalizedReceiptHash,
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            TwoAppSigningContract.validateHandoffEnvelope(
                keys, profile.handoffSchema, true, namespace, namespace, responseHash,
                responseHash, profile.wireId, profile, "actual-haze-app-qr-pixels",
                listOf(screenshotHashes[0], screenshotHashes[0], screenshotHashes[2]), frames,
                listOf(screenshotHashes[0], screenshotHashes[0], screenshotHashes[2]),
                transactionId, finalizedReceiptHash,
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            TwoAppSigningContract.validateHandoffEnvelope(
                keys, profile.handoffSchema, true, namespace, namespace, responseHash,
                responseHash, profile.wireId, profile, "actual-haze-app-qr-pixels",
                screenshotHashes, listOf(frames[1], frames[0], frames[2]), screenshotHashes,
                transactionId, finalizedReceiptHash,
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            val sevenHashes = (1..7).map { it.toString().padStart(2, '0').repeat(32) }
            val sevenFrames = (1..7).map { "ur:bytes/$it-7/lpadamcs" }
            TwoAppSigningContract.validateHandoffEnvelope(
                keys, profile.handoffSchema, true, namespace, namespace, responseHash,
                responseHash, profile.wireId, profile, "actual-haze-app-qr-pixels",
                sevenHashes, sevenFrames, sevenHashes, transactionId, finalizedReceiptHash,
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            TwoAppSigningContract.validateHandoffEnvelope(
                keys, profile.handoffSchema, true, namespace, namespace, responseHash,
                responseHash, profile.wireId, profile, "actual-haze-app-qr-pixels",
                screenshotHashes, frames, screenshotHashes, transactionId.uppercase(),
                finalizedReceiptHash,
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            TwoAppSigningContract.validateHandoffEnvelope(
                keys, profile.handoffSchema, true, namespace, namespace, responseHash,
                responseHash, profile.wireId, profile, "actual-haze-app-qr-pixels",
                screenshotHashes, frames, screenshotHashes, transactionId, "c7",
            )
        }
    }

    @Test
    fun `handoff binds exact namespace and response hash`() {
        val namespace = "0123456789abcdef"
        val responseHash = "a5".repeat(32)

        TwoAppSigningContract.validateHandoffNamespaceAndHash(
            namespace,
            namespace,
            responseHash,
            responseHash,
        )
        TwoAppSigningContract.validateHandoffEnvelope(
            setOf("schema", "syntheticOnly", "namespace", "responseSha256"),
            "vizor.offline-ordinary-handoff-complete.v1",
            true,
            namespace,
            namespace,
            responseHash,
            responseHash,
        )
        assertThrows(IllegalArgumentException::class.java) {
            TwoAppSigningContract.validateHandoffNamespaceAndHash(
                namespace,
                "fedcba9876543210",
                responseHash,
                responseHash,
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            TwoAppSigningContract.validateHandoffNamespaceAndHash(
                namespace,
                namespace,
                responseHash,
                "b6".repeat(32),
            )
        }
    }

    @Test
    fun `response digest is stable lowercase hex`() {
        assertEquals(
            "039058c6f2c0cb492c533b0a4d14ef77cc0f78abccced5287d84a1a2011cfb81",
            TwoAppSigningContract.sha256(byteArrayOf(1, 2, 3)),
        )
    }

    @Test
    fun `result lifecycle admits only the signer handshake order`() {
        val lifecycle = TwoAppResultLifecycle()

        listOf(
            "awaiting_home",
            "ready",
            "request_accepted",
            "review_ready",
            "native_response",
            "signed_response",
            "handoff_accepted",
            "complete",
        ).forEach(lifecycle::commit)

        assertThrows(IllegalArgumentException::class.java) { lifecycle.commit("complete") }
    }

    @Test
    fun `result lifecycle keeps rejection terminal`() {
        val request = TwoAppResultLifecycle()
        request.commit("awaiting_home")
        request.commit("ready")
        request.commit("request_rejected")
        assertThrows(IllegalArgumentException::class.java) { request.commit("request_accepted") }

        val handoff = TwoAppResultLifecycle()
        listOf(
            "awaiting_home",
            "ready",
            "request_accepted",
            "review_ready",
            "native_response",
            "signed_response",
            "handoff_rejected",
        ).forEach(handoff::commit)
        assertThrows(IllegalArgumentException::class.java) { handoff.commit("complete") }
    }
}
