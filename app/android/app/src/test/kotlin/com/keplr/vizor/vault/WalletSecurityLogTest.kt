package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.nio.file.Files
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * Stands in for the Rust commands. Rust owns merge, eviction and expiry (covered by its own
 * tests); this fake only prepends rows so the Kotlin file and session handling can be checked.
 */
internal class FakeSecurityLogRust {
    val commands = mutableListOf<Int>()
    val hidden = mutableListOf<ByteArray>()

    fun call(command: Int, stored: ByteArray, value: ByteArray, session: String, walletId: ByteArray): ByteArray {
        commands += command
        require(session.length == 16)
        return when (command) {
            28 -> seal(walletId, rows(walletId, stored).let { listOf(value) + it }.take(20))
            29 -> plain(rows(walletId, stored))
            30 -> { require(stored.isEmpty() && walletId.size == 8); hidden.add(0, value.copyOf()); ByteArray(0) }
            31 -> { require(stored.isEmpty() && walletId.size == 8); plain(hidden) }
            else -> error("unexpected command $command")
        }
    }

    private fun key(walletId: ByteArray) = SecretKeySpec(walletId + walletId, "AES")
    private fun plain(rows: List<ByteArray>) = byteArrayOf(1, rows.size.toByte()) + rows.fold(ByteArray(0)) { a, b -> a + b }
    private fun seal(walletId: ByteArray, rows: List<ByteArray>): ByteArray {
        val nonce = ByteArray(12).also { java.security.SecureRandom().nextBytes(it) }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key(walletId), GCMParameterSpec(128, nonce))
        return byteArrayOf(1) + nonce + cipher.doFinal(plain(rows).copyOf(182))
    }
    private fun rows(walletId: ByteArray, stored: ByteArray): List<ByteArray> {
        if (stored.isEmpty()) return emptyList()
        require(stored.size == 211 && stored[0] == 1.toByte())
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(walletId), GCMParameterSpec(128, stored.copyOfRange(1, 13)))
        val plain = cipher.doFinal(stored.copyOfRange(13, stored.size))
        return List(plain[1].toInt()) { plain.copyOfRange(2 + it * 6, 8 + it * 6) }
    }
}

class WalletSecurityLogTest {
    @get:Rule val temporary = TemporaryFolder()
    private val a = AndroidSecurityLogTicket(ByteArray(16) { 1 }, "0100000000000000")
    private val b = AndroidSecurityLogTicket(ByteArray(16) { 2 }, "0100000000000000")
    private val extraWord = AndroidSecurityLogTicket(ByteArray(8) { 7 }, "0100000000000000", hidden = true)
    private val day = 20_000L

    private fun store(
        path: java.nio.file.Path,
        rust: FakeSecurityLogRust = FakeSecurityLogRust(),
        today: () -> Long = { day },
        schedule: (() -> Unit) -> Unit = { it() },
    ) = WalletSecurityLog(path, today, schedule, rust::call)

    private fun read(store: WalletSecurityLog, ticket: AndroidSecurityLogTicket): Result<List<SecurityLogEvent>> {
        var result: Result<List<SecurityLogEvent>>? = null
        store.readAsync(ticket) { result = it }
        return checkNotNull(result)
    }

    @Test fun standardLogKeepsOnlySealedBytesInOneOwnerOnlyFile() {
        val dir = temporary.newFolder().toPath()
        val rust = FakeSecurityLogRust()
        val store = store(dir, rust)
        store.record(a, SecurityEventKind.SIGNED) { true }
        store.record(a, SecurityEventKind.FAILED_UNLOCK, count = 7) { true }
        val events = read(store, a).getOrThrow()
        assertEquals(listOf(SecurityLogEvent(SecurityEventKind.FAILED_UNLOCK, 20_000, 7),
            SecurityLogEvent(SecurityEventKind.SIGNED, 20_000, 1)), events)
        assertEquals(setOf("kind", "day", "count"), events.first().channelValue().keys)
        assertEquals(listOf(28, 28, 29), rust.commands)
        val file = Files.list(dir).use { it.findFirst().get() }
        assertEquals(211L, Files.size(file))
        assertEquals(setOf("OWNER_READ", "OWNER_WRITE"), Files.getPosixFilePermissions(file).map { it.name }.toSet())
    }

    @Test fun extraWordEventsGoToRustMemoryAndNeverTouchStorage() {
        val dir = temporary.newFolder().toPath().resolve("security-log")
        val rust = FakeSecurityLogRust()
        val store = store(dir, rust)
        store.record(extraWord, SecurityEventKind.SIGNED) { true }
        store.record(extraWord, SecurityEventKind.NETWORK) { true }
        assertEquals(listOf(SecurityEventKind.NETWORK, SecurityEventKind.SIGNED), read(store, extraWord).getOrThrow().map { it.kind })
        assertEquals(listOf(30, 30, 31), rust.commands)
        assertFalse(Files.exists(dir))
        // A stale extra-word ticket records nothing.
        store.record(extraWord, SecurityEventKind.SIGNED) { false }
        assertEquals(2, rust.hidden.size)
    }

    @Test fun aCountBeyondItsByteIsDropped() {
        val dir = temporary.newFolder().toPath()
        val rust = FakeSecurityLogRust()
        for (count in listOf(-1, 256)) store(dir, rust).record(a, SecurityEventKind.FAILED_UNLOCK, count) { true }
        assertTrue(rust.commands.isEmpty())
        store(dir, rust).record(a, SecurityEventKind.FAILED_UNLOCK, 255) { true }
        assertEquals(listOf(28), rust.commands)
    }

    @Test fun invalidDaysAndZeroCountAreRefusedBeforeScheduling() {
        val dir = temporary.newFolder().toPath()
        val jobs = mutableListOf<() -> Unit>()
        var failures = 0
        val rejectedDays = listOf(4_294_967_296L, Long.MIN_VALUE, VaultLimits.SECURITY_LOG_MAX_DAY + 1L)
        for (day in rejectedDays) {
            store(dir, today = { day }, schedule = { jobs += it })
                .record(a, SecurityEventKind.SIGNED, failed = { failures++ }) { true }
        }
        store(dir, today = { 20_000L }, schedule = { jobs += it })
            .record(a, SecurityEventKind.SIGNED, count = 0, failed = { failures++ }) { true }
        assertTrue(jobs.isEmpty())
        assertEquals(rejectedDays.size + 1, failures)
    }

    @Test fun outOfRangeReadDaysFailBeforeCallingRust() {
        val rust = FakeSecurityLogRust()
        for (day in listOf(4_294_967_296L, Long.MIN_VALUE, VaultLimits.SECURITY_LOG_MAX_DAY + 1L)) {
            val store = store(temporary.newFolder().toPath(), rust, today = { day })
            assertTrue(read(store, a).isFailure)
        }
        assertTrue(rust.commands.isEmpty())
    }

    @Test fun dayZeroAndTheMaximumDayAreRecordedAndRead() {
        for (day in listOf(0L, VaultLimits.SECURITY_LOG_MAX_DAY.toLong())) {
            val dir = temporary.newFolder().toPath()
            val store = store(dir, today = { day })
            store.record(a, SecurityEventKind.SIGNED) { true }
            assertEquals(listOf(SecurityLogEvent(SecurityEventKind.SIGNED, day.toInt(), 1)), read(store, a).getOrThrow())
        }
    }

    @Test fun anEventThatIsNotWrittenReportsItOnce() {
        val dir = temporary.newFolder().toPath()
        var failures = 0
        store(dir).record(a, SecurityEventKind.FAILED_UNLOCK, 3, failed = { failures++ }) { true }
        assertEquals(0, failures)
        store(dir).record(a, SecurityEventKind.FAILED_UNLOCK, 3, failed = { failures++ }) { false }
        assertEquals(1, failures)
        store(dir).record(extraWord, SecurityEventKind.SIGNED, failed = { failures++ }) { false }
        assertEquals(2, failures)
        store(dir, schedule = { throw IllegalStateException("queue full") })
            .record(a, SecurityEventKind.FAILED_UNLOCK, 3, failed = { failures++ }) { true }
        assertEquals(3, failures)
        val blocked = temporary.newFile().toPath()
        store(blocked).record(a, SecurityEventKind.FAILED_UNLOCK, 3, failed = { failures++ }) { true }
        assertEquals(4, failures)
        val retiring = store(dir)
        retiring.retire(a.walletId)
        retiring.record(a, SecurityEventKind.FAILED_UNLOCK, 3, failed = { failures++ }) { true }
        assertEquals(5, failures)
    }

    @Test fun aReplaceThatLandsBeforeItsDirectorySyncFailsCountsAsWritten() {
        val dir = temporary.newFolder().toPath()
        var failures = 0
        val store = WalletSecurityLog(dir, { day }, { it() }, FakeSecurityLogRust()::call) {
            throw java.io.IOException("directory sync")
        }
        store.record(a, SecurityEventKind.FAILED_UNLOCK, 3, failed = { failures++ }) { true }
        // The row is already in the file, so putting the count back would record it twice.
        assertEquals(0, failures)
        assertEquals(listOf(SecurityLogEvent(SecurityEventKind.FAILED_UNLOCK, 20_000, 3)), read(store, a).getOrThrow())
    }

    @Test fun vaultsAreIsolatedAndRetirementFencesQueuedWrites() {
        val jobs = mutableListOf<() -> Unit>()
        val store = store(temporary.newFolder().toPath(), schedule = { jobs += it })
        store.record(a, SecurityEventKind.CREATED) { true }; jobs.removeAt(0)()
        store.record(b, SecurityEventKind.RESTORED) { true }; jobs.removeAt(0)()
        store.record(a, SecurityEventKind.SIGNED) { true }
        store.retire(a.walletId)
        jobs.removeAt(0)()
        store.record(a, SecurityEventKind.SETTINGS) { true }; jobs.removeAt(0)()
        store.readAsync(a) { assertTrue(it.isFailure) }; jobs.removeAt(0)()
        store.readAsync(b) { assertEquals(listOf(SecurityEventKind.RESTORED), it.getOrThrow().map { e -> e.kind }) }; jobs.removeAt(0)()
    }

    @Test fun retirementClearsFinalAndAbandonedTemporaryUntilExactCancellationReleasesIt() {
        val dir = temporary.newFolder().toPath(); val store = store(dir)
        store.record(a, SecurityEventKind.CREATED) { true }
        val file = Files.list(dir).use { it.findFirst().get() }
        val abandoned = dir.resolve(".${file.fileName}.tmp"); Files.copy(file, abandoned)
        store.retire(a.walletId)
        assertFalse(Files.exists(file)); assertFalse(Files.exists(abandoned))
        store.record(a, SecurityEventKind.SETTINGS) { true }
        assertFalse(Files.exists(file))
        store.releaseRetirement(a.walletId)
        store.record(a, SecurityEventKind.SETTINGS) { true }
        assertEquals(listOf(SecurityEventKind.SETTINGS), read(store, a).getOrThrow().map { it.kind })
    }

    @Test fun staleAndFailedWritesNeverReachTheStoreOrBlockTheirSource() {
        val jobs = mutableListOf<() -> Unit>()
        val blocked = temporary.newFile().toPath()
        val store = store(blocked, schedule = { jobs += it })
        store.record(a, SecurityEventKind.SIGNED) { true }
        assertEquals(1, jobs.size)
        jobs.removeAt(0)() // Delayed disk failure is swallowed, not returned to signing.
        val dir = temporary.newFolder().toPath()
        val safe = store(dir)
        for (kind in SecurityEventKind.entries) safe.record(a, kind) { false }
        assertTrue(read(safe, a).getOrThrow().isEmpty())
        assertEquals(0, Files.list(dir).use { it.count() }.toInt())
    }

    @Test fun ciphertextHidesTheDayAndTamperingFailsTheRead() {
        val dir = temporary.newFolder().toPath()
        val store = store(dir)
        store.record(a, SecurityEventKind.SIGNED) { true }
        val file = Files.list(dir).use { it.findFirst().get() }
        val bytes = Files.readAllBytes(file)
        assertEquals(211, bytes.size)
        val dayBytes = ByteBuffer.allocate(4).putInt(20_000).array().asList()
        assertFalse(bytes.asList().windowed(4).any { it == dayBytes })
        bytes[20] = (bytes[20].toInt() xor 1).toByte(); Files.write(file, bytes)
        assertTrue(read(store, a).isFailure)
        assertEquals(1L, Files.list(dir).use { it.count() })
    }

    @Test fun malformedFileIsAnErrorRatherThanAnEmptyOrCrossVaultLog() {
        val dir = temporary.newFolder().toPath()
        val store = store(dir)
        store.record(a, SecurityEventKind.CREATED) { true }
        val file = Files.list(dir).use { it.findFirst().get() }
        Files.write(file, byteArrayOf(1, 1, 1))
        assertTrue(read(store, a).isFailure)
        assertTrue(read(store, b).getOrThrow().isEmpty())
    }

    @Test fun dayIsTheDeviceLocalCalendarDateAcrossTimeZones() {
        // 2024-10-04T23:30 and 2024-10-05T00:30 local time in UTC-8 (PDT on that date) and UTC+9.
        for (zone in listOf("America/Los_Angeles", "Asia/Seoul")) {
            val id = java.time.ZoneId.of(zone)
            fun at(hour: Int, minute: Int, day: Int) = java.time.Clock.fixed(
                java.time.LocalDateTime.of(2024, 10, day, hour, minute).atZone(id).toInstant(), id)
            assertEquals("$zone before midnight", 20_000L, WalletSecurityLog.localEpochDay(at(23, 30, 4)))
            assertEquals("$zone after midnight", 20_001L, WalletSecurityLog.localEpochDay(at(0, 30, 5)))
        }
    }

    @Test fun decodeReadsEachRow() {
        fun row(kind: Int, day: Int, count: Int) = ByteBuffer.allocate(6).put(kind.toByte()).putInt(day).put(count.toByte()).array()
        assertEquals(listOf(SecurityLogEvent(SecurityEventKind.FAILED_UNLOCK, 2_932_896, 255)),
            WalletSecurityLog.decode(byteArrayOf(1, 1) + row(8, 2_932_896, 255)))
        assertTrue(WalletSecurityLog.decode(byteArrayOf(1, 0)).isEmpty())
    }

    @Test fun theEarlierLogDirectoryIsDeletedWithoutBlocking() {
        val base = temporary.newFolder().toPath()
        val earlier = base.resolve("security-log-v1")
        Files.createDirectories(earlier)
        Files.write(earlier.resolve("a".repeat(64)), ByteArray(211))
        Files.write(earlier.resolve(".${"a".repeat(64)}.tmp"), ByteArray(3))
        val jobs = mutableListOf<() -> Unit>()
        val store = store(base.resolve("security-log"), schedule = { jobs += it })
        store.discard(earlier)
        assertTrue(Files.exists(earlier)) // Queued, not done on the caller.
        jobs.removeAt(0)()
        assertFalse(Files.exists(earlier))
        // Absent or not a directory: nothing happens and nothing is thrown.
        store.discard(earlier); jobs.removeAt(0)()
        val file = base.resolve("not-a-directory").also { Files.write(it, byteArrayOf(1)) }
        store.discard(file); jobs.removeAt(0)()
        assertTrue(Files.exists(file))
        store(base, schedule = { throw IllegalStateException("queue full") }).discard(earlier)
    }
}

class SecurityLogSourceTest {
    @Test fun showingMyAddressLeavesNoSecurityLogEntry() {
        // The observer wraps only these methods; every other result passes through unlogged.
        assertFalse("revealReceiveAddress" in SecurityLogSource.methods)
        assertNull(SecurityLogSource.event("revealReceiveAddress", mapOf("version" to 1, "id" to "a".repeat(64)), null))
        assertNull(SecurityLogSource.event("revealReceiveAddress", mapOf("version" to 1, "id" to "a".repeat(64)),
            mapOf("version" to 1, "id" to "a".repeat(64), "status" to "completed")))
    }

    @Test fun showingTheAccountQrWithQuantumStorageLeavesNoSecurityLogEntry() {
        // Like the account QR without keys, it is a disclosure, not a logged protected action.
        for (method in listOf("revealQuantumSafeAccount", "revealAccount")) {
            assertFalse(method in SecurityLogSource.methods)
            assertNull(SecurityLogSource.event(method, mapOf("version" to 1, "id" to "a".repeat(64)), null))
            assertNull(SecurityLogSource.event(method, mapOf("version" to 1, "id" to "a".repeat(64)),
                mapOf("version" to 1, "id" to "a".repeat(64), "status" to "completed")))
        }
    }

    @Test fun onlyAuthoritativeCompletionsGenerateProtectedActionEvents() {
        fun event(method: String, status: String) = SecurityLogSource.event(method, mapOf("mode" to "create"), mapOf("status" to status))
        assertNull(event("launchRecovery", "completed"))
        assertNull(event("launchRecovery", "cancelled"))
        assertEquals(SecurityEventKind.SIGNED, SecurityLogSource.event("finishSharedSpend", null, mapOf("phase" to "response")))
        for (method in listOf("redisplaySharedSpendResponse", "replaySigningRound", "openPassphraseWallet", "closePassphraseWallet"))
            assertNull(SecurityLogSource.event(method, null, mapOf("phase" to "response", "status" to "completed")))
        for (method in listOf("configureVaultBiometrics", "configureVaultSigningSettings")) {
            assertEquals(SecurityEventKind.SETTINGS, event(method, "configured"))
            assertNull(event(method, "cancelled"))
        }
        assertEquals(SecurityEventKind.SETTINGS, event("launchVaultPasscodeChange", "changed"))
        assertNull(event("launchVaultPasscodeChange", "cancelled"))
        assertNull(event("launchPhraseView", "readAuthorized"))
        for (status in listOf("cancelled", "closed", "completed")) assertNull(event("launchPhraseView", status))
        assertEquals(SecurityEventKind.SETTINGS, SecurityLogSource.event("oneTimeAddressVerificationSet", mapOf("enabled" to true), mapOf("enabled" to true), false))
        assertNull(SecurityLogSource.event("oneTimeAddressVerificationSet", mapOf("enabled" to true), mapOf("enabled" to true), true))
        assertFalse("pqTransparentSigningSet" in SecurityLogSource.methods)
        assertNull(SecurityLogSource.event("pqTransparentSigningSet", mapOf("enabled" to true), mapOf("enabled" to true), false))
        assertNull(SecurityLogSource.event("pqTransparentSigningSet", mapOf("enabled" to true), mapOf("enabled" to true), true))
        assertNull(SecurityLogSource.event("pqTransparentSigningSet", mapOf("enabled" to true), mapOf("enabled" to true), null))
    }

    @Test fun nameAndPictureChangesAreNotSecuritySettings() {
        for (method in listOf("vaultPresentationWrite", "vaultAvatarWrite")) {
            assertFalse(method in SecurityLogSource.methods)
            assertNull(SecurityLogSource.event(method, null, mapOf("version" to 2, "session" to "0100000000000000")))
        }
        assertTrue("configureVaultSigningSettings" in SecurityLogSource.methods)
    }

    @Test fun eventsStartedInTheExtraWordVaultCannotAttachToTheStandardLog() {
        for (method in SecurityLogSource.methods) {
            val result = mapOf("phase" to "response", "status" to "configured", "enabled" to true)
            assertNull(SecurityLogSource.event(method, mapOf("enabled" to true), result, false, eligibleAtStart = false))
        }
    }

    @Test fun autoLockRecordsOnlyAChangedExactNativeReadback() {
        assertTrue("autoLockSet" in SecurityLogSource.methods)
        assertFalse("autoLockRead" in SecurityLogSource.methods)
        for (previous in listOf(0, 30, 60)) for (next in listOf(0, 30, 60)) {
            val packet = mapOf("version" to 1, "delaySeconds" to next)
            assertEquals(if (previous == next) null else SecurityEventKind.SETTINGS,
                SecurityLogSource.event("autoLockSet", packet, packet, previousDelaySeconds = previous))
            assertNull(SecurityLogSource.event("autoLockSet", packet, packet,
                eligibleAtStart = false, previousDelaySeconds = previous))
        }
        val packet = mapOf("version" to 1, "delaySeconds" to 60)
        assertNull(SecurityLogSource.event("autoLockSet", packet, packet))
        assertNull(SecurityLogSource.event("autoLockSet", packet, packet, previousDelaySeconds = 45))
        val invalid = listOf(null, emptyMap<String, Any>(), packet + ("extra" to 0),
            packet + ("version" to 2), packet + ("version" to true), packet + ("version" to 1.0),
            packet + ("version" to 1L), packet + ("delaySeconds" to true),
            packet + ("delaySeconds" to 60.0), packet + ("delaySeconds" to 60L),
            packet + ("delaySeconds" to 45), mapOf("code" to "auto_lock_unavailable"))
        for (value in invalid) {
            assertNull(SecurityLogSource.event("autoLockSet", value, packet, previousDelaySeconds = 30))
            assertNull(SecurityLogSource.event("autoLockSet", packet, value, previousDelaySeconds = 30))
        }
        assertNull(SecurityLogSource.event("autoLockSet", packet,
            mapOf("version" to 1, "delaySeconds" to 0), previousDelaySeconds = 30))
        assertEquals("0100000000000000",
            SecurityLogSource.completionSession("autoLockSet", "0100000000000000", packet))
        assertNull(SecurityLogSource.completionSession("autoLockSet", null, packet))
    }

    @Test fun kindTagsMatchTheRustFormat() {
        assertEquals(listOf(1, 2, 3, 4, 5, 6, 7, 8), SecurityEventKind.entries.map { it.tag })
        assertEquals(listOf("CREATED", "RESTORED", "SIGNED", "NETWORK", "IGNORED", "SETTINGS", "PHRASE_VIEWED", "FAILED_UNLOCK"),
            SecurityEventKind.entries.map { it.name })
    }

    @Test fun passcodeChangeAcceptsOnlyItsExactSuccessor() {
        val first = "0100000000000000"; val next = "0200000000000000"
        assertEquals(next, SecurityLogSource.completionSession("launchVaultPasscodeChange", first, null))
        assertEquals(first, SecurityLogSource.completionSession("finishSharedSpend", first, null))
        assertNull(SecurityLogSource.completionSession("launchVaultPasscodeChange", "ffffffffffffffff", null))
        assertNull(SecurityLogSource.completionSession("launchVaultPasscodeChange", null, null))
    }

    @Test fun signalRequestsAcceptOnlyNetworkAndIgnoredWarnings() {
        val read = mapOf("version" to 1, "session" to "0100000000000000")
        assertNotNull(SecurityLogSource.request(read, false))
        for (kind in 0..9) {
            val request = read + mapOf("kind" to kind)
            assertEquals(kind in 4..5, SecurityLogSource.request(request, true) != null)
            for (extra in listOf("timestamp", "day", "walletID")) assertNull(SecurityLogSource.request(request + mapOf(extra to 1), true))
        }
        assertNull(SecurityLogSource.request(read + mapOf("version" to true), false))
    }
}
