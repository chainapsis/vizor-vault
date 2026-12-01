package com.keplr.vizor.vault

import java.nio.ByteBuffer
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Assert.assertFalse
import org.junit.Test

class WalletStartContractTest {
    @Test
    fun setupMetadataReadAdmitsOnlyStrictVersionTwoWithoutChangingOtherReads() {
        assertTrue(WalletSetupMetadataChannel.acceptsRead(mapOf("version" to 2)))
        for (arguments in listOf(mapOf("version" to 1), mapOf("version" to true),
            mapOf("version" to 2.0), mapOf("version" to 2, "extra" to 1))) {
            assertFalse(WalletSetupMetadataChannel.acceptsRead(arguments))
        }
        assertTrue(PresentationRequest.read(mapOf("version" to 1)))
    }

    @Test
    fun setupMetadataCodecUsesNumericKindsAndHidesBaseFacts() {
        val keys = setOf("version", "network", "origin", "month", "startKind", "startValue", "effectiveHeight", "session")
        val choices = listOf(WalletStartChoice.None, WalletStartChoice.Month(202205), WalletStartChoice.Height(419_200))
        for ((kind, choice) in choices.withIndex()) {
            val metadata = WalletPresentation(null, 0, 2, "2026-11", byteArrayOf(1, 2, 3, 4, 5, 6, 7, 8), choice)
            val height = when (choice) { WalletStartChoice.None -> null; is WalletStartChoice.Month -> 1_643_200L; is WalletStartChoice.Height -> choice.value }
            val codec = io.flutter.plugin.common.StandardMessageCodec.INSTANCE
            val bytes = codec.encodeMessage(WalletSetupMetadataChannel.encode(metadata, 0, height))!!
            bytes.flip()
            val value = codec.decodeMessage(bytes) as Map<*, *>
            assertEquals(keys, value.keys)
            assertEquals(2, value["version"])
            assertEquals(kind, value["startKind"])
            assertEquals(if (kind == 0) null else choice.value, value["startValue"])
            assertEquals(height, value["effectiveHeight"])
            assertEquals("0102030405060708", value["session"])
        }
        val hidden = WalletSetupMetadataChannel.encode(null, 0, null)
        assertEquals(keys, hidden.keys)
        for (key in keys - setOf("version", "network")) assertEquals(null, hidden[key])
    }

    @Test
    fun choiceEncodingAndSetupCommandAreFixedWidthAndBigEndian() {
        assertArrayEquals(ByteArray(5), WalletStartChoice.None.encode())
        assertArrayEquals(
            byteArrayOf(1, 0, 3, 22, 70),
            WalletStartChoice.Month(202310).encode(),
        )
        assertArrayEquals(
            byteArrayOf(2, -1, -1, -1, -1),
            WalletStartChoice.Height(4_294_967_295L).encode(),
        )

        val command = WalletStartChoice.Height(419_200).setupCommand(2, "2026-11")
        assertEquals(13, command.size)
        assertEquals(2, command[0].toInt())
        assertEquals("2026-11", String(command, 1, 7, Charsets.US_ASCII))
        assertEquals(2, command[8].toInt())
        assertEquals(419_200L, ByteBuffer.wrap(command, 9, 4).int.toLong() and 0xffff_ffffL)
    }

    @Test
    fun setupCommandRejectsOriginChoiceMismatchAndMonthAfterSetup() {
        listOf(
            WalletStartChoice.Month(202610) to 1,
            WalletStartChoice.Height(419_200) to 1,
        ).forEach { (choice, origin) ->
            assertThrows(VaultFailure::class.java) {
                choice.setupCommand(origin, "2026-11")
            }
        }
        assertThrows(VaultFailure::class.java) {
            WalletStartChoice.Month(202612).setupCommand(2, "2026-11")
        }

        assertEquals(
            13,
            WalletStartChoice.None.setupCommand(1, "2026-11").size,
        )
        assertEquals(
            13,
            WalletStartChoice.Month(202611).setupCommand(2, "2026-11").size,
        )
        assertEquals(
            13,
            WalletStartChoice.Height(4_294_967_295L).setupCommand(2, "2026-11").size,
        )
    }

    @Test
    fun choiceParserRejectsAliasesNoncanonicalMonthsAndOutOfRangeHeights() {
        assertEquals(WalletStartChoice.None, WalletStartChoice.decode(0, 0))
        assertEquals(WalletStartChoice.Month(201810), WalletStartChoice.decode(1, 201810))
        assertEquals(WalletStartChoice.Month(999912), WalletStartChoice.decode(1, 999912))
        assertEquals(WalletStartChoice.Height(419_200), WalletStartChoice.decode(2, 419_200))
        assertEquals(WalletStartChoice.Height(4_294_967_295L), WalletStartChoice.decode(2, 4_294_967_295L))

        listOf(
            0L to 1L,
            1L to 201809L,
            1L to 202313L,
            2L to 0L,
            2L to 419199L,
            3L to 419200L,
        ).forEach { (kind, value) ->
            assertThrows(VaultFailure::class.java) {
                WalletStartChoice.decode(kind.toInt(), value)
            }
        }
    }

    @Test
    fun choiceDebugDescriptionsNeverIncludePrivateBirthdayValues() {
        assertEquals("None", WalletStartChoice.None.toString())
        assertEquals("Month", WalletStartChoice.Month(202310).toString())
        assertEquals("Height", WalletStartChoice.Height(419_200).toString())
    }
}
