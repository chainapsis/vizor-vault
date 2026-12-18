package com.keplr.vizor.vault

import java.nio.ByteBuffer
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.Implementation
import org.robolectric.annotation.Implements
import org.robolectric.shadow.api.Shadow
import org.robolectric.util.ReflectionHelpers

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35], shadows = [SettlementRelayBridge::class])
class WalletSettlementRelayTest {
    private val token = ByteArray(32) { 7 }

    @Before fun reset() {
        SettlementRelayBridge.__staticInitializer__()
        SettlementRelayBridge.reset()
        assertTrue(Shadow.extract<Any>(NativeBridge) is SettlementRelayBridge)
    }

    @Test fun releaseAcceptsUnchangedCommittedChangedAndUnknown() {
        for (result in listOf(
            WalletSettlementResult.UNCHANGED,
            WalletSettlementResult.COMMITTED_CHANGED,
            WalletSettlementResult.UNKNOWN_HANDLE,
        )) {
            SettlementRelayBridge.reset()
            SettlementRelayBridge.outcomes.add(0)
            SettlementRelayBridge.results.add(result)
            assertTrue("result $result", WalletNative.release(token))
            assertEquals(1, SettlementRelayBridge.calls)
            assertEquals(10, SettlementRelayBridge.command)
            assertArrayEquals(token, SettlementRelayBridge.token)
            assertTrue(SettlementRelayBridge.onlyHandleField)
        }
    }

    @Test fun releaseRejectsUncertainMissingByteAndFailedCallAndPollsPending() {
        val scenarios = listOf(
            listOf(0) to listOf<Int?>(WalletSettlementResult.UNCERTAIN),
            listOf(0) to listOf<Int?>(null),
            listOf(5) to emptyList<Int?>(),
        )
        for ((outcomes, results) in scenarios) {
            SettlementRelayBridge.reset()
            SettlementRelayBridge.outcomes.addAll(outcomes)
            SettlementRelayBridge.results.addAll(results)
            assertFalse("outcomes $outcomes results $results", WalletNative.release(token))
        }
        SettlementRelayBridge.reset()
        SettlementRelayBridge.outcomes.addAll(listOf(7, 0))
        SettlementRelayBridge.results.add(WalletSettlementResult.COMMITTED_CHANGED)
        assertTrue(WalletNative.release(token))
        assertEquals(2, SettlementRelayBridge.calls)
        assertTrue(WalletNative.release(ByteArray(32)))
        assertEquals(2, SettlementRelayBridge.calls)
    }

    @Test fun cancelChangeReturnsExactByteAndNullWithoutProof() {
        for (result in listOf(
            WalletSettlementResult.UNCHANGED,
            WalletSettlementResult.COMMITTED_CHANGED,
            WalletSettlementResult.UNCERTAIN,
            WalletSettlementResult.UNKNOWN_HANDLE,
        )) {
            SettlementRelayBridge.reset()
            SettlementRelayBridge.outcomes.add(0)
            SettlementRelayBridge.results.add(result)
            assertEquals(result, WalletNative.cancelChange(token))
        }
        SettlementRelayBridge.reset()
        SettlementRelayBridge.outcomes.add(0)
        SettlementRelayBridge.results.add(null)
        assertNull(WalletNative.cancelChange(token))
        SettlementRelayBridge.reset()
        SettlementRelayBridge.outcomes.add(5)
        assertNull(WalletNative.cancelChange(token))
        SettlementRelayBridge.reset()
        SettlementRelayBridge.outcomes.addAll(listOf(7, 0))
        SettlementRelayBridge.results.add(WalletSettlementResult.COMMITTED_CHANGED)
        assertEquals(WalletSettlementResult.COMMITTED_CHANGED, WalletNative.cancelChange(token))
        assertEquals(2, SettlementRelayBridge.calls)
        assertEquals(WalletSettlementResult.UNCHANGED, WalletNative.cancelChange(ByteArray(32)))
        assertEquals(2, SettlementRelayBridge.calls)
    }
}

@Implements(NativeBridge::class, isInAndroidSdk = false)
class SettlementRelayBridge {
    @Implementation fun walletCall(command: Int, input: ByteBuffer, length: Int): ByteArray {
        calls++
        SettlementRelayBridge.command = command
        assertTrue(input.isDirect)
        val source = input.duplicate()
        val fields = List(8) {
            val size = source.int
            check(size >= 0 && size <= source.remaining())
            ByteArray(size).also(source::get)
        }
        assertFalse(source.hasRemaining())
        assertEquals(32 + fields.sumOf { it.size }, length)
        onlyHandleField = fields.filterIndexed { index, _ -> index != 6 }.all { it.isEmpty() }
        assertEquals(32, fields[6].size)
        token = fields[6].copyOf()
        val outcome = outcomes.removeFirstOrNull() ?: 0
        val extra = if (outcome == 7 || results.isEmpty()) ByteArray(0) else {
            val result = results.removeFirst()
            if (result == null) ByteArray(0) else byteArrayOf(result.toByte())
        }
        return ByteBuffer.allocate(60 + extra.size).putInt(0).putInt(outcome).putLong(0)
            .put(ByteArray(32)).putInt(0).putInt(0).putInt(extra.size).put(extra).array()
    }

    companion object {
        var calls = 0
        var command = -1
        var token = ByteArray(0)
        var onlyHandleField = false
        val outcomes = ArrayDeque<Int>()
        val results = ArrayDeque<Int?>()
        fun reset() {
            calls = 0
            command = -1
            token = ByteArray(0)
            onlyHandleField = false
            outcomes.clear()
            results.clear()
        }
        @JvmStatic @Implementation fun __staticInitializer__() {
            val constructor = NativeBridge::class.java.getDeclaredConstructor().apply { isAccessible = true }
            ReflectionHelpers.setStaticField(NativeBridge::class.java, "INSTANCE", constructor.newInstance())
        }
    }
}
