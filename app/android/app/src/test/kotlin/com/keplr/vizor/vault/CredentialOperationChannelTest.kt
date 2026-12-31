package com.keplr.vizor.vault

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer
import java.nio.ByteOrder
import org.junit.Assert.*
import org.junit.Test

class CredentialOperationChannelTest {
    @Test fun passphraseAccountSubmitAloneAdmits256ByteInputsWithoutExpandingOtherScalars() {
        val messenger = Messenger(); val endpoint = Endpoint()
        var purposes = 0
        CredentialOperationChannel(messenger, endpoint, publishSessionState = { true }, sessionDeliveryFailed = {}, secretInput = { _, _, reply ->
            purposes++
            reply(mapOf("version" to 1, "id" to operation, "status" to "accepted"))
        })
        val extra = mapOf("version" to 1, "id" to operation, "token" to ByteArray(32) { 1 },
            "primary" to ByteArray(256) { 65 }, "confirmation" to ByteArray(256) { 66 })
        messenger.receive(packet("passphraseAccount.submit", extra))
        assertEquals(1, purposes)
        for (invalid in listOf(
            extra + ("primary" to ByteArray(257)),
            extra + ("confirmation" to "x".repeat(256)),
            extra + ("token" to ByteArray(65)),
            extra + ("unexpected" to 1),
        )) messenger.receive(packet("passphraseAccount.submit", invalid))
        messenger.receive(packet("passphraseAccount.begin", extra))
        messenger.receive(packet("recoveryInput.submit", extra))
        messenger.receive(packet("verify", fields() + ("primary" to ByteArray(65))))
        assertEquals(1, purposes)
        assertEquals(0, endpoint.calls)
        assertEquals(0, endpoint.failed)
        assertTrue(messenger.replies.drop(1).all { codec.decodeEnvelope(ByteBuffer.wrap(it)) == null })
    }

    @Test fun purposeInputAdoptsBeforePacketErasureAndErasesOnlyOwnedReplyBytes() {
        val messenger = Messenger(); val endpoint = Endpoint()
        var borrowed: ByteArray? = null
        var adopted: ByteArray? = null
        val replyToken = ByteArray(32) { 7 }
        CredentialOperationChannel(messenger, endpoint, publishSessionState = { true }, sessionDeliveryFailed = {}, secretInput = { method, arguments, reply ->
            assertEquals("recoveryInput.submit", method)
            val fields = arguments as Map<*, *>
            borrowed = fields["indices"] as ByteArray
            adopted = borrowed!!.copyOf()
            reply(mapOf("version" to 1, "id" to fields["id"], "generation" to fields["generation"],
                "revision" to fields["revision"], "operation" to fields["operation"],
                "status" to "input", "token" to replyToken))
        })
        messenger.receive(packet("recoveryInput.submit", mapOf("version" to 1,
            "id" to operation, "generation" to 1, "revision" to 3, "operation" to operation,
            "token" to ByteArray(32) { 3 }, "indices" to ByteArray(48) { if (it % 2 == 0) 0 else 1 })))
        assertEquals(0, endpoint.calls)
        assertTrue(checkNotNull(borrowed).all { it == 0.toByte() })
        assertTrue(checkNotNull(adopted).any { it != 0.toByte() })
        assertTrue(replyToken.all { it == 0.toByte() })
        val decoded = codec.decodeEnvelope(ByteBuffer.wrap(messenger.replies.single())) as Map<*, *>
        assertTrue((decoded["token"] as ByteArray).all { it == 7.toByte() })
        assertTrue(messenger.engineBorrowed.all { buffer ->
            (0 until buffer.position()).all { buffer.get(it) == 0.toByte() } })
        adopted!!.fill(0)
    }

    @Test fun recoveryCheckAllowsOneWorkerAndInvalidatesCancelledResults() {
        val slot = RecoveryCheckSlot()
        val input = ByteArray(48) { 1 }
        val queued = checkNotNull(slot.begin(input))
        assertNull(slot.begin(input))
        slot.cancel()
        assertNull(queued.verify { error("cancelled input must not reach Rust") })
        assertFalse(slot.finish(queued))
        val running = checkNotNull(slot.begin(input))
        var observed: ByteBuffer? = null
        runCatching { running.verify { observed = it; slot.cancel(); error("native failure") } }
        val bytes = checkNotNull(observed)
        assertTrue(bytes.isDirect)
        assertTrue((0 until bytes.capacity()).all { bytes.get(it) == 0.toByte() })
        assertFalse(slot.finish(running))
        val retry = checkNotNull(slot.begin(input))
        assertFalse(slot.finish(queued))
        assertTrue(slot.finish(retry))
    }

    @Test fun recoveryCheckRoutesOnSecretChannelWithinBoundsAndErasesInput() {
        val messenger = Messenger(); val endpoint = Endpoint()
        var borrowed: ByteArray? = null
        var routed = 0
        CredentialOperationChannel(messenger, endpoint, publishSessionState = { true }, sessionDeliveryFailed = {}, secretInput = { method, arguments, reply ->
            assertEquals("recoveryCheck.verify", method)
            routed++
            val fields = arguments as Map<*, *>
            borrowed = fields["indices"] as ByteArray
            reply(mapOf("version" to 1, "operation" to fields["operation"], "status" to "matched"))
        })
        messenger.receive(packet("recoveryCheck.verify", mapOf("version" to 1,
            "operation" to operation, "indices" to ByteArray(48) { if (it == 47) 102 else 0 })))
        // Reject oversized indices (> 64 bytes) before dispatching to secretInput.
        messenger.receive(packet("recoveryCheck.verify", mapOf("version" to 1,
            "operation" to operation, "indices" to ByteArray(65) { 1 })))
        assertEquals(1, routed)
        assertEquals(0, endpoint.calls)
        assertTrue(checkNotNull(borrowed).all { it == 0.toByte() })
        val decoded = codec.decodeEnvelope(ByteBuffer.wrap(messenger.replies.first())) as Map<*, *>
        assertEquals("matched", decoded["status"])
        assertNull(codec.decodeEnvelope(ByteBuffer.wrap(messenger.replies[1])))
    }

    @Test fun purposeInputEncodeFailureSettlesOnceAndRetiresTheNativeEndpoint() {
        val messenger = Messenger(); val endpoint = Endpoint()
        CredentialOperationChannel(messenger, endpoint, publishSessionState = { true }, sessionDeliveryFailed = {}, secretInput = { _, _, reply ->
            reply(mapOf("oversized" to "x".repeat(4097)))
        })
        messenger.receive(packet("recoveryInput.begin", mapOf("version" to 1)))
        assertEquals(1, endpoint.failed)
        assertEquals(1, messenger.replies.size)
        assertNull(codec.decodeEnvelope(ByteBuffer.wrap(messenger.replies.single())))
    }
    @Test fun sessionSnapshotPrecedesPrivacyAndSecretReplyAndBootstrapAbsenceIsKnown() {
        val messenger = Messenger(); val endpoint = Endpoint()
        lateinit var channel: CredentialOperationChannel
        var snapshotFailures = 0
        val state = SessionSnapshot(1, 0, 0, 1, 0uL, 0, 0).fields()
        channel = CredentialOperationChannel(messenger, endpoint,
            publishSessionState = { channel.sessionState(state) },
            sessionDeliveryFailed = { snapshotFailures++ },
            secretInput = { _, _, reply -> reply(mapOf("version" to 1, "id" to operation, "status" to "input")) })
        channel.privacyCover(AppPrivacyTuple(1, 1, AppPrivacyState.LOCKED), held = true)
        assertEquals(listOf("sessionState", "privacyCover"), messenger.events.map { codec.decodeMethodCall(ByteBuffer.wrap(it)).method })
        assertEquals(0, messenger.sessionCallbacks)
        messenger.receive(packet("privacyAttach", mapOf("version" to 1)))
        endpoint.complete!!(CredentialOperationReply.Attached)
        assertEquals(1, messenger.sessionCallbacks)
        assertEquals(0, snapshotFailures)
        messenger.receive(packet("recoveryInput.begin", mapOf("version" to 1)))
        assertEquals("sessionState", codec.decodeMethodCall(ByteBuffer.wrap(messenger.events.last())).method)
        assertEquals(2, messenger.replies.size)
        messenger.missingSessionReply = true
        channel.privacyCover(AppPrivacyTuple(2, 1, AppPrivacyState.LOCKED), held = true)
        assertEquals(1, snapshotFailures)
        assertEquals(1, endpoint.failed)
    }

    @Test fun failedSnapshotErasesOwnedInputReplyBeforeBoundedTransportRetirement() {
        val messenger = Messenger()
        val token = ByteArray(32) { 7 }
        var faults = 0
        lateinit var channel: CredentialOperationChannel
        val endpoint = object : CredentialOperationEndpoint {
            override fun receive(command: CredentialOperationCommand, completed: (CredentialOperationReply) -> Unit) = error("No credential")
            override fun engineDetached() = Unit
            override fun transportFailed() {
                assertTrue(token.all { it == 0.toByte() })
                faults++
                channel.privacyCover(AppPrivacyTuple(2, 1, AppPrivacyState.LOCKED), held = true)
            }
        }
        channel = CredentialOperationChannel(messenger, endpoint,
            publishSessionState = { false }, sessionDeliveryFailed = {},
            secretInput = { _, _, reply -> reply(mapOf("version" to 1, "token" to token)) })
        messenger.receive(packet("recoveryInput.begin", mapOf("version" to 1)))
        assertEquals(1, faults)
        assertNull(codec.decodeEnvelope(ByteBuffer.wrap(messenger.replies.single())))
        assertTrue(messenger.events.isEmpty())
    }

    private val codec = StandardMethodCodec.INSTANCE
    private val operation = "1".repeat(64)
    private fun fields() = mapOf("version" to 1, "operation" to operation,
        "token" to ByteArray(32) { 1 }, "method" to "pin",
        "primary" to byteArrayOf(49, 50, 51, 52, 53, 54), "confirmation" to null)
    private fun packet(method: String = "verify", fields: Any? = fields()) =
        codec.encodeMethodCall(MethodCall(method, fields)).apply { flip() }
    private class Messenger : BinaryMessenger {
        var handler: BinaryMessenger.BinaryMessageHandler? = null
        val events = mutableListOf<ByteArray>()
        var sessionCallbacks = 0
        var missingSessionReply = false
        val engineBorrowed = mutableListOf<ByteBuffer>()
        val replies = mutableListOf<ByteArray>()
        override fun send(channel: String, message: ByteBuffer?) = send(channel, message, null)
        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {
            assertEquals(CredentialOperationProtocol.channel, channel)
            // Pinned Android Flutter JNI copies synchronously; retain only that copy as the engine.
            val source = checkNotNull(message)
            engineBorrowed += source
            val view = source.duplicate().apply { flip() }
            val copy = ByteArray(view.remaining()).also(view::get)
            events += copy
            if (callback != null) {
                assertEquals("sessionState", StandardMethodCodec.INSTANCE.decodeMethodCall(ByteBuffer.wrap(copy)).method)
                sessionCallbacks++
                callback.reply(if (missingSessionReply) null else StandardMethodCodec.INSTANCE.encodeSuccessEnvelope(null).apply { flip() })
            }
        }
        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) {
            assertEquals(CredentialOperationProtocol.channel, channel)
            this.handler = handler
        }
        fun receive(source: ByteBuffer) {
            checkNotNull(handler).onMessage(source) { encoded ->
                val buffer = checkNotNull(encoded)
                engineBorrowed += buffer
                val view = buffer.duplicate().apply { flip() }
                replies += ByteArray(view.remaining()).also(view::get)
            }
        }
    }

    private class Endpoint : CredentialOperationEndpoint {
        var calls = 0
        var detached = 0
        var failed = 0
        var command: CredentialOperationCommand? = null
        var complete: ((CredentialOperationReply) -> Unit)? = null
        var adopt: ((CredentialOperationCommand) -> Unit)? = null
        override fun receive(command: CredentialOperationCommand, completed: (CredentialOperationReply) -> Unit) {
            calls++; this.command = command; complete = completed; adopt?.invoke(command)
        }
        override fun engineDetached() { detached++ }
        override fun transportFailed() { failed++ }
    }

    @Test fun asynchronousOperationReplyOwnsNoDecodedInputAndDoesNotModifyEngineRequest() {
        val messenger = Messenger(); val endpoint = Endpoint()
        val channel = CredentialOperationChannel(messenger, endpoint, publishSessionState = { true }, sessionDeliveryFailed = {})
        var worker: ByteArray? = null
        endpoint.adopt = { worker = (it as CredentialOperationCommand.Submit).primary.copyOf() }
        val input = packet()
        val original = ByteArray(input.remaining()).also { input.duplicate().get(it) }
        messenger.receive(input)
        assertTrue(messenger.replies.isEmpty())
        val decoded = endpoint.command as CredentialOperationCommand.Submit
        assertTrue(decoded.primary.all { it == 0.toByte() } && decoded.token.all { it == 0.toByte() })
        assertTrue(worker!!.any { it != 0.toByte() })
        assertArrayEquals(original, ByteArray(input.remaining()).also { input.duplicate().get(it) })
        endpoint.complete!!(CredentialOperationReply.Step(CredentialOperationStep.Done(operation, "completed")))
        endpoint.complete!!(CredentialOperationReply.Step(CredentialOperationStep.Done(operation, "completed")))
        assertEquals(1, messenger.replies.size)
        val result = codec.decodeEnvelope(ByteBuffer.wrap(messenger.replies.single())) as Map<*, *>
        assertEquals("done", result["next"])
        assertTrue(messenger.engineBorrowed.all { buffer -> (0 until buffer.position()).all { buffer.get(it) == 0.toByte() } })
        worker!!.fill(0); channel.close()
    }

    @Test fun rawBoundsRejectOversizeDeclaredAllocationNestedDuplicateAndTrailingBeforeEndpoint() {
        val messenger = Messenger(); val endpoint = Endpoint()
        CredentialOperationChannel(messenger, endpoint, publishSessionState = { true }, sessionDeliveryFailed = {})
        val duplicate = ByteBuffer.allocate(100).order(ByteOrder.nativeOrder()).apply {
            put(7).put(13).put("privacyAttach".toByteArray()).put(13).put(2)
            repeat(2) { put(7).put(7).put("version".toByteArray()).put(3).putInt(1) }
            flip()
        }
        val huge = ByteBuffer.allocate(6).order(ByteOrder.nativeOrder()).apply {
            put(7).put(255.toByte()).putInt(Int.MAX_VALUE); flip()
        }
        val trailing = packet("privacyAttach", mapOf("version" to 1)).let {
            ByteBuffer.allocate(it.remaining()+1).put(it).put(0).apply { flip() }
        }
        val bad = listOf(ByteBuffer.allocate(4097), huge, duplicate, trailing,
            packet(fields = fields() + ("primary" to ByteArray(65))),
            packet(fields = fields() + ("version" to mapOf("nested" to 1))))
        bad.forEach(messenger::receive)
        assertEquals(0, endpoint.calls)
        assertEquals(bad.size, messenger.replies.size)
        messenger.replies.forEach { assertArrayEquals(byteArrayOf(0, 0), it) }
    }

    @Test fun engineDetachCompletesTransportOnceButRetainsNativeWorkerUntilItsActualDrain() {
        val messenger = Messenger(); val endpoint = Endpoint()
        val channel = CredentialOperationChannel(messenger, endpoint, publishSessionState = { true }, sessionDeliveryFailed = {})
        var worker: ByteArray? = null
        endpoint.adopt = { worker = (it as CredentialOperationCommand.Submit).primary.copyOf() }
        messenger.receive(packet())
        channel.close(); channel.close()
        assertNull(messenger.handler)
        assertEquals(1, endpoint.detached)
        assertArrayEquals(byteArrayOf(0, 0), messenger.replies.single())
        assertTrue(worker!!.any { it != 0.toByte() })
        endpoint.complete!!(CredentialOperationReply.Step(CredentialOperationStep.Done(operation, "completed")))
        assertEquals(1, messenger.replies.size)
        worker!!.fill(0)
    }

    @Test fun capabilityReplyErasesOnlyOwnedCopyAndCannotErasePurposePayloadBorrow() {
        val messenger = Messenger(); val endpoint = Endpoint()
        CredentialOperationChannel(messenger, endpoint, publishSessionState = { true }, sessionDeliveryFailed = {})
        val originalToken = ByteArray(32) { 7 }
        messenger.receive(packet())
        endpoint.complete!!(CredentialOperationReply.Step(CredentialOperationStep.Need(operation,
            "unlock", WalletCredentialMethod.PIN, 0, originalToken)))
        assertTrue(originalToken.all { it == 7.toByte() })
        val need = codec.decodeEnvelope(ByteBuffer.wrap(messenger.replies.last())) as Map<*, *>
        assertArrayEquals(originalToken, need["token"] as ByteArray)
        val nativePayload = ByteArray(8) { 5 }
        messenger.receive(packet())
        endpoint.complete!!(CredentialOperationReply.Step(CredentialOperationStep.Done(operation,
            "completed", value = mapOf("ownedPurposeFixture" to nativePayload))))
        assertTrue(nativePayload.all { it == 5.toByte() })
        originalToken.fill(0); nativePayload.fill(0)
    }

    @Test fun oversizedNativeReplyAndEndpointFailureNeverEchoInputOrProviderError() {
        val messenger = Messenger(); val endpoint = Endpoint()
        CredentialOperationChannel(messenger, endpoint, publishSessionState = { true }, sessionDeliveryFailed = {})
        messenger.receive(packet())
        endpoint.complete!!(CredentialOperationReply.Step(CredentialOperationStep.Done(operation,
            "completed", value = mapOf("boundedFixture" to "x".repeat(4096)))))
        assertArrayEquals(byteArrayOf(0, 0), messenger.replies.single())
        assertEquals(1, endpoint.failed)
        var readmitted = false
        endpoint.adopt = { readmitted = true }
        messenger.receive(packet())
        assertEquals(1, endpoint.failed)
        assertFalse(readmitted)
        assertArrayEquals(byteArrayOf(0, 0), messenger.replies.last())
        assertTrue((endpoint.command as CredentialOperationCommand.Submit).primary.all { it == 0.toByte() })

        val freshMessenger = Messenger(); val freshEndpoint = Endpoint()
        CredentialOperationChannel(freshMessenger, freshEndpoint, publishSessionState = { true }, sessionDeliveryFailed = {})
        freshEndpoint.adopt = { throw IllegalStateException("Untrusted provider detail must not cross") }
        freshMessenger.receive(packet())
        assertEquals(1, freshEndpoint.failed)
        assertArrayEquals(byteArrayOf(0, 0), freshMessenger.replies.single())
        assertTrue((freshEndpoint.command as CredentialOperationCommand.Submit).primary.all { it == 0.toByte() })
    }

    @Test fun onlyClosedPrivacyAndRevocationEventsAreSentWithoutAnyRenderedAck() {
        val messenger = Messenger(); val endpoint = Endpoint()
        val channel = CredentialOperationChannel(messenger, endpoint, publishSessionState = { true }, sessionDeliveryFailed = {})
        val tuple = AppPrivacyTuple(2, 1, AppPrivacyState.LOCKED)
        channel.privacyCover(tuple, held = true)
        channel.operationRevoked(operation, "background")
        val cover = codec.decodeMethodCall(ByteBuffer.wrap(messenger.events[0]))
        assertEquals("privacyCover", cover.method); assertEquals(tuple.fields(), cover.arguments)
        val revoked = codec.decodeMethodCall(ByteBuffer.wrap(messenger.events[1]))
        assertEquals("operationRevoked", revoked.method)
        assertEquals(mapOf("version" to 1, "operation" to operation, "reason" to "background"), revoked.arguments)
        assertTrue(messenger.engineBorrowed.all { buffer -> (0 until buffer.position()).all { buffer.get(it) == 0.toByte() } })
        channel.privacyCover(tuple, held = false)
        val settled = codec.decodeMethodCall(ByteBuffer.wrap(messenger.events[2]))
        assertEquals("privacyLockSettled", settled.method)
        assertEquals(tuple.fields(), settled.arguments)
        channel.close(); channel.privacyCover(tuple, held = true)
        assertEquals(3, messenger.events.size)
    }
}
