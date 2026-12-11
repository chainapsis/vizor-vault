package com.keplr.vizor.vault

import java.nio.file.Files
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class WalletSecurityLogTest {
    @get:Rule val temporary = TemporaryFolder()
    private val a = ByteArray(16) { 1 }
    private val b = ByteArray(16) { 2 }

    private val session = "0100000000000000"
    private fun store(path: java.nio.file.Path, now: () -> Long = { 100L }, schedule: (() -> Unit) -> Unit = { it() }) =
        WalletSecurityLog(path, now, schedule) { _, id, bytes, seal ->
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            val key = SecretKeySpec(id + id, "AES")
            if (seal) {
                val nonce = ByteArray(12).also { java.security.SecureRandom().nextBytes(it) }
                cipher.init(Cipher.ENCRYPT_MODE, key, GCMParameterSpec(128, nonce))
                byteArrayOf(1) + nonce + cipher.doFinal(bytes.copyOf(182))
            } else {
                cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, bytes.copyOfRange(1, 13)))
                val plain = cipher.doFinal(bytes.copyOfRange(13, bytes.size))
                try { plain.copyOf(2 + plain[1].toInt() * 9) } finally { plain.fill(0) }
            }
        }

    @Test fun keepsTwentyNewestInsertionsWithOnlyKindAndNativeTime() {
        var time = 100L
        val dir = temporary.newFolder().toPath()
        val store = store(dir, { time-- }, { it() })
        repeat(25) { store.record(a, SecurityEventKind.SIGNED, session) { true } }
        var events: List<SecurityLogEvent>? = null
        store.readAsync(a, session) { events = it.getOrThrow() }
        val kept = checkNotNull(events)
        assertEquals(20, kept.size)
        assertEquals(76L, kept.first().timestamp)
        assertEquals(95L, kept.last().timestamp)
        assertEquals(setOf("kind", "timestamp"), kept.first().channelValue().keys)
        assertEquals(211L, Files.size(Files.list(dir).use { it.findFirst().get() }))
        assertEquals(setOf("OWNER_READ", "OWNER_WRITE"), Files.getPosixFilePermissions(Files.list(dir).use { it.findFirst().get() }).map { it.name }.toSet())
    }

    @Test fun vaultsAreIsolatedAndRetirementFencesQueuedWrites() {
        val jobs = mutableListOf<() -> Unit>()
        val store = store(temporary.newFolder().toPath(), { 100L }, { jobs += it })
        store.record(a, SecurityEventKind.CREATED, session) { true }; jobs.removeAt(0)()
        store.record(b, SecurityEventKind.RESTORED, session) { true }; jobs.removeAt(0)()
        store.record(a, SecurityEventKind.SIGNED, session) { true }
        store.retire(a)
        jobs.removeAt(0)()
        store.record(a, SecurityEventKind.SETTINGS, session) { true }; jobs.removeAt(0)()
        store.readAsync(a, session) { assertTrue(it.isFailure) }; jobs.removeAt(0)()
        store.readAsync(b, session) { assertEquals(listOf(SecurityEventKind.RESTORED), it.getOrThrow().map { e -> e.kind }) }; jobs.removeAt(0)()
    }

    @Test fun retirementClearsFinalAndAbandonedTemporaryUntilExactCancellationReleasesIt() {
        val dir = temporary.newFolder().toPath(); val store = store(dir)
        store.record(a, SecurityEventKind.CREATED, session) { true }
        val file = Files.list(dir).use { it.findFirst().get() }
        val abandoned = dir.resolve(".${file.fileName}.tmp"); Files.copy(file, abandoned)
        store.retire(a)
        assertFalse(Files.exists(file)); assertFalse(Files.exists(abandoned))
        store.record(a, SecurityEventKind.SETTINGS, session) { true }
        assertFalse(Files.exists(file))
        store.releaseRetirement(a)
        store.record(a, SecurityEventKind.SETTINGS, session) { true }
        store.readAsync(a, session) { assertEquals(listOf(SecurityEventKind.SETTINGS), it.getOrThrow().map { e -> e.kind }) }
    }

    @Test fun hiddenStaleAndFailedWritesNeverReachTheStoreOrBlockTheirSource() {
        val jobs = mutableListOf<() -> Unit>()
        val blocked = temporary.newFile().toPath()
        val store = store(blocked, { 100L }, { jobs += it })
        store.record(a, SecurityEventKind.SIGNED, session) { true }
        assertEquals(1, jobs.size)
        jobs.removeAt(0)() // Delayed disk failure is swallowed, not returned to signing.
        val dir = temporary.newFolder().toPath()
        val safe = store(dir, { 100L }, { it() })
        for (kind in SecurityEventKind.entries) safe.record(a, kind, session) { false }
        safe.readAsync(a, session) { assertTrue(it.getOrThrow().isEmpty()) }
        assertEquals(0, Files.list(dir).use { it.count() }.toInt())
    }

    @Test fun ciphertextHidesKindTimeAndRejectsTamperingOrAnotherVault() {
        val dir = temporary.newFolder().toPath()
        val store = store(dir, { 0x01020304050607L })
        store.record(a, SecurityEventKind.SIGNED, session) { true }
        val file = Files.list(dir).use { it.findFirst().get() }
        val bytes = Files.readAllBytes(file)
        assertEquals(211, bytes.size)
        assertFalse(bytes.asList().windowed(8).any { it == listOf<Byte>(0, 1, 2, 3, 4, 5, 6, 7) })
        bytes[20] = (bytes[20].toInt() xor 1).toByte(); Files.write(file, bytes)
        store.readAsync(a, session) { assertTrue(it.isFailure) }
        assertEquals(1L, Files.list(dir).use { it.count() })
    }

    @Test fun hiddenSigningAndSettingsCannotWriteTheBaseFile() {
        val dir = temporary.newFolder().toPath(); val store = store(dir)
        store.record(a, SecurityEventKind.CREATED, session) { true }
        val file = Files.list(dir).use { it.findFirst().get() }; val before = Files.readAllBytes(file)
        for (method in listOf("finishSharedSpend", "vaultPresentationWrite", "configureVaultBiometrics")) {
            val result = mapOf("phase" to "response", "status" to "configured", "version" to 2,
                "session" to session, "outcome" to "committed", "enabled" to true, "retryRequired" to false)
            val kind = SecurityLogSource.event(method, mapOf("enabled" to true), result, eligibleAtStart = false)
            assertNull(kind) // Hidden action cannot attach even if base becomes current before its callback.
            if (kind != null) store.record(a, kind, session) { true }
        }
        for (method in listOf("openPassphraseWallet", "closePassphraseWallet"))
            assertNull(SecurityLogSource.event(method, null, mapOf("status" to "completed")))
        assertArrayEquals(before, Files.readAllBytes(file))
    }

    @Test fun malformedDataIsAnErrorRatherThanAnEmptyOrCrossVaultLog() {
        val dir = temporary.newFolder().toPath()
        val store = store(dir, { 100L }, { it() })
        store.record(a, SecurityEventKind.CREATED, session) { true }
        val file = Files.list(dir).use { it.findFirst().get() }
        Files.write(file, byteArrayOf(1, 1, 127))
        store.readAsync(a, session) { assertTrue(it.isFailure) }
        store.readAsync(b, session) { assertTrue(it.getOrThrow().isEmpty()) }
    }
}

class SecurityLogSourceTest {
    @Test fun showingTheQuantumSafeAddressLeavesNoSecurityLogEntry() {
        // The observer wraps only these methods; every other result passes through unlogged.
        assertFalse("revealQuantumSafeAddress" in SecurityLogSource.methods)
        assertNull(SecurityLogSource.event("revealQuantumSafeAddress", mapOf("version" to 1, "id" to "a".repeat(64)), null))
        assertNull(SecurityLogSource.event("revealQuantumSafeAddress", mapOf("version" to 1, "id" to "a".repeat(64)),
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
        assertNull(SecurityLogSource.event("launchRecovery", mapOf("mode" to "restore"), mapOf("status" to "completed")))
        assertEquals(SecurityEventKind.SIGNED, SecurityLogSource.event("finishSharedSpend", null, mapOf("phase" to "response")))
        // Dart's arguments and the reply cannot choose; only the native review's purpose can.
        assertEquals(SecurityEventKind.SIGNED, SecurityLogSource.event("finishSharedSpend", mapOf("publicKeys" to true, "purpose" to "pq_keys"),
            mapOf("phase" to "response", "publicKeys" to true, "purpose" to "pq_keys")))
        assertEquals(SecurityEventKind.SHARED_KEYS, SecurityLogSource.event("finishSharedSpend", null, mapOf("phase" to "response"), publicKeys = true))
        assertEquals(10, SecurityEventKind.SHARED_KEYS.tag)
        assertNull(SecurityLogSource.event("finishSharedSpend", null, mapOf("phase" to "error"), publicKeys = true))
        assertNull(SecurityLogSource.event("finishSharedSpend", null, mapOf("phase" to "response"), eligibleAtStart = false, publicKeys = true))
        for (method in listOf("redisplaySharedSpendResponse", "replaySigningRound", "openPassphraseWallet", "closePassphraseWallet"))
            assertNull(SecurityLogSource.event(method, null, mapOf("phase" to "response", "status" to "completed")))
        for (method in listOf("vaultPresentationWrite", "vaultAvatarWrite")) {
            assertEquals(SecurityEventKind.SETTINGS, SecurityLogSource.event(method, null, mapOf("version" to 2, "session" to "0100000000000000")))
            assertNull(SecurityLogSource.event(method, null, mapOf("code" to "vault_storage")))
            assertNull(SecurityLogSource.event(method, null, mapOf("version" to 2, "session" to "0200000000000000"), metadataChanged = false))
        }
        assertEquals(SecurityEventKind.SETTINGS, event("configureVaultBiometrics", "configured"))
        assertNull(event("configureVaultBiometrics", "cancelled"))
        assertEquals(SecurityEventKind.SETTINGS, event("launchVaultPasscodeChange", "changed"))
        assertNull(event("launchVaultPasscodeChange", "cancelled"))
        assertEquals(SecurityEventKind.SETTINGS, SecurityLogSource.event("oneTimeAddressVerificationSet", mapOf("enabled" to true), mapOf("enabled" to true), false))
        assertNull(SecurityLogSource.event("oneTimeAddressVerificationSet", mapOf("enabled" to true), mapOf("enabled" to true), true))
        assertEquals(SecurityEventKind.SETTINGS, SecurityLogSource.event("pqTransparentSigningSet", mapOf("enabled" to true), mapOf("enabled" to true), false))
        assertNull(SecurityLogSource.event("pqTransparentSigningSet", mapOf("enabled" to true), mapOf("enabled" to true), true))
        assertNull(SecurityLogSource.event("pqTransparentSigningSet", mapOf("enabled" to true), mapOf("enabled" to true), null))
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
        assertEquals(9, SecurityEventKind.SETTINGS.tag)
    }
    @Test fun mutationCompletionAcceptsOnlyItsExactSuccessorAndIgnoresNoOpMetadata() {
        val first = "0100000000000000"; val next = "0200000000000000"
        for (method in listOf("vaultPresentationWrite", "vaultAvatarWrite", "launchVaultPasscodeChange")) {
            assertEquals(next, SecurityLogSource.completionSession(method, first, mapOf("session" to next)))
            if (method != "launchVaultPasscodeChange")
                assertNull(SecurityLogSource.completionSession(method, first, mapOf("session" to "0300000000000000")))
        }
        assertNull(SecurityLogSource.completionSession("vaultAvatarWrite", null, mapOf("session" to next)))
        assertEquals(first, SecurityLogSource.completionSession("finishSharedSpend", first, null))
        assertNull(SecurityLogSource.completionSession("launchVaultPasscodeChange", "ffffffffffffffff", null))
    }
    @Test fun signalRequestsNeverAcceptCriticalKindsOrExtraData() {
        val read = mapOf("version" to 1, "session" to "0100000000000000")
        assertNotNull(SecurityLogSource.request(read, false))
        for (kind in 1..9) {
            val request = read + mapOf("kind" to kind)
            assertEquals(kind in 4..8, SecurityLogSource.request(request, true) != null)
            for (extra in listOf("timestamp", "text", "walletID")) assertNull(SecurityLogSource.request(request + mapOf(extra to 1), true))
        }
        assertNull(SecurityLogSource.request(read + mapOf("version" to true), false))
    }
}
