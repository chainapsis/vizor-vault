package com.keplr.vizor.vault

import com.keplr.vizor.vault.MainActivity.ScopeKind
import io.flutter.plugin.common.MethodChannel
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.LooperMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
@LooperMode(LooperMode.Mode.PAUSED)
class AndroidScanSessionErrorTest {
    private val id = "ab".repeat(32)

    private class Reply : MethodChannel.Result {
        val successes = mutableListOf<Any?>()
        val errors = mutableListOf<String>()
        override fun success(result: Any?) { successes.add(result) }
        override fun error(code: String, message: String?, details: Any?) {
            assertNull(details)
            errors.add(code)
        }
        override fun notImplemented() = fail("Unexpected reply")
    }

    private fun refusing(expectedKind: ScopeKind, failure: Exception): AndroidScanSession {
        val activity = testMainActivityController().get()
        val host = AndroidCameraSession::class.java.getDeclaredField("host")
            .apply { isAccessible = true }.get(activity.scanSession) as AndroidScanSession.Host
        return AndroidScanSession(activity, object : AndroidScanSession.Host by host {
            override fun reserveScope(kind: ScopeKind, id: String): MainActivity.NativeScope {
                assertEquals(this@AndroidScanSessionErrorTest.id, id)
                assertEquals(expectedKind, kind)
                throw failure
            }
        })
    }

    @Test fun addressReservationUsesTheCanonicalChannelCode() {
        val reply = Reply()
        refusing(ScopeKind.ADDRESS, VaultFailure(VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED))
            .startAddressScan(id, reply)
        assertTrue(reply.successes.isEmpty())
        assertEquals(listOf("one_time_address_verification_disabled"), reply.errors)
    }

    @Test fun signingReservationReturnsOneStructuredErrorAndPreservesNativeStatus() {
        for ((failure, expected) in listOf(
            VaultFailure(VaultFailureCode.BUSY) to mapOf("code" to "busy"),
            nativeStatusFailure(42) to mapOf("nativeStatus" to 42L),
            IllegalStateException() to mapOf("code" to "storage"),
        )) {
            val reply = Reply()
            refusing(ScopeKind.SHARED_SPEND, failure).startSharedSpend(id, reply)
            assertTrue(reply.errors.isEmpty())
            val body = reply.successes.single() as Map<*, *>
            assertEquals(5, body.size)
            assertEquals(1, body["version"])
            assertEquals("sharedSpend", body["kind"])
            assertEquals(id, body["id"])
            assertTrue(body.containsValue("error"))
            assertEquals(expected, body["result"])
        }
    }
}
