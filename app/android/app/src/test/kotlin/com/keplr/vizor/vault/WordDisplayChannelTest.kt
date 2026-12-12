package com.keplr.vizor.vault

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer
import org.junit.Assert.*
import org.junit.Test

class WordDisplayChannelTest {
    private val codec = StandardMethodCodec.INSTANCE
    private val request = WordDisplayRequest("1".repeat(64), 17, Long.MAX_VALUE)
    private class Messenger : BinaryMessenger {
        var handler: BinaryMessenger.BinaryMessageHandler? = null
        val borrowed = mutableListOf<ByteBuffer>()
        val engineCopies = mutableListOf<ByteArray>()
        var throwAfterCopy = false
        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) { this.handler = handler }
        override fun send(channel: String, message: ByteBuffer?) = Unit
        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) = Unit
        fun receive(message: ByteBuffer) {
            handler!!.onMessage(message) { packet ->
                val source = checkNotNull(packet)
                borrowed += source
                val view = source.duplicate().apply { flip() }
                engineCopies += ByteArray(view.remaining()).also(view::get)
                if (throwAfterCopy) throw IllegalStateException("Public synthetic transport failure")
            }
        }
    }
    private class Endpoint : CredentialOperationEndpoint {
        var credentials = 0
        var failures = 0
        var detached = 0
        override fun receive(command: CredentialOperationCommand, completed: (CredentialOperationReply) -> Unit) {
            credentials++
            val operation = (command as CredentialOperationCommand.Revoke).operation
            completed(CredentialOperationReply.Step(CredentialOperationStep.Failed(operation, CredentialOperationFailure.STALE_OPERATION)))
        }
        override fun engineDetached() { detached++ }
        override fun transportFailed() { failures++ }
    }
    private fun call(method: String, fields: Any?) =
        codec.encodeMethodCall(MethodCall(method, fields)).apply { flip() }

    @Test fun phrasePublicationRequiresSuccessfulCurrentWordReadAndTransport() {
        for (outcome in listOf("success", "cancelled", "readFailure", "snapshotFailure", "transportFailure")) {
            val messenger = Messenger(); val endpoint = Endpoint(); val engine = Any()
            val phrase = WordDisplayRequest("2".repeat(64))
            var completeRead: ((Result<WordDisplayReply.Words>) -> Unit)? = null
            var publications = 0
            val owner = WordDisplayOwner(PrivateWorkEffects { TestPrivateWork() }, phrase, engine,
                { null }, { completeRead = it }, { _, done -> done(true) }, {})
            val channel = CredentialOperationChannel(messenger, endpoint,
                publishSessionState = { outcome != "snapshotFailure" }, sessionDeliveryFailed = {},
                wordInterrupted = owner::interrupt) { method, fields, reply ->
                owner.receive(engine, fields, method.endsWith(".consume"), reply)
            }
            try {
                messenger.receive(call("wordDisplay.phrase.awaitTerminal", phrase.fields()))
                messenger.receive(call("wordDisplay.phrase.consume", phrase.fields()))
                assertEquals(0, publications)
                if (outcome == "cancelled") owner.close(WordDisplayEnd.CANCELLED)
                messenger.throwAfterCopy = outcome == "transportFailure"
                val source = ByteArray(52).also { it[51] = 1 }
                val words = AndroidPhraseWords(source)
                if (outcome == "readFailure") {
                    completeRead!!(Result.failure(VaultFailure(VaultFailureCode.UNAVAILABLE)))
                    words.close()
                } else {
                    completeRead!!(Result.success(WordDisplayReply.Words(phrase, listOf("public", "sample"),
                        words::wordIndex, words::close, published = { publications++ })))
                }
                assertEquals(outcome, if (outcome == "success") 1 else 0, publications)
                assertTrue(source.all { it == 0.toByte() })
            } finally { messenger.throwAfterCopy = false; owner.interrupt(); channel.close() }
        }
    }

    @Test fun failedSnapshotErasesWordsBeforeReportingTransportUncertainty() {
        val messenger = Messenger()
        val source = ByteArray(52).also { it[51] = 1 }
        val words = AndroidPhraseWords(source)
        var failures = 0
        val strictEndpoint = object : CredentialOperationEndpoint {
            override fun receive(command: CredentialOperationCommand, completed: (CredentialOperationReply) -> Unit) = error("No credential")
            override fun engineDetached() = Unit
            override fun transportFailed() { assertTrue(source.all { it == 0.toByte() }); failures++ }
        }
        val channel = CredentialOperationChannel(messenger, strictEndpoint,
            publishSessionState = { false }, sessionDeliveryFailed = {},
            wordDisplay = { _, _, reply -> reply(WordDisplayReply.Words(request, listOf("public", "sample"), words::wordIndex, words::close)) })
        try {
            messenger.receive(call("wordDisplay.setup.consume", request.fields()))
            assertEquals(1, failures)
            assertTrue(source.all { it == 0.toByte() })
            val result = codec.decodeEnvelope(ByteBuffer.wrap(messenger.engineCopies.single())) as Map<*, *>
            assertNull(result["words"])
            assertEquals("failed", result["status"])
        } finally { channel.close() }
    }

    @Test fun parkedObserverDoesNotBlockConsumeOrAnUnrelatedCredentialRequest() {
        val messenger = Messenger(); val endpoint = Endpoint(); val engine = Any()
        val nativePacket = ByteArray(52).also { it[51] = 1 }
        var nativeDrain: ((Boolean) -> Unit)? = null
        val owner = WordDisplayOwner(PrivateWorkEffects { TestPrivateWork() }, request, engine, { null }, { done ->
            val words = AndroidPhraseWords(nativePacket)
            done(Result.success(WordDisplayReply.Words(request, listOf("public", "sample"), words::wordIndex, words::close)))
        }, { _, done -> nativeDrain = done }, {})
        val channel = CredentialOperationChannel(messenger, endpoint, publishSessionState = { true }, sessionDeliveryFailed = {},
            wordInterrupted = owner::interrupt) { method, fields, reply ->
            owner.receive(engine, fields, method.endsWith(".consume"), reply)
        }
        try {
            messenger.receive(call("wordDisplay.setup.awaitTerminal", request.fields()))
            assertTrue(messenger.engineCopies.isEmpty())
            messenger.receive(call("wordDisplay.setup.consume", request.fields()))
            assertEquals(1, messenger.engineCopies.size)
            val words = codec.decodeEnvelope(ByteBuffer.wrap(messenger.engineCopies[0])) as Map<*, *>
            assertEquals(request.fields() + mapOf("status" to "words", "words" to List(24) { if (it == 23) "sample" else "public" }), words)
            assertTrue(nativePacket.all { it == 0.toByte() })
            val owned = messenger.borrowed.single()
            assertEquals(4096, owned.capacity())
            assertTrue((0 until owned.capacity()).all { owned.get(it) == 0.toByte() })
            // The simulated pinned-JNI copy remains decodable after the app-owned allocation is wiped.
            assertEquals("words", (codec.decodeEnvelope(ByteBuffer.wrap(messenger.engineCopies[0])) as Map<*, *>)["status"])
            messenger.receive(call("revoke", mapOf("version" to 1, "operation" to "2".repeat(64))))
            assertEquals(1, endpoint.credentials)
            assertEquals(2, messenger.engineCopies.size)
            owner.close(WordDisplayEnd.CONTINUED)
            assertEquals(2, messenger.engineCopies.size)
            nativeDrain!!(true)
            val ended = codec.decodeEnvelope(ByteBuffer.wrap(messenger.engineCopies[2])) as Map<*, *>
            assertEquals(request.fields() + mapOf("status" to "ended", "reason" to "continued", "cleanup" to "settled"), ended)
        } finally {
            owner.interrupt(); nativeDrain?.invoke(true); channel.close()
            messenger.engineCopies.forEach { it.fill(0) }
        }
    }

    @Test fun detachWipesALateNativeReplyAndNeverRepliesTwiceToTheParkedObserver() {
        val messenger = Messenger(); val endpoint = Endpoint(); val engine = Any()
        var nativeRead: ((Result<WordDisplayReply.Words>) -> Unit)? = null
        var nativeDrain: ((Boolean) -> Unit)? = null
        val owner = WordDisplayOwner(PrivateWorkEffects { TestPrivateWork() }, request, engine, { null }, { nativeRead = it }, { _, done -> nativeDrain = done }, {})
        val channel = CredentialOperationChannel(messenger, endpoint, publishSessionState = { true }, sessionDeliveryFailed = {},
            wordInterrupted = owner::interrupt) { method, fields, reply -> owner.receive(engine, fields, method.endsWith(".consume"), reply) }
        messenger.receive(call("wordDisplay.setup.awaitTerminal", request.fields()))
        messenger.receive(call("wordDisplay.setup.consume", request.fields()))
        channel.close()
        assertTrue(owner.borrowed)
        assertEquals(2, messenger.engineCopies.size)
        val packet = ByteArray(52).also { it[51] = 1 }
        val words = AndroidPhraseWords(packet)
        nativeRead!!(Result.success(WordDisplayReply.Words(request, listOf("public", "sample"), words::wordIndex, words::close)))
        assertTrue(packet.all { it == 0.toByte() })
        nativeDrain!!(true)
        assertFalse(owner.borrowed)
        assertEquals(2, messenger.engineCopies.size)
        messenger.engineCopies.forEach { assertArrayEquals(byteArrayOf(0, 0), it); it.fill(0) }
    }

    @Test fun ambiguousCopyThenExceptionWipesTheOwnedPacketAndInterruptsWithoutReplay() {
        val messenger = Messenger(); val endpoint = Endpoint()
        val packet = ByteArray(52).also { it[51] = 1 }
        var interrupted = 0
        val channel = CredentialOperationChannel(messenger, endpoint, publishSessionState = { true }, sessionDeliveryFailed = {}, wordInterrupted = {
            interrupted++
            assertTrue(packet.all { it == 0.toByte() })
            messenger.borrowed.forEach { owned ->
                assertTrue((0 until owned.capacity()).all { owned.get(it) == 0.toByte() })
            }
        }) { _, fields, reply ->
            val words = AndroidPhraseWords(packet)
            reply(WordDisplayReply.Words(fields, listOf("public", "sample"), words::wordIndex, words::close))
        }
        messenger.throwAfterCopy = true
        messenger.receive(call("wordDisplay.setup.consume", request.fields()))
        assertEquals(1, endpoint.failures)
        assertEquals(1, interrupted)
        assertEquals(1, messenger.engineCopies.size)
        assertTrue(packet.all { it == 0.toByte() })
        val allocation = messenger.borrowed.single()
        assertTrue((0 until allocation.capacity()).all { allocation.get(it) == 0.toByte() })
        assertEquals("words", (codec.decodeEnvelope(ByteBuffer.wrap(messenger.engineCopies.single())) as Map<*, *>)["status"])
        messenger.throwAfterCopy = false
        channel.close()
        messenger.engineCopies.forEach { it.fill(0) }
    }
}
