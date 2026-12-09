package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.StandardOpenOption.READ
import java.nio.file.attribute.PosixFilePermissions

class MultiWalletTest {
    private fun files(path: Path, stage: (WalletWriteStage) -> Unit = {}) =
        AndroidWalletFiles(path, stage,
            ::inspectJvmVaultTemporary, ::requireCurrentJvmVaultTemporary,
            { file, directory ->
                Files.setPosixFilePermissions(
                    file,
                    PosixFilePermissions.fromString(if (directory) "rwx------" else "rw-------")
                )
                Unit
            },
            { FileChannel.open(it, READ).use { channel -> channel.force(true) } },
            ::identifyJvmWalletFile)

    private fun expect(code: VaultFailureCode, action: () -> Unit) {
        try {
            action()
            fail("expected bounded failure")
        } catch (error: VaultFailure) {
            assertEquals(code, error.code)
        }
    }

    private fun document(id: ByteArray) = ByteArray(1652).also { id.copyInto(it, 12) }

    @Test
    fun classifiesAllFiveOrphanStatesWithoutTreatingDocumentLossAsEmpty() {
        val root = Files.createTempDirectory("wallet-orphans")
        val absent = files(root.resolve("absent"))
        assertEquals(
            WalletOrphanState.ABSENT,
            absent.classify(false)
        )
        val pending =
            files(root.resolve("pending"))
        pending.prepareRoot(ByteArray(16) { 1 })
        assertEquals(
            WalletOrphanState.PREPARE_ONLY,
            pending.classify(false)
        )
        assertEquals(WalletOrphanState.ROOT_ONLY, pending.classify(true))
        pending.finishRoot(ByteArray(16) { 1 })
        pending.createDocument(
            document(ByteArray(16) { 1 }),
            ByteArray(16) { 1 })
        assertEquals(
            WalletOrphanState.BOTH,
            pending.classify(true)
        )
        assertEquals(WalletOrphanState.DOCUMENT_ONLY, pending.classify(false))
        expect(VaultFailureCode.STORAGE) { pending.clearPrepareOnly(false) }
    }

    @Test
    fun onlyAWriteThatReachedTheTargetReplacementLatchesUntilAuthenticatedReread() {
        for (fault in WalletWriteStage.entries) {
            val path = Files.createTempDirectory("wallet-fault")
            val writer =
                files(path) { if (it == fault) throw java.io.IOException("injected write stage") }
            try {
                writer.prepareRoot(ByteArray(16) { 1 })
                fail("expected injected interruption")
            } catch (_: java.io.IOException) {
            }
            val next = files(path)
            if (fault in setOf(WalletWriteStage.WRITTEN, WalletWriteStage.FILE_SYNCED)) {
                next.prepareRoot(ByteArray(16) { 2 })
            } else {
                expect(VaultFailureCode.STORAGE) { next.prepareRoot(ByteArray(16) { 2 }) }
                expect(VaultFailureCode.STORAGE) {
                    next.reconcileAuthenticated(next.snapshot()) { _, _ -> false }
                }
                next.reconcileAuthenticated(next.snapshot()) { document, counter ->
                    document == null && counter == null
                }
                next.prepareRoot(ByteArray(16) { 2 })
            }
            assertEquals(WalletOrphanState.PREPARE_ONLY, next.classify(false))
        }
    }

    @Test
    fun staleDocumentOrCounterCannotOverwriteAnotherMutation() {
        val writer = files(Files.createTempDirectory("wallet-cas"))

        val id = ByteArray(16) { 2 }
        writer.prepareRoot(id)
        writer.finishRoot(id)

        val original = document(id)
        writer.createDocument(original, id)
        val initial = writer.snapshot()

        val reserved = ByteArray(128) { 3 }
        val checkpoint = writer.checkpoint(initial, reserved) { true }
        expect(VaultFailureCode.STORAGE) {
            writer.checkpoint(
                initial,
                ByteArray(128) { 4 }) { true }
        }
        val changed = original.copyOf().also { it[30] = 1 }
        val committed = writer.commit(checkpoint, changed, ByteArray(128) { 4 }) { true }
        assertArrayEquals(changed, committed.document)
        assertArrayEquals(
            ByteArray(128) { 4 },
            committed.counter
        )
        expect(VaultFailureCode.STORAGE) { writer.commit(checkpoint, original, reserved) { true } }
    }

    @Test
    fun cancellationDuringFinalReadbackIsUncertainNotCancelled() {
        val path = Files.createTempDirectory("wallet-late-cancel")
        var active = true

        var stopAtReadback = false
        var readbacks = 0
        val writer = files(path) { stage ->
            if (stopAtReadback && stage == WalletWriteStage.READ_BACK && ++readbacks == 2) {
                active = false
            }
        }
        val id = ByteArray(16) { 4 }
        writer.prepareRoot(id)
        writer.finishRoot(id)

        val original = document(id)
        writer.createDocument(original, id)
        val checkpoint = writer.checkpoint(writer.snapshot(), ByteArray(128) { 1 }) { true }
        stopAtReadback = true
        val changed = original.copyOf().also { it[50] = 1 }
        expect(VaultFailureCode.STORAGE) {
            writer.commit(
                checkpoint,
                changed,
                ByteArray(128) { 2 }) { active }
        }
        expect(VaultFailureCode.STORAGE) {
            files(path).checkpoint(
                files(path).snapshot(),
                ByteArray(128)
            ) { true }
        }
    }

    @Test fun counterReadRetriesOnceBeforeTreatingAnExistingRecordAsMissing() {
        val path = Files.createTempDirectory("wallet-counter-retry")
        val normal = files(path)
        val id = ByteArray(16) { 5 }
        normal.prepareRoot(id)
        normal.finishRoot(id)
        normal.createDocument(document(id), id)
        val expected = ByteArray(128) { 9 }
        normal.checkpoint(normal.snapshot(), expected) { true }

        var failures = 1
        val retrying = AndroidWalletFiles(
            path,
            inspect = { file, size ->
                if (file.fileName.toString() == "attempts.bin" && failures-- > 0) {
                    throw java.io.IOException("injected first read")
                }
                inspectJvmVaultTemporary(file, size)
            },
            requireCurrent = ::requireCurrentJvmVaultTemporary,
            protect = { file, directory ->
                Files.setPosixFilePermissions(
                    file,
                    PosixFilePermissions.fromString(if (directory) "rwx------" else "rw-------"),
                )
            },
            sync = { FileChannel.open(it, READ).use { channel -> channel.force(true) } },
            identify = ::identifyJvmWalletFile,
        )
        assertArrayEquals(expected, retrying.snapshot().counter)
    }

    @Test fun preparedCancellationWaitDoesNotOwnTheGlobalWriterLock() {
        val path = Files.createTempDirectory("wallet-cancel-lock")
        val writer = files(path)
        val id = ByteArray(16) { 6 }
        writer.prepareRoot(id)
        writer.finishRoot(id)
        val original = document(id)
        writer.createDocument(original, id)

        val proof = writer.preparedMutationCancellationProof(original)!!
        val waiting = java.util.concurrent.CountDownLatch(1)
        val release = java.util.concurrent.CountDownLatch(1)
        val executor = java.util.concurrent.Executors.newFixedThreadPool(2)
        try {
            val cancellation = executor.submit<Boolean> {
                waiting.countDown()
                release.await()
                writer.confirmPreparedMutationCancelled(proof)
            }
            assertTrue(waiting.await(1, java.util.concurrent.TimeUnit.SECONDS))
            val snapshot = executor.submit<AndroidWalletFiles.Snapshot> { writer.snapshot() }
                .get(1, java.util.concurrent.TimeUnit.SECONDS)
            assertArrayEquals(original, snapshot.document)
            release.countDown()
            assertTrue(cancellation.get(1, java.util.concurrent.TimeUnit.SECONDS))
        } finally {
            release.countDown()
            executor.shutdownNow()
            proof.fill(0)
        }
    }

    @Test
    fun rootEnvelopeCannotBeConfusedWithSeedEnvelope() {
        val envelope =
            WalletRootEnvelope(AndroidVaultProfile.TEE, ByteArray(12) { 1 }, ByteArray(80) { 2 })
        val bytes = envelope.encode()

        val parsed = WalletRootEnvelope.parse(bytes)
        assertEquals(103, bytes.size)
        assertArrayEquals(envelope.ciphertext, parsed.ciphertext)
        expect(VaultFailureCode.CUSTODY_CORRUPT) { WalletRootEnvelope.parse(ByteArray(80)) }
        parsed.close()
        envelope.close()
        assertTrue(envelope.ciphertext.all { it == 0.toByte() })
    }

    @Test
    fun packetParsesOnlyBoundedNativeFieldsAndErasesOwnedBytes() {
        val bytes =
            ByteBuffer.allocate(60 + 2).putInt(0).putInt(4).putLong(60000).put(ByteArray(32))
                .putInt(0).putInt(0).putInt(2).put(byteArrayOf(1, 2)).array()
        val reply = WalletNative.decode(bytes)
        assertEquals(4, reply.outcome)
        assertEquals(
            60000L,
            reply.waitMs
        )
        reply.close()
        assertArrayEquals(byteArrayOf(0, 0), reply.extra)
        expect(VaultFailureCode.NATIVE) { WalletNative.decode(bytes + byteArrayOf(0)) }
        expect(VaultFailureCode.NATIVE) { WalletNative.decode(ByteArray(12)) }
    }

    @Test
    fun hiddenPresentationNeverReadsBaseSlotAndUnavailableIsNotDefault() {
        val selected = WalletPresentation(
            "Public fixture", 0, 1, "2026-11",
            byteArrayOf(1, 2, 3, 4, 5, 6, 7, 8),
        )
        var reads = 0
        val read = {
            reads++
            selected
        }
        assertSame(
            selected,
            WalletPresentation.readForContext(AndroidPassphraseContextKind.BASE, read)
        )
        assertNull(WalletPresentation.readForContext(AndroidPassphraseContextKind.PASSPHRASE, read))
        expect(VaultFailureCode.UNAVAILABLE) {
            WalletPresentation.readForContext(
                AndroidPassphraseContextKind.UNAVAILABLE,
                read
            )
        }
        assertEquals(1, reads)
    }

    @Test
    fun presentationContainsNoEntropyAndRequiresCanonicalFields() {
        val bytes = ByteArray(149)
        bytes[1] = 4
        "Test".encodeToByteArray()
            .copyInto(bytes, 2)
        bytes[130] = 3
        bytes[131] = 1
        bytes[132] = 2
        bytes[133] = 1
        "2023-03".encodeToByteArray().copyInto(bytes, 134)
        byteArrayOf(8, 7, 6, 5, 4, 3, 2, 1).copyInto(bytes, 141)
        val info = WalletPresentation.decode(bytes)
        assertEquals(
            "Test",
            info.name
        )
        assertEquals("03", info.avatarId)
        assertEquals("2023-03", info.month)
        assertEquals("0807060504030201", info.session)
        expect(VaultFailureCode.CORRUPT) { WalletPresentation.decode(bytes.copyOf(154)) }
        bytes[130] = 16
        expect(VaultFailureCode.CORRUPT) { WalletPresentation.decode(bytes) }
        bytes[130] = 3
        bytes.fill(0, 141, 149)
        expect(VaultFailureCode.CORRUPT) { WalletPresentation.decode(bytes) }
    }

    @Test
    fun presentationRequiresKnownOriginAndCanonicalOrEmptyMonth() {
        fun presentation(origin: Int, setupMonth: String?): ByteArray = ByteArray(149).also { bytes ->
            bytes[1] = 4
            "Test".encodeToByteArray().copyInto(bytes, 2)
            bytes[130] = 3
            bytes[131] = 1
            bytes[132] = origin.toByte()
            if (setupMonth != null) {
                bytes[133] = 1
                setupMonth.encodeToByteArray().copyInto(bytes, 134)
            }
            byteArrayOf(8, 7, 6, 5, 4, 3, 2, 1).copyInto(bytes, 141)
        }

        for ((origin, setupMonth) in listOf(3 to "2026-11", 2 to "2026-13")) {
            expect(VaultFailureCode.CORRUPT) {
                WalletPresentation.decode(presentation(origin, setupMonth))
            }
        }

        WalletPresentation.decode(presentation(0, null))
        WalletPresentation.decode(presentation(1, "2026-11"))
        WalletPresentation.decode(presentation(2, "2026-11"))
        WalletPresentation.decode(presentation(2, null))

        val absentMonthWithBytes = presentation(2, null)
        absentMonthWithBytes[140] = 1
        expect(VaultFailureCode.CORRUPT) {
            WalletPresentation.decode(absentMonthWithBytes)
        }
    }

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
    fun setupMetadataCodecHidesBaseFacts() {
        val keys = setOf("version", "network", "origin", "month", "session")
        val metadata = WalletPresentation(null, 0, 2, "2026-11", byteArrayOf(1, 2, 3, 4, 5, 6, 7, 8))
        val codec = io.flutter.plugin.common.StandardMessageCodec.INSTANCE
        val bytes = codec.encodeMessage(WalletSetupMetadataChannel.encode(metadata, 0))!!
        bytes.flip()
        val value = codec.decodeMessage(bytes) as Map<*, *>
        assertEquals(keys, value.keys)
        assertEquals(2, value["version"])
        assertEquals("restored", value["origin"])
        assertEquals("2026-11", value["month"])
        assertEquals("0102030405060708", value["session"])
        val hidden = WalletSetupMetadataChannel.encode(null, 0)
        assertEquals(keys, hidden.keys)
        for (key in keys - setOf("version", "network")) assertEquals(null, hidden[key])
    }

    @Test
    fun lifecycleLockAdmissionCoalescesAndAStaleDrainCannotReleaseNewWork() {
        val admission = WalletLockAdmission()
        val first = checkNotNull(admission.begin())
        assertNull(admission.begin())
        expect(VaultFailureCode.BUSY) { admission.admit { Unit } }
        admission.complete(first, true)
        admission.admit { Unit }

        val second = checkNotNull(admission.begin())
        admission.complete(first, true)
        expect(VaultFailureCode.BUSY) { admission.admit { Unit } }
        admission.complete(second, false)
        expect(VaultFailureCode.BUSY) { admission.admit { Unit } }
        val retry = checkNotNull(admission.begin())
        assertSame(second, retry)
        admission.complete(retry, true)
        admission.admit { Unit }
        admission.admit { Unit }

        val abandoned = checkNotNull(admission.begin())
        assertTrue(admission.abandon(abandoned))
        expect(VaultFailureCode.BUSY) { admission.admit { Unit } }
        val recreatedActivityRetry = checkNotNull(admission.begin())
        assertNotSame(abandoned, recreatedActivityRetry)
        assertFalse(admission.complete(abandoned, true))
        expect(VaultFailureCode.BUSY) { admission.admit { Unit } }
        assertTrue(admission.complete(recreatedActivityRetry, true))
        admission.admit { Unit }
    }
}
