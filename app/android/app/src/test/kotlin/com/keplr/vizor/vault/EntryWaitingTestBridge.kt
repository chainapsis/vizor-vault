package com.keplr.vizor.vault

import java.nio.ByteBuffer
import org.robolectric.annotation.Implementation
import org.robolectric.annotation.Implements
import org.robolectric.util.ReflectionHelpers

/** UI-only tests never execute JNI. Preserve the object for native method references. */
@Implements(value = NativeBridge::class, isInAndroidSdk = false)
class EntryWaitingTestBridge {
    @Implementation fun viewingStatus(): Int = if (opened) 0 else 14
    @Implementation fun walletCall(command: Int, input: ByteBuffer, length: Int): ByteArray {
        check(command in setOf(6, 10, 13))
        val extra = if (command == 13 && selected) ByteArray(32) { 1 } else ByteArray(0)
        return ByteBuffer.allocate(60 + extra.size).putInt(0).putInt(0).putLong(0).put(ByteArray(32))
            .putInt(0).putInt(0).putInt(extra.size).put(extra).array()
    }
    @Implementation fun passphraseStatus(): ByteArray = ByteBuffer.allocate(16).putInt(0).putInt(1).putLong(1).array()
    companion object {
        @Volatile var opened = true
        @Volatile var selected = true
        @JvmStatic @Implementation fun __staticInitializer__() {
            val constructor = NativeBridge::class.java.getDeclaredConstructor().apply { isAccessible = true }
            ReflectionHelpers.setStaticField(NativeBridge::class.java, "INSTANCE", constructor.newInstance())
        }
    }
}
