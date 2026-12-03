package com.keplr.vizor.vault

import io.flutter.plugin.common.MethodChannel
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class SetupCompletionReceiptTest {
    private val id = "ab".repeat(32)
    private class Reply : MethodChannel.Result {
        var value: Any? = null
        var error: String? = null
        override fun success(result: Any?) { value = result }
        override fun error(code: String, message: String?, details: Any?) { error = code }
        override fun notImplemented() = fail("Expected the completion wait handler")
    }
    private fun receipt(eligible: Boolean, savingRevision: Long?): Pair<MainActivity, Map<String, Any>> {
        val activity = Robolectric.buildActivity(MainActivity::class.java).get()
        val terminal = mapOf("version" to 1, "id" to id, "generation" to 7L, "revision" to 8L, "phase" to "completed")
        for ((name, value) in mapOf("setupReceipt" to terminal, "setupReceiptSavingRevision" to savingRevision,
            "setupReceiptCanAwaitCompletion" to eligible)) {
            MainActivity::class.java.getDeclaredField(name).apply { isAccessible = true }.set(activity, value)
        }
        return activity to terminal
    }
    private fun wait(activity: MainActivity, revision: Long, requestId: String = id): Reply = Reply().also {
        activity.handleSetupFlow("awaitSetupCompletion", mapOf("version" to 1, "id" to requestId,
            "generation" to 7L, "revision" to revision), it)
    }

    @Test fun restoreAndOtherNonSavingTerminalReceiptsRefuseEvenTheirExactRevision() {
        val (activity, _) = receipt(eligible = false, savingRevision = null)
        val reply = wait(activity, 8)
        assertNull(reply.value)
        assertEquals("vault_cancelled", reply.error)
    }

    @Test fun acceptedCreateReceiptAllowsOnlyItsSavingOrTerminalRevisionAndReadDoesNotReplayWork() {
        val (activity, terminal) = receipt(eligible = true, savingRevision = 7L)
        assertEquals(terminal, wait(activity, 7).value)
        assertEquals(terminal, wait(activity, 8).value)
        assertEquals(terminal, wait(activity, 8).value)
        assertEquals("vault_cancelled", wait(activity, 6).error)
        assertEquals("vault_cancelled", wait(activity, 9).error)
        assertEquals(setOf("version", "id", "generation", "phase"),
            (wait(activity, 8, "cd".repeat(32)).value as Map<*, *>).keys)
    }

    @Test fun immediateAcceptedCreateTerminalRemainsReadableWithoutAPublishedSavingRevision() {
        val (activity, terminal) = receipt(eligible = true, savingRevision = null)
        assertEquals(terminal, wait(activity, 8).value)
        assertEquals("vault_cancelled", wait(activity, 7).error)
        assertEquals("vault_cancelled", wait(activity, 9).error)
    }

    @Test fun rejectedCreateSaveDoesNotAdmitATerminalWait() {
        val (activity, _) = receipt(eligible = false, savingRevision = null)
        assertEquals("vault_cancelled", wait(activity, 8).error)
    }
}
