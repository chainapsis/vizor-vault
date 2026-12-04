package com.keplr.vizor.vault

import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class WalletPublicPresentationHostTest {
    private class Wire(val call: MethodCall, val reply: BinaryMessenger.BinaryReply) {
        val fields get() = call.arguments as Map<*, *>
        fun ack(rendered: Boolean, surface: String = fields["surface"] as String) {
            val result = fields + mapOf("surface" to surface, "rendered" to rendered)
            reply.reply(StandardMethodCodec.INSTANCE.encodeSuccessEnvelope(result).apply { flip() })
        }
    }

    private class Messenger : BinaryMessenger {
        val calls = mutableListOf<Wire>()
        var failSend = false
        override fun send(channel: String, message: ByteBuffer?) = send(channel, message, null)
        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {
            if (failSend) throw IllegalStateException("Fixture transport unavailable")
            calls += Wire(StandardMethodCodec.INSTANCE.decodeMethodCall(message!!.duplicate().apply { flip() }), callback!!)
        }
        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) = Unit
    }

    private class Fixture {
        val messenger = Messenger()
        var current = true
        val accepted = mutableListOf<WalletPublicSurface>()
        val host = WalletPublicPresentationHost(MethodChannel(messenger, "public-fixture"), { current })
        fun attach() {
            var attached = false
            host.attach(mapOf("version" to 2), object : MethodChannel.Result {
                override fun success(result: Any?) { attached = true }
                override fun error(code: String, message: String?, details: Any?) = fail("Attachment rejected")
                override fun notImplemented() = fail("Attachment unavailable")
            })
            assertTrue(attached)
            shadowOf(Looper.getMainLooper()).idle()
        }
        fun publish(surface: WalletPublicSurface = WalletPublicSurface.WAITING) =
            host.publish(surface, { current }, accepted::add)
    }

    @Test fun mountedReadinessRetriesOnlyWithFreshRevisionAndRejectsOldAck() {
        val f = Fixture()
        try {
            val frame = f.publish()
            assertTrue(f.messenger.calls.isEmpty())
            f.attach()
            val old = f.messenger.calls.single()
            old.ack(false)
            assertTrue(f.accepted.isEmpty())
            assertEquals(1, f.messenger.calls.size)
            f.attach()
            val fresh = f.messenger.calls.last()
            assertEquals(old.fields["epoch"], fresh.fields["epoch"])
            assertTrue((fresh.fields["revision"] as Long) > (old.fields["revision"] as Long))
            old.ack(true)
            assertTrue(f.accepted.isEmpty())
            fresh.ack(true)
            assertTrue(frame.isAcknowledged)
            assertEquals(listOf(WalletPublicSurface.WAITING), f.accepted)
            f.attach()
            assertEquals(3, f.messenger.calls.size)
        } finally { f.host.close() }
    }

    @Test fun homeMayAcknowledgeActualSafeFailureButFailureCannotBecomeHome() {
        val f = Fixture()
        try {
            f.attach()
            f.publish(WalletPublicSurface.HOME)
            f.messenger.calls.last().ack(true, "entryFailure")
            assertEquals(listOf(WalletPublicSurface.ENTRY_FAILURE), f.accepted)
            val failed = f.publish(WalletPublicSurface.ENTRY_FAILURE)
            f.messenger.calls.last().ack(true, "home")
            assertFalse(failed.isCurrent())
            assertEquals(1, f.accepted.size)
        } finally { f.host.close() }
    }

    @Test fun malformedAndTransportErrorsRetireOnlyTheirExactRevision() {
        val f = Fixture()
        try {
            f.attach()
            val frame = f.publish()
            val old = f.messenger.calls.last()
            f.host.replace(frame, WalletPublicSurface.HOME)
            old.reply.reply(StandardMethodCodec.INSTANCE.encodeErrorEnvelope("fixture", null, null).apply { flip() })
            assertTrue(frame.isCurrent())
            f.messenger.calls.last().reply.reply(StandardMethodCodec.INSTANCE.encodeSuccessEnvelope(mapOf("rendered" to true)).apply { flip() })
            assertFalse(frame.isCurrent())
            f.attach()
            assertEquals(2, f.messenger.calls.size)
            val unsupported = f.publish()
            f.messenger.calls.last().reply.reply(null)
            assertFalse(unsupported.isCurrent())
            val errored = f.publish()
            f.messenger.calls.last().reply.reply(StandardMethodCodec.INSTANCE.encodeErrorEnvelope("fixture", null, null).apply { flip() })
            assertFalse(errored.isCurrent())
            assertTrue(f.accepted.isEmpty())
        } finally { f.host.close() }
    }

    @Test fun thrownSendAndWindowRetirementCannotPublishAcceptance() {
        val f = Fixture()
        try {
            f.attach()
            f.messenger.failSend = true
            assertFalse(f.publish().isCurrent())
            f.messenger.failSend = false
            f.publish()
            f.current = false
            f.messenger.calls.last().ack(true)
            assertTrue(f.accepted.isEmpty())
        } finally { f.host.close() }
    }
}
