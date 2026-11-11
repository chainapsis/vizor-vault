package com.chainapsis.seal

import java.nio.file.Files
import java.security.SecureRandom
import java.time.Clock
import java.time.Instant
import java.time.ZoneId
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class PresentationPreferencesTest {
    @get:Rule val temporary = TemporaryFolder()

    @Test fun signingNetworkNeverCreatesAnotherCustodyContainer() {
        val root = temporary.newFolder("wallet-root").toPath()
        val child = VaultNamespace.directory(root, "vault-v1")
        assertEquals(root.resolve("vault-v1"), child)
        Files.createDirectory(child)
        assertFalse(Files.exists(root.resolve("testnet")))
    }

    @Test fun onePresentationIdentityKeepsItsNameAndBackupForBothNetworks() {
        val root = temporary.newFolder("wallet-presentation").toPath()
        val path = VaultNamespace.directory(root, "vault-presentation-v1")
        val unrelated = Files.createDirectory(root.resolve("testnet"))
        val sentinel = unrelated.resolve("unowned")
        Files.write(sentinel, "unowned".encodeToByteArray())
        val first = AndroidVaultPresentationStore(path)
        val identity = first.bindFresh(VaultSetupMetadata(VaultSetupOrigin.CREATED, "2026-10"))
        first.writeName(identity, "My wallet")
        val second = AndroidVaultPresentationStore(path)
        assertArrayEquals(identity.generation, second.bootstrapExisting().generation)
        assertEquals("My wallet", second.readName(identity))
        assertEquals("2026-10", second.readSetup(identity)?.month)
        second.clear()
        assertNull(first.openExisting())
        assertEquals("unowned", Files.readAllBytes(sentinel).decodeToString())
    }

    @Test fun accountNameAcceptsBoundedVisibleNfcAndEmptyClear() {
        assertEquals("Vault One", VaultAccountName.canonical("Vault One"))
        assertEquals("", VaultAccountName.canonical(""))
        assertNull(VaultAccountName.canonical(" padded "))
        assertNull(VaultAccountName.canonical("line\nbreak"))
        assertNull(VaultAccountName.canonical("left\u202Eright"))
        assertNull(VaultAccountName.canonical("e\u0301"))
        assertNull(VaultAccountName.canonical("a".repeat(129)))
    }

    @Test fun channelRequestsRequireExactKeysAndRuntimeTypes() {
        val id = "a".repeat(64)
        assertTrue(PresentationRequest.read(mapOf("version" to 1)))
        assertFalse(PresentationRequest.read(mapOf("version" to true)))
        assertFalse(PresentationRequest.read(mapOf("version" to 1, "extra" to 1)))
        assertEquals("Local", PresentationRequest.write(mapOf("version" to 1, "name" to "Local")))
        assertNull(PresentationRequest.write(mapOf("version" to 1, "name" to "Local", "approved" to true)))
        assertEquals(id to true, PresentationRequest.beginQr(mapOf("version" to 1, "id" to id, "boostBrightness" to true)))
        assertNull(PresentationRequest.beginQr(mapOf("version" to 1, "id" to id, "boostBrightness" to 1)))
        assertTrue(PresentationRequest.slotRead(mapOf("version" to 2)))
        assertFalse(PresentationRequest.slotRead(mapOf("version" to 1)))
        assertEquals(
            "Local" to "0807060504030201",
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

    @Test fun freshBindingMakesInterruptedOldAliasUnusable() {
        val store = AndroidVaultPresentationStore(temporary.root.toPath().resolve("presentation"), seededRandom())
        val first = store.bindFresh()
        assertEquals("First", store.writeName(first, "First"))
        val second = store.bindFresh()
        assertNull(store.readName(second))
        assertFails { store.readName(first) }
    }

    @Test fun restoredSetupSurvivesRestartInTheOneCustodyDomain() {
        val root = temporary.root.toPath().resolve("presentation")
        val store = AndroidVaultPresentationStore(root, seededRandom())
        val testnet = store.bindFresh(
            VaultSetupMetadata(VaultSetupOrigin.RESTORED, "2026-09"),
        )
        val reopened = AndroidVaultPresentationStore(root, seededRandom())
        val existing = reopened.openExisting()!!
        assertArrayEquals(testnet.generation, existing.generation)
        assertEquals(VaultSetupMetadata(VaultSetupOrigin.RESTORED, "2026-09"), reopened.readSetup(existing))
        assertEquals(VaultNetwork.MAINNET, reopened.openExisting()?.network)
        assertEquals(VaultSetupMetadata(VaultSetupOrigin.RESTORED, "2026-09"), reopened.readSetup(existing))
    }

    @Test fun freshBindingWithoutMetadataIsUnknownAndClearRemovesAllRecords() {
        val root = temporary.root.toPath().resolve("presentation")
        val store = AndroidVaultPresentationStore(root, seededRandom())
        val identity = store.bindFresh()
        assertNull(store.readSetup(identity))
        store.writeName(identity, "Temporary")
        store.clear()
        assertNull(store.openExisting())
        assertEquals(0, Files.list(root).use { it.count() })
    }

    @Test fun setupUnlinkFailureCannotBlockClearOrReattachToFreshIdentity() {
        val root = temporary.root.toPath().resolve("presentation")
        val random = seededRandom()
        val initial = AndroidVaultPresentationStore(root, random)
        val previous = initial.bindFresh(
            VaultSetupMetadata(VaultSetupOrigin.RESTORED, "2026-09"),
        )
        assertEquals("Previous", initial.writeName(previous, "Previous"))
        val setup = root.resolve("setup-metadata.v1")
        val alias = root.resolve("account-name.v1")
        val failing = AndroidVaultPresentationStore(root, random) { path ->
            if (path == setup) throw java.io.IOException("controlled setup unlink failure")
            Files.deleteIfExists(path)
        }

        failing.clear()
        assertNull(failing.openExisting())
        assertFalse(Files.exists(alias))
        assertTrue(Files.exists(setup))

        val current = failing.bindFresh()
        assertFails { failing.readSetup(current) }
        assertFails { failing.readSetup(previous) }
        val replacement = failing.bindFresh(
            VaultSetupMetadata(VaultSetupOrigin.CREATED, "2026-10"),
        )
        assertEquals(
            VaultSetupMetadata(VaultSetupOrigin.CREATED, "2026-10"),
            failing.readSetup(replacement),
        )
    }

    @Test fun requiredIdentityAndAliasUnlinkFailuresRemainFatal() {
        for (blockedName in listOf("identity.v1", "account-name.v1")) {
            val root = temporary.newFolder().toPath().resolve("presentation")
            val initial = AndroidVaultPresentationStore(root, seededRandom())
            val identity = initial.bindFresh(
                VaultSetupMetadata(VaultSetupOrigin.CREATED, "2026-10"),
            )
            assertEquals("Bound", initial.writeName(identity, "Bound"))
            val blocked = root.resolve(blockedName)
            val failing = AndroidVaultPresentationStore(root, seededRandom()) { path ->
                if (path == blocked) throw java.io.IOException("controlled required unlink failure")
                Files.deleteIfExists(path)
            }

            try { failing.clear(); fail("Expected required $blockedName failure") }
            catch (_: java.io.IOException) { }
            if (blockedName == "identity.v1") {
                assertArrayEquals(identity.generation, failing.openExisting()!!.generation)
                assertEquals(
                    VaultSetupMetadata(VaultSetupOrigin.CREATED, "2026-10"),
                    failing.readSetup(identity),
                )
            } else {
                assertNull(failing.openExisting())
                assertTrue(Files.exists(blocked))
            }
        }
    }

    @Test fun setupMonthUsesLocalZoneAndRejectsInvalidValues() {
        val clock = Clock.fixed(Instant.parse("2025-12-31T15:30:00Z"), ZoneId.of("Asia/Seoul"))
        assertEquals("2026-01", VaultSetupMonth.local(clock))
        assertTrue(VaultSetupMonth.isCanonical("2026-01"))
        assertFalse(VaultSetupMonth.isCanonical("2026-13"))
        try { VaultSetupMetadata(VaultSetupOrigin.CREATED, "2026-1"); fail("Expected invalid month") }
        catch (_: IllegalArgumentException) {}
    }

    @Test fun optionalSetupWriteFailureDoesNotInvalidateCommittedIdentity() {
        val root = temporary.root.toPath().resolve("presentation")
        Files.createDirectories(root.resolve("setup-metadata.v1"))
        Files.write(root.resolve("setup-metadata.v1/blocked"), byteArrayOf(1))
        val store = AndroidVaultPresentationStore(root, seededRandom())

        try {
            store.bindFresh(
                VaultSetupMetadata(VaultSetupOrigin.CREATED, "2026-10"),
            )
            fail("Expected optional metadata write failure")
        } catch (_: Exception) {}

        assertNotNull(store.openExisting())
    }

    @Test fun clearRemovesIdentityAndAlias() {
        val root = temporary.root.toPath().resolve("presentation")
        val store = AndroidVaultPresentationStore(root, seededRandom())
        val identity = store.bindFresh()
        store.writeName(identity, "Temporary")
        store.clear()
        assertNull(store.openExisting())
        assertEquals(0, Files.list(root).use { it.count() })
    }

    @Test fun tamperedAliasFailsClosed() {
        val root = temporary.root.toPath().resolve("presentation")
        val store = AndroidVaultPresentationStore(root, seededRandom())
        val identity = store.bindFresh()
        store.writeName(identity, "Bound")
        val alias = root.resolve("account-name.v1")
        val bytes = Files.readAllBytes(alias).also { it[20] = (it[20].toInt() xor 1).toByte() }
        Files.write(alias, bytes)
        assertFails { store.readName(identity) }
    }

    @Test fun qrLeaseIsExactIdempotentAndStaleEndCannotRestoreReplacement() {
        val effects = FakeEffects()
        val controller = QrPresentationController(effects)
        val first = "a".repeat(64)
        val second = "b".repeat(64)
        assertTrue(controller.begin(first, true) { it == first })
        assertTrue(controller.begin(first, false) { it == first })
        assertEquals(1, effects.begins)
        assertFalse(controller.begin(second, true) { true })
        assertFalse(controller.end(second))
        assertEquals(0, effects.ends)
        assertTrue(controller.end(first))
        assertEquals(1, effects.ends)
        assertTrue(controller.begin(second, false) { true })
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

    @Test fun idleGrantExpiresWithoutClosingQrAndUserInputReacquiresIt() {
        var awake = false
        val clock = IdleScheduler()
        val idle = AndroidIdlePreferenceController({ awake }, { awake = it }, clock)
        val effects = FakeEffects(idle)
        val qr = QrPresentationController(effects)
        assertTrue(qr.begin("response", true) { true })
        clock.advance(119_999)
        assertTrue(awake)
        clock.advance(1)
        assertFalse(awake)
        assertEquals(0, effects.ends)
        assertTrue(qr.begin("response", true) { true })
        assertFalse(awake)
        idle.noteUserActivity()
        assertTrue(awake)
        clock.advance(120_000)
        assertFalse(awake)
        assertEquals(0, effects.ends)
        assertTrue(qr.end("response"))
        assertEquals(1, effects.ends)
    }

    @Test fun activityChannelHasExactShapeAndInactiveDeliveryCannotRenewOrCreateAnOwner() {
        var awake = false
        val clock = IdleScheduler()
        val idle = AndroidIdlePreferenceController({ awake }, { awake = it }, clock)
        var value: Any? = null
        var error: String? = null
        val reply = object : io.flutter.plugin.common.MethodChannel.Result {
            override fun success(result: Any?) { value = result; error = null }
            override fun error(code: String, message: String?, details: Any?) { error = code }
            override fun notImplemented() { fail("Activity method must be implemented") }
        }
        notePresentationActivity(mapOf("version" to 1), true, idle, reply)
        assertEquals(mapOf("version" to 1, "status" to "noted"), value)
        assertFalse(awake)
        idle.begin("request")
        clock.advance(119_999)
        notePresentationActivity(mapOf("version" to 1), false, idle, reply)
        assertNull(error)
        assertEquals(mapOf("version" to 1, "status" to "noted"), value)
        for (invalid in listOf(null, emptyMap<String, Any>(), mapOf("version" to true),
            mapOf("version" to 1L), mapOf("version" to 2), mapOf("version" to 1, "id" to "untrusted"))) {
            notePresentationActivity(invalid, true, idle, reply)
            assertEquals("invalid_argument", error)
        }
        clock.advance(1)
        assertFalse(awake)
        notePresentationActivity(mapOf("version" to 1), true, idle, reply)
        assertNull(error)
        assertTrue(awake)
        idle.end("request")
        assertFalse(awake)
    }

    @Test fun duplicateBeginAndOwnerTransferNeverRenewTheUserDeadline() {
        var awake = false
        val clock = IdleScheduler()
        val idle = AndroidIdlePreferenceController({ awake }, { awake = it }, clock)
        assertTrue(idle.begin("request"))
        clock.advance(100_000)
        assertTrue(idle.begin("request"))
        assertTrue(idle.begin("response"))
        assertTrue(idle.end("request"))
        clock.advance(20_000)
        assertFalse(awake)
        assertTrue(idle.end("response"))
        assertTrue(idle.begin("successor"))
        assertFalse(awake)
        idle.noteUserActivity()
        assertTrue(awake)
        assertTrue(idle.end("successor"))
        assertFalse(awake)
    }

    @Test fun oldExpiryCannotReleaseARenewedOrReplacementGrant() {
        var awake = false
        val clock = IdleScheduler()
        val idle = AndroidIdlePreferenceController({ awake }, { awake = it }, clock)
        idle.begin("old")
        val first = clock.tasks.last().body
        clock.advance(119_999)
        idle.noteUserActivity()
        first()
        assertTrue(awake)
        clock.advance(1)
        assertTrue(awake)
        val renewed = clock.tasks.last().body
        idle.end("old")
        idle.begin("replacement")
        renewed()
        assertTrue(awake)
        assertFalse(idle.end("old"))
        clock.advance(119_999)
        assertFalse(awake)
        idle.end("replacement")
        idle.noteUserActivity()
        assertFalse(awake)
        assertTrue(clock.tasks.none { !it.cancelled })
    }

    @Test fun idleExpiryAndFinalEndPreserveAnAlreadyEnabledPriorFlag() {
        var awake = true
        val writes = mutableListOf<Boolean>()
        val clock = IdleScheduler()
        val idle = AndroidIdlePreferenceController({ awake }, { awake = it; writes += it }, clock)
        idle.begin("request")
        idle.begin("qr")
        clock.advance(120_000)
        assertTrue(awake)
        idle.end("request")
        idle.noteUserActivity()
        idle.end("qr")
        assertTrue(awake)
        assertTrue(writes.isEmpty())
        assertTrue(clock.tasks.none { !it.cancelled })
    }

    @Test fun expiredGrantDoesNotRestoreItsOldBaselineAfterAnExternalChange() {
        var awake = false
        val clock = IdleScheduler()
        val idle = AndroidIdlePreferenceController({ awake }, { awake = it }, clock)
        idle.begin("request")
        clock.advance(120_000)
        assertFalse(awake)
        awake = true
        idle.end("request")
        assertTrue(awake)
        idle.begin("replacement")
        assertTrue(awake)
        idle.noteUserActivity()
        idle.end("replacement")
        assertTrue(awake)
    }

    @Test fun reacquiredGrantCapturesTheNewPriorValueAfterExpiry() {
        var awake = true
        val clock = IdleScheduler()
        val idle = AndroidIdlePreferenceController({ awake }, { awake = it }, clock)
        idle.begin("request")
        clock.advance(120_000)
        assertTrue(awake)
        awake = false
        idle.noteUserActivity()
        assertTrue(awake)
        idle.end("request")
        assertFalse(awake)
    }

    @Test fun untimedSecretOwnerOutlivesExpiredQrWithoutRefillingItsLease() {
        var awake = false
        val clock = IdleScheduler()
        val idle = AndroidIdlePreferenceController({ awake }, { awake = it }, clock)
        val secret = Any()
        idle.begin("qr")
        clock.advance(119_000)
        idle.beginSecret(secret)
        clock.advance(901_000)
        assertTrue(awake)
        assertTrue(idle.endSecret(secret))
        assertFalse(awake)
        assertTrue(idle.end("qr"))
        assertFalse(awake)
    }

    @Test fun endingSecretOwnerPreservesOnlyTheRemainingTimedOwnerBudget() {
        var awake = false
        val clock = IdleScheduler()
        val idle = AndroidIdlePreferenceController({ awake }, { awake = it }, clock)
        val secret = Any()
        idle.beginSecret(secret)
        clock.advance(10_000)
        idle.begin("request")
        clock.advance(10_000)
        idle.endSecret(secret)
        assertTrue(awake)
        clock.advance(99_999)
        assertTrue(awake)
        clock.advance(1)
        assertFalse(awake)
    }

    @Test fun lateSecretReleaseCannotEndAReplacementOrChangeTheCapturedPriorValue() {
        for (prior in listOf(false, true)) {
            var awake = prior
            val clock = IdleScheduler()
            val idle = AndroidIdlePreferenceController({ awake }, { awake = it }, clock)
            val old = Any(); val current = Any()
            idle.beginSecret(old)
            idle.beginSecret(current)
            assertTrue(idle.endSecret(old))
            clock.advance(901_000)
            assertFalse(idle.endSecret(old))
            assertTrue(awake)
            idle.endSecret(current)
            assertEquals(prior, awake)
        }
    }

    @Test fun nativeAccountRoleCannotElevateBrightnessButResponseStillCan() {
        val effects = FakeEffects()
        val qr = QrPresentationController(effects)
        assertTrue(qr.begin("account", true, "account") { it == "account" })
        assertEquals(listOf(false), effects.brightness)
        assertTrue(qr.begin("account", true, "account") { true })
        assertEquals(1, effects.begins)
        qr.end("account")
        assertTrue(qr.begin("response", true, "account") { it == "response" })
        assertEquals(listOf(false, true), effects.brightness)
        assertFalse(qr.end("account"))
        qr.revokeAll()
        assertEquals(2, effects.ends)
    }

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

    private fun seededRandom() = SecureRandom.getInstance("SHA1PRNG").apply { setSeed(byteArrayOf(1, 2, 3)) }
    private fun assertFails(block: () -> Unit) {
        try { block(); fail("Expected failure") } catch (_: VaultPresentationStorageException) {}
    }
}
