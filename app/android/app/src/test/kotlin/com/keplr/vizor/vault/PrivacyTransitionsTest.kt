package com.keplr.vizor.vault

import java.io.File
import java.nio.ByteBuffer
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class PrivacyTransitionsTest {
    @Test fun sharedRustTransitionPacketsPreserveEveryTupleAndEffect() {
        val fixture = JSONObject(File("../../../fixtures/mobile/privacy-cover-transitions.json").readText())
        assertEquals("vizor.privacy-cover-transitions.v1", fixture.getString("schema"))
        val cases = fixture.getJSONArray("cases")
        assertEquals(7, cases.length())
        for (i in 0 until cases.length()) {
            val steps = cases.getJSONObject(i).getJSONArray("steps")
            for (j in 0 until steps.length()) {
                val step = steps.getJSONObject(j)
                val hex = step.getString("packetHex")
                val packet = hex.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
                val result = checkNotNull(PrivacyTransitionResult.decode(packet))
                val expected = step.getJSONObject("expected")
                assertEquals(expected.getInt("reply"), result.reply)
                assertEquals(expected.getLong("owner"), result.owner)
                assertEquals(expected.getLong("coverEpoch"), result.tuple.coverEpoch)
                assertEquals(expected.getLong("selectionEpoch"), result.tuple.selectionEpoch)
                assertEquals(expected.getInt("state"), result.tuple.state.ordinal + 1)
                assertEquals(expected.getInt("flags"), result.flags)
                assertEquals(setOf("version", "coverEpoch", "selectionEpoch", "state"), result.tuple.fields().keys)
            }
        }
    }

    private fun packet() = ByteBuffer.allocate(40).putInt(0).putInt(0).putLong(1)
        .putLong(2).putLong(3).putInt(2).putInt(19).array()

    @Test fun malformedNativeMetadataNeverBecomesAFrameProof() {
        assertNull(PrivacyTransitionResult.decode(null))
        assertNull(PrivacyTransitionResult.decode(ByteArray(39)))
        assertNull(PrivacyTransitionResult.decode(ByteArray(41)))
        for ((offset, value) in listOf(0 to 1, 4 to 5, 32 to 0, 32 to 6, 36 to 64)) {
            val bytes = packet(); ByteBuffer.wrap(bytes).putInt(offset, value)
            assertNull(PrivacyTransitionResult.decode(bytes))
        }
        for (offset in listOf(8, 16, 24)) for (value in listOf(0L, -1L)) {
            val bytes = packet(); ByteBuffer.wrap(bytes).putLong(offset, value)
            assertNull(PrivacyTransitionResult.decode(bytes))
        }
    }

    @Test fun lostCommittedRemovalReplyReinstallsAndFencesBeforeReturningUnsafe() {
        val rust = TestPrivacyDriver()
        var lose = true
        val driver = PrivacyTransitionDriver { event, owner, facts, tuple ->
            val result = rust.call(event, owner, facts, tuple)
            if (event == PrivacyCommand.REMOVED && lose) { lose = false; null } else result
        }
        var installed = false
        val events = mutableListOf<AppPrivacyTuple>()
        val gate = AppPrivacyCoverGate(driver, { false }, { installed = true }, { installed = false }, events::add)
        gate.attach()
        val old = checkNotNull(gate.current)
        assertEquals(AppPrivacyReadyStatus.UNSAFE,
            gate.ready(old, { true }, { true }, { true }, { false }).status)
        assertTrue(installed)
        assertTrue(gate.held)
        assertTrue(checkNotNull(gate.current).coverEpoch > old.coverEpoch)
        assertEquals(AppPrivacyReadyStatus.STALE,
            gate.ready(old, { true }, { true }, { true }, { false }).status)
        assertEquals(AppPrivacyReadyStatus.RELEASED,
            gate.ready(checkNotNull(gate.current), { true }, { true }, { true }, { false }).status)
        assertFalse(installed)
    }

    @Test fun staleEngineCannotTriggerAnyPhysicalOrRustTransition() {
        var calls = 0; var effects = 0
        val rust = TestPrivacyDriver()
        val driver = PrivacyTransitionDriver { event, owner, facts, tuple ->
            calls++; rust.call(event, owner, facts, tuple)
        }
        val gate = AppPrivacyCoverGate(driver, { false }, { effects++ }, { effects++ }, {})
        gate.attach()
        val tuple = checkNotNull(gate.current)
        val previous = calls to effects
        assertEquals(AppPrivacyReadyStatus.UNSAFE,
            gate.ready(tuple, { false }, { true }, { true }, { false }).status)
        assertEquals(previous, calls to effects)
    }

    @Test fun partiallyFailedRemovalAndContradictoryReleaseBothRestoreProtection() {
        for (throwAfterRemoval in listOf(false, true)) {
            val rust = TestPrivacyDriver()
            val driver = PrivacyTransitionDriver { event, owner, facts, tuple ->
                val result = rust.call(event, owner, facts, tuple)
                if (event == PrivacyCommand.REMOVED && !throwAfterRemoval)
                    result?.copy(flags = result.flags or 1) else result
            }
            var installed = false
            val gate = AppPrivacyCoverGate(driver, { false }, { installed = true }, {
                installed = false
                if (throwAfterRemoval) error("Synthetic OS removal failure")
            }, {})
            gate.attach()
            assertEquals(AppPrivacyReadyStatus.UNSAFE,
                gate.ready(checkNotNull(gate.current), { true }, { true }, { true }, { false }).status)
            assertTrue(installed)
            assertTrue(gate.held)
        }
    }

    @Test fun failedReprotectionDropsTheBindingAfterOneAttemptAndStaysClosed() {
        val rust = TestPrivacyDriver()
        var finishing = false
        var protections = 0
        var installed = false
        val driver = PrivacyTransitionDriver { event, owner, facts, tuple ->
            when {
                event == PrivacyCommand.REMOVED -> {
                    rust.call(event, owner, facts, tuple); finishing = true; null
                }
                finishing && event == PrivacyCommand.PROTECT -> { protections++; null }
                else -> rust.call(event, owner, facts, tuple)
            }
        }
        val gate = AppPrivacyCoverGate(driver, { false }, { installed = true }, { installed = false }, {})
        gate.attach()
        assertEquals(AppPrivacyReadyStatus.UNSAFE,
            gate.ready(checkNotNull(gate.current), { true }, { true }, { true }, { false }).status)
        assertEquals(1, protections)
        assertTrue(installed)
        assertTrue(gate.held)
        assertNull(gate.current)
    }

    @Test fun retiredWindowCallbacksCannotBindOverTheirSuccessor() {
        val rust = TestPrivacyDriver()
        val first = AppPrivacyCoverGate(rust, { false }, {}, {}, {})
        first.attach()
        val second = AppPrivacyCoverGate(rust, { false }, {}, {}, {})
        second.attach()
        val current = checkNotNull(second.current)
        first.requireProtection(force = true)
        first.requireProtection(force = true)
        first.detach()
        assertEquals(current, second.current)
        assertEquals(AppPrivacyReadyStatus.RELEASED,
            second.ready(current, { true }, { true }, { true }, { false }).status)
    }
}
