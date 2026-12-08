package com.keplr.vizor.vault

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.Implementation
import org.robolectric.annotation.Implements
import org.robolectric.util.ReflectionHelpers
import org.robolectric.util.ReflectionHelpers.ClassParameter

/** Actual production dispatcher with only the native selected-network read shadowed. */
@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35], shadows = [NetworkChannelNativeBridge::class])
class MainActivityNetworkChannelTest {
    @Before fun bindNativeShadow() {
        NetworkChannelNativeBridge.__staticInitializer__()
    }

    private class Reply : MethodChannel.Result {
        var successes = 0
        val errors = mutableListOf<String>()
        var missing = 0
        override fun success(result: Any?) { successes++ }
        override fun error(code: String, message: String?, details: Any?) { errors += code }
        override fun notImplemented() { missing++ }
    }

    private fun dispatch(method: String, arguments: Any?, reply: Reply): Boolean {
        val activity = Robolectric.buildActivity(MainActivity::class.java).get()
        return ReflectionHelpers.callInstanceMethod(activity, "handleNetworkChannelCall",
            ClassParameter.from(MethodCall::class.java, MethodCall(method, arguments)),
            ClassParameter.from(MethodChannel.Result::class.java, reply))
    }

    private fun request() = mapOf<String, Any>(
        "version" to 2, "target" to 2, "session" to "0100000000000000")

    @Test fun unrelatedMethodsRemainUnclaimed() {
        val reply = Reply()
        assertFalse(dispatch("networkState", null, reply))
        assertEquals(0, reply.successes + reply.errors.size + reply.missing)
    }

    @Test fun malformedOrStaleTargetRequestsAreRejectedBeforeActivation() {
        for (args in listOf(
            null, emptyMap<String, Any>(),
            request() + ("version" to 1),
            request() + ("version" to 2.0),
            request() + ("target" to 0),
            request() + ("target" to 3),
            request() + ("target" to 2.0),
            request() + ("target" to 1),
            request() + ("session" to "010000000000000A"),
            request() - "session",
            request() + ("extra" to true),
        )) {
            val reply = Reply()
            assertTrue(dispatch("networkSwitch", args, reply))
            assertEquals(listOf("invalid_argument"), reply.errors)
            assertEquals(0, reply.successes + reply.missing)
        }
    }

    @Test fun productionDispatcherReachesExistingForegroundAdmission() {
        val reply = Reply()
        // The activity has not resumed: a valid request reaches the real gate
        // and is rejected before custody or a Rust activation token is reserved.
        assertTrue(dispatch("networkSwitch", request(), reply))
        assertEquals(listOf("vault_inactive"), reply.errors)
        assertEquals(0, reply.successes + reply.missing)
    }
}

@Implements(value = NativeBridge::class, isInAndroidSdk = false)
class NetworkChannelNativeBridge {
    @Implementation fun signerNetwork(): Int = 1
    companion object {
        @JvmStatic @Implementation fun __staticInitializer__() =
            LockTestDictionaryBridge.__staticInitializer__()
    }
}
