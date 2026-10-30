package com.chainapsis.seal

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.nio.file.Files
import java.security.MessageDigest
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class VaultAvatarChannelTest {
    @Test fun unlistedIdReadsAsNullAndStorageFailuresRemainErrorsUntilExplicitSave() {
        val f = Fixture()
        f.store.writeName(f.identity!!, "Public account")
        val name = Files.readAllBytes(f.directory.resolve("account-name.v1"))
        val path = f.directory.resolve("account-avatar")
        val body = "VZAVATR1".encodeToByteArray() + f.identity.generation + "next".encodeToByteArray()
        val bytes = body + MessageDigest.getInstance("SHA-256").digest(body)
        Files.write(path, bytes)
        val unknown = f.call(); f.drain()
        assertEquals(mapOf("version" to 1, "network" to 0, "avatar" to null), unknown.value)
        assertArrayEquals(bytes, Files.readAllBytes(path))
        Files.delete(path); Files.createDirectory(path)
        val failedRead = f.call(); f.drain()
        assertEquals("vault_storage", failedRead.error); assertNull(failedRead.value)
        val failedWrite = f.write("15"); f.drain()
        assertEquals("vault_storage", failedWrite.error); assertNull(failedWrite.value)
        Files.delete(path)
        val saved = f.write("15"); f.drain()
        assertEquals(mapOf("version" to 1, "network" to 0, "avatar" to "15"), saved.value)
        assertArrayEquals(name, Files.readAllBytes(f.directory.resolve("account-name.v1")))
    }
    @get:Rule val temporary = TemporaryFolder()
    private class Reply : MethodChannel.Result {
        var value: Any? = null
        var error: String? = null
        var count = 0
        var checkAck: (() -> Unit)? = null
        override fun success(result: Any?) { checkAck?.invoke(); value = result; count++ }
        override fun error(code: String, message: String?, details: Any?) { assertNull(details); error = code; count++ }
        override fun notImplemented() = fail("Unexpected method")
    }
    private inner class Fixture(val bind: Boolean = true) {
        val directory = temporary.newFolder().toPath().resolve("presentation")
        val store = AndroidVaultPresentationStore(directory)
        val identity = if (bind) store.bindFresh() else null
        val admission = AndroidRustAdmission()
        val gate = AndroidVaultStorageGate()
        var network = VaultNetwork.MAINNET
        var networkEpoch = 1L
        var foregroundEpoch = 1L
        var foreground = true
        var kind = AndroidPassphraseContextKind.BASE
        var locked = true
        var captures = 0
        var stores = 0
        var inspections = 0
        val workers = ArrayDeque<() -> Unit>()
        val replies = ArrayDeque<() -> Unit>()
        val channel = AndroidVaultAvatarChannel(
            capture = {
                captures++
                val observation = gate.observationTicket()
                if (!foreground || observation == null) null
                else VaultAvatarContext(network, networkEpoch, kind, admission.ticket(), observation, foregroundEpoch)
            },
            admission = admission, storageGate = gate,
            inventoryLocked = { inspections++; locked }, store = { stores++; store },
            worker = { workers.add(it) }, main = { replies.add(it) },
        )
        fun call(method: String = "vaultAvatarRead", args: Any? = mapOf("version" to 1)): Reply = Reply().also {
            assertTrue(channel.handle(MethodCall(method, args), it))
        }
        fun write(id: String = "03") = call("vaultAvatarWrite", mapOf("version" to 1, "avatar" to id))
        fun work() { workers.removeFirst().invoke() }
        fun deliver() { replies.removeFirst().invoke() }
        fun drain() { work(); deliver() }
        fun selected() = store.readAvatar(store.openExisting()!!)
        fun homeRead(args: Any? = mapOf("version" to 1)) = call("vaultHomeImageRead", args)
        fun homeWrite(id: String = "ronin") = call("vaultHomeImageWrite", mapOf("version" to 1, "homeImage" to id))
        fun selectedHome() = store.readHomeImage(store.openExisting()!!)

    }

    @Test fun channelUsesExactKeysAndRuntimeTypesWithoutTouchingStorageForBadCalls() {
        val f = Fixture()
        val badReads = listOf(null, emptyMap<String, Any>(), mapOf("version" to true), mapOf("version" to 1L),
            mapOf("version" to 1.0), mapOf("version" to 2), mapOf("version" to 1, "network" to 0))
        badReads.forEach { assertEquals("invalid_argument", f.call(args = it).error) }
        val badWrites = listOf<Any?>(null, mapOf("version" to 1), mapOf("version" to true, "avatar" to "01"),
            mapOf("version" to 1L, "avatar" to "01"), mapOf("version" to 1, "avatar" to null),
            mapOf("version" to 1, "avatar" to ""), mapOf("version" to 1, "avatar" to "00"),
            mapOf("version" to 1, "avatar" to "../01"), mapOf("version" to 1, "avatar" to "pine"),
            mapOf("version" to 1, "avatar" to "01", "network" to 0))
        badWrites.forEach { assertEquals("invalid_argument", f.call("vaultAvatarWrite", it).error) }
        assertFalse(f.channel.handle(MethodCall("vaultPresentationRead", mapOf("version" to 1)), Reply()))
        assertEquals(0, f.captures); assertEquals(0, f.stores); assertTrue(f.workers.isEmpty())
    }

    @Test fun absentAndAllChoicesHaveExactRepliesAndOneSharedBaseAcrossNetworks() {
        val f = Fixture()
        val absent = f.call(); f.drain()
        assertEquals(mapOf("version" to 1, "network" to 0, "avatar" to null), absent.value)
        assertEquals((1..15).map { it.toString().padStart(2, '0') }, VaultAvatarId.entries.map { it.wire })
        for (id in VaultAvatarId.entries.map { it.wire }) {
            val saved = f.write(id)
            assertEquals(0, saved.count)
            saved.checkAck = { assertEquals(id, f.selected()) }
            f.drain()
            assertEquals(mapOf("version" to 1, "network" to 0, "avatar" to id), saved.value)
            assertEquals(1, saved.count)
            f.network = VaultNetwork.TESTNET; f.networkEpoch++
            val testnet = f.call(); f.drain()
            assertEquals(mapOf("version" to 1, "network" to 1, "avatar" to id), testnet.value)
            f.network = VaultNetwork.MAINNET; f.networkEpoch++
        }
        assertEquals(setOf("identity.v1", "account-avatar"), Files.list(f.directory).use { it.map { p -> p.fileName.toString() }.toList().toSet() })
    }

    @Test fun hiddenReadAndWriteNeverOpenBaseStorageOrInspectInventory() {
        val f = Fixture(); f.store.writeAvatar(f.identity!!, "01")
        Files.write(f.directory.resolve("account-avatar"), ByteArray(1024 * 1024))
        f.kind = AndroidPassphraseContextKind.PASSPHRASE
        val read = f.call()
        assertEquals(mapOf("version" to 1, "network" to 0, "avatar" to null), read.value)
        assertEquals("vault_unavailable", f.write().error)
        assertEquals(0, f.stores); assertEquals(0, f.inspections); assertTrue(f.workers.isEmpty())
    }

    @Test fun unavailableOrInactiveContextCannotAccessBase() {
        val f = Fixture(); f.kind = AndroidPassphraseContextKind.UNAVAILABLE
        assertEquals("vault_unavailable", f.call().error)
        assertEquals("vault_unavailable", f.write().error)
        f.foreground = false; f.kind = AndroidPassphraseContextKind.BASE
        assertEquals("vault_unavailable", f.call().error)
        assertEquals("vault_unavailable", f.write().error)
        assertEquals(0, f.stores); assertTrue(f.workers.isEmpty())
    }

    @Test fun contextSwitchBeforeOrAfterInventoryCannotPublishOrMutateBase() {
        for (afterWork in listOf(false, true)) for (writing in listOf(false, true)) {
            val f = Fixture(); f.store.writeAvatar(f.identity!!, "01")
            val result = if (writing) f.write() else f.call()
            if (afterWork) f.work()
            f.kind = AndroidPassphraseContextKind.PASSPHRASE
            if (!afterWork) f.work()
            f.deliver()
            assertEquals("vault_unavailable", result.error); assertNull(result.value)
            assertEquals("01", f.selected()); assertEquals(1, result.count)
        }
    }

    @Test fun allNativeFreshnessFactsRejectLateMutationEvenAfterRoundTrips() {
        val changes: List<(Fixture) -> Unit> = listOf(
            { it.foreground = false },
            { it.foregroundEpoch++ },
            { it.network = VaultNetwork.TESTNET },
            { it.networkEpoch += 2 },
            { it.kind = AndroidPassphraseContextKind.UNAVAILABLE },
            { it.admission.transition {} },
            { it.gate.reserveOwner().close() },
            { it.gate.reserveRemoval().close() },
        )
        for (change in changes) {
            val f = Fixture(); f.store.writeAvatar(f.identity!!, "06")
            val result = f.write(); f.work(); change(f); f.deliver()
            assertEquals("vault_unavailable", result.error)
            assertEquals("06", f.selected()); assertNull(result.value); assertEquals(1, result.count)
        }
    }

    @Test fun newGenerationDuringInventoryOrQueuedReplyCannotReceiveOldWrite() {
        for (afterWork in listOf(false, true)) {
            val f = Fixture(); val result = f.write()
            if (afterWork) f.work()
            f.store.bindFresh()
            if (!afterWork) f.work()
            f.deliver()
            assertEquals("vault_unavailable", result.error)
            assertNull(f.selected()); assertEquals(1, result.count)
        }
    }

    @Test fun absentGenerationBootstrapRequiresUnchangedInventoryAndIdentity() {
        val f = Fixture(bind = false)
        val result = f.write(); assertNull(f.store.openExisting()); f.drain()
        assertEquals("03", f.selected()); assertNull(result.error)
        val replaced = Fixture(bind = false)
        val stale = replaced.write(); replaced.work(); replaced.store.bindFresh(); replaced.deliver()
        assertEquals("vault_unavailable", stale.error); assertNull(replaced.selected())
    }

    @Test fun unlockedInventoryAndPresentationFaultNeverAuthorizeAWrite() {
        val f = Fixture(); f.locked = false
        val result = f.write(); f.drain()
        assertEquals("vault_unavailable", result.error); assertNull(f.selected())
        val corrupt = Fixture()
        val bad = corrupt.write(); corrupt.work()
        Files.write(corrupt.directory.resolve("identity.v1"), byteArrayOf(1))
        corrupt.deliver()
        assertEquals("vault_storage", bad.error); assertNull(bad.value)
        assertFalse(corrupt.gate.hasCleanupFault)
    }

    @Test fun storageFaultOrOwnerCannotGainAnObservationAndDoesNotBlockTheirOwner() {
        val f = Fixture(); val result = f.write(); f.work()
        val owner = f.gate.reserveOwner(); f.deliver()
        assertEquals("vault_unavailable", result.error); assertTrue(owner.isCurrent)
        owner.close()
        assertNull(f.selected())
        val faulted = Fixture(); val failed = faulted.write(); faulted.work()
        val blocked = faulted.gate.reserveOwner(); blocked.block(); blocked.close(); faulted.deliver()
        assertEquals("vault_unavailable", failed.error); assertTrue(faulted.gate.hasCleanupFault)
    }

    @Test fun homeImageRequiresExactRequestTypesAndCatalogIdsBeforeStorage() {
        val f = Fixture()
        for (args in listOf(null, emptyMap<String, Any>(), mapOf("version" to true), mapOf("version" to 1L),
            mapOf("version" to 1.0), mapOf("version" to 2), mapOf("version" to 1, "network" to 0))) {
            assertEquals("invalid_argument", f.homeRead(args).error)
        }
        for (args in listOf(null, mapOf("version" to 1), mapOf("version" to 1L, "homeImage" to "letter"),
            mapOf("version" to true, "homeImage" to "letter"), mapOf("version" to 1, "homeImage" to 1),
            mapOf("version" to 1, "homeImage" to "Letter"), mapOf("version" to 1, "homeImage" to "next"),
            mapOf("version" to 1, "avatar" to "letter"), mapOf("version" to 1, "homeImage" to "letter", "network" to 0))) {
            assertEquals("invalid_argument", f.call("vaultHomeImageWrite", args).error)
        }
        assertEquals(0, f.captures); assertEquals(0, f.stores); assertTrue(f.workers.isEmpty())
    }

    @Test fun homeImageReplyUsesExactKeysDurableAckAndSharedBaseAcrossNetworks() {
        val f = Fixture()
        val absent = f.homeRead(); f.drain()
        assertEquals(mapOf("version" to 1, "network" to 0, "homeImage" to "letter"), absent.value)
        for (id in VaultHomeImageId.entries.map { it.wire }) {
            val saved = f.homeWrite(id)
            assertEquals(0, saved.count)
            saved.checkAck = {
                val reopened = AndroidVaultPresentationStore(f.directory)
                assertEquals(id, reopened.readHomeImage(reopened.openExisting()!!))
            }
            f.drain()
            assertEquals(mapOf("version" to 1, "network" to 0, "homeImage" to id), saved.value)
            assertEquals(1, saved.count)
            f.network = VaultNetwork.TESTNET; f.networkEpoch++
            val read = f.homeRead(); f.drain()
            assertEquals(mapOf("version" to 1, "network" to 1, "homeImage" to id), read.value)
            f.network = VaultNetwork.MAINNET; f.networkEpoch++
        }
        assertEquals(setOf("identity.v1", "home-image"), Files.list(f.directory).use { it.map { p -> p.fileName.toString() }.toList().toSet() })
    }

    @Test fun hiddenHomeImageDefaultsWithoutReadingBaseAndCannotWrite() {
        val f = Fixture(); f.store.writeHomeImage(f.identity!!, "dragon")
        Files.write(f.directory.resolve("home-image"), ByteArray(1024 * 1024))
        f.kind = AndroidPassphraseContextKind.PASSPHRASE
        assertEquals(mapOf("version" to 1, "network" to 0, "homeImage" to "letter"), f.homeRead().value)
        assertEquals("vault_unavailable", f.homeWrite().error)
        assertEquals(0, f.stores); assertEquals(0, f.inspections); assertTrue(f.workers.isEmpty())
        f.kind = AndroidPassphraseContextKind.UNAVAILABLE
        assertEquals("vault_unavailable", f.homeRead().error)
        f.kind = AndroidPassphraseContextKind.BASE; f.foreground = false
        assertEquals("vault_unavailable", f.homeWrite().error)
        assertEquals(0, f.stores)
    }

    @Test fun homeImageLateReadAndWriteHonorEveryNativeFreshnessFence() {
        val changes: List<(Fixture) -> Unit> = listOf(
            { it.foreground = false }, { it.foregroundEpoch++ },
            { it.network = VaultNetwork.TESTNET }, { it.networkEpoch += 2 },
            { it.kind = AndroidPassphraseContextKind.PASSPHRASE },
            { it.kind = AndroidPassphraseContextKind.UNAVAILABLE },
            { it.admission.transition {} }, { it.gate.reserveOwner().close() },
            { it.gate.reserveRemoval().close() }, { it.store.bindFresh() },
        )
        for (afterWork in listOf(false, true)) for (writing in listOf(false, true)) for (change in changes) {
            val f = Fixture(); f.store.writeHomeImage(f.identity!!, "seer")
            val result = if (writing) f.homeWrite() else f.homeRead()
            if (afterWork) f.work()
            change(f)
            if (!afterWork) f.work()
            f.deliver()
            assertEquals("vault_unavailable", result.error); assertNull(result.value); assertEquals(1, result.count)
            assertNotEquals("ronin", f.selectedHome())
        }
    }

    @Test fun homeImageBootstrapRequiresUnchangedIdentityAndLockedInventory() {
        val f = Fixture(bind = false)
        val read = f.homeRead(); assertNull(f.store.openExisting()); f.drain()
        assertEquals(mapOf("version" to 1, "network" to 0, "homeImage" to "letter"), read.value)
        val replaced = Fixture(bind = false)
        val stale = replaced.homeWrite(); replaced.work(); replaced.store.bindFresh(); replaced.deliver()
        assertEquals("vault_unavailable", stale.error); assertEquals("letter", replaced.selectedHome())
        val unlocked = Fixture(); unlocked.locked = false
        val refused = unlocked.homeWrite(); unlocked.drain()
        assertEquals("vault_unavailable", refused.error); assertEquals("letter", unlocked.selectedHome())
    }

    @Test fun homeImageStorageErrorsNeverAcknowledgeOrTouchAvatar() {
        val f = Fixture(); f.store.writeAvatar(f.identity!!, "03")
        val file = f.directory.resolve("home-image"); Files.createDirectory(file)
        val read = f.homeRead(); f.drain()
        assertEquals("vault_storage", read.error); assertNull(read.value); assertEquals(1, read.count)
        val write = f.homeWrite(); f.drain()
        assertEquals("vault_storage", write.error); assertNull(write.value); assertEquals(1, write.count)
        assertEquals("03", f.selected()); assertFalse(f.gate.hasCleanupFault)
        Files.delete(file)
        val success = f.homeWrite(); f.drain()
        assertEquals("ronin", f.selectedHome()); assertNull(success.error); assertEquals("03", f.selected())
    }
}
