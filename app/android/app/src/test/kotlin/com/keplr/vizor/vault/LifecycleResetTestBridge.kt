package com.keplr.vizor.vault

import org.robolectric.annotation.Implementation
import org.robolectric.annotation.Implements
import org.robolectric.util.ReflectionHelpers

/** Exact idle-reset reply for the no-JNI lifecycle and following addition fixtures. */
@Implements(value = NativeBridge::class, isInAndroidSdk = false)
class LifecycleResetTestBridge {
    @Implementation fun call(payload: ByteArray): ByteArray {
        check(payload.contentEquals("{\"op\":\"reset\"}".encodeToByteArray()))
        resets++
        return "{\"ok\":true}".encodeToByteArray()
    }
    companion object {
        var resets = 0
        @JvmStatic @Implementation fun __staticInitializer__() {
            val constructor = NativeBridge::class.java.getDeclaredConstructor().apply { isAccessible = true }
            ReflectionHelpers.setStaticField(NativeBridge::class.java, "INSTANCE", constructor.newInstance())
        }
    }
}
