package com.keplr.vizor.vault

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.junit.Assert.*
import org.junit.Test

class WalletPresentationChannelTest {
    private class Reply : MethodChannel.Result {
        var value: Any? = null
        var error: String? = null
        var count = 0
        override fun success(result: Any?) { count++; value = result }
        override fun error(code: String, message: String?, details: Any?) { count++; error = code }
        override fun notImplemented() = fail("Unexpected method")
    }

    private val readArgs = mapOf("version" to 2)
    private val session = "0102030405060708"
    private val slot = readArgs + ("session" to session)
    private var kind = AndroidPassphraseContextKind.BASE
    private var available = true
    private var stored = WalletPresentation("Sample", 2, 0, null, ByteArray(8) { (it + 1).toByte() })
    private var reads = 0
    private var submitted: Pair<String, Int>? = null
    private var finish: ((Throwable?) -> Unit)? = null
    private val channel = WalletPresentationChannel(
        foreground = { available }, available = { available }, context = { kind }, network = { 1 },
        read = { reads++; stored },
        write = { name, avatar, expected, _, done ->
            try {
                assertArrayEquals(ByteArray(8) { (it + 1).toByte() }, expected)
                submitted = name to avatar
                finish = done
            } finally { expected.fill(0) }
        },
    )

    private fun dispatch(method: String, args: Any?): Reply {
        val call = MethodCall(method, args)
        val reply = Reply()
        val avatar = channel.handleAvatar(call, reply)
        val selection = channel.handleSelection(call, reply)
        assertTrue(avatar xor selection)
        return reply
    }

    @Test fun unrelatedCallIsLeftForTheNextHandler() {
        val call = MethodCall("networkSwitch", null)
        val reply = Reply()
        assertFalse(channel.handleAvatar(call, reply))
        assertFalse(channel.handleSelection(call, reply))
        assertEquals(0, reply.count)
    }

    @Test fun malformedRequestsStopBeforeSlotAccess() {
        for (method in listOf("walletSelectionSession", "vaultAvatarRead", "vaultAvatarWrite",
                "vaultPresentationRead", "vaultPresentationWrite")) {
            assertEquals("invalid_argument", dispatch(method, slot).error)
        }
        assertEquals("vault_inactive", dispatch("selectedWalletSummary", readArgs).error)
        assertEquals("vault_inactive", dispatch("selectedWalletDisplayIdentity", slot).error)
        assertEquals(0, reads)
        assertNull(submitted)
    }

    @Test fun unavailableProfileAndAvatarKeepDistinctErrors() {
        available = false
        assertEquals("vault_inactive", dispatch("vaultPresentationRead", readArgs).error)
        assertEquals("vault_unavailable", dispatch("vaultAvatarRead", readArgs).error)
        assertEquals("vault_inactive", dispatch("selectedWalletSummary", slot).error)
        assertEquals("vault_inactive", dispatch("selectedWalletDisplayIdentity", slot + ("viewingGeneration" to "1")).error)
        assertEquals(0, reads)
    }

    @Test fun hiddenReadsAndCombinedWritesDoNotLookUpTheBaseSlot() {
        kind = AndroidPassphraseContextKind.PASSPHRASE
        val hidden = mapOf("version" to 2, "network" to 1, "session" to null)
        assertEquals(hidden + ("accountName" to null), dispatch("vaultPresentationRead", readArgs).value)
        assertEquals(hidden + ("avatar" to null), dispatch("vaultAvatarRead", readArgs).value)
        val avatar = slot + ("avatar" to "03")
        assertEquals("vault_unavailable", dispatch("vaultAvatarWrite", avatar).error)
        assertEquals("vault_unavailable", dispatch("vaultPresentationWrite", avatar + ("name" to "Sample")).error)
        assertEquals(0, reads)
        assertNull(submitted)
    }

    @Test fun staleSessionCannotSubmitAWrite() {
        val args = slot + mapOf("session" to "0102030405060709", "name" to "Edited")
        assertEquals("vault_cancelled", dispatch("vaultPresentationWrite", args).error)
        assertNull(submitted)
    }

    @Test fun combinedWriteReturnsOnlyTheStoredProfileAfterCompletion() {
        val reply = dispatch("vaultPresentationWrite", slot + mapOf("name" to "Edited", "avatar" to "04"))
        assertEquals("Edited" to 4, submitted)
        assertEquals(0, reply.count)
        stored = WalletPresentation("Stored", 5, 0, null, ByteArray(8) { 1 })
        checkNotNull(finish)(null)
        assertEquals(1, reply.count)
        assertEquals(mapOf("version" to 2, "network" to 1, "session" to "0101010101010101",
            "accountName" to "Stored", "avatar" to "05"), reply.value)
    }

    @Test fun individualUpdatesKeepTheOtherFieldAndReturnOnlyTheirOwnField() {
        val name = dispatch("vaultPresentationWrite", slot + ("name" to "New"))
        assertEquals("New" to 2, submitted)
        checkNotNull(finish)(null)
        val header = slot + ("network" to 1)
        assertEquals(header + ("accountName" to "Sample"), name.value)
        val avatar = dispatch("vaultAvatarWrite", slot + ("avatar" to "03"))
        assertEquals("Sample" to 3, submitted)
        checkNotNull(finish)(null)
        assertEquals(header + ("avatar" to "02"), avatar.value)
    }

    @Test fun failedWriteDoesNotReadBackOrPublishAProfile() {
        val reply = dispatch("vaultPresentationWrite", slot + mapOf("name" to "New", "avatar" to "04"))
        val before = reads
        checkNotNull(finish)(VaultFailure(VaultFailureCode.CANCELLED))
        assertEquals(before, reads)
        assertEquals(1, reply.count)
        assertEquals("vault_cancelled", reply.error)
        assertNull(reply.value)
    }
}
