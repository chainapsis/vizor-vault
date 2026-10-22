package com.chainapsis.seal

import io.flutter.plugin.common.MethodChannel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CredentialHandoffTest {
    private class Transport {
        val payloads = mutableListOf<Map<String, Any?>>()
        var reply: MethodChannel.Result? = null

        fun send(payload: Map<String, Any?>, result: MethodChannel.Result?): Boolean {
            payloads.add(payload)
            reply = result
            return true
        }
    }

    @Test fun `begin requires exact positive acknowledgement and rejects a late reply`() {
        var now = 100L
        val transport = Transport()
        val handoff = AndroidCredentialHandoff(
            channel = { null }, foreground = { true }, onRevoked = {}, now = { now },
            transport = transport::send,
        )
        var result: Result<CredentialHandoffTicket>? = null
        val id = "ab".repeat(32)
        handoff.begin("signing", id, 10) { result = it }

        val begin = transport.payloads.single()
        assertEquals(1, begin["version"])
        assertEquals("begin", begin["phase"])
        assertEquals("signing", begin["purpose"])
        assertEquals(id, begin["id"])
        assertEquals(10, begin["remainingMs"])
        assertTrue((begin["token"] as String).matches(Regex("^[0-9a-f]{64}$")))
        assertNull(result)

        now = 110L
        transport.reply!!.success(mapOf("version" to 1, "accepted" to true))
        assertEquals(VaultFailureCode.CANCELLED, (result!!.exceptionOrNull() as VaultFailure).code)
        assertFalse(handoff.isActive)
    }

    @Test fun `pause defers completed delivery until resume and publishes exact end identity`() {
        var foreground = true
        val transport = Transport()
        val handoff = AndroidCredentialHandoff(
            channel = { null }, foreground = { foreground }, onRevoked = {}, now = { 100L },
            transport = transport::send,
        )
        var ticket: CredentialHandoffTicket? = null
        handoff.begin("entry", null, 120_000) { ticket = it.getOrThrow() }
        transport.reply!!.success(mapOf("version" to 1, "accepted" to true))
        assertNotNull(ticket)

        handoff.paused()
        foreground = false
        var deliveries = 0
        handoff.complete(ticket!!) { deliveries++ }
        assertEquals(0, deliveries)
        assertTrue(handoff.isActive)

        foreground = true
        handoff.resumed()
        assertEquals(1, deliveries)
        assertFalse(handoff.isActive)
        assertEquals(mapOf(
            "version" to 1, "phase" to "end", "purpose" to "entry", "id" to null,
            "token" to ticket!!.token, "reason" to "completed",
        ), transport.payloads.last())
    }

    @Test fun `deadline expiry revokes instead of delivering`() {
        var now = 100L
        val transport = Transport()
        var revocations = 0
        val handoff = AndroidCredentialHandoff(
            channel = { null }, foreground = { true }, onRevoked = { revocations++ }, now = { now },
            transport = transport::send,
        )
        var ticket: CredentialHandoffTicket? = null
        handoff.begin("entry", null, 5) { ticket = it.getOrThrow() }
        transport.reply!!.success(mapOf("version" to 1, "accepted" to true))
        now = 105L
        var deliveries = 0
        handoff.complete(ticket!!) { deliveries++ }

        assertEquals(0, deliveries)
        assertEquals(1, revocations)
        assertEquals("revoked", transport.payloads.last()["reason"])
        assertFalse(handoff.isActive)
    }

    @Test fun `user leave revokes the exact active ticket`() {
        val transport = Transport()
        var revocations = 0
        val handoff = AndroidCredentialHandoff(
            channel = { null }, foreground = { true }, onRevoked = { revocations++ }, now = { 100L },
            transport = transport::send,
        )
        handoff.begin("entry", null, 100) {}
        transport.reply!!.success(mapOf("version" to 1, "accepted" to true))
        handoff.userLeft()
        assertEquals(1, revocations)
        assertEquals("revoked", transport.payloads.last()["reason"])
        assertFalse(handoff.isActive)
    }

    @Test fun `native only handoff bridges one credential pause without a Dart message`() {
        var foreground = true
        val transport = Transport()
        var revocations = 0
        val handoff = AndroidCredentialHandoff(
            channel = { null }, foreground = { foreground }, onRevoked = { revocations++ },
            now = { 100L }, transport = transport::send,
        )
        var ticket: CredentialHandoffTicket? = null
        handoff.beginNative("creation", 120_000) { ticket = it.getOrThrow() }
        assertTrue(handoff.isActive)
        assertTrue(handoff.preservesNativeVault)
        assertTrue(handoff.preservesRecoveryOverlay)
        assertFalse(handoff.preservesPhraseOverlay)
        assertFalse(handoff.preservesSharedSpend)
        assertTrue(transport.payloads.isEmpty())

        assertTrue(handoff.paused())
        assertTrue(handoff.stopped())
        foreground = false
        var deliveries = 0
        handoff.complete(ticket!!) { deliveries++ }
        assertEquals(0, deliveries)

        foreground = true
        handoff.resumed()
        assertEquals(1, deliveries)
        assertEquals(0, revocations)
        assertTrue(transport.payloads.isEmpty())
        assertFalse(handoff.isActive)
    }

    @Test fun `a second lifecycle transition revokes a native only handoff`() {
        var revocations = 0
        val handoff = AndroidCredentialHandoff(
            channel = { null }, foreground = { true }, onRevoked = { revocations++ }, now = { 100L },
        )
        handoff.beginNative("phraseReveal", 120_000) {}
        assertTrue(handoff.preservesPhraseOverlay)
        assertTrue(handoff.paused())
        assertFalse(handoff.paused())
        assertEquals(1, revocations)
        assertFalse(handoff.isActive)

        handoff.beginNative("accountExport", 120_000) {}
        assertFalse(handoff.stopped())
        assertEquals(2, revocations)
        assertFalse(handoff.isActive)
    }

    @Test fun `retirement handoff preserves only its native confirmation and drains before delivery`() {
        var active = true
        var revoked = 0
        val handoff = AndroidCredentialHandoff({ null }, { active }, { revoked++ }, { 1L }, { _, _ -> error("No Dart authorization") })
        var ticket: CredentialHandoffTicket? = null
        handoff.beginNative("retirement", 120_000) { ticket = it.getOrThrow() }
        assertTrue(handoff.preservesRetirementOverlay)
        assertFalse(handoff.preservesSharedSpend)
        active = false; assertTrue(handoff.paused()); assertTrue(handoff.stopped())
        var delivered = false
        handoff.complete(ticket!!) { delivered = true; assertFalse(handoff.preservesRetirementOverlay) }
        assertFalse(delivered)
        active = true; handoff.resumed(); assertTrue(delivered); assertEquals(0, revoked)
    }

    @Test fun `screen lock revokes retirement even with no qr preference request`() {
        var active = true
        var revoked = 0
        val handoff = AndroidCredentialHandoff({ null }, { active }, { revoked++ }, { 1L }, { _, _ -> error("No QR-setting request") })
        var ticket: CredentialHandoffTicket? = null
        handoff.beginNative("retirement", 120_000) { ticket = it.getOrThrow() }
        active = false; assertTrue(handoff.paused()); assertTrue(handoff.stopped())
        var delivered = false
        handoff.complete(ticket!!) { delivered = true }
        handoff.screenLocked()
        active = true; handoff.resumed()
        assertFalse(delivered); assertFalse(handoff.preservesRetirementOverlay)
        assertEquals(1, revoked)
    }

    @Test fun `native only handoff rejects unknown purposes`() {
        var result: Result<CredentialHandoffTicket>? = null
        val handoff = AndroidCredentialHandoff(
            channel = { null }, foreground = { true }, onRevoked = {}, now = { 100L },
        )
        handoff.beginNative("unknown", 120_000) { result = it }
        assertEquals(VaultFailureCode.CANCELLED, (result!!.exceptionOrNull() as VaultFailure).code)
        assertFalse(handoff.isActive)
    }

    @Test fun `passphrase handoff preserves only its exact native modal`() {
        val handoff = AndroidCredentialHandoff(
            channel = { null }, foreground = { true }, onRevoked = {}, now = { 100L },
        )
        var ticket: CredentialHandoffTicket? = null
        handoff.beginNative("passphraseOpen", 120_000) { ticket = it.getOrThrow() }

        assertNotNull(ticket)
        assertTrue(handoff.preservesNativeVault)
        assertTrue(handoff.preservesPassphraseOverlay)
        assertFalse(handoff.preservesPhraseOverlay)
        assertFalse(handoff.preservesRecoveryOverlay)
        assertFalse(handoff.preservesSharedSpend)
        assertTrue(handoff.paused())
        assertTrue(handoff.stopped())
    }

    @Test fun `native only handoff revokes on genuine user leave`() {
        val transport = Transport()
        var revocations = 0
        val handoff = AndroidCredentialHandoff(
            channel = { null }, foreground = { true }, onRevoked = { revocations++ },
            now = { 100L }, transport = transport::send,
        )
        handoff.beginNative("creation", 120_000) {}
        handoff.userLeft()

        assertEquals(1, revocations)
        assertTrue(transport.payloads.isEmpty())
        assertFalse(handoff.isActive)
    }

    @Test fun `screen lock revokes a preference handoff with a queued authentication result`() {
        var foreground = true
        val transport = Transport()
        var revocations = 0
        val handoff = AndroidCredentialHandoff(
            channel = { null }, foreground = { foreground }, onRevoked = { revocations++ },
            now = { 100L }, transport = transport::send,
        )
        var ticket: CredentialHandoffTicket? = null
        handoff.begin("qrPreference", "ab".repeat(32), 120_000) { ticket = it.getOrThrow() }
        transport.reply!!.success(mapOf("version" to 1, "accepted" to true))
        foreground = false
        assertTrue(handoff.paused())
        assertTrue(handoff.stopped())
        var deliveries = 0
        handoff.complete(ticket!!) { deliveries++ }
        handoff.screenLocked()
        foreground = true
        handoff.resumed()
        handoff.complete(ticket!!) { deliveries++ }
        assertEquals(0, deliveries)
        assertEquals(1, revocations)
        assertEquals("revoked", transport.payloads.last()["reason"])
        assertFalse(handoff.isActive)
    }

    @Test fun `credential activity stop alone preserves the preference handoff`() {
        var foreground = true
        val transport = Transport()
        var revocations = 0
        val handoff = AndroidCredentialHandoff(
            channel = { null }, foreground = { foreground }, onRevoked = { revocations++ },
            now = { 100L }, transport = transport::send,
        )
        var ticket: CredentialHandoffTicket? = null
        handoff.begin("qrPreference", "ab".repeat(32), 120_000) { ticket = it.getOrThrow() }
        transport.reply!!.success(mapOf("version" to 1, "accepted" to true))
        foreground = false
        assertTrue(handoff.paused())
        assertTrue(handoff.stopped())
        var deliveries = 0
        handoff.complete(ticket!!) { deliveries++ }
        foreground = true
        handoff.resumed()
        assertEquals(1, deliveries)
        assertEquals(0, revocations)
        assertFalse(handoff.isActive)
    }
}
