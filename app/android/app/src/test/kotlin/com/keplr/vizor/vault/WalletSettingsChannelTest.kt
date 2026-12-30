package com.keplr.vizor.vault

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.junit.Assert.*
import org.junit.Test

class WalletSettingsChannelTest {
    private class Reply : MethodChannel.Result {
        var value: Any? = null
        var error: String? = null
        var count = 0
        override fun success(result: Any?) { count++; value = result }
        override fun error(code: String, message: String?, details: Any?) { count++; error = code }
        override fun notImplemented() = fail("Unexpected reply")
    }

    private val ids = mutableListOf<ByteArray>()
    private val events = mutableListOf<String>()
    private val changes = mutableListOf<WalletSigningPolicy?>()
    private var readable = true
    private var secondId: Byte = 1
    private var secondMethod = WalletCredentialMethod.PIN
    private var configured = true
    private var failRead = false
    private val channel = WalletSettingsChannel(
        readable = { readable },
        enabled = { events += "enabled"; configured },
        signing = {
            events += "signing"
            if (failRead) throw VaultFailure(VaultFailureCode.STORAGE)
            WalletSigningPolicy.CREDENTIAL to configured
        },
        biometricName = { events += "name"; "Sample" },
        biometricAvailable = { events += "available"; true },
        configure = { _, policy -> changes += policy },
        selected = {
            events += "selected"
            val first = ids.isEmpty()
            val id = ByteArray(16) { if (first) 1 else secondId }
            ids += id
            WalletCredentialBinding(if (first) WalletCredentialMethod.PIN else secondMethod, id)
        },
    )

    private fun send(method: String, args: Any? = null): Reply = Reply().also {
        assertTrue(channel.handle(MethodCall(method, args), it))
    }

    private fun assertClosed() {
        for (id in ids) assertArrayEquals(ByteArray(16), id)
    }

    @Test fun readsRecheckBindingBeforePublishingAndCloseBothCopies() {
        val unlock = send("readVaultUnlockSettings")
        val common = mapOf("version" to 1, "method" to "pin", "biometricName" to "Sample",
            "biometricEnabled" to true, "biometricAvailable" to true)
        assertEquals(common, unlock.value)
        assertEquals(listOf("selected", "enabled", "selected", "name", "available"), events)
        assertClosed()
        events.clear()
        configured = false
        val signing = send("readVaultSigningSettings")
        assertEquals(common + mapOf("biometricEnabled" to false, "policy" to "credential"), signing.value)
        assertEquals(listOf("selected", "signing", "selected", "name", "available"), events)
        assertClosed()
    }

    @Test fun changedMethodOrWalletRejectsBothReadsWithTheirOwnCodes() {
        for (methodChanged in listOf(true, false)) {
            secondMethod = if (methodChanged) WalletCredentialMethod.PASSWORD else WalletCredentialMethod.PIN
            secondId = if (methodChanged) 1 else 2
            for ((method, error) in listOf("readVaultUnlockSettings" to "vault_unavailable",
                    "readVaultSigningSettings" to "vault_cancelled")) {
                ids.clear()
                val reply = send(method)
                assertEquals(1, reply.count)
                assertNull(reply.value)
                assertEquals(error, reply.error)
                assertEquals(2, ids.size)
                assertClosed()
            }
        }
        assertFalse("name" in events)
    }

    @Test fun unclaimedAndBusyCallsDoNotReadTheSelection() {
        val reply = Reply()
        assertFalse(channel.handle(MethodCall("appVersion", null), reply))
        assertEquals(0, reply.count)
        for (method in listOf("readVaultUnlockSettings", "readVaultSigningSettings")) {
            readable = true
            assertEquals("vault_busy", send(method, emptyMap<String, Any>()).error)
            readable = false
            assertEquals("vault_busy", send(method).error)
        }
        assertTrue(events.isEmpty())
    }

    @Test fun onlyAcceptedChangeShapesReachTheOwner() {
        for (method in listOf("configureVaultBiometrics", "configureVaultSigningSettings")) {
            assertEquals("invalid_argument", send(method).error)
            assertEquals("invalid_argument", send(method, mapOf("version" to true)).error)
        }
        assertEquals("invalid_argument", send("configureVaultSigningSettings", mapOf("version" to 1)).error)
        assertTrue(changes.isEmpty())
        send("configureVaultBiometrics", emptyMap<String, Any>())
        send("configureVaultBiometrics", mapOf("version" to 1))
        send("configureVaultSigningSettings", mapOf("version" to 1, "policy" to "credentialThenBiometrics"))
        assertEquals(listOf(null, null, WalletSigningPolicy.CREDENTIAL_THEN_BIOMETRICS), changes)
        assertTrue(ids.isEmpty())
    }

    @Test fun failedPreparationClosesTheSelectedBinding() {
        configured = false
        for (failure in listOf(false, true)) {
            failRead = failure
            val reply = Reply()
            assertNull(channel.prepare(reply, WalletSigningPolicy.CREDENTIAL_THEN_BIOMETRICS) {
                error("Policy changes must use signing settings")
            })
            assertEquals(if (failure) "vault_storage" else "vault_unavailable", reply.error)
            assertClosed()
        }
        val reply = Reply()
        assertNull(channel.prepare(reply, null) { throw VaultFailure(VaultFailureCode.STORAGE) })
        assertEquals("vault_storage", reply.error)
        assertClosed()
    }

    @Test fun successfulPreparationTransfersTheOriginalBindingToTheCaller() {
        val reply = Reply()
        val prepared = checkNotNull(channel.prepare(reply, null) { id ->
            assertSame(ids.single(), id)
            false
        })
        prepared.binding.use {
            assertSame(ids.single(), it.walletId)
            assertArrayEquals(ByteArray(16) { 1 }, it.walletId)
            assertFalse(prepared.configured)
            assertEquals(0, reply.count)
        }
        assertClosed()
    }
}
