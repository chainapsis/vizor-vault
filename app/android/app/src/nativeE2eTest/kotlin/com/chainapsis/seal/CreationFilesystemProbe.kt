package com.chainapsis.seal

import android.content.Context
import android.system.Os
import android.system.OsConstants
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.Path
import java.security.MessageDigest
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import org.json.JSONArray
import org.json.JSONObject

/**
 * Excluded Android filesystem/JNI evidence for creation reconciliation.
 *
 * The key and plaintext are public test fixtures. This probe does not establish
 * Android Keystore, biometric authentication, process-death, or power-loss behavior.
 */
internal object CreationFilesystemProbe {
    private const val SCHEMA = "seal.android-creation-filesystem-probe.v1"
    private val NONCE = Regex("^[0-9a-f]{32}$")

    fun run(context: Context, nonce: String): JSONObject {
        require(NONCE.matches(nonce)) { "Creation filesystem probe requires a 128-bit lowercase nonce" }
        val parent = context.applicationContext.noBackupFilesDir.toPath().resolve(".e2e")
        if (!Files.exists(parent, NOFOLLOW_LINKS)) {
            Files.createDirectory(parent)
            Os.chmod(parent.toString(), 0x1C0)
        }
        requirePrivateDirectory(parent)
        val root = parent.resolve("creation-$nonce")
        check(!Files.exists(root, NOFOLLOW_LINKS)) { "Creation filesystem probe directory already exists" }
        Files.createDirectory(root)
        Os.chmod(root.toString(), 0x1C0)
        requirePrivateDirectory(root)

        val states = JSONArray()
        try {
            orphanPrepareCreatedPrivate(root.resolve("orphan-private-create"), states)
            orphanPrepareBesideCommittedVault(root.resolve("orphan-committed-vault"), states)
            orphanPrepareUnsafeSets(root.resolve("orphan-unsafe-sets"), states)
            preparedShortUpdate(root.resolve("prepared-short-update"), states)
            preparedMarkerBlocked(root.resolve("prepared-marker-blocked"), states)
            preparedUnknownPreserved(root.resolve("prepared-unknown"), states)
            preparedUnsafePreserved(root.resolve("prepared-unsafe"), states)
            authorizedFixedBlobMismatch(root.resolve("authorized-blob-mismatch"), states)
            authorizedFixedMarkerMismatch(root.resolve("authorized-marker-mismatch"), states)
            authorizedJournalSyncCut(root.resolve("authorized-journal-sync-cut"), states)
            authorizedBlobAndMarkerCuts(root.resolve("authorized-blob-marker-cuts"), states)
            return JSONObject()
                .put("schema", SCHEMA)
                .put("nonce", nonce)
                .put("network", VaultNetwork.selected().label)
                .put("profile", AndroidVaultProfile.STRONGBOX.name)
                .put("publisher", "NativeBridge.publishVaultFile")
                .put("filesystem", "Android Os private regular-file metadata")
                .put("syntheticOnly", JSONArray(listOf(
                    "public AES fixture key",
                    "public deterministic plaintext",
                    "controlled in-process cut and sync-fault injection",
                )))
                .put("notEstablished", JSONArray(listOf(
                    "Android Keystore or StrongBox custody",
                    "biometric authentication",
                    "real process death or power loss",
                )))
                .put("states", states)
                .put("ownedArtifactsCleaned", true)
        } finally {
            deleteOwnedTree(root)
        }
    }

    private fun orphanPrepareCreatedPrivate(directory: Path, states: JSONArray) {
        prepareDirectory(directory)
        val keys = FixtureKeys()
        val orphan = orphanPrepare(directory, '1')
        expectFailure {
            withNewPrivatePendingCreationFile(orphan) {
                val stat = Os.lstat(orphan.toString())
                check(OsConstants.S_ISREG(stat.st_mode))
                check(stat.st_uid == Os.getuid() && stat.st_nlink == 1L)
                check(stat.st_size == 0L && stat.st_mode and 0x1FF == 0x180)
                throw java.io.IOException("controlled interruption before first write")
            }
        }
        check(!keys.contains())
        states.put(snapshot("orphan-private-create/zero-byte-0600", directory, keys))

        FileVaultPendingCreations(directory).reconcileOrphanedPrepareTemporaries()

        check(!Files.exists(orphan, NOFOLLOW_LINKS) && !keys.contains())
        states.put(snapshot("orphan-private-create/reaped-without-key", directory, keys))
    }

    private fun orphanPrepareBesideCommittedVault(directory: Path, states: JSONArray) {
        prepareDirectory(directory)
        val keys = FixtureKeys()
        val form = AndroidVaultStorageForm.bound(AndroidVaultProfile.STRONGBOX, VaultNetwork.selected())
        keys.create(form)
        val originalKey = keys.load(form).key
        val fixedRecord = record(keys.load(form), form, 0x39)
        val marker = expectedMarker(form.profile)
        try {
            FileVaultBlobs(directory, ::publishAndroidVaultFile, ::syncVaultDirectory).commitNew(fixedRecord)
            FileVaultExpectations(directory, VaultNetwork.selected()).commitNew(form.profile)
            val orphan = orphanPrepare(directory, '2')
            writePrivate(orphan, ByteArray(41) { 0x2A })
            val before = snapshot("orphan-committed-vault/before-native-removal", directory, keys)

            expectStorage { NativeVaultRemovalFiles.open(directory).close() }

            val refused = snapshot("orphan-committed-vault/native-removal-refused", directory, keys)
            requireUnchanged(before, refused)
            states.put(before).put(refused)

            FileVaultPendingCreations(directory).reconcileOrphanedPrepareTemporaries()

            check(!Files.exists(orphan, NOFOLLOW_LINKS))
            check(keys.load(form).key === originalKey && keys.deleted == 0)
            val actualRecord = FileVaultBlobs(directory, ::publishAndroidVaultFile, ::syncVaultDirectory).read()
            try { check(actualRecord.contentEquals(fixedRecord)) }
            finally { actualRecord.fill(0) }
            val actualMarker = Files.readAllBytes(directory.resolve("vault.expected"))
            try { check(actualMarker.contentEquals(marker)) }
            finally { actualMarker.fill(0) }
            NativeVaultRemovalFiles.open(directory).close()
            val after = snapshot("orphan-committed-vault/reaped-native-removal-opened", directory, keys)
            requireFixedCustodyUnchanged(before, after)
            states.put(after)
        } finally {
            fixedRecord.fill(0)
            marker.fill(0)
        }
    }

    private fun orphanPrepareUnsafeSets(directory: Path, states: JSONArray) {
        prepareDirectory(directory)
        val symlinkCase = directory.resolve("symlink")
        prepareDirectory(symlinkCase)
        val symlinkKeys = FixtureKeys()
        writePrivate(orphanPrepare(symlinkCase, '3'), ByteArray(19) { 3 })
        writePrivate(orphanPrepare(symlinkCase, '4'), ByteArray(VaultPendingCreationCodec.BYTES) { 4 })
        val target = symlinkCase.resolve("public-target")
        writePrivate(target, byteArrayOf(5, 6, 7))
        Files.createSymbolicLink(orphanPrepare(symlinkCase, '5'), target.fileName)
        val symlinkBefore = snapshot("orphan-unsafe-set/symlink-before", symlinkCase, symlinkKeys)

        expectStorage { FileVaultPendingCreations(symlinkCase).reconcileOrphanedPrepareTemporaries() }

        val symlinkAfter = snapshot("orphan-unsafe-set/symlink-preserved", symlinkCase, symlinkKeys)
        requireUnchanged(symlinkBefore, symlinkAfter)
        states.put(symlinkBefore).put(symlinkAfter)

        val malformedCase = directory.resolve("malformed")
        prepareDirectory(malformedCase)
        val malformedKeys = FixtureKeys()
        writePrivate(orphanPrepare(malformedCase, '6'), ByteArray(23) { 6 })
        writePrivate(orphanPrepare(malformedCase, '7'), ByteArray(VaultPendingCreationCodec.BYTES) { 7 })
        val malformed = malformedCase.resolve(".creation-${"A".repeat(64)}.prepare.tmp")
        writePrivate(malformed, byteArrayOf(8))
        val malformedBefore = snapshot("orphan-unsafe-set/malformed-before", malformedCase, malformedKeys)

        expectStorage { FileVaultPendingCreations(malformedCase).reconcileOrphanedPrepareTemporaries() }

        val malformedAfter = snapshot("orphan-unsafe-set/malformed-preserved", malformedCase, malformedKeys)
        requireUnchanged(malformedBefore, malformedAfter)
        states.put(malformedBefore).put(malformedAfter)
    }

    private fun preparedShortUpdate(directory: Path, states: JSONArray) {
        prepareDirectory(directory)
        val keys = FixtureKeys()
        val pending = FileVaultPendingCreations(directory)
        val prepared = pending.prepare(AndroidVaultProfile.STRONGBOX, VaultNetwork.selected())
        keys.create(prepared.form)
        val update = directory.resolve(".creation-${prepared.transactionId.hex()}.update.tmp")
        writePrivate(update, ByteArray(31) { 0x5A })
        states.put(snapshot("prepared-short-update/before-reopen", directory, keys))

        reconcileFresh(directory, keys)
        check(!keys.contains() && FileVaultPendingCreations(directory).read() == null)
        check(!Files.exists(update, NOFOLLOW_LINKS))
        states.put(snapshot("prepared-short-update/rolled-back", directory, keys))
    }

    private fun preparedMarkerBlocked(directory: Path, states: JSONArray) {
        prepareDirectory(directory)
        val keys = FixtureKeys()
        val pending = FileVaultPendingCreations(directory)
        val prepared = pending.prepare(AndroidVaultProfile.STRONGBOX, VaultNetwork.selected())
        keys.create(prepared.form)
        FileVaultExpectations(directory, VaultNetwork.selected()).commitNew(AndroidVaultProfile.STRONGBOX)
        val before = snapshot("prepared-marker-blocked/before", directory, keys)
        expectStorage { reconcileFresh(directory, keys) }
        val after = snapshot("prepared-marker-blocked/after", directory, keys)
        requireUnchanged(before, after)
        check(keys.contains() && FileVaultPendingCreations(directory).read()!!.sameValue(prepared))
        states.put(before).put(after)
    }

    private fun preparedUnknownPreserved(directory: Path, states: JSONArray) {
        prepareDirectory(directory)
        val keys = FixtureKeys()
        val pending = FileVaultPendingCreations(directory)
        val prepared = pending.prepare(AndroidVaultProfile.STRONGBOX, VaultNetwork.selected())
        keys.create(prepared.form)
        val unknown = directory.resolve("neighbor-public-fixture")
        writePrivate(unknown, "public-neighbor".encodeToByteArray())
        states.put(snapshot("prepared-unknown/before", directory, keys))
        reconcileFresh(directory, keys)
        check(!keys.contains() && FileVaultPendingCreations(directory).read() == null)
        check(Files.readAllBytes(unknown).contentEquals("public-neighbor".encodeToByteArray()))
        states.put(snapshot("prepared-unknown/preserved", directory, keys))
    }

    private fun preparedUnsafePreserved(directory: Path, states: JSONArray) {
        prepareDirectory(directory)
        val keys = FixtureKeys()
        val pending = FileVaultPendingCreations(directory)
        val prepared = pending.prepare(AndroidVaultProfile.STRONGBOX, VaultNetwork.selected())
        keys.create(prepared.form)
        val target = directory.resolve("public-target")
        writePrivate(target, byteArrayOf(1, 2, 3))
        val update = directory.resolve(".creation-${prepared.transactionId.hex()}.update.tmp")
        Files.createSymbolicLink(update, target.fileName)
        val before = snapshot("prepared-unsafe/before", directory, keys)
        expectStorage { reconcileFresh(directory, keys) }
        val after = snapshot("prepared-unsafe/after", directory, keys)
        requireUnchanged(before, after)
        states.put(before).put(after)
    }

    private fun authorizedFixedBlobMismatch(directory: Path, states: JSONArray) {
        prepareDirectory(directory)
        val keys = FixtureKeys()
        val authorized = authorize(directory, keys)
        val mismatch = record(keys.load(authorized.form), authorized.form, 0x44)
        FileVaultBlobs(directory, ::publishAndroidVaultFile, ::syncVaultDirectory).commitNew(mismatch)
        val before = snapshot("authorized-blob-mismatch/before", directory, keys)
        expectStorage { reconcileFresh(directory, keys) }
        val after = snapshot("authorized-blob-mismatch/after", directory, keys)
        requireUnchanged(before, after)
        states.put(before).put(after)
        mismatch.fill(0)
    }

    private fun authorizedFixedMarkerMismatch(directory: Path, states: JSONArray) {
        prepareDirectory(directory)
        val keys = FixtureKeys()
        authorize(directory, keys)
        FileVaultExpectations(directory, VaultNetwork.selected()).commitNew(AndroidVaultProfile.TEE)
        val before = snapshot("authorized-marker-mismatch/before", directory, keys)
        expectStorage { reconcileFresh(directory, keys) }
        val after = snapshot("authorized-marker-mismatch/after", directory, keys)
        requireUnchanged(before, after)
        states.put(before).put(after)
    }

    private fun authorizedJournalSyncCut(directory: Path, states: JSONArray) {
        prepareDirectory(directory)
        val keys = FixtureKeys()
        var directorySyncs = 0
        val pending = FileVaultPendingCreations(
            directory,
            ::publishAndroidVaultFile,
            { path ->
                if (path == directory && ++directorySyncs == 2) throw java.io.IOException("controlled journal sync cut")
                syncVaultDirectory(path)
            },
        )
        val prepared = pending.prepare(AndroidVaultProfile.STRONGBOX, VaultNetwork.selected())
        keys.create(prepared.form)
        val record = record(keys.load(prepared.form), prepared.form, 0x21)
        val marker = expectedMarker(prepared.form.profile)
        expectStorage { pending.authorize(prepared, record, marker) }
        check(directorySyncs == 2)
        check(FileVaultPendingCreations(directory).read()?.state == VaultPendingCreationState.AUTHORIZED)
        states.put(snapshot("authorized-journal-sync-cut/published", directory, keys))
        reconcileFresh(directory, keys)
        checkCommitted(directory, keys, record)
        states.put(snapshot("authorized-journal-sync-cut/reopened", directory, keys))
        record.fill(0); marker.fill(0)
    }

    private fun authorizedBlobAndMarkerCuts(directory: Path, states: JSONArray) {
        prepareDirectory(directory)
        val keys = FixtureKeys()
        val authorized = authorize(directory, keys)
        val blobTemporary = directory.resolve(".vault-${authorized.transactionId.hex()}.tmp")
        writePrivate(blobTemporary, authorized.record.copyOf(37))
        states.put(snapshot("authorized-short-blob/before-reopen", directory, keys))

        var blobDirectorySyncs = 0
        val cutBlobs = FileVaultBlobs(
            directory,
            ::publishAndroidVaultFile,
            { path ->
                if (path == directory && ++blobDirectorySyncs == 2) throw java.io.IOException("controlled blob sync cut")
                syncVaultDirectory(path)
            },
        )
        expectFailure { reconcilePendingCreation(
            keys, cutBlobs, FileVaultExpectations(directory, VaultNetwork.selected()),
            FileVaultPendingCreations(directory), VaultNetwork.selected(),
        ) }
        check(blobDirectorySyncs == 2)
        check(Files.exists(directory.resolve("vault.bin"), NOFOLLOW_LINKS))
        check(!Files.exists(directory.resolve("vault.expected"), NOFOLLOW_LINKS))
        check(FileVaultPendingCreations(directory).read()?.state == VaultPendingCreationState.AUTHORIZED)
        states.put(snapshot("authorized-blob-sync-cut/published-marker-absent", directory, keys))

        val markerTemporary = directory.resolve(".expected-${authorized.transactionId.hex()}.tmp")
        writePrivate(markerTemporary, authorized.expectation.copyOf(7))
        states.put(snapshot("authorized-short-marker/before-reopen", directory, keys))
        var markerDirectorySyncs = 0
        val cutExpectations = FileVaultExpectations(
            directory,
            VaultNetwork.selected(),
            ::publishAndroidVaultFile,
            { path ->
                if (path == directory && ++markerDirectorySyncs == 2) throw java.io.IOException("controlled marker sync cut")
                syncVaultDirectory(path)
            },
        )
        expectStorage { reconcilePendingCreation(
            keys, FileVaultBlobs(directory, ::publishAndroidVaultFile, ::syncVaultDirectory),
            cutExpectations, FileVaultPendingCreations(directory), VaultNetwork.selected(),
        ) }
        check(markerDirectorySyncs == 2)
        check(Files.exists(directory.resolve("vault.bin"), NOFOLLOW_LINKS))
        check(Files.exists(directory.resolve("vault.expected"), NOFOLLOW_LINKS))
        check(FileVaultPendingCreations(directory).read()?.state == VaultPendingCreationState.AUTHORIZED)
        val beforeRemoval = snapshot("authorized-marker-sync-cut/before-native-removal", directory, keys)
        expectStorage { NativeVaultRemovalFiles.open(directory).close() }
        val afterRemoval = snapshot("authorized-marker-sync-cut/native-removal-refused", directory, keys)
        requireUnchanged(beforeRemoval, afterRemoval)
        states.put(beforeRemoval).put(afterRemoval)

        reconcileFresh(directory, keys)
        checkCommitted(directory, keys, authorized.record)
        states.put(snapshot("authorized-marker-last/converged", directory, keys))
    }

    private fun authorize(directory: Path, keys: FixtureKeys): VaultPendingCreation {
        val pending = FileVaultPendingCreations(directory)
        val prepared = pending.prepare(AndroidVaultProfile.STRONGBOX, VaultNetwork.selected())
        keys.create(prepared.form)
        val record = record(keys.load(prepared.form), prepared.form, 0x11)
        val marker = expectedMarker(prepared.form.profile)
        return try { pending.authorize(prepared, record, marker) }
        finally { record.fill(0); marker.fill(0) }
    }

    private fun reconcileFresh(directory: Path, keys: FixtureKeys) {
        reconcilePendingCreation(
            keys,
            FileVaultBlobs(directory, ::publishAndroidVaultFile, ::syncVaultDirectory),
            FileVaultExpectations(directory, VaultNetwork.selected()),
            FileVaultPendingCreations(directory),
            VaultNetwork.selected(),
        )
    }

    private fun checkCommitted(directory: Path, keys: FixtureKeys, expectedRecord: ByteArray) {
        val blobs = FileVaultBlobs(directory, ::publishAndroidVaultFile, ::syncVaultDirectory)
        val actual = blobs.read()
        try { check(actual.contentEquals(expectedRecord)) }
        finally { actual.fill(0) }
        check(FileVaultExpectations(directory, VaultNetwork.selected()).readForm() ==
            AndroidVaultStorageForm.bound(AndroidVaultProfile.STRONGBOX, VaultNetwork.selected()))
        check(FileVaultPendingCreations(directory).read() == null)
        check(keys.contains() && keys.deleted == 0)
    }

    private fun record(key: VaultWrappingKey, form: AndroidVaultStorageForm, fill: Int): ByteArray {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key.key)
        cipher.updateAAD(VaultEnvelope.aad(form))
        val encrypted = cipher.doFinal(ByteArray(VaultEnvelope.PLAINTEXT_BYTES) { fill.toByte() })
        return try { VaultEnvelope.encrypted(form.profile, cipher.iv, encrypted).use { it.encode() } }
        finally { encrypted.fill(0) }
    }

    private fun snapshot(label: String, directory: Path, keys: FixtureKeys): JSONObject {
        val directoryStat = Os.lstat(directory.toString())
        val files = JSONArray()
        Files.list(directory).use { stream ->
            stream.sorted().forEach { path ->
                val stat = Os.lstat(path.toString())
                val regular = OsConstants.S_ISREG(stat.st_mode)
                val item = JSONObject()
                    .put("name", path.fileName.toString())
                    .put("regular", regular)
                    .put("symlink", OsConstants.S_ISLNK(stat.st_mode))
                    .put("size", stat.st_size)
                    .put("uid", stat.st_uid)
                    .put("links", stat.st_nlink)
                    .put("mode", stat.st_mode and 0x1FF)
                    .put("sha256", if (regular) sha256(Files.readAllBytes(path)) else JSONObject.NULL)
                files.put(item)
            }
        }
        val marker = expectedMarker(AndroidVaultProfile.STRONGBOX)
        return try {
            JSONObject()
                .put("label", label)
                .put("network", VaultNetwork.selected().label)
                .put("expectedMarkerHex", marker.hex())
                .put("expectedMarkerSha256", sha256(marker))
                .put("fixtureKeyPresent", keys.contains())
                .put("fixtureKeyDeletes", keys.deleted)
                .put("fixtureKeySha256", fixtureKeySha256(keys))
                .put("directory", JSONObject()
                    .put("directory", OsConstants.S_ISDIR(directoryStat.st_mode))
                    .put("uid", directoryStat.st_uid)
                    .put("mode", directoryStat.st_mode and 0x1FF)
                    .put("device", directoryStat.st_dev)
                    .put("inode", directoryStat.st_ino))
                .put("files", files)
        } finally { marker.fill(0) }
    }

    private fun requireUnchanged(before: JSONObject, after: JSONObject) {
        check(before.getString("network") == after.getString("network"))
        check(before.getString("expectedMarkerSha256") == after.getString("expectedMarkerSha256"))
        check(before.getBoolean("fixtureKeyPresent") == after.getBoolean("fixtureKeyPresent"))
        check(before.getInt("fixtureKeyDeletes") == after.getInt("fixtureKeyDeletes"))
        check(before.optString("fixtureKeySha256") == after.optString("fixtureKeySha256"))
        check(before.getJSONObject("directory").toString() == after.getJSONObject("directory").toString())
        check(before.getJSONArray("files").toString() == after.getJSONArray("files").toString())
    }

    private fun requireFixedCustodyUnchanged(before: JSONObject, after: JSONObject) {
        check(before.getString("network") == after.getString("network"))
        check(before.getString("expectedMarkerSha256") == after.getString("expectedMarkerSha256"))
        check(before.getBoolean("fixtureKeyPresent") == after.getBoolean("fixtureKeyPresent"))
        check(before.getInt("fixtureKeyDeletes") == after.getInt("fixtureKeyDeletes"))
        check(before.optString("fixtureKeySha256") == after.optString("fixtureKeySha256"))
        val beforeFiles = before.getJSONArray("files")
        val afterFiles = after.getJSONArray("files")
        for (fixedName in listOf("vault.bin", "vault.expected")) {
            val expected = (0 until beforeFiles.length())
                .map { beforeFiles.getJSONObject(it) }.single { it.getString("name") == fixedName }
            val actual = (0 until afterFiles.length())
                .map { afterFiles.getJSONObject(it) }.single { it.getString("name") == fixedName }
            check(expected.toString() == actual.toString())
        }
    }

    private fun prepareDirectory(path: Path) {
        Files.createDirectory(path)
        Os.chmod(path.toString(), 0x1C0)
        requirePrivateDirectory(path)
        FileVaultBlobs(path, ::publishAndroidVaultFile, ::syncVaultDirectory)
    }

    private fun requirePrivateDirectory(path: Path) {
        val stat = Os.lstat(path.toString())
        check(OsConstants.S_ISDIR(stat.st_mode) && stat.st_uid == Os.getuid() && stat.st_mode and 0x3F == 0)
    }

    private fun writePrivate(path: Path, bytes: ByteArray) {
        Files.write(path, bytes)
        Os.chmod(path.toString(), 0x180)
        syncVaultDirectory(path.parent)
    }

    private fun expectedMarker(profile: AndroidVaultProfile) =
        VaultExpectationCodec.encode(profile, VaultNetwork.selected())

    private fun orphanPrepare(directory: Path, digit: Char) =
        directory.resolve(".creation-${digit.toString().repeat(64)}.prepare.tmp")

    private fun fixtureKeySha256(keys: FixtureKeys): Any {
        if (!keys.contains()) return JSONObject.NULL
        val encoded = keys.load().key.encoded
        return try { sha256(encoded) }
        finally { encoded.fill(0) }
    }

    private fun expectStorage(body: () -> Unit) {
        val failure = runCatching(body).exceptionOrNull() as? VaultFailure
        check(failure?.code == VaultFailureCode.STORAGE) { "Expected STORAGE failure, got $failure" }
    }

    private fun expectFailure(body: () -> Unit) {
        check(runCatching(body).isFailure) { "Expected controlled filesystem fault" }
    }

    private fun deleteOwnedTree(root: Path) {
        if (!Files.exists(root, NOFOLLOW_LINKS)) return
        Files.walk(root).use { stream ->
            stream.sorted(Comparator.reverseOrder()).forEach { path -> Files.delete(path) }
        }
    }

    private fun sha256(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).hex()

    private fun ByteArray.hex(): String = joinToString("") { "%02x".format(it) }

    private class FixtureKeys : VaultKeys {
        private var current: VaultWrappingKey? = null
        private var form: AndroidVaultStorageForm? = null
        var deleted = 0
            private set

        fun create(expected: AndroidVaultStorageForm) {
            check(current == null)
            form = expected
            current = VaultWrappingKey(
                KeyGenerator.getInstance("AES").apply { init(256) }.generateKey(),
                VaultKeyObservation(
                    31, 2, 256, 3, setOf("GCM"), setOf("NoPadding"), true, true,
                    true, 3, -1, true, false,
                ),
            )
        }

        override fun contains() = current != null
        override fun containsExactly(form: AndroidVaultStorageForm) = current != null && this.form == form
        override fun generate(profile: AndroidVaultProfile): VaultWrappingKey = error("Probe creates fixture keys explicitly")
        override fun load() = current ?: throw VaultFailure(VaultFailureCode.MISSING)
        override fun load(form: AndroidVaultStorageForm): VaultWrappingKey {
            if (!containsExactly(form)) throw VaultFailure(VaultFailureCode.CORRUPT)
            return load()
        }
        override fun deleteCreated(key: VaultWrappingKey) {
            if (current === key) {
                current = null
                form = null
                deleted++
            }
        }
    }
}
