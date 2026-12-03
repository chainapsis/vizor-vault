package com.keplr.vizor.vault

import java.io.IOException
import java.nio.file.Files
import java.nio.file.Path
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class WalletCredentialDurabilityTest {
    @get:Rule val temporary = TemporaryFolder()

    private fun paths(): Triple<Path, Path, Path> {
        val root = temporary.root.toPath()
        val directory = root.resolve("vault-biometric-v1")
        return Triple(root, directory.resolve("record"), directory.resolve("record.new"))
    }

    @Test fun recordPublicationForcesFileAndBothDirectoryEntriesBeforeSuccess() {
        val (root, path, staged) = paths()
        val bytes = byteArrayOf(2, 4, 6, 8)
        val synced = mutableListOf<Path>()
        val stages = mutableListOf<AndroidVaultBiometrics.RecordWriteStage>()

        AndroidVaultBiometrics.writeRecordDurably(
            path, staged, bytes,
            syncDirectory = { synced.add(it) },
            stage = { stages += it },
        )

        assertArrayEquals(bytes, Files.readAllBytes(path))
        assertFalse(Files.exists(staged))
        assertEquals(listOf(root, path.parent), synced)
        assertEquals(AndroidVaultBiometrics.RecordWriteStage.entries, stages)
    }

    @Test fun postForceFailureDurablyRemovesTheTemporaryAndBlocksCustody() {
        val (_, path, staged) = paths()
        var blocks = 0
        val synced = mutableListOf<Path>()

        val failure = runCatching {
            AndroidVaultBiometrics.writeRecordDurably(
                path, staged, byteArrayOf(1, 2, 3),
                syncDirectory = { synced.add(it) },
                stage = { if (it == AndroidVaultBiometrics.RecordWriteStage.FILE_SYNCED) throw IOException("injected") },
                blockCustody = { blocks++ },
            )
        }.exceptionOrNull()

        assertEquals(VaultFailureCode.STORAGE, (failure as VaultFailure).code)
        assertFalse(Files.exists(path))
        assertFalse(Files.exists(staged))
        assertEquals(listOf(path.parent.parent, path.parent), synced)
        assertEquals(1, blocks)
    }

    @Test fun renamedRecordIsNotReportedDurableWhenDirectorySyncFails() {
        val (_, path, staged) = paths()
        var blocks = 0

        val failure = runCatching {
            AndroidVaultBiometrics.writeRecordDurably(
                path, staged, byteArrayOf(9, 8, 7),
                syncDirectory = { if (it == path.parent) throw IOException("injected") },
                blockCustody = { blocks++ },
            )
        }.exceptionOrNull()

        assertEquals(VaultFailureCode.STORAGE, (failure as VaultFailure).code)
        assertTrue(Files.exists(path))
        assertFalse(Files.exists(staged))
        assertEquals(1, blocks)
    }

    @Test fun exactReadbackMismatchBlocksWithoutClaimingThePolicyWasSaved() {
        val (_, path, staged) = paths()
        var blocks = 0
        val failure = runCatching {
            AndroidVaultBiometrics.writeRecordDurably(path, staged, byteArrayOf(1, 2, 3),
                syncDirectory = {},
                stage = { if (it == AndroidVaultBiometrics.RecordWriteStage.DIRECTORY_SYNCED)
                    Files.write(path, byteArrayOf(4, 5, 6)) },
                blockCustody = { blocks++ })
        }.exceptionOrNull() as VaultFailure
        assertEquals(VaultFailureCode.STORAGE, failure.code)
        assertEquals(1, blocks)
        assertFalse(Files.exists(staged))
    }

    @Test fun cancellationBeforeReplacementLeavesTheCurrentRecordIntact() {
        val (_, path, staged) = paths()
        Files.createDirectories(path.parent)
        Files.write(path, byteArrayOf(1))
        var current = true
        var blocks = 0
        val failure = runCatching {
            AndroidVaultBiometrics.writeRecordDurably(path, staged, byteArrayOf(2),
                syncDirectory = {},
                stage = { if (it == AndroidVaultBiometrics.RecordWriteStage.FILE_SYNCED) current = false },
                blockCustody = { blocks++ }, current = { current })
        }.exceptionOrNull() as VaultFailure
        assertEquals(VaultFailureCode.CANCELLED, failure.code)
        assertArrayEquals(byteArrayOf(1), Files.readAllBytes(path))
        assertEquals(0, blocks)
        assertFalse(Files.exists(staged))
    }

    @Test fun deletedRecordIsNotReportedGoneWhenDirectorySyncFails() {
        val (_, path, _) = paths()
        Files.createDirectories(path.parent)
        Files.write(path, byteArrayOf(1))
        var blocks = 0
        var syncs = 0

        val failure = runCatching {
            AndroidVaultBiometrics.deleteRecordDurably(
                path,
                blockCustody = { blocks++ },
                syncDirectory = {
                    syncs++
                    if (syncs == 1) throw IOException("injected")
                },
            )
        }.exceptionOrNull()

        assertEquals(VaultFailureCode.STORAGE, (failure as VaultFailure).code)
        assertFalse(Files.exists(path))
        assertEquals(1, blocks)

        AndroidVaultBiometrics.deleteRecordDurably(
            path,
            blockCustody = { blocks++ },
            syncDirectory = {
                assertEquals(path.parent, it)
                syncs++
            },
        )
        assertEquals(2, syncs)
        assertEquals(1, blocks)
    }

    @Test fun recordDeletionPersistsItsParentBeforeSuccess() {
        val (_, path, _) = paths()
        Files.createDirectories(path.parent)
        Files.write(path, byteArrayOf(1))
        val synced = mutableListOf<Path>()

        AndroidVaultBiometrics.deleteRecordDurably(path, syncDirectory = { synced.add(it) })

        assertFalse(Files.exists(path))
        assertEquals(listOf(path.parent), synced)
    }
}
