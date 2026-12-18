package com.keplr.vizor.vault

import java.nio.file.Files
import java.time.Clock
import java.time.Instant
import java.time.ZoneId
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class PresentationPreferencesTest {
    @Test fun displayProjectionRequiresExactSessionAndCanonicalViewingGeneration() {
        val source = mapOf("version" to 2, "session" to "0100000000000000", "viewingGeneration" to "18446744073709551615")
        val valid = PresentationRequest.displayIdentity(source)!!
        assertArrayEquals(byteArrayOf(1, 0, 0, 0, 0, 0, 0, 0), valid.first)
        assertEquals(ULong.MAX_VALUE, valid.second)
        assertNull(PresentationRequest.displayIdentity(source - "viewingGeneration"))
        for (invalid in listOf("0", "01", "+1", "-1", "18446744073709551616", "1\n", 1, true)) {
            assertNull(PresentationRequest.displayIdentity(source + ("viewingGeneration" to invalid)))
        }
        assertNull(PresentationRequest.displayIdentity(source + ("hidden" to true)))
    }
    @Test fun displayProjectionDecodesTheFieldsRustValidated() {
        val valid = "3BBB E910".encodeToByteArray() + byteArrayOf(15) + "Calm Owl".encodeToByteArray()
        assertEquals(Triple("3BBB E910", 15, "Calm Owl"), WalletPresentation.decodeDisplayIdentity(valid))
        val undecodable = listOf(valid.copyOf(10), valid.copyOf(10) + byteArrayOf(0xff.toByte()))
        for (bytes in undecodable) assertThrows(VaultFailure::class.java) {
            WalletPresentation.decodeDisplayIdentity(bytes)
        }
    }
    @Test fun lockPaintFlagIsOptionalPublicBooleanAndHasNoOtherFields() {
        assertEquals(false, PresentationRequest.lockWallet(mapOf("version" to 1)))
        for (painted in listOf(false, true))
            assertEquals(painted, PresentationRequest.lockWallet(mapOf("version" to 1, "publicFramePainted" to painted)))
        for (bad in listOf(mapOf("version" to true), mapOf("version" to 1, "publicFramePainted" to 1),
            mapOf("version" to 1, "publicFramePainted" to true, "extra" to 0)))
            assertNull(PresentationRequest.lockWallet(bad))
    }
    @get:Rule val temporary = TemporaryFolder()

    @Test fun signingNetworkNeverCreatesAnotherCustodyContainer() {
        val root = temporary.newFolder("wallet-root").toPath()
        val child = VaultNamespace.directory(root, "vault-v1")
        assertEquals(root.resolve("vault-v1"), child)
        Files.createDirectory(child)
        assertFalse(Files.exists(root.resolve("testnet")))
    }



    @Test fun accountNameChecksOnlyTransportBoundsAndLeavesContentToRust() {
        for (name in listOf("Vault One", "", "\uD83D\uDE00", "\u2764\uFE0F",
            "\uD83D\uDC68\u200D\uD83D\uDC69\u200D\uD83D\uDC67", "\u0E2A\u0E27\u0E31\u0E2A\u0E14\u0E35",
            "\u0928\u092E\u0938\u094D\u0924\u0947", " padded ", "e\u0301", "a".repeat(128))) {
            assertEquals(name, VaultAccountName.withinTransportBounds(name))
            assertEquals(Triple(name, "0807060504030201", null), PresentationRequest.slotWrite(
                mapOf("version" to 2, "name" to name, "session" to "0807060504030201")))
        }
        assertNull(VaultAccountName.withinTransportBounds("a".repeat(129)))
        assertNull(VaultAccountName.withinTransportBounds("\uD83D\uDE00".repeat(33)))
        assertNull(VaultAccountName.withinTransportBounds("lone\uD83D"))
    }

    @Test fun storedPresentationNamesThatRustAcceptedDecodeOnAndroid() {
        for (name in listOf("\uD83D\uDE00", "\u2764\uFE0F", "\u0E2A\u0E27\u0E31\u0E2A\u0E14\u0E35")) {
            val encoded = name.encodeToByteArray()
            val bytes = ByteArray(149)
            bytes[1] = encoded.size.toByte()
            encoded.copyInto(bytes, 2)
            bytes[130] = 3
            bytes[131] = 1
            byteArrayOf(8, 7, 6, 5, 4, 3, 2, 1).copyInto(bytes, 141)
            assertEquals(name, WalletPresentation.decode(bytes).name)
        }
    }

    @Test fun channelRequestsRequireExactKeysAndRuntimeTypes() {
        val id = "a".repeat(64)
        assertTrue(PresentationRequest.read(mapOf("version" to 1)))
        assertFalse(PresentationRequest.read(mapOf("version" to true)))
        assertFalse(PresentationRequest.read(mapOf("version" to 1, "extra" to 1)))
        assertEquals(id to true, PresentationRequest.beginQr(mapOf("version" to 1, "id" to id, "boostBrightness" to true)))
        assertNull(PresentationRequest.beginQr(mapOf("version" to 1, "id" to id, "boostBrightness" to 1)))
        assertTrue(PresentationRequest.slotRead(mapOf("version" to 2)))
        assertFalse(PresentationRequest.slotRead(mapOf("version" to 1)))
        assertEquals(
            Triple("Local", "0807060504030201", null),
            PresentationRequest.slotWrite(
                mapOf("version" to 2, "name" to "Local", "session" to "0807060504030201"),
            ),
        )
        assertNull(PresentationRequest.slotWrite(
            mapOf("version" to 2, "name" to "Local", "session" to "080706050403020A"),
        ))
        assertArrayEquals(
            byteArrayOf(8, 7, 6, 5, 4, 3, 2, 1),
            PresentationRequest.sessionBytes("0807060504030201"),
        )
        assertEquals(
            "0807060504030201",
            PresentationRequest.session(
                mapOf("version" to 2, "target" to 2, "session" to "0807060504030201"),
                setOf("version", "target", "session"),
            ),
        )
        assertNull(PresentationRequest.session(
            mapOf("version" to 2, "target" to 2, "session" to "0807060504030201", "extra" to true),
            setOf("version", "target", "session"),
        ))
        assertEquals(
            "03" to "0807060504030201",
            VaultAvatarId.writeV2(
                mapOf("version" to 2, "avatar" to "03", "session" to "0807060504030201"),
            ),
        )
    }

    @Test fun profileWriteKeepsOneExactSelectionAndRejectsMalformedFields() {
        val request = mapOf("version" to 2, "name" to "Local", "session" to "0807060504030201", "avatar" to "02")
        val parsed = checkNotNull(PresentationRequest.slotWrite(request))
        assertEquals("Local", parsed.first)
        assertEquals("0807060504030201", parsed.second)
        assertEquals(VaultAvatarId.parse("02"), parsed.third)
        for (avatar in listOf(null, 2, "2", "00", "16")) {
            assertNull(PresentationRequest.slotWrite(request + ("avatar" to avatar)))
        }
        assertNull(PresentationRequest.slotWrite(request + ("version" to true)))
        assertNull(PresentationRequest.slotWrite(request + ("session" to "stale")))
        assertNull(PresentationRequest.slotWrite(request + ("name" to "a".repeat(129))))
        assertNull(PresentationRequest.slotWrite(request + ("extra" to 1)))
    }











    @Test fun setupMonthUsesLocalZoneAndRejectsInvalidValues() {
        val clock = Clock.fixed(Instant.parse("2025-12-31T15:30:00Z"), ZoneId.of("Asia/Seoul"))
        assertEquals("2026-01", VaultSetupMonth.local(clock))
        assertTrue(VaultSetupMonth.isCanonical("2026-01"))
        assertFalse(VaultSetupMonth.isCanonical("2026-1"))
        assertFalse(VaultSetupMonth.isCanonical("2026-13"))
    }

    @Test fun setupCommandIsOriginThenMonthAndRejectsUnknownOriginsAndMonths() {
        for (origin in 1..2) {
            assertArrayEquals(byteArrayOf(origin.toByte()) + "2026-11".toByteArray(),
                VaultSetupMonth.setupCommand(origin, "2026-11"))
        }
        for ((origin, month) in listOf(0 to "2026-11", 3 to "2026-11", 2 to "2026-13")) {
            assertThrows(VaultFailure::class.java) { VaultSetupMonth.setupCommand(origin, month) }
        }
    }







    @Test fun qrLeaseIsExactIdempotentAndStaleEndCannotRestoreReplacement() {
        val effects = FakeEffects()
        val controller = qrController(effects)
        val first = "a".repeat(64)
        val second = "b".repeat(64)
        assertTrue(controller.begin(first, QrDisplay.RESPONSE))
        assertTrue(controller.begin(first, QrDisplay.RESPONSE))
        assertEquals(1, effects.begins)
        assertFalse(controller.begin(second, QrDisplay.RESPONSE))
        assertFalse(controller.end(second))
        assertEquals(0, effects.ends)
        assertTrue(controller.end(first))
        assertEquals(1, effects.ends)
        assertTrue(controller.begin(second, QrDisplay.RESPONSE))
        assertFalse(controller.end(first))
        assertEquals(1, effects.ends)
        controller.revokeAll()
        assertEquals(2, effects.ends)
    }

    @Test fun idleOwnersRestoreExactPriorStateInEitherEndOrder() {
        listOf(true, false).forEach { requestFirst ->
            var enabled = false
            val idle = AndroidIdlePreferenceController({ enabled }, { enabled = it }, IdleScheduler())
            val request = AndroidRequestKeepAwakeController(idle)
            assertTrue(request.begin("request"))
            assertTrue(idle.begin("qr:response"))
            assertTrue(enabled)
            if (requestFirst) {
                assertTrue(request.end("request")); assertTrue(enabled)
                assertTrue(idle.end("qr:response"))
            } else {
                assertTrue(idle.end("qr:response")); assertTrue(enabled)
                assertTrue(request.end("request"))
            }
            assertFalse(enabled)
        }

        var enabled = true
        val idle = AndroidIdlePreferenceController({ enabled }, { enabled = it }, IdleScheduler())
        val request = AndroidRequestKeepAwakeController(idle)
        assertTrue(request.begin("request")); assertTrue(request.end("request"))
        assertTrue(enabled)
    }

    @Test fun visibleQrOwnersStayAwakePastTwoMinutesWithoutInput() {
        for (id in listOf("response", "account")) {
            var awake = false
            val clock = IdleScheduler()
            val idle = AndroidIdlePreferenceController({ awake }, { awake = it }, clock)
            val effects = FakeEffects(idle)
            val qr = qrController(effects)
            clock.advance(121_000)
            assertTrue(qr.begin(id, QrDisplay.RESPONSE))
            clock.advance(600_000)
            assertTrue(awake)
            assertEquals(0, effects.ends)
            assertTrue(clock.tasks.isEmpty())
            assertTrue(qr.end(id))
            assertFalse(awake)
        }
    }

    @Test fun scanGrantSurvivesNoTouchAndBackgroundReleasesItImmediately() {
        var awake = false
        val clock = IdleScheduler()
        val idle = AndroidIdlePreferenceController({ awake }, { awake = it }, clock)
        val request = AndroidRequestKeepAwakeController(idle)
        clock.advance(121_000)
        assertTrue(request.begin("scan"))
        clock.advance(600_000)
        assertTrue(awake)
        assertTrue(request.revokeAll())
        assertFalse(awake)
        assertTrue(request.begin("replacement"))
        assertFalse(request.end("scan"))
        assertTrue(awake)
        assertTrue(request.end("replacement"))
        assertFalse(awake)
        assertTrue(clock.tasks.isEmpty())
    }

    @Test fun duplicateBeginAndOwnerTransferKeepOneGrantUntilLastVisibleOwnerEnds() {
        var awake = false
        val clock = IdleScheduler()
        val idle = AndroidIdlePreferenceController({ awake }, { awake = it }, clock)
        idle.begin("request")
        clock.advance(121_000)
        idle.begin("request")
        idle.begin("response")
        idle.end("request")
        clock.advance(600_000)
        assertTrue(awake)
        assertFalse(idle.end("request"))
        idle.end("response")
        assertFalse(awake)
    }

    @Test fun revokingAccountAndResponseQrRestoresTheOriginalFlag() {
        for (prior in listOf(false, true)) for (id in listOf("account", "response")) {
            var awake = prior
            val clock = IdleScheduler()
            val idle = AndroidIdlePreferenceController({ awake }, { awake = it }, clock)
            var answer = QrDisplay.SHOW
            val qr = qrController(FakeEffects(idle)) { answer }
            assertTrue(qr.begin(id, QrDisplay.RESPONSE))
            clock.advance(121_000)
            assertTrue(awake)
            qr.revokeAll()
            assertEquals(prior, awake)
            answer = 0
            assertFalse(qr.begin(id, QrDisplay.RESPONSE))
            assertEquals(prior, awake)
        }
    }

    @Test fun secretAndQrOwnersRestoreOnlyAfterBothHaveLeftInEitherOrder() {
        for (secretFirst in listOf(false, true)) {
            var awake = false
            val clock = IdleScheduler()
            val idle = AndroidIdlePreferenceController({ awake }, { awake = it }, clock)
            val secret = Any()
            idle.begin("qr"); idle.beginSecret(secret)
            clock.advance(600_000)
            assertTrue(awake)
            if (secretFirst) {
                idle.endSecret(secret); assertTrue(awake); idle.end("qr")
            } else {
                idle.end("qr"); assertTrue(awake); idle.endSecret(secret)
            }
            assertFalse(awake)
        }
    }

    @Test fun lateSecretReleaseCannotEndAReplacementOrChangeTheCapturedPriorValue() {
        for (prior in listOf(false, true)) {
            var awake = prior
            val clock = IdleScheduler()
            val idle = AndroidIdlePreferenceController({ awake }, { awake = it }, clock)
            val old = Any(); val current = Any()
            idle.beginSecret(old); idle.beginSecret(current)
            idle.endSecret(old)
            clock.advance(901_000)
            assertFalse(idle.endSecret(old)); assertTrue(awake)
            idle.endSecret(current)
            assertEquals(prior, awake)
        }
    }

    @Test fun onlyRustsAnswerShowsAnIdAndRaisesBrightness() {
        val effects = FakeEffects(); val asked = mutableListOf<Int>(); var answer = 0
        val qr = qrController(effects) { asked += it; answer }
        assertFalse(qr.begin("account", QrDisplay.ACCOUNT))
        assertEquals(0, effects.begins)
        answer = QrDisplay.SHOW
        assertTrue(qr.begin("account", QrDisplay.ACCOUNT or QrDisplay.BOOST))
        assertTrue(qr.begin("account", QrDisplay.ACCOUNT))
        assertEquals(listOf(false), effects.brightness)
        answer = 0
        assertFalse(qr.begin("response", QrDisplay.RESPONSE))
        assertEquals("Another holder is a fact for Rust", QrDisplay.RESPONSE or QrDisplay.HELD, asked.last())
        qr.end("account")
        answer = QrDisplay.SHOW or QrDisplay.BRIGHT
        assertTrue(qr.begin("response", QrDisplay.RESPONSE or QrDisplay.BOOST))
        assertEquals(QrDisplay.RESPONSE or QrDisplay.BOOST, asked.last())
        assertEquals(listOf(false, true), effects.brightness)
        assertFalse(qr.end("account"))
        qr.revokeAll()
        assertEquals(2, effects.ends)
    }

    /** The JVM has no library. By default a free display shows and a held one does not. */
    private fun qrController(effects: QrPresentationEffects,
        decide: (Int) -> Int = { if (it and QrDisplay.HELD == 0) QrDisplay.SHOW else 0 }) = QrPresentationController(effects, decide)

    private class IdleScheduler : VaultScheduler {
        data class Task(val at: Long, val body: () -> Unit, var cancelled: Boolean = false)
        var time = 0L
        val tasks = mutableListOf<Task>()
        override fun now() = time
        override fun requireMain() = Unit
        override fun worker(body: () -> Unit) = body()
        override fun main(body: () -> Unit) = body()
        override fun timeout(milliseconds: Long, body: () -> Unit): AutoCloseable {
            val task = Task(time + milliseconds, body)
            tasks += task
            return AutoCloseable { task.cancelled = true }
        }
        fun advance(milliseconds: Long) {
            time += milliseconds
            while (true) {
                val task = tasks.firstOrNull { !it.cancelled && it.at <= time } ?: break
                task.cancelled = true
                task.body()
            }
        }
    }

    private class FakeEffects(private val idle: AndroidIdlePreferenceController? = null) : QrPresentationEffects {
        var begins = 0
        var ends = 0
        val brightness = mutableListOf<Boolean>()
        override fun begin(id: String, boostBrightness: Boolean): QrPresentationEffects.Snapshot {
            begins++
            brightness += boostBrightness
            idle?.begin("qr:$id")
            return QrPresentationEffects.Snapshot(false, -1f, if (boostBrightness) 1f else null, "qr:$id")
        }
        override fun end(snapshot: QrPresentationEffects.Snapshot) {
            ends++
            snapshot.idleOwner?.let { idle?.end(it) }
        }
    }


}
