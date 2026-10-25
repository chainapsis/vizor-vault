package com.chainapsis.seal

import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.file.Files
import java.nio.file.Path
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

private fun ByteBuffer.zeroedDirectBuffer(): Boolean {
    if (!isDirect) return false
    val bytes = ByteArray(capacity())
    duplicate().apply { clear() }.get(bytes)
    return bytes.all { it == 0.toByte() }
}

internal fun jvmVaultBlobs(
    path: Path,
    sync: (Path) -> Unit = { java.nio.channels.FileChannel.open(it, java.nio.file.StandardOpenOption.READ).use { channel -> channel.force(true) } },
) = FileVaultBlobs(
    path, { source, target -> Files.createLink(target, source); Files.delete(source) }, sync,
    ::inspectJvmVaultTemporary, ::requireCurrentJvmVaultTemporary,
    ::restrictJvmVaultTemporary, ::inspectIncompleteJvmVaultTemporary,
)

private fun restrictJvmVaultTemporary(path: Path) = Files.setPosixFilePermissions(path, setOf(
    java.nio.file.attribute.PosixFilePermission.OWNER_READ,
    java.nio.file.attribute.PosixFilePermission.OWNER_WRITE,
))

private fun inspectIncompleteJvmVaultTemporary(path: Path, maximumSize: Int): VaultTemporaryInspection {
    val basic = Files.readAttributes(path, java.nio.file.attribute.BasicFileAttributes::class.java, java.nio.file.LinkOption.NOFOLLOW_LINKS)
    val uid = (Files.getAttribute(path, "unix:uid", java.nio.file.LinkOption.NOFOLLOW_LINKS) as Number).toInt()
    val currentUid = (Files.getAttribute(path.parent, "unix:uid", java.nio.file.LinkOption.NOFOLLOW_LINKS) as Number).toInt()
    val links = (Files.getAttribute(path, "unix:nlink", java.nio.file.LinkOption.NOFOLLOW_LINKS) as Number).toLong()
    val mode = (Files.getAttribute(path, "unix:mode", java.nio.file.LinkOption.NOFOLLOW_LINKS) as Number).toInt()
    validateVaultTemporaryAttributesAtMost(
        VaultTemporaryAttributes(basic.isRegularFile, basic.size(), uid, links, mode), maximumSize, currentUid,
    )
    val bytes = ByteArray(basic.size().toInt())
    java.nio.channels.FileChannel.open(path, java.nio.file.StandardOpenOption.READ, java.nio.file.LinkOption.NOFOLLOW_LINKS).use { channel ->
        val destination = ByteBuffer.wrap(bytes)
        while (destination.hasRemaining()) if (channel.read(destination) <= 0) throw VaultFailure(VaultFailureCode.STORAGE)
        if (channel.read(ByteBuffer.allocate(1)) != -1) throw VaultFailure(VaultFailureCode.STORAGE)
    }
    val device = (Files.getAttribute(path, "unix:dev", java.nio.file.LinkOption.NOFOLLOW_LINKS) as Number).toLong()
    val inode = (Files.getAttribute(path, "unix:ino", java.nio.file.LinkOption.NOFOLLOW_LINKS) as Number).toLong()
    return VaultTemporaryInspection(bytes, VaultTemporaryIdentity(device, inode))
}

private fun inspectJvmVaultTemporary(path: Path, expectedSize: Int): VaultTemporaryInspection =
    inspectIncompleteJvmVaultTemporary(path, expectedSize).also {
        if (it.bytes.size != expectedSize) {
            it.bytes.fill(0)
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
    }

private fun validateIncompleteJvmVaultTemporary(path: Path, maximumSize: Long) {
    if (maximumSize > Int.MAX_VALUE) throw VaultFailure(VaultFailureCode.STORAGE)
    inspectIncompleteJvmVaultTemporary(path, maximumSize.toInt()).bytes.fill(0)
}

private fun requireCurrentJvmVaultTemporary(path: Path, inspection: VaultTemporaryInspection) {
    val device = (Files.getAttribute(path, "unix:dev", java.nio.file.LinkOption.NOFOLLOW_LINKS) as Number).toLong()
    val inode = (Files.getAttribute(path, "unix:ino", java.nio.file.LinkOption.NOFOLLOW_LINKS) as Number).toLong()
    if (inspection.identity != VaultTemporaryIdentity(device, inode)) throw VaultFailure(VaultFailureCode.STORAGE)
}

private fun jvmPendingCreations(
    directory: Path,
    sync: (Path) -> Unit = {},
    inspect: (Path, Int) -> VaultTemporaryInspection = ::inspectIncompleteJvmVaultTemporary,
    requireCurrent: (Path, VaultTemporaryInspection) -> Unit = ::requireCurrentJvmVaultTemporary,
) = FileVaultPendingCreations(
    directory,
    { source, target -> Files.createLink(target, source); Files.delete(source) },
    sync,
    { path, size ->
        if (size > Int.MAX_VALUE) throw VaultFailure(VaultFailureCode.STORAGE)
        inspectJvmVaultTemporary(path, size.toInt()).bytes.fill(0)
    },
    ::validateIncompleteJvmVaultTemporary,
    inspect,
    requireCurrent,
)

private fun orphanPreparePath(directory: Path, digit: Char = '1') =
    directory.resolve(".creation-${digit.toString().repeat(64)}.prepare.tmp")

private fun writePrivate(path: Path, bytes: ByteArray) {
    Files.write(path, bytes)
    restrictJvmVaultTemporary(path)
}

// Test-target-only adapters use Java AES and a public synthetic plaintext.
// They exercise storage and cancellation, never Android hardware authentication.
internal class SyntheticVaultKeys : VaultKeys {
    var current: VaultWrappingKey? = null
    var deleted = 0
    var loads = 0
    var observed = observation()
    var cleanupFails = false
    var cleanupNoop = false
    var exactForm: AndroidVaultStorageForm? = null
    var ambiguous = false
    var beforeGenerate: (() -> Unit)? = null
    var beforeLoad: (() -> Unit)? = null

    override fun contains() = current != null
    override fun containsExactly(form: AndroidVaultStorageForm) =
        current != null && !ambiguous && (exactForm == null || exactForm == form)
    override fun generate(profile: AndroidVaultProfile): VaultWrappingKey {
        check(current == null)
        beforeGenerate?.invoke()
        return VaultWrappingKey(KeyGenerator.getInstance("AES").apply { init(256) }.generateKey(), observed)
            .also { current = it }
    }
    override fun load(): VaultWrappingKey {
        loads++
        beforeLoad?.invoke()
        return current ?: throw VaultFailure(VaultFailureCode.MISSING)
    }
    override fun load(form: AndroidVaultStorageForm): VaultWrappingKey {
        if (!containsExactly(form)) throw VaultFailure(VaultFailureCode.CORRUPT)
        return load()
    }
    override fun deleteCreated(key: VaultWrappingKey) {
        if (cleanupFails) throw java.io.IOException()
        if (cleanupNoop) return
        if (current === key) { current = null; deleted++ }
    }

    companion object {
        fun observation() = VaultKeyObservation(
            31, 2, 256, 3, setOf("GCM"), setOf("NoPadding"), true, true,
            true, AndroidVaultPolicy.AUTHENTICATION_TYPES, -1, true, false,
        )
    }
}

internal class SyntheticVaultExpectations(
    initialProfile: AndroidVaultProfile? = null,
    val network: VaultNetwork = VaultNetwork.MAINNET,
) : VaultExpectations {
    var form: AndroidVaultStorageForm? = initialProfile?.let { AndroidVaultStorageForm.bound(it, network) }
    var profile: AndroidVaultProfile?
        get() = form?.profile
        set(value) { form = value?.let { AndroidVaultStorageForm.bound(it, network) } }
    var readFailure: VaultFailureCode? = null
    var commitFailure = false
    var failAfterWrite = false
    override fun read(): AndroidVaultProfile? {
        readFailure?.let { throw VaultFailure(it) }
        return form?.requireBoundTo(network)
    }
    override fun readForm(): AndroidVaultStorageForm? {
        readFailure?.let { throw VaultFailure(it) }
        return form
    }
    override fun commitNew(profile: AndroidVaultProfile) {
        if (commitFailure) throw VaultFailure(VaultFailureCode.STORAGE)
        if (this.profile != null) throw VaultFailure(VaultFailureCode.STORAGE)
        form = AndroidVaultStorageForm.bound(profile, network)
        if (failAfterWrite) throw VaultFailure(VaultFailureCode.STORAGE)
    }
}

internal fun syntheticReceiveAddress() = "utest1fvzgk52v3fykp5lxcm6vcwxwwy0saa2wmfx98y32jxh2rsflug44ehs99n25fupfh5h823w69epmzq52qjrg7g2yk4agf9dnxg3tnue6".encodeToByteArray()

internal fun addressClassification(category: Int = 1, network: Int = 2, kind: Int = 1, mask: Int = 1,
    status: Int = 0): ByteArray = ByteBuffer.allocate(20).putInt(status)
    .putInt(if (status == 0) category else 0).putInt(if (status == 0 && category <= 2) network else 0)
    .putInt(if (status == 0 && category <= 2) kind else 0).putInt(if (status == 0 && category <= 2) mask else 0).array()

internal fun addressVerificationPacket(address: ByteArray = syntheticReceiveAddress(), verdict: Int = 1,
    orchardState: Int = 1, receiverMask: Int = 1, unsupportedMask: Int = 0,
    transparentState: Int = 0, searchLimit: Int = 0, activeNetwork: Int = 2,
    detectedNetwork: Int = 2, kind: Int = 1, status: Int = 0): ByteArray = ByteBuffer.allocate(556).apply {
    putInt(status)
    if (status == 0) {
        putInt(verdict).putInt(kind).putInt(activeNetwork).putInt(detectedNetwork).putInt(receiverMask)
            .putInt(orchardState).putInt(transparentState).putInt(unsupportedMask).putInt(searchLimit)
            .putInt(address.size).put(address)
    }
}.array()

private fun canonicalSharedSpendResponse(kind: Int): ByteArray {
    require(kind == 3 || kind == 11)
    val fixedFields = if (kind == 3) 4 else 5
    return ByteArrayOutputStream().apply {
        write(if (kind == 3) 0x87 else 0x88)
        write(1)
        write(kind)
        repeat(fixedFields) { field ->
            write(0x58)
            write(0x20)
            repeat(32) { write(field + 1) }
        }
        write(0x98)
        write(64)
        repeat(64) { index ->
            val actionIndex = index % 32
            write(0x83)
            write(if (index < 32) 3 else 4)
            if (actionIndex < 24) write(actionIndex) else {
                write(0x18)
                write(actionIndex)
            }
            write(0x58)
            write(0x40)
            repeat(64) { write(index + 1) }
        }
    }.toByteArray()
}

internal class SyntheticVaultNative : VaultNativeAccess {
    var phraseReveals = 0
    var phrasePacketOverride: ByteArray? = null
    var afterPhrase: (() -> Unit)? = null
    val phrasePackets = mutableListOf<ByteArray>()
    val phraseHandles = mutableListOf<ByteArray>()
    override fun revealPhrase(handle: ByteArray, payload: ByteArray): ByteArray {
        phraseReveals++
        secretReferences.add(payload)
        phraseHandles.add(handle)
        val result = phrasePacketOverride?.copyOf() ?: ByteArray(52).also { it[51] = 102 }
        phrasePackets.add(result)
        afterPhrase?.invoke()
        return result
    }
    val secretReferences = mutableListOf<ByteArray>()
    var confirmations = 0
    var restores = 0
    var exports = 0
    var afterExport: (() -> Unit)? = null
    val exportPackets = mutableListOf<ByteArray>()
    var exportStatus = 0
    var pairingExports = 0
    val pairingExportPackets = mutableListOf<ByteArray>()
    var pairingExportStatus = 0
    val exportTokenReferences = mutableListOf<ByteArray>()
    var signingStatus = 0
    var afterSigning: (() -> Unit)? = null
    var validationStatus: Int? = null
    var signatures = 0
    var spendReviews = 0
    var spendSignatures = 0
    var linkedTexReviews = 0
    var linkedTexSignatures = 0
    var transparentOperationReviews = 0
    var enforceViewingForReviews = false
    var transparentOperationSignatures = 0
    var spendBuffersWereDirect = true
    val spendBuffers = mutableListOf<ByteBuffer>()
    var addressVerifications = 0
    var addressVerdict = 1
    var addressPacketOverride: ByteArray? = null
    var afterAddress: (() -> Unit)? = null
    val addressReferences = mutableListOf<ByteArray>()
    var signResponseOverride: ByteArray? = null
    val signPackets = mutableListOf<ByteArray>()
    var spendResponseOverride: ByteArray? = null
    var spendSigningStatus = 0
    val spendSignPackets = mutableListOf<ByteArray>()
    var scans = 0
    var multipleRecipientScans = 0
    var independentBatchScans = 0
    var activeScan: ByteArray? = null
    var scanPacketOverride: ByteArray? = null
    var scanLifetimeKind = AndroidQrLifetime.TIMED_TAG
    var scanRemainingMs = 120_000
    var scanThrows = false
    var afterScan: (() -> Unit)? = null
    var cancelStatus = 0
    var cancelThrows = false
    val cancelledHandles = mutableListOf<ByteArray>()
    var afterConfirmation: (() -> Unit)? = null
    var status = 0
    val expected = ByteArray(80) { (it + 1).toByte() }

    override fun confirm(token: ByteArray, answers: ByteArray): ByteArray {
        confirmations++
        afterConfirmation?.invoke()
        return packet(if (status == 0) expected else byteArrayOf(), status)
            .also { secretReferences.add(it) }
    }
    override fun completeRestore(token: ByteArray): ByteArray {
        restores++
        return packet(if (status == 0) expected else byteArrayOf(), status)
            .also { secretReferences.add(it) }
    }
    override fun validate(payload: ByteArray): Int {
        secretReferences.add(payload)
        return validationStatus ?: if (payload.contentEquals(expected)) 0 else 1
    }
    var networkStatus = 0
    var networkChecks = 0
    override fun networkStatus(payload: ByteArray): Int {
        networkChecks++
        secretReferences.add(payload)
        return networkStatus
    }
    fun exportFinish(token: ByteArray): ByteArray {
        exportTokenReferences.add(token)
        afterExport?.invoke()
        return if (token.firstOrNull() == 9.toByte()) {
            pairingExports++
            packet(if (pairingExportStatus == 0) byteArrayOf(0xa1.toByte(), 0x09) else byteArrayOf(), pairingExportStatus).also(pairingExportPackets::add)
        } else {
            exports++
            packet(if (exportStatus == 0) byteArrayOf(0xa1.toByte(), 0x01) else byteArrayOf(), exportStatus).also(exportPackets::add)
        }
    }
    override fun classifyAddressCandidate(address: ByteArray) = if (address.contentEquals(syntheticReceiveAddress()))
        addressClassification() else addressClassification(category = 4)
    override fun verifyAddress(handle: ByteArray, address: ByteArray): ByteArray {
        addressVerifications++
        addressReferences.add(handle); addressReferences.add(address)
        afterAddress?.invoke()
        val state = when (addressVerdict) { 2 -> 2; 4 -> 3; else -> 1 }
        return addressPacketOverride?.copyOf() ?: addressVerificationPacket(address, addressVerdict, state)
    }
    override fun beginReviewScan(): ByteArray {
        scans++
        val handle = ByteArray(32) { scans.toByte() }
        activeScan = handle.copyOf()
        val result = scanPacketOverride?.copyOf() ?: ByteBuffer.allocate(44)
            .putInt(0).put(handle).putInt(scanLifetimeKind).putInt(scanRemainingMs).array()
        afterScan?.invoke()
        if (scanThrows) throw VaultFailure(VaultFailureCode.NATIVE)
        return result.also { secretReferences.add(it) }
    }

    override fun beginMultipleRecipientReviewScan(): ByteArray {
        multipleRecipientScans++
        return beginReviewScan()
    }
    override fun beginIndependentBatchReviewScan(): ByteArray {
        independentBatchScans++
        return beginReviewScan()
    }
    override fun cancelHandle(handle: ByteArray): Int {
        cancelledHandles.add(handle.copyOf())
        if (cancelThrows) throw IllegalStateException()
        if (cancelStatus != 0) return cancelStatus
        if (activeScan?.contentEquals(handle) != true) return 2
        activeScan = null
        return 0
    }
    override fun finish(lease: ByteArray, payload: ByteArray): ByteArray {
        signatures++
        afterSigning?.invoke()
        return packet(signResponseOverride ?: byteArrayOf(0xa1.toByte(), 0x02), signingStatus).also(signPackets::add)
    }
    override fun spendReview(handle: ByteArray): ByteArray {
        spendReviews++
        if (enforceViewingForReviews && !viewingReady) return packet(byteArrayOf(), 14)
        return packet(ByteArray(224) { 3 } + "{\"schema_version\":2}".encodeToByteArray())
    }
    override fun spendFinish(lease: ByteArray, payload: ByteBuffer): ByteArray {
        spendSignatures++
        spendBuffersWereDirect = spendBuffersWereDirect && payload.isDirect
        val bytes = ByteArray(payload.remaining()).also(payload::get)
        assert(bytes.contentEquals(expected))
        spendBuffers.add(payload)
        return packet(
            spendResponseOverride ?: byteArrayOf(0xa1.toByte(), 0x03),
            spendSigningStatus,
        ).also(spendSignPackets::add)
    }
    var roundFinishes = 0
    var afterRoundFinish: (() -> Unit)? = null
    val roundPackets = mutableListOf<ByteArray>()
    val roundConceals = mutableListOf<ByteArray>()
    val roundTerminations = mutableListOf<ByteArray>()
    val roundRollbacks = mutableListOf<ByteArray>()
    override fun roundFinish(lease: ByteArray, terminal: ByteArray, payload: ByteBuffer): ByteArray {
        roundFinishes++
        spendBuffersWereDirect = spendBuffersWereDirect && payload.isDirect
        val bytes = ByteArray(payload.remaining()).also(payload::get)
        assert(bytes.contentEquals(expected))
        bytes.fill(0)
        spendBuffers.add(payload)
        val result = packet(ByteArray(64) { 9 } + ByteBuffer.allocate(8)
            .putInt(AndroidQrLifetime.TIMED_TAG).putInt(60_000).array())
        roundPackets.add(result)
        afterRoundFinish?.invoke()
        return result
    }
    override fun roundConceal(requestRetire: ByteArray): Int {
        roundConceals.add(requestRetire.copyOf())
        return 0
    }
    override fun roundTerminate(terminal: ByteArray): Int {
        roundTerminations.add(terminal.copyOf())
        return 0
    }
    override fun roundRollback(lease: ByteArray): ByteArray {
        roundRollbacks.add(lease.copyOf())
        return ByteBuffer.allocate(12)
            .putInt(0)
            .putInt(AndroidQrLifetime.TIMED_TAG)
            .putInt(120_000)
            .array()
    }
    override fun linkedTexReview(handle: ByteArray): ByteArray {
        linkedTexReviews++
        if (enforceViewingForReviews && !viewingReady) return packet(byteArrayOf(), 14)
        return spendReview(handle)
    }
    override fun linkedTexFinish(lease: ByteArray, payload: ByteBuffer): ByteArray {
        linkedTexSignatures++
        return spendFinish(lease, payload)
    }
    override fun transparentOperationReview(handle: ByteArray): ByteArray {
        transparentOperationReviews++
        return linkedTexReview(handle)
    }
    override fun transparentOperationFinish(lease: ByteArray, payload: ByteBuffer): ByteArray {
        transparentOperationSignatures++
        return linkedTexFinish(lease, payload)
    }
    var viewingReady = false
    var viewingPrepares = 0
    var viewingInvalidates = 0
    val viewingInvalidateStatuses = ArrayDeque<Int>()
    var passphrasePrepares = 0
    var passphrasePrepareStatus = 0
    var passphraseBufferWasDirect = true
    override fun viewingInstallBegin() = packet(ByteArray(32) { 0x55 })
    override fun viewingInstallPrepare(token: ByteArray, payload: ByteBuffer): Int {
        viewingPrepares++
        return 0
    }
    override fun viewingInstallCommit(token: ByteArray): Int { viewingReady = true; return 0 }
    override fun viewingInstallCancel(token: ByteArray): Int = 0
    override fun viewingInvalidate(): Int {
        viewingInvalidates++
        val status = viewingInvalidateStatuses.removeFirstOrNull() ?: 0
        if (status == 0) viewingReady = false
        return status
    }
    override fun viewingStatus(): Int = if (viewingReady) 0 else 14
    override fun passphrasePrepare(token: ByteArray, payload: ByteBuffer): Int {
        passphrasePrepares++
        passphraseBufferWasDirect = passphraseBufferWasDirect && payload.isDirect
        secretReferences.add(ByteArray(payload.remaining()).also(payload::get))
        return passphrasePrepareStatus
    }
    private fun packet(bytes: ByteArray, code: Int = 0) =
        ByteBuffer.allocate(4 + bytes.size).putInt(code).put(bytes).array()
}

class VaultStoreTest {
    @get:Rule val temporary = TemporaryFolder()

    private class Fixture(path: Path, val blobs: VaultBlobs = jvmVaultBlobs(path)) {
        val keys = SyntheticVaultKeys()
        val native = SyntheticVaultNative()
        val expectations = SyntheticVaultExpectations()
        val pending = MemoryVaultPendingCreations()
        val store = AndroidVaultStore(keys, blobs, native, expectations, AndroidVaultStorageGate().reserveOwner(), pending)
        val lifetime = AndroidVaultLifetime().also { it.resume() }
        var ticket = lifetime.reserve()

        fun create() {
            store.prepareCreation(AndroidVaultProfile.STRONGBOX).use { creation ->
                creation.confirmAndPersist(creation.cipher, ByteArray(32), ByteArray(6), lifetime, ticket)
            }
        }
    }

    private fun fixture() = Fixture(temporary.newFolder().toPath())

    @Test fun restoredDraftCompletesWithoutBackupConfirmationAndPersists() {
        val f = fixture()
        f.store.prepareCreation(AndroidVaultProfile.STRONGBOX).use { creation ->
            creation.completeRestoreAndPersist(
                creation.cipher,
                ByteArray(32) { 7 },
                f.lifetime,
                f.ticket,
                null,
            ).fill(0)
        }
        assertEquals(1, f.native.restores)
        assertEquals(0, f.native.confirmations)
        assertTrue(f.blobs.contains())
        assertTrue(f.native.secretReferences.all { bytes -> bytes.all { it == 0.toByte() } })
    }

    private class FixedVaultBlobs(var record: ByteArray) : VaultBlobs {
        override fun contains() = true
        override fun read() = record.copyOf()
        override fun commitNew(record: ByteArray) { error("Phrase compatibility never writes storage") }
    }

    private fun encryptedRecord(
        form: AndroidVaultStorageForm,
        key: javax.crypto.SecretKey,
        payload: ByteArray,
    ): ByteArray {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key)
        cipher.updateAAD(VaultEnvelope.aad(form))
        val encrypted = cipher.doFinal(payload)
        return try {
            VaultEnvelope.encrypted(form.profile, cipher.iv, encrypted).use { envelope ->
                envelope.encode().also { it[9] = form.version.toByte() }
            }
        } finally { encrypted.fill(0) }
    }

    @Test fun onlyCentralProtectedRecordValidationCanClassifyCustodyCorruption() {
        for (status in listOf(1, 9)) {
            val f = fixture()
            f.create()
            f.native.validationStatus = status
            val reads = listOf<() -> AndroidVaultStore.Read>(
                { f.store.prepareSigning(ByteArray(32) { 1 }) },
                { f.store.preparePhraseReveal(ByteArray(32) { 7 }) },
                { f.store.prepareSigning(ByteArray(32) { 7 }) },
            )
            for (prepare in reads) {
                prepare().use { read ->
                    fails(if (status == 1) VaultFailureCode.CUSTODY_CORRUPT else VaultFailureCode.NATIVE) {
                        read.finish(read.cipher, f.lifetime, f.ticket)
                    }
                }
            }
            assertEquals(0, f.native.signatures)
            assertEquals(0, f.native.signatures)
            assertEquals(0, f.native.scans)
            assertEquals(0, f.native.phraseReveals)
            assertEquals(0, f.native.addressVerifications)
            assertEquals(0, f.keys.deleted)
        }
    }

    @Test fun signingDerivationFailureDoesNotChangeCanonicalRecoveryWords() {
        for (status in listOf(11, 12)) {
            val f = fixture()
            f.create()
            f.native.networkStatus = status
            val reads = listOf<() -> AndroidVaultStore.Read>(
                { f.store.prepareSigning(ByteArray(32) { 1 }) },
                { f.store.prepareSigning(ByteArray(32) { 7 }) },
            )
            for (prepare in reads) {
                prepare().use { read ->
                    fails(VaultFailureCode.NETWORK_MISMATCH) { read.finish(read.cipher, f.lifetime, f.ticket) }
                }
            }
            assertEquals(0, f.native.signatures)
            assertEquals(0, f.native.signatures)
            assertEquals(0, f.native.scans)
            assertEquals(0, f.native.addressVerifications)
            // Phrase viewing validates integrity only and remains available.
            f.store.preparePhraseReveal(ByteArray(32) { 7 }).use { read ->
                read.finish(read.cipher, f.lifetime, f.ticket).fill(0)
            }
            assertEquals(1, f.native.phraseReveals)
            assertEquals(0, f.keys.deleted)
            assertTrue(f.blobs.contains())
            assertTrue(f.native.secretReferences.all { it.all { byte -> byte == 0.toByte() } })
        }
    }

    @Test fun phraseAndSigningReadTheSameCanonicalRecordWithoutRewriting() {
        val form = AndroidVaultStorageForm.bound(AndroidVaultProfile.STRONGBOX, VaultNetwork.MAINNET)
        val keys = SyntheticVaultKeys()
        val key = keys.generate(form.profile).key
        keys.exactForm = form
        val native = SyntheticVaultNative()
        val record = encryptedRecord(form, key, native.expected)
        val blobs = FixedVaultBlobs(record.copyOf())
        val expectations = SyntheticVaultExpectations().apply { this.form = form }
        val store = AndroidVaultStore(keys, blobs, native, expectations,
            AndroidVaultStorageGate().reserveOwner())
        val lifetime = AndroidVaultLifetime().also { it.resume() }
        val ticket = lifetime.reserve()

        store.preparePhraseReveal(ByteArray(32) { 7 }).use { read ->
            read.finish(read.cipher, lifetime, ticket).fill(0)
        }
        assertEquals(1, native.phraseReveals)
        assertEquals(0, native.networkChecks)
        assertArrayEquals(record, blobs.record)
        assertEquals(form, expectations.form)
        store.prepareSigning(ByteArray(32) { 1 }).use { read ->
            read.finish(read.cipher, lifetime, ticket).fill(0)
        }
        assertEquals(1, native.signatures)
        blobs.record.fill(0)
        record.fill(0)
    }

    @Test fun phraseRejectsAmbiguousAliasesAndFormChangesBeforeNativeUse() {
        val form = AndroidVaultStorageForm.bound(AndroidVaultProfile.STRONGBOX, VaultNetwork.MAINNET)
        val keys = SyntheticVaultKeys()
        val key = keys.generate(form.profile).key
        keys.exactForm = form
        val native = SyntheticVaultNative()
        val record = encryptedRecord(form, key, native.expected)
        val expectations = SyntheticVaultExpectations().apply { this.form = form }
        val store = AndroidVaultStore(keys, FixedVaultBlobs(record), native, expectations,
            AndroidVaultStorageGate().reserveOwner())
        val lifetime = AndroidVaultLifetime().also { it.resume() }
        val ticket = lifetime.reserve()

        keys.ambiguous = true
        fails(VaultFailureCode.CUSTODY_CORRUPT) { store.preparePhraseReveal(ByteArray(32) { 7 }) }
        keys.ambiguous = false
        store.preparePhraseReveal(ByteArray(32) { 7 }).use { read ->
            expectations.form = AndroidVaultStorageForm.bound(form.profile, VaultNetwork.TESTNET)
            fails(VaultFailureCode.CUSTODY_CORRUPT) { read.finish(read.cipher, lifetime, ticket) }
        }
        assertEquals(0, native.phraseReveals)
        record.fill(0)
    }

    @Test fun nativeMismatchStatusFromAConsumerIsTypedAndNeverCustodyCorrupt() {
        for (status in listOf(11, 12)) {
            val f = fixture()
            f.create()
            f.native.signingStatus = status
            f.store.prepareSigning(ByteArray(32) { 1 }).use { read ->
                fails(VaultFailureCode.NETWORK_MISMATCH) { read.finish(read.cipher, f.lifetime, f.ticket) }
            }
            assertEquals(0, f.keys.deleted)
        }
    }

    @Test fun selectedViewingContextUnavailableOrStaleIsNotClassifiedAsCustodyCorruption() {
        for (status in listOf(14, 15)) {
            val f = fixture()
            f.create()
            f.native.signingStatus = status
            f.store.prepareSigning(ByteArray(32) { 1 }).use { read ->
                fails(VaultFailureCode.UNAVAILABLE) { read.finish(read.cipher, f.lifetime, f.ticket) }
            }
            assertEquals(1, f.native.signatures)
            assertEquals(0, f.keys.deleted)
            assertTrue(f.blobs.contains())
            assertTrue(f.native.secretReferences.all { it.all { byte -> byte == 0.toByte() } })
        }
    }

    @Test fun unboundOrForeignExpectationBlocksReadAndCreationBeforeAuthentication() {
        val f = fixture()
        f.create()
        val references = f.native.secretReferences.size
        f.expectations.readFailure = VaultFailureCode.NETWORK_MISMATCH
        fails(VaultFailureCode.NETWORK_MISMATCH) { f.store.prepareSigning(ByteArray(32) { 1 }) }
        fails(VaultFailureCode.NETWORK_MISMATCH) { f.store.preparePhraseReveal(ByteArray(32) { 7 }) }
        fails(VaultFailureCode.NETWORK_MISMATCH) { f.store.prepareSigning(ByteArray(32) { 7 }) }
        fails(VaultFailureCode.NETWORK_MISMATCH) { f.store.prepareCreation(AndroidVaultProfile.STRONGBOX) }
        assertEquals(references, f.native.secretReferences.size)
        // Only creation checked the network; refused reads never decrypted.
        assertEquals(1, f.native.networkChecks)
        assertEquals(0, f.keys.deleted)
        assertTrue(f.blobs.contains())
    }

    @Test fun oneCustodyAadOpensTheSameRecordAndRejectsAnotherDomain() {
        for (profile in AndroidVaultProfile.entries) {
            val mainnet = VaultEnvelope.aad(profile, VaultNetwork.MAINNET)
            val testnet = VaultEnvelope.aad(profile, VaultNetwork.TESTNET)
            assertFalse(mainnet.contentEquals(testnet))
            assertEquals(2.toByte(), mainnet[9])
            assertEquals(1.toByte(), mainnet[11])
            assertEquals(2.toByte(), testnet[11])
            assertTrue(String(mainnet, 12, mainnet.size - 12, Charsets.UTF_8).endsWith("/mainnet/0"))
        }
        // Both transaction networks use this same canonical custody domain.
        val path = temporary.newFolder().toPath()
        val keys = SyntheticVaultKeys()
        val blobs = jvmVaultBlobs(path)
        val expectations = SyntheticVaultExpectations(network = VaultNetwork.MAINNET)
        val lifetime = AndroidVaultLifetime().also { it.resume() }
        val ticket = lifetime.reserve()
        val mainnet = AndroidVaultStore(keys, blobs, SyntheticVaultNative(), expectations, AndroidVaultStorageGate().reserveOwner())
        mainnet.prepareCreation(AndroidVaultProfile.STRONGBOX).use { creation ->
            creation.confirmAndPersist(creation.cipher, ByteArray(32), ByteArray(6), lifetime, ticket)
        }
        val native = SyntheticVaultNative()
        val testnet = AndroidVaultStore(keys, blobs, native, expectations, AndroidVaultStorageGate().reserveOwner())
        testnet.prepareSigning(ByteArray(32) { 1 }).use { read -> read.finish(read.cipher, lifetime, ticket).fill(0) }
        assertEquals(1, native.signatures)
        val foreign = encryptedRecord(AndroidVaultStorageForm.bound(AndroidVaultProfile.STRONGBOX, VaultNetwork.TESTNET), keys.load().key, native.expected)
        val rejected = AndroidVaultStore(keys, FixedVaultBlobs(foreign), native, expectations, AndroidVaultStorageGate().reserveOwner())
        rejected.prepareSigning(ByteArray(32) { 1 }).use { read ->
            fails(VaultFailureCode.CUSTODY_CORRUPT) { read.finish(read.cipher, lifetime, ticket) }
        }
        assertEquals(1, native.signatures)
        val same = SyntheticVaultNative()
        AndroidVaultStore(keys, blobs, same, expectations, AndroidVaultStorageGate().reserveOwner())
            .prepareSigning(ByteArray(32) { 1 }).use { read -> read.finish(read.cipher, lifetime, ticket).fill(0) }
        assertEquals(1, same.signatures)
    }

    @Test fun rejectedPurposeOutputNeverBecomesAStoredKeyFault() {
        val f = fixture()
        f.create()
        f.native.signingStatus = 1
        f.store.prepareSigning(ByteArray(32) { 1 }).use { read ->
            fails(VaultFailureCode.NATIVE) { read.finish(read.cipher, f.lifetime, f.ticket) }
        }
        f.native.signingStatus = 1
        f.store.prepareSigning(ByteArray(32) { 7 }).use { read ->
            fails(VaultFailureCode.NATIVE) { read.finish(read.cipher, f.lifetime, f.ticket) }
        }
        assertEquals(2, f.native.signatures)
        assertEquals(0, f.native.addressVerifications)
        assertEquals(0, f.keys.deleted)
        assertTrue(f.native.secretReferences.all { it.all { byte -> byte == 0.toByte() } })
    }

    @Test fun failedExpectationCommitPreservesPublishedCustodyAndRefusesReplacement() {
        for (afterWrite in listOf(false, true)) {
            val f = fixture()
            f.expectations.commitFailure = !afterWrite
            f.expectations.failAfterWrite = afterWrite
            fails(VaultFailureCode.STORAGE) { f.create() }
            assertTrue(f.blobs.contains())
            assertNotNull(f.keys.current)
            assertEquals(0, f.keys.deleted)
            fails(VaultFailureCode.ALREADY_EXISTS) { f.store.prepareCreation(AndroidVaultProfile.TEE) }
            if (!afterWrite) fails(VaultFailureCode.CUSTODY_MISSING) { f.store.prepareSigning(ByteArray(32) { 1 }) }
            assertEquals(0, f.native.signatures)
        }
    }

    @Test fun badOrChangedExpectationBlocksProtectedReadBeforeNativeUse() {
        val f = fixture()
        f.create()
        val original = f.blobs.read()
        for (code in listOf(VaultFailureCode.CORRUPT, VaultFailureCode.UNAVAILABLE)) {
            f.expectations.readFailure = code
            fails(if (code == VaultFailureCode.CORRUPT) VaultFailureCode.CUSTODY_CORRUPT else code) { f.store.prepareSigning(ByteArray(32) { 1 }) }
            fails(code) { f.store.prepareCreation(AndroidVaultProfile.STRONGBOX) }
        }
        f.expectations.readFailure = null
        f.expectations.profile = AndroidVaultProfile.TEE
        fails(VaultFailureCode.CUSTODY_CORRUPT) { f.store.prepareSigning(ByteArray(32) { 1 }) }
        f.expectations.profile = AndroidVaultProfile.STRONGBOX
        f.store.prepareSigning(ByteArray(32) { 1 }).use { read ->
            f.expectations.profile = null
            fails(VaultFailureCode.CUSTODY_CORRUPT) { read.finish(read.cipher, f.lifetime, f.ticket) }
        }
        assertArrayEquals(original, f.blobs.read())
        assertEquals(0, f.native.signatures)
        assertEquals(0, f.keys.deleted)
    }

    private fun fails(code: VaultFailureCode, body: () -> Unit) {
        try { body(); fail("Expected stable failure $code") }
        catch (failure: VaultFailure) { assertEquals(code, failure.code) }
    }

    @Test fun exactMeasuredProfileRejectsDowngradeAndAuthenticationReuse() {
        val good = SyntheticVaultKeys.observation()
        assertTrue(AndroidVaultPolicy.accepts(AndroidVaultProfile.STRONGBOX, good))
        assertTrue(
            AndroidVaultPolicy.accepts(
                AndroidVaultProfile.STRONGBOX,
                good.copy(authenticationValiditySeconds = 0),
            ),
        )
        assertFalse(isPerUseAuthenticationValidity(null))
        val rejected = listOf(
            good.copy(apiLevel = 30), good.copy(securityLevel = 0), good.copy(securityLevel = -1),
            good.copy(securityLevel = 1), good.copy(keySize = 128), good.copy(purposes = 1),
            good.copy(blockModes = setOf("CBC")), good.copy(encryptionPaddings = setOf("PKCS7Padding")),
            good.copy(generated = false), good.copy(nonExportable = false),
            good.copy(authenticationRequired = false), good.copy(authenticationTypes = 2),
            good.copy(authenticationValiditySeconds = -2), good.copy(authenticationValiditySeconds = 30),
            good.copy(hardwareAuthentication = false), good.copy(onBodyReuse = true),
        )
        rejected.forEach { assertFalse(AndroidVaultPolicy.accepts(AndroidVaultProfile.STRONGBOX, it)) }
        assertTrue(AndroidVaultPolicy.accepts(AndroidVaultProfile.TEE, good.copy(securityLevel = 1)))
        assertFalse(AndroidVaultPolicy.accepts(AndroidVaultProfile.TEE, good))
    }

    @Test fun roundTripPersistsOnlyAuthenticatedCiphertextAndWipesOwnedPlaintext() {
        val f = fixture()
        f.create()
        val record = f.blobs.read()
        assertEquals(VaultEnvelope.BYTES, record.size)
        assertFalse(record.asList().windowed(80).any { it == f.native.expected.asList() })
        f.store.prepareSigning(ByteArray(32) { 1 }).use { read ->
            assertArrayEquals(byteArrayOf(0xa1.toByte(), 0x02), read.finish(read.cipher, f.lifetime, f.ticket))
            fails(VaultFailureCode.CANCELLED) { read.finish(read.cipher, f.lifetime, f.ticket) }
        }
        val lease = ByteArray(32) { 9 }
        f.store.prepareSigning(lease).use { read ->
            assertArrayEquals(byteArrayOf(0xa1.toByte(), 0x02), read.finish(read.cipher, f.lifetime, f.ticket))
        }
        assertEquals(2, f.native.signatures)
                                assertTrue(f.native.secretReferences.all { bytes -> bytes.all { it == 0.toByte() } })
        assertTrue(lease.all { it == 9.toByte() })
        assertEquals(0, f.keys.deleted)
    }

    @Test fun sharedSpendUsesPurposeBoundDirectBuffersAndWipesPlaintext() {
        val f = fixture()
        f.create()
        val lease = ByteArray(32) { 8 }
        f.store.prepareSharedSpendSigning(lease).use { read ->
            assertArrayEquals(byteArrayOf(0xa1.toByte(), 0x03), read.finish(read.cipher, f.lifetime, f.ticket))
        }
        assertEquals(0, f.native.spendReviews)
        assertEquals(1, f.native.spendSignatures)
        assertTrue(f.native.spendBuffersWereDirect)
        assertTrue(f.native.spendBuffers.all { buffer ->
            val bytes = ByteArray(buffer.capacity())
            val copy = buffer.duplicate()
            copy.clear()
            copy.get(bytes)
            bytes.all { it == 0.toByte() }
        })
        assertTrue(f.native.secretReferences.all { bytes -> bytes.all { it == 0.toByte() } })
        assertTrue(lease.all { it == 8.toByte() })
    }

    @Test fun linkedTexReviewAndSigningUseDistinctPurposeBoundDirectBuffers() {
        val f = fixture()
        f.create()
        val lease = ByteArray(32) { 8 }
        f.store.prepareLinkedTexSigning(lease).use { read ->
            assertArrayEquals(byteArrayOf(0xa1.toByte(), 0x03), read.finish(read.cipher, f.lifetime, f.ticket))
        }
        assertEquals(0, f.native.linkedTexReviews)
        assertEquals(1, f.native.linkedTexSignatures)
        assertEquals(0, f.native.spendReviews)
        assertEquals(1, f.native.spendSignatures)
        assertTrue(f.native.spendBuffersWereDirect)
        assertTrue(f.native.spendBuffers.all { buffer ->
            val bytes = ByteArray(buffer.capacity())
            buffer.duplicate().apply { clear() }.get(bytes)
            bytes.all { it == 0.toByte() }
        })
        assertTrue(f.native.secretReferences.all { bytes -> bytes.all { it == 0.toByte() } })
        assertTrue(lease.all { it == 8.toByte() })
    }

    @Test fun sharedSpendSigningAcceptsBoundedLargeResponsesAndKeepsLegacyLimit() {
        val responses = listOf(
            canonicalSharedSpendResponse(3),
            canonicalSharedSpendResponse(11),
            ByteArray(64 * 1024) { ((it % 251) + 1).toByte() },
        )
        assertTrue(responses[0].size > 1536)
        assertTrue(responses[1].size > 1536)
        for (response in responses) {
            val f = fixture()
            f.create()
            f.native.spendResponseOverride = response
            val lease = ByteArray(32) { 8 }
            f.store.prepareSharedSpendSigning(lease).use { read ->
                val result = read.finish(read.cipher, f.lifetime, f.ticket)
                assertArrayEquals(response, result)
                result.fill(0)
            }
            assertTrue(f.native.spendSignPackets.single().all { it == 0.toByte() })
            assertTrue(f.native.spendBuffers.single().let { buffer ->
                val bytes = ByteArray(buffer.capacity())
                buffer.duplicate().apply { clear() }.get(bytes)
                bytes.all { it == 0.toByte() }
            })
            assertTrue(f.native.secretReferences.all { bytes -> bytes.all { it == 0.toByte() } })
            assertTrue(lease.all { it == 8.toByte() })
        }

        val legacy = fixture()
        legacy.create()
        legacy.native.signResponseOverride = ByteArray(1537) { 7 }
        legacy.store.prepareSigning(ByteArray(32) { 9 }).use { read ->
            fails(VaultFailureCode.NATIVE) {
                read.finish(read.cipher, legacy.lifetime, legacy.ticket)
            }
        }
        assertTrue(legacy.native.signPackets.single().all { it == 0.toByte() })
    }

    @Test fun sharedSpendSigningRejectsExcessAndNativeErrorsAndWipesOwnedBuffers() {
        for ((size, status) in listOf((64 * 1024 + 1) to 0, 2048 to 1)) {
            val f = fixture()
            f.create()
            f.native.spendResponseOverride = ByteArray(size) { 5 }
            f.native.spendSigningStatus = status
            val lease = ByteArray(32) { 8 }
            f.store.prepareSharedSpendSigning(lease).use { read ->
                fails(VaultFailureCode.NATIVE) {
                    read.finish(read.cipher, f.lifetime, f.ticket)
                }
            }
            assertTrue(f.native.spendSignPackets.single().all { it == 0.toByte() })
            assertTrue(f.native.spendBuffers.single().let { buffer ->
                val bytes = ByteArray(buffer.capacity())
                buffer.duplicate().apply { clear() }.get(bytes)
                bytes.all { it == 0.toByte() }
            })
            assertTrue(f.native.secretReferences.all { bytes -> bytes.all { it == 0.toByte() } })
            assertTrue(lease.all { it == 8.toByte() })
        }
    }

    @Test fun selectedContextStaleIsUnavailableForEverySigningRoute() {
        data class Route(
            val prepare: (Fixture, ByteArray) -> AndroidVaultStore.Read,
            val makeStale: (SyntheticVaultNative) -> Unit,
        )
        val routes = listOf(
            Route({ f, lease -> f.store.prepareSigning(lease) }, { it.signingStatus = 15 }),
            Route({ f, lease -> f.store.prepareSharedSpendSigning(lease) }, { it.spendSigningStatus = 15 }),
            Route({ f, lease -> f.store.prepareLinkedTexSigning(lease) }, { it.spendSigningStatus = 15 }),
            Route({ f, lease -> f.store.prepareTransparentOperationSigning(lease) }, { it.spendSigningStatus = 15 }),
        )
        routes.forEach { route ->
            val f = fixture()
            f.create()
            route.makeStale(f.native)
            val lease = ByteArray(32) { 8 }
            route.prepare(f, lease).use { read ->
                fails(VaultFailureCode.UNAVAILABLE) {
                    read.finish(read.cipher, f.lifetime, f.ticket)
                }
            }
            assertTrue(lease.all { it == 8.toByte() })
            assertTrue(f.native.secretReferences.all { bytes -> bytes.all { it == 0.toByte() } })
            assertTrue(f.native.signPackets.all { packet -> packet.all { it == 0.toByte() } })
            assertTrue(f.native.spendSignPackets.all { packet -> packet.all { it == 0.toByte() } })
        }
    }

    @Test fun existingRecordOrOrphanKeyBlocksCreationWithoutDeletingAnything() {
        val f = fixture()
        f.create()
        val original = f.blobs.read()
        fails(VaultFailureCode.ALREADY_EXISTS) { f.store.prepareCreation(AndroidVaultProfile.TEE) }
        assertArrayEquals(original, f.blobs.read())
        assertEquals(0, f.keys.deleted)
        f.keys.current = null
        fails(VaultFailureCode.CUSTODY_MISSING) { f.store.prepareSigning(ByteArray(32) { 1 }) }
        fails(VaultFailureCode.ALREADY_EXISTS) { f.store.prepareCreation(AndroidVaultProfile.STRONGBOX) }
        val keyOnly = fixture()
        keyOnly.keys.generate(AndroidVaultProfile.STRONGBOX)
        fails(VaultFailureCode.ALREADY_EXISTS) { keyOnly.store.prepareCreation(AndroidVaultProfile.STRONGBOX) }
        assertEquals(0, keyOnly.keys.deleted)
    }

    @Test fun preparedJournalIsDurableBeforeWrappingKeyGeneration() {
        val f = fixture()
        f.keys.beforeGenerate = {
            assertEquals(VaultPendingCreationState.PREPARED, f.pending.read()?.state)
            assertFalse(f.blobs.contains())
            assertNull(f.expectations.profile)
        }
        f.store.prepareCreation(AndroidVaultProfile.STRONGBOX).close()
        assertNull(f.pending.read())
        assertFalse(f.keys.contains())
    }

    @Test fun pendingCreationCodecRejectsEveryAuthenticatedFieldMutation() {
        val prepared = VaultPendingCreationCodec.prepared(
            AndroidVaultProfile.STRONGBOX, VaultNetwork.MAINNET, ByteArray(32) { (it + 1).toByte() },
        )
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        val key = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
        cipher.init(Cipher.ENCRYPT_MODE, key)
        cipher.updateAAD(VaultEnvelope.aad(prepared.form))
        val encrypted = cipher.doFinal(ByteArray(VaultEnvelope.PLAINTEXT_BYTES))
        val record = VaultEnvelope.encrypted(prepared.form.profile, cipher.iv, encrypted).use { it.encode() }
        val authorized = VaultPendingCreationCodec.authorized(
            prepared, record, VaultExpectationCodec.encode(prepared.form.profile, VaultNetwork.MAINNET),
        )
        for (value in listOf(prepared, authorized)) {
            val encoded = VaultPendingCreationCodec.encode(value)
            assertEquals(VaultPendingCreationCodec.BYTES, encoded.size)
            assertEquals(value.state, VaultPendingCreationCodec.decode(encoded).state)
            for (index in listOf(0, 9, 10, 11, 16, 55, 96, encoded.lastIndex)) {
                val corrupt = encoded.copyOf().also { it[index] = (it[index].toInt() xor 1).toByte() }
                fails(VaultFailureCode.CORRUPT) { VaultPendingCreationCodec.decode(corrupt) }
            }
        }
        encrypted.fill(0); record.fill(0)
    }

    @Test fun filePendingCreationPublishesPreparedWithoutReplacementAndAtomicallyAuthorizes() {
        val directory = temporary.newFolder().toPath()
        val syncs = mutableListOf<Path>()
        val pending = FileVaultPendingCreations(
            directory,
            { source, target -> Files.createLink(target, source) },
            { syncs.add(it) },
            { path, size ->
                val attributes = Files.readAttributes(path, java.nio.file.attribute.BasicFileAttributes::class.java)
                if (!attributes.isRegularFile || attributes.size() != size) throw VaultFailure(VaultFailureCode.CORRUPT)
            },
            ::validateIncompleteJvmVaultTemporary,
            ::inspectIncompleteJvmVaultTemporary,
            ::requireCurrentJvmVaultTemporary,
        )
        val prepared = pending.prepare(AndroidVaultProfile.STRONGBOX, VaultNetwork.MAINNET)
        assertEquals(VaultPendingCreationState.PREPARED, pending.read()!!.state)
        fails(VaultFailureCode.STORAGE) {
            pending.prepare(AndroidVaultProfile.STRONGBOX, VaultNetwork.MAINNET)
        }
        assertTrue(pending.read()!!.sameTransaction(prepared))

        val key = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
        val record = encryptedRecord(prepared.form, key, ByteArray(VaultEnvelope.PLAINTEXT_BYTES))
        val marker = VaultExpectationCodec.encode(prepared.form.profile, VaultNetwork.MAINNET)
        val authorized = pending.authorize(prepared, record, marker)
        assertEquals(VaultPendingCreationState.AUTHORIZED, pending.read()!!.state)
        assertArrayEquals(record, pending.read()!!.record)
        pending.deleteExact(authorized)
        assertNull(pending.read())
        assertEquals(3, syncs.size)
    }

    @Test fun pendingCreationInodeIsPrivateBeforeItsFirstWriteEvenWhenWritingFails() {
        val directory = temporary.newFolder().toPath()
        val target = orphanPreparePath(directory)
        try {
            withNewPrivatePendingCreationFile(target) {
                val mode = (Files.getAttribute(target, "unix:mode", java.nio.file.LinkOption.NOFOLLOW_LINKS) as Number).toInt()
                assertEquals(0, mode and 0x3F)
                throw java.io.IOException("interrupted before first write")
            }
            fail("Expected interrupted write")
        } catch (_: java.io.IOException) { }
        assertTrue(Files.exists(target, java.nio.file.LinkOption.NOFOLLOW_LINKS))
        assertEquals(0L, Files.size(target))
        val mode = (Files.getAttribute(target, "unix:mode", java.nio.file.LinkOption.NOFOLLOW_LINKS) as Number).toInt()
        assertEquals(0, mode and 0x3F)
    }

    @Test fun orphanPrepareRecoveryPreclassifiesAndRemovesOnlyExactPrivateCandidates() {
        val directory = temporary.newFolder().toPath()
        val candidates = listOf(
            orphanPreparePath(directory, '1') to ByteArray(0),
            orphanPreparePath(directory, '2') to ByteArray(23) { 2 },
            orphanPreparePath(directory, '3') to ByteArray(VaultPendingCreationCodec.BYTES) { 3 },
        )
        candidates.forEach { (path, bytes) -> writePrivate(path, bytes) }
        val neighbor = directory.resolve("vault.bin").also { Files.write(it, byteArrayOf(9, 8, 7)) }
        val inspected = mutableListOf<ByteArray>()
        var syncs = 0
        val pending = jvmPendingCreations(directory, { syncs++ }, { path, maximum ->
            inspectIncompleteJvmVaultTemporary(path, maximum).also { inspected += it.bytes }
        })

        pending.reconcileOrphanedPrepareTemporaries()

        candidates.forEach { (path, _) -> assertFalse(Files.exists(path, java.nio.file.LinkOption.NOFOLLOW_LINKS)) }
        assertArrayEquals(byteArrayOf(9, 8, 7), Files.readAllBytes(neighbor))
        assertEquals(1, syncs)
        assertTrue(inspected.all { bytes -> bytes.all { it == 0.toByte() } })
    }

    @Test fun orphanPrepareRecoveryPreservesAllCandidatesWhenAnyEntryIsUnsafeOrAmbiguous() {
        val cases = listOf("uppercase", "update", "oversize", "symlink", "hardlink", "permissive")
        for (case in cases) {
            val directory = temporary.newFolder().toPath()
            val safe = orphanPreparePath(directory, '1').also { writePrivate(it, ByteArray(7) { 1 }) }
            val unsafe = when (case) {
                "uppercase" -> directory.resolve(".creation-${"A".repeat(64)}.prepare.tmp")
                    .also { writePrivate(it, ByteArray(1)) }
                "update" -> directory.resolve(".creation-${"2".repeat(64)}.update.tmp")
                    .also { writePrivate(it, ByteArray(1)) }
                "oversize" -> orphanPreparePath(directory, '2')
                    .also { writePrivate(it, ByteArray(VaultPendingCreationCodec.BYTES + 1)) }
                "symlink" -> orphanPreparePath(directory, '2').also { path ->
                    val target = directory.resolve("foreign").also { Files.write(it, byteArrayOf(4)) }
                    Files.createSymbolicLink(path, target.fileName)
                }
                "hardlink" -> orphanPreparePath(directory, '2').also { path ->
                    writePrivate(path, byteArrayOf(5))
                    Files.createLink(directory.resolve("alias"), path)
                }
                else -> orphanPreparePath(directory, '2').also { path ->
                    writePrivate(path, byteArrayOf(6))
                    Files.setPosixFilePermissions(path, java.nio.file.attribute.PosixFilePermissions.fromString("rw-r--r--"))
                }
            }

            fails(VaultFailureCode.STORAGE) { jvmPendingCreations(directory).reconcileOrphanedPrepareTemporaries() }

            assertTrue("$case safe candidate", Files.exists(safe, java.nio.file.LinkOption.NOFOLLOW_LINKS))
            assertTrue("$case unsafe candidate", Files.exists(unsafe, java.nio.file.LinkOption.NOFOLLOW_LINKS))
        }
    }

    @Test fun orphanPrepareRecoveryRejectsReplacementAndAJournalAppearingAfterClassification() {
        run {
            val directory = temporary.newFolder().toPath()
            val candidate = orphanPreparePath(directory).also { writePrivate(it, byteArrayOf(1)) }
            val pending = jvmPendingCreations(directory, requireCurrent = { path, inspection ->
                Files.delete(path)
                writePrivate(path, byteArrayOf(2))
                requireCurrentJvmVaultTemporary(path, inspection)
            })
            fails(VaultFailureCode.STORAGE) { pending.reconcileOrphanedPrepareTemporaries() }
            assertArrayEquals(byteArrayOf(2), Files.readAllBytes(candidate))
        }

        run {
            val directory = temporary.newFolder().toPath()
            val candidate = orphanPreparePath(directory).also { writePrivate(it, byteArrayOf(2)) }
            var inspections = 0
            val pending = jvmPendingCreations(directory, inspect = { path, maximum ->
                if (++inspections == 2) {
                    Files.setPosixFilePermissions(
                        path, java.nio.file.attribute.PosixFilePermissions.fromString("rw-r--r--"),
                    )
                }
                inspectIncompleteJvmVaultTemporary(path, maximum)
            })
            fails(VaultFailureCode.STORAGE) { pending.reconcileOrphanedPrepareTemporaries() }
            assertTrue(Files.exists(candidate, java.nio.file.LinkOption.NOFOLLOW_LINKS))
        }

        run {
            val directory = temporary.newFolder().toPath()
            val candidate = orphanPreparePath(directory).also { writePrivate(it, byteArrayOf(3)) }
            var published = false
            val pending = jvmPendingCreations(directory, inspect = { path, maximum ->
                inspectIncompleteJvmVaultTemporary(path, maximum).also {
                    if (!published) {
                        published = true
                        val value = VaultPendingCreationCodec.prepared(
                            AndroidVaultProfile.STRONGBOX, VaultNetwork.MAINNET, ByteArray(32) { 7 },
                        )
                        writePrivate(directory.resolve("vault.creation.pending"), VaultPendingCreationCodec.encode(value))
                    }
                }
            })
            fails(VaultFailureCode.STORAGE) { pending.reconcileOrphanedPrepareTemporaries() }
            assertTrue(Files.exists(candidate, java.nio.file.LinkOption.NOFOLLOW_LINKS))
            assertNotNull(pending.read())
        }
    }

    @Test fun orphanPrepareRecoveryIsBoundedAndMissingDirectoryIsANoop() {
        val missing = temporary.root.toPath().resolve("missing")
        assertFalse(FileVaultPendingCreations.hasReconciliationWork(missing))
        jvmPendingCreations(missing).reconcileOrphanedPrepareTemporaries()

        val directory = temporary.newFolder().toPath()
        val candidate = orphanPreparePath(directory).also { writePrivate(it, byteArrayOf(1)) }
        repeat(256) { Files.write(directory.resolve("neighbor-$it"), byteArrayOf()) }
        assertTrue(FileVaultPendingCreations.hasReconciliationWork(directory))
        fails(VaultFailureCode.STORAGE) { jvmPendingCreations(directory).reconcileOrphanedPrepareTemporaries() }
        assertTrue(Files.exists(candidate, java.nio.file.LinkOption.NOFOLLOW_LINKS))

        val candidateDirectory = temporary.newFolder().toPath()
        repeat(65) { index ->
            val id = index.toString(16).padStart(64, '0')
            writePrivate(candidateDirectory.resolve(".creation-$id.prepare.tmp"), byteArrayOf(index.toByte()))
        }
        fails(VaultFailureCode.STORAGE) {
            jvmPendingCreations(candidateDirectory).reconcileOrphanedPrepareTemporaries()
        }
        assertEquals(65, Files.list(candidateDirectory).use { it.count() })
    }

    @Test fun orphanPrepareRecoveryReportsDirectorySyncFailureAfterSafeRemoval() {
        val directory = temporary.newFolder().toPath()
        val candidate = orphanPreparePath(directory).also { writePrivate(it, byteArrayOf(1)) }
        val pending = jvmPendingCreations(directory, { throw java.io.IOException("fsync failed") })

        fails(VaultFailureCode.STORAGE) { pending.reconcileOrphanedPrepareTemporaries() }

        assertFalse(Files.exists(candidate, java.nio.file.LinkOption.NOFOLLOW_LINKS))
    }

    @Test fun failedOrphanClassificationCanBeCorrectedAndRetriedWithoutCreatingCustody() {
        val directory = temporary.newFolder().toPath()
        val orphan = orphanPreparePath(directory).also { path ->
            writePrivate(path, ByteArray(11) { 5 })
            Files.setPosixFilePermissions(path, java.nio.file.attribute.PosixFilePermissions.fromString("rw-r--r--"))
        }
        val keys = SyntheticVaultKeys()
        val pending = jvmPendingCreations(directory)
        val store = AndroidVaultStore(
            keys, jvmVaultBlobs(directory), SyntheticVaultNative(), SyntheticVaultExpectations(),
            AndroidVaultStorageGate().reserveOwner(), pending,
        )

        fails(VaultFailureCode.STORAGE) { store.prepareCreation(AndroidVaultProfile.STRONGBOX) }
        assertFalse(keys.contains())
        assertTrue(Files.exists(orphan, java.nio.file.LinkOption.NOFOLLOW_LINKS))

        restrictJvmVaultTemporary(orphan)
        store.prepareCreation(AndroidVaultProfile.STRONGBOX).close()
        assertFalse(Files.exists(orphan, java.nio.file.LinkOption.NOFOLLOW_LINKS))
        assertFalse(keys.contains())
        assertNull(pending.read())
    }

    @Test fun prepareRetryReapsExactOrphanBeforeCheckingCustodyState() {
        val directory = temporary.newFolder().toPath()
        val pending = jvmPendingCreations(directory)
        val orphan = orphanPreparePath(directory).also { writePrivate(it, ByteArray(17) { 4 }) }
        val keys = SyntheticVaultKeys()
        val blobs = jvmVaultBlobs(directory)
        val expectations = SyntheticVaultExpectations()
        val store = AndroidVaultStore(
            keys, blobs, SyntheticVaultNative(), expectations, AndroidVaultStorageGate().reserveOwner(), pending,
        )

        store.prepareCreation(AndroidVaultProfile.STRONGBOX).close()

        assertFalse(Files.exists(orphan, java.nio.file.LinkOption.NOFOLLOW_LINKS))
        assertFalse(keys.contains())
        assertNull(pending.read())

        val stale = orphanPreparePath(directory, '2').also { writePrivate(it, byteArrayOf(8)) }
        val key = keys.generate(AndroidVaultProfile.STRONGBOX)
        val record = encryptedRecord(
            AndroidVaultStorageForm.bound(AndroidVaultProfile.STRONGBOX, VaultNetwork.MAINNET),
            key.key, ByteArray(VaultEnvelope.PLAINTEXT_BYTES),
        )
        blobs.commitNew(record)
        expectations.profile = AndroidVaultProfile.STRONGBOX
        fails(VaultFailureCode.ALREADY_EXISTS) { store.prepareCreation(AndroidVaultProfile.STRONGBOX) }
        assertFalse(Files.exists(stale, java.nio.file.LinkOption.NOFOLLOW_LINKS))
        assertTrue(keys.contains())
        assertArrayEquals(record, blobs.read())
        assertEquals(AndroidVaultProfile.STRONGBOX, expectations.profile)
    }

    @Test fun preparedStartupRollsBackOnlyItsExactOwnedKeyAndJournal() {
        val keys = SyntheticVaultKeys()
        val pending = MemoryVaultPendingCreations()
        pending.prepare(AndroidVaultProfile.STRONGBOX, VaultNetwork.MAINNET)
        keys.generate(AndroidVaultProfile.STRONGBOX)
        val blobs = object : VaultBlobs {
            override fun contains() = false
            override fun read() = error("absent")
            override fun commitNew(record: ByteArray) = error("unused")
        }
        reconcilePendingCreation(keys, blobs, SyntheticVaultExpectations(), pending, VaultNetwork.MAINNET)
        assertFalse(keys.contains())
        assertEquals(1, keys.deleted)
        assertNull(pending.read())
    }

    @Test fun preparedRollbackClassifiesForeignTemporaryBeforeDeletingKey() {
        val directory = temporary.newFolder().toPath()
        val keys = SyntheticVaultKeys()
        val pending = MemoryVaultPendingCreations()
        val prepared = pending.prepare(AndroidVaultProfile.STRONGBOX, VaultNetwork.MAINNET)
        keys.generate(AndroidVaultProfile.STRONGBOX)
        val blobs = jvmVaultBlobs(directory)
        val name = ".vault-${prepared.transactionId.joinToString("") { "%02x".format(it) }}.tmp"
        val foreign = directory.resolve(name)
        Files.write(foreign, ByteArray(3) { 7 })
        fails(VaultFailureCode.STORAGE) {
            reconcilePendingCreation(keys, blobs, SyntheticVaultExpectations(), pending, VaultNetwork.MAINNET)
        }
        assertTrue(keys.contains())
        assertEquals(0, keys.deleted)
        assertArrayEquals(ByteArray(3) { 7 }, Files.readAllBytes(foreign))
        assertTrue(pending.read()!!.sameValue(prepared))
    }

    @Test fun preparedRollbackPreservesCustodyForEveryOwnedExpectationTemporary() {
        for (kind in listOf("empty", "short", "full", "symlink")) {
            val directory = temporary.newFolder().toPath()
            val pending = FileVaultPendingCreations(
                directory,
                { source, target -> Files.createLink(target, source); Files.delete(source) },
                {},
                { path, size ->
                    val attributes = Files.readAttributes(
                        path, java.nio.file.attribute.BasicFileAttributes::class.java,
                        java.nio.file.LinkOption.NOFOLLOW_LINKS,
                    )
                    if (!attributes.isRegularFile || attributes.size() != size) {
                        throw VaultFailure(VaultFailureCode.CORRUPT)
                    }
                },
                ::validateIncompleteJvmVaultTemporary,
                ::inspectIncompleteJvmVaultTemporary,
                ::requireCurrentJvmVaultTemporary,
            )
            val prepared = pending.prepare(AndroidVaultProfile.STRONGBOX, VaultNetwork.MAINNET)
            val keys = SyntheticVaultKeys().also { it.generate(AndroidVaultProfile.STRONGBOX) }
            val marker = directory.resolve(
                ".expected-${prepared.transactionId.joinToString("") { "%02x".format(it) }}.tmp",
            )
            val expectedBytes = when (kind) {
                "empty" -> ByteArray(0)
                "short" -> ByteArray(7) { 0x35 }
                "full" -> VaultExpectationCodec.encode(prepared.form.profile, VaultNetwork.MAINNET)
                else -> ByteArray(5) { 0x62 }
            }
            val aliasTarget = if (kind == "symlink") {
                directory.resolve("foreign-target").also {
                    Files.write(it, expectedBytes)
                    Files.createSymbolicLink(marker, it.fileName)
                }
            } else {
                Files.write(marker, expectedBytes)
                null
            }
            val update = directory.resolve(
                ".creation-${prepared.transactionId.joinToString("") { "%02x".format(it) }}.update.tmp",
            )
            val updateBytes = ByteArray(11) { 0x27 }
            Files.write(update, updateBytes)
            restrictJvmVaultTemporary(update)
            val diskExpectations = FileVaultExpectations(directory)
            val expectations = object : VaultExpectations by SyntheticVaultExpectations() {
                override fun requireOwnedTemporaryAbsent(transactionId: ByteArray) =
                    diskExpectations.requireOwnedTemporaryAbsent(transactionId)
            }

            fails(VaultFailureCode.STORAGE) {
                reconcilePendingCreation(
                    keys,
                    object : VaultBlobs {
                        override fun contains() = false
                        override fun read() = error("absent")
                        override fun commitNew(record: ByteArray) = error("unused")
                    },
                    expectations, pending, VaultNetwork.MAINNET,
                )
            }

            assertTrue("$kind key", keys.contains())
            assertEquals("$kind deleted key", 0, keys.deleted)
            assertTrue("$kind journal", pending.read()!!.sameValue(prepared))
            assertArrayEquals("$kind update", updateBytes, Files.readAllBytes(update))
            assertTrue("$kind marker", Files.exists(marker, java.nio.file.LinkOption.NOFOLLOW_LINKS))
            if (aliasTarget == null) {
                assertArrayEquals("$kind bytes", expectedBytes, Files.readAllBytes(marker))
            } else {
                assertTrue("symlink entry", Files.isSymbolicLink(marker))
                assertArrayEquals("symlink target", expectedBytes, Files.readAllBytes(aliasTarget))
            }
        }
    }

    @Test fun preparedJournalRollsBackItsTruncatedAuthorizationUpdateBeforeDeletingKey() {
        val directory = temporary.newFolder().toPath()
        val pending = FileVaultPendingCreations(
            directory,
            { source, target -> Files.createLink(target, source) },
            {},
            { path, size ->
                val attributes = Files.readAttributes(
                    path, java.nio.file.attribute.BasicFileAttributes::class.java,
                    java.nio.file.LinkOption.NOFOLLOW_LINKS,
                )
                if (!attributes.isRegularFile || attributes.size() != size) {
                    throw VaultFailure(VaultFailureCode.CORRUPT)
                }
            },
            ::validateIncompleteJvmVaultTemporary,
            ::inspectIncompleteJvmVaultTemporary,
            ::requireCurrentJvmVaultTemporary,
        )
        val prepared = pending.prepare(AndroidVaultProfile.STRONGBOX, VaultNetwork.MAINNET)
        val keys = SyntheticVaultKeys().also { it.generate(AndroidVaultProfile.STRONGBOX) }
        val update = directory.resolve(
            ".creation-${prepared.transactionId.joinToString("") { "%02x".format(it) }}.update.tmp",
        )
        val truncated = ByteArray(31) { 0x5a }
        Files.write(update, truncated)
        restrictJvmVaultTemporary(update)

        reconcilePendingCreation(
            keys,
            object : VaultBlobs {
                override fun contains() = false
                override fun read() = error("absent")
                override fun commitNew(record: ByteArray) = error("unused")
            },
            SyntheticVaultExpectations(), pending, VaultNetwork.MAINNET,
        )

        assertFalse(keys.contains())
        assertEquals(1, keys.deleted)
        assertNull(pending.read())
        assertFalse(Files.exists(update))
    }

    @Test fun authorizedJournalRepairsItsTruncatedBlobAndExpectationTemporaries() {
        fun authorized(): Triple<SyntheticVaultKeys, MemoryVaultPendingCreations, VaultPendingCreation> {
            val keys = SyntheticVaultKeys().also { it.generate(AndroidVaultProfile.STRONGBOX) }
            val pending = MemoryVaultPendingCreations()
            val prepared = pending.prepare(AndroidVaultProfile.STRONGBOX, VaultNetwork.MAINNET)
            val record = encryptedRecord(
                prepared.form,
                KeyGenerator.getInstance("AES").apply { init(256) }.generateKey(),
                ByteArray(VaultEnvelope.PLAINTEXT_BYTES),
            )
            return Triple(
                keys, pending,
                pending.authorize(prepared, record, VaultExpectationCodec.encode(prepared.form.profile, VaultNetwork.MAINNET)),
            )
        }

        run {
            val directory = temporary.newFolder().toPath()
            val (keys, pending, journal) = authorized()
            val blobs = jvmVaultBlobs(directory)
            val partial = directory.resolve(
                ".vault-${journal.transactionId.joinToString("") { "%02x".format(it) }}.tmp",
            )
            Files.write(partial, journal.record.copyOf(37))
            restrictJvmVaultTemporary(partial)
            val expectations = SyntheticVaultExpectations()
            reconcilePendingCreation(keys, blobs, expectations, pending, VaultNetwork.MAINNET)
            assertTrue(keys.contains())
            assertNull(pending.read())
            assertFalse(Files.exists(partial))
            assertArrayEquals(journal.record, blobs.read())
            assertEquals(journal.form.profile, expectations.profile)
        }

        run {
            val directory = temporary.newFolder().toPath()
            val (keys, pending, journal) = authorized()
            val blobs = jvmVaultBlobs(directory)
            blobs.commitOwned(journal.record, journal.transactionId)
            val partial = directory.resolve(
                ".expected-${journal.transactionId.joinToString("") { "%02x".format(it) }}.tmp",
            )
            Files.write(partial, journal.expectation.copyOf(7))
            restrictJvmVaultTemporary(partial)
            val diskExpectations = FileVaultExpectations(
                directory,
                { _, _ -> error("publication is covered by the synthetic marker below") },
                {}, ::inspectJvmVaultTemporary, ::requireCurrentJvmVaultTemporary,
                ::restrictJvmVaultTemporary, ::inspectIncompleteJvmVaultTemporary,
            )
            val committed = SyntheticVaultExpectations()
            val expectations = object : VaultExpectations by committed {
                override fun reconcileOwnedTemporary(
                    profile: AndroidVaultProfile,
                    transactionId: ByteArray,
                    expected: ByteArray,
                ) = diskExpectations.reconcileOwnedTemporary(profile, transactionId, expected)
            }
            reconcilePendingCreation(keys, blobs, expectations, pending, VaultNetwork.MAINNET)
            assertTrue(keys.contains())
            assertNull(pending.read())
            assertFalse(Files.exists(partial))
            assertEquals(journal.form.profile, committed.profile)
        }
    }

    @Test fun exactAuthorizedJournalCanReplaceFullPrivateUnfinishedBlobButDirectCommitCannot() {
        val directory = temporary.newFolder().toPath()
        val keys = SyntheticVaultKeys().also { it.generate(AndroidVaultProfile.STRONGBOX) }
        val pending = MemoryVaultPendingCreations()
        val prepared = pending.prepare(AndroidVaultProfile.STRONGBOX, VaultNetwork.MAINNET)
        val record = encryptedRecord(
            prepared.form,
            KeyGenerator.getInstance("AES").apply { init(256) }.generateKey(),
            ByteArray(VaultEnvelope.PLAINTEXT_BYTES),
        )
        val marker = VaultExpectationCodec.encode(prepared.form.profile, VaultNetwork.MAINNET)
        val authorized = pending.authorize(prepared, record, marker)
        val blobs = jvmVaultBlobs(directory)
        val path = directory.resolve(
            ".vault-${authorized.transactionId.joinToString("") { "%02x".format(it) }}.tmp",
        )
        val mismatch = ByteArray(VaultEnvelope.BYTES) { 0x44 }
        Files.write(path, mismatch)
        restrictJvmVaultTemporary(path)

        fails(VaultFailureCode.STORAGE) { blobs.commitOwned(record, authorized.transactionId) }
        assertArrayEquals(mismatch, Files.readAllBytes(path))

        val expectations = SyntheticVaultExpectations()
        reconcilePendingCreation(keys, blobs, expectations, pending, VaultNetwork.MAINNET)
        assertArrayEquals(record, blobs.read())
        assertEquals(prepared.form.profile, expectations.profile)
        assertNull(pending.read())
        assertFalse(Files.exists(path))
        assertEquals(0, keys.deleted)
    }

    @Test fun incompleteRepairPreservesUnsafeMetadataAndInspectionCloseFailure() {
        run {
            val directory = temporary.newFolder().toPath()
            val pending = FileVaultPendingCreations(
                directory,
                { source, target -> Files.createLink(target, source) },
                {},
                { path, size ->
                    val attributes = Files.readAttributes(path, java.nio.file.attribute.BasicFileAttributes::class.java)
                    if (!attributes.isRegularFile || attributes.size() != size) {
                        throw VaultFailure(VaultFailureCode.CORRUPT)
                    }
                },
                ::validateIncompleteJvmVaultTemporary,
                ::inspectIncompleteJvmVaultTemporary,
                ::requireCurrentJvmVaultTemporary,
            )
            val prepared = pending.prepare(AndroidVaultProfile.STRONGBOX, VaultNetwork.MAINNET)
            val keys = SyntheticVaultKeys().also { it.generate(AndroidVaultProfile.STRONGBOX) }
            val update = directory.resolve(
                ".creation-${prepared.transactionId.joinToString("") { "%02x".format(it) }}.update.tmp",
            )
            Files.write(update, ByteArray(19) { 3 })
            restrictJvmVaultTemporary(update)
            val alias = directory.resolve("update-hardlink")
            Files.createLink(alias, update)
            fails(VaultFailureCode.STORAGE) {
                reconcilePendingCreation(
                    keys,
                    object : VaultBlobs {
                        override fun contains() = false
                        override fun read() = error("absent")
                        override fun commitNew(record: ByteArray) = error("unused")
                    },
                    SyntheticVaultExpectations(), pending, VaultNetwork.MAINNET,
                )
            }
            assertTrue(keys.contains())
            assertTrue(pending.read()!!.sameValue(prepared))
            assertTrue(Files.exists(update))
            assertTrue(Files.exists(alias))
        }

        run {
            val directory = temporary.newFolder().toPath()
            val keys = SyntheticVaultKeys().also { it.generate(AndroidVaultProfile.STRONGBOX) }
            val pending = MemoryVaultPendingCreations()
            val prepared = pending.prepare(AndroidVaultProfile.STRONGBOX, VaultNetwork.MAINNET)
            val record = encryptedRecord(
                prepared.form,
                KeyGenerator.getInstance("AES").apply { init(256) }.generateKey(),
                ByteArray(VaultEnvelope.PLAINTEXT_BYTES),
            )
            val authorized = pending.authorize(
                prepared, record,
                VaultExpectationCodec.encode(prepared.form.profile, VaultNetwork.MAINNET),
            )
            val path = directory.resolve(
                ".vault-${authorized.transactionId.joinToString("") { "%02x".format(it) }}.tmp",
            )
            Files.write(path, record.copyOf(23))
            restrictJvmVaultTemporary(path)
            val blobs = FileVaultBlobs(
                directory, { _, _ -> fail("close failure must reject before publication") }, {},
                ::inspectJvmVaultTemporary, ::requireCurrentJvmVaultTemporary, ::restrictJvmVaultTemporary,
                { _, _ -> throw VaultFailure(VaultFailureCode.STORAGE) },
            )
            fails(VaultFailureCode.STORAGE) {
                reconcilePendingCreation(keys, blobs, SyntheticVaultExpectations(), pending, VaultNetwork.MAINNET)
            }
            assertTrue(keys.contains())
            assertTrue(pending.read()!!.sameValue(authorized))
            assertArrayEquals(record.copyOf(23), Files.readAllBytes(path))
        }
    }

    @Test fun authorizedCrashPointsAfterBlobAndMarkerConvergeWithoutDeletingKey() {
        for (markerAlreadyPublished in listOf(false, true)) {
            val directory = temporary.newFolder().toPath()
            val keys = SyntheticVaultKeys().also { it.generate(AndroidVaultProfile.STRONGBOX) }
            val pending = MemoryVaultPendingCreations()
            val prepared = pending.prepare(AndroidVaultProfile.STRONGBOX, VaultNetwork.MAINNET)
            val record = encryptedRecord(
                prepared.form,
                KeyGenerator.getInstance("AES").apply { init(256) }.generateKey(),
                ByteArray(VaultEnvelope.PLAINTEXT_BYTES),
            )
            val marker = VaultExpectationCodec.encode(prepared.form.profile, VaultNetwork.MAINNET)
            val authorized = pending.authorize(prepared, record, marker)
            val blobs = jvmVaultBlobs(directory)
            val expectations = SyntheticVaultExpectations()
            blobs.commitOwned(record, authorized.transactionId)
            if (markerAlreadyPublished) {
                expectations.commitOwned(prepared.form.profile, authorized.transactionId, marker)
            }

            reconcilePendingCreation(keys, blobs, expectations, pending, VaultNetwork.MAINNET)

            assertArrayEquals(record, blobs.read())
            assertEquals(prepared.form.profile, expectations.profile)
            assertNull(pending.read())
            assertTrue(keys.contains())
            assertEquals(0, keys.deleted)
        }
    }

    @Test fun postRenameSyncFailuresConvergeFromPublishedJournalBlobAndMarker() {
        val directory = temporary.newFolder().toPath()
        var journalSyncs = 0
        val pending = FileVaultPendingCreations(
            directory,
            { source, target -> Files.createLink(target, source) },
            { if (++journalSyncs == 2) throw java.io.IOException("authorized journal sync") },
            { path, size ->
                val attributes = Files.readAttributes(path, java.nio.file.attribute.BasicFileAttributes::class.java)
                if (!attributes.isRegularFile || attributes.size() != size) throw VaultFailure(VaultFailureCode.CORRUPT)
            },
            ::validateIncompleteJvmVaultTemporary,
            ::inspectIncompleteJvmVaultTemporary,
            ::requireCurrentJvmVaultTemporary,
        )
        val prepared = pending.prepare(AndroidVaultProfile.STRONGBOX, VaultNetwork.MAINNET)
        val record = encryptedRecord(
            prepared.form,
            KeyGenerator.getInstance("AES").apply { init(256) }.generateKey(),
            ByteArray(VaultEnvelope.PLAINTEXT_BYTES),
        )
        val marker = VaultExpectationCodec.encode(prepared.form.profile, VaultNetwork.MAINNET)
        fails(VaultFailureCode.STORAGE) { pending.authorize(prepared, record, marker) }
        val authorized = pending.read()!!
        assertEquals(VaultPendingCreationState.AUTHORIZED, authorized.state)

        val keys = SyntheticVaultKeys().also { it.generate(AndroidVaultProfile.STRONGBOX) }
        var blobSyncs = 0
        val failingBlobs = FileVaultBlobs(
            directory,
            { source, target -> Files.createLink(target, source); Files.delete(source) },
            { if (++blobSyncs == 2) throw java.io.IOException("blob sync") },
            ::inspectJvmVaultTemporary, ::requireCurrentJvmVaultTemporary, ::restrictJvmVaultTemporary,
        )
        val expectations = object : VaultExpectations {
            var form: AndroidVaultStorageForm? = null
            var failOnce = true
            override fun read() = form?.profile
            override fun readForm() = form
            override fun commitNew(profile: AndroidVaultProfile) = error("unused")
            override fun commitOwned(profile: AndroidVaultProfile, transactionId: ByteArray, expected: ByteArray) {
                form = AndroidVaultStorageForm.bound(profile, VaultNetwork.MAINNET)
                if (failOnce) {
                    failOnce = false
                    throw VaultFailure(VaultFailureCode.STORAGE)
                }
            }
        }
        try {
            reconcilePendingCreation(keys, failingBlobs, expectations, pending, VaultNetwork.MAINNET)
            fail("Expected post-rename directory sync failure")
        } catch (_: java.io.IOException) { }
        assertArrayEquals(record, failingBlobs.read())
        assertTrue(pending.read()!!.sameValue(authorized))

        val stableBlobs = jvmVaultBlobs(directory)
        fails(VaultFailureCode.STORAGE) {
            reconcilePendingCreation(keys, stableBlobs, expectations, pending, VaultNetwork.MAINNET)
        }
        assertEquals(prepared.form, expectations.readForm())
        assertTrue(pending.read()!!.sameValue(authorized))

        reconcilePendingCreation(keys, stableBlobs, expectations, pending, VaultNetwork.MAINNET)
        assertNull(pending.read())
        assertTrue(keys.contains())
        assertEquals(0, keys.deleted)
    }

    @Test fun authorizedInterruptionResumesExactCiphertextThenPublishesMarkerLast() {
        val directory = temporary.newFolder().toPath()
        val disk = jvmVaultBlobs(directory)
        var failPublication = true
        val blobs = object : VaultBlobs {
            override fun contains() = disk.contains()
            override fun read() = disk.read()
            override fun commitNew(record: ByteArray) = disk.commitNew(record)
            override fun commitOwned(record: ByteArray, transactionId: ByteArray) {
                if (failPublication) throw VaultFailure(VaultFailureCode.STORAGE)
                disk.commitOwned(record, transactionId)
            }
        }
        val f = Fixture(directory, blobs)
        fails(VaultFailureCode.STORAGE) { f.create() }
        val authorized = f.pending.read()!!
        assertEquals(VaultPendingCreationState.AUTHORIZED, authorized.state)
        assertTrue(f.keys.contains())
        assertFalse(blobs.contains())
        assertNull(f.expectations.profile)

        failPublication = false
        reconcilePendingCreation(f.keys, blobs, f.expectations, f.pending, VaultNetwork.MAINNET)
        assertArrayEquals(authorized.record, blobs.read())
        assertEquals(AndroidVaultProfile.STRONGBOX, f.expectations.profile)
        assertNull(f.pending.read())
        assertEquals(0, f.keys.deleted)
    }

    @Test fun reconciliationPreservesForeignOrMismatchedCustody() {
        val keys = SyntheticVaultKeys()
        val pending = MemoryVaultPendingCreations()
        pending.prepare(AndroidVaultProfile.STRONGBOX, VaultNetwork.MAINNET)
        keys.generate(AndroidVaultProfile.STRONGBOX)
        keys.ambiguous = true
        val blobs = object : VaultBlobs {
            override fun contains() = false
            override fun read() = error("absent")
            override fun commitNew(record: ByteArray) = error("unused")
        }
        fails(VaultFailureCode.STORAGE) {
            reconcilePendingCreation(keys, blobs, SyntheticVaultExpectations(), pending, VaultNetwork.MAINNET)
        }
        assertTrue(keys.contains())
        assertNotNull(pending.read())
        assertEquals(0, keys.deleted)
    }

    @Test fun unexpectedWrappingLevelDoesNotFallBackAndDeletesOnlyNewKey() {
        val f = fixture()
        f.keys.observed = f.keys.observed.copy(securityLevel = 1)
        fails(VaultFailureCode.UNAVAILABLE) { f.store.prepareCreation(AndroidVaultProfile.STRONGBOX) }
        assertEquals(1, f.keys.deleted)
        assertFalse(f.blobs.contains())
    }

    @Test fun postGenerationInspectionFailureMustDeleteAndConfirmOwnedAlias() {
        val key = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
        var aliasPresent = true
        try {
            inspectNewVaultKey(key, { throw java.security.InvalidKeyException() }) {
                aliasPresent = false
                !aliasPresent
            }
            fail("Expected original inspection failure")
        } catch (_: java.security.InvalidKeyException) { }
        assertFalse(aliasPresent)
        fails(VaultFailureCode.STORAGE) {
            inspectNewVaultKey(key, { throw java.security.InvalidKeyException() }) { false }
        }
        fails(VaultFailureCode.STORAGE) {
            inspectNewVaultKey(key, { throw java.security.InvalidKeyException() }) { throw java.io.IOException() }
        }
    }

    @Test fun failedOrUnconfirmedCleanupSurfacesStorageFaultWithoutClaimingSuccess() {
        for (throwing in listOf(false, true)) {
            val f = fixture()
            val creation = f.store.prepareCreation(AndroidVaultProfile.STRONGBOX)
            f.keys.cleanupFails = throwing
            f.keys.cleanupNoop = !throwing
            fails(VaultFailureCode.STORAGE) { creation.close() }
            assertNotNull(f.keys.current)
            assertFalse(f.blobs.contains())
            fails(VaultFailureCode.STORAGE) { f.store.prepareCreation(AndroidVaultProfile.STRONGBOX) }
        }
    }

    @Test fun unusableKeyAndProviderErrorsAreNotAuthenticationDenials() {
        for (failure in listOf(
            java.security.UnrecoverableKeyException(), java.security.InvalidKeyException(),
            java.security.InvalidAlgorithmParameterException(), java.security.NoSuchAlgorithmException(),
            java.security.ProviderException(),
        )) assertEquals(VaultFailureCode.UNAVAILABLE, AndroidVaultStore.failureCode(failure))
        assertEquals(VaultFailureCode.STORAGE, AndroidVaultStore.failureCode(java.io.IOException()))
        assertEquals(VaultFailureCode.DENIED, AndroidVaultStore.failureCode(VaultFailure(VaultFailureCode.DENIED)))
        assertEquals(
            VaultFailureCode.CUSTODY_CORRUPT,
            protectedCustodyFailureCode(android.security.keystore.KeyPermanentlyInvalidatedException()),
        )
        assertEquals(
            VaultFailureCode.UNAVAILABLE,
            protectedCustodyFailureCode(java.security.InvalidKeyException()),
        )
    }

    @Test fun wrongCryptoObjectConsumesCreationBeforeConfirmationAndErasesAnswers() {
        val f = fixture()
        val creation = f.store.prepareCreation(AndroidVaultProfile.STRONGBOX)
        val answers = ByteArray(6) { 7 }
        fails(VaultFailureCode.DENIED) {
            creation.confirmAndPersist(Cipher.getInstance("AES/GCM/NoPadding"), ByteArray(32), answers, f.lifetime, f.ticket)
        }
        assertEquals(0, f.native.confirmations)
        assertTrue(answers.all { it == 0.toByte() })
        assertEquals(1, f.keys.deleted)
        val replacementAnswers = ByteArray(6) { 8 }
        fails(VaultFailureCode.CANCELLED) {
            creation.confirmAndPersist(creation.cipher, ByteArray(32), replacementAnswers, f.lifetime, f.ticket)
        }
        assertTrue(replacementAnswers.all { it == 0.toByte() })
    }

    @Test fun oldCreationReplayCannotCleanUpReplacementKey() {
        val f = fixture()
        val old = f.store.prepareCreation(AndroidVaultProfile.STRONGBOX)
        fails(VaultFailureCode.DENIED) {
            old.confirmAndPersist(null, ByteArray(32), ByteArray(6), f.lifetime, f.ticket)
        }
        val replacement = f.store.prepareCreation(AndroidVaultProfile.STRONGBOX)
        val replacementKey = f.keys.current
        fails(VaultFailureCode.CANCELLED) {
            old.confirmAndPersist(old.cipher, ByteArray(32), ByteArray(6), f.lifetime, f.ticket)
        }
        assertSame(replacementKey, f.keys.current)
        replacement.close()
        assertEquals(2, f.keys.deleted)
    }

    @Test fun backgroundAfterNativeConfirmationPreventsPersistenceAndClearsOwnedKey() {
        val f = fixture()
        f.native.afterConfirmation = { f.lifetime.background() }
        fails(VaultFailureCode.CANCELLED) { f.create() }
        assertFalse(f.blobs.contains())
        assertEquals(1, f.keys.deleted)
        assertTrue(f.native.secretReferences.all { bytes -> bytes.all { it == 0.toByte() } })
    }

    @Test fun failedConfirmationPacketIsWipedAndOriginalDeadlineIsReported() {
        val f = fixture()
        f.native.status = 5
        fails(VaultFailureCode.EXPIRED) { f.create() }
        assertFalse(f.blobs.contains())
        assertEquals(1, f.keys.deleted)
        assertTrue(f.native.secretReferences.all { bytes -> bytes.all { it == 0.toByte() } })
    }

    @Test fun corruptedTagAndProfileCannotReachNativeSecretUse() {
        for (index in listOf(10, 23, VaultEnvelope.BYTES - 1)) {
            val directory = temporary.newFolder().toPath()
            val f = Fixture(directory)
            f.create()
            val bytes = f.blobs.read()
            bytes[index] = (bytes[index].toInt() xor if (index == 10) 3 else 1).toByte()
            Files.write(directory.resolve("vault.bin"), bytes)
            if (index == 10) f.keys.observed = f.keys.observed.copy(securityLevel = 1)
            // The actual loaded observation must be rechecked on every use.
            f.keys.current = VaultWrappingKey(f.keys.current!!.key, f.keys.observed)
            fails(VaultFailureCode.CUSTODY_CORRUPT) {
                f.store.prepareSigning(ByteArray(32) { 1 }).use { read -> read.finish(read.cipher, f.lifetime, f.ticket) }
            }
            assertEquals(0, f.native.signatures)
            assertEquals(0, f.keys.deleted)
        }
    }

    @Test fun ciphertextHeaderAndBoundedFileRejectMalformedAndSymlinkedRecords() {
        val directory = temporary.newFolder().toPath()
        val f = Fixture(directory)
        f.create()
        val original = f.blobs.read()
        for (size in listOf(0, VaultEnvelope.BYTES - 1, VaultEnvelope.BYTES + 1)) {
            Files.write(directory.resolve("vault.bin"), ByteArray(size))
            fails(VaultFailureCode.CUSTODY_CORRUPT) { f.store.prepareSigning(ByteArray(32) { 1 }) }
        }
        for (index in listOf(0, 8, 9, 10)) {
            val malformed = original.copyOf().also { it[index] = 99 }
            Files.write(directory.resolve("vault.bin"), malformed)
            fails(VaultFailureCode.CUSTODY_CORRUPT) { f.store.prepareSigning(ByteArray(32) { 1 }) }
        }
        Files.delete(directory.resolve("vault.bin"))
        val outside = temporary.newFile().toPath()
        Files.write(outside, original)
        Files.createSymbolicLink(directory.resolve("vault.bin"), outside)
        fails(VaultFailureCode.CUSTODY_CORRUPT) { f.store.prepareSigning(ByteArray(32) { 1 }) }
        assertEquals(0, f.keys.deleted)
    }

    @Test fun interruptedDirectorySyncPreservesPublishedCiphertextAndItsKey() {
        val directory = temporary.newFolder().toPath()
        val f = Fixture(directory, jvmVaultBlobs(directory) { if (it == directory) throw java.io.IOException() })
        fails(VaultFailureCode.STORAGE) { f.create() }
        assertTrue(f.blobs.contains())
        assertEquals(0, f.keys.deleted)
        fails(VaultFailureCode.ALREADY_EXISTS) { f.store.prepareCreation(AndroidVaultProfile.STRONGBOX) }
        fails(VaultFailureCode.CUSTODY_MISSING) { f.store.prepareSigning(ByteArray(32) { 1 }) }
        assertNull(f.expectations.profile)
        assertEquals(0, f.native.signatures)
    }

    @Test fun parentDirectoryMustBeDurableBeforeAnyWrappingKeyCanBeGenerated() {
        val parent = temporary.newFolder().toPath()
        val child = parent.resolve("vault-v1")
        val keys = SyntheticVaultKeys()
        var synchronizedPath: Path? = null
        fails(VaultFailureCode.STORAGE) {
            val blobs = jvmVaultBlobs(child) { synchronizedPath = it; throw java.io.IOException() }
            AndroidVaultStore(keys, blobs, SyntheticVaultNative(), SyntheticVaultExpectations(), AndroidVaultStorageGate().reserveOwner()).prepareCreation(AndroidVaultProfile.STRONGBOX)
        }
        assertEquals(parent, synchronizedPath)
        assertNull(keys.current)
        assertFalse(Files.exists(child.resolve("vault.bin")))
        val synced = mutableListOf<Path>()
        // A failed first attempt left an empty child; retry must still flush its
        // parent, rather than assuming an existing entry is already durable.
        jvmVaultBlobs(child) { synced.add(it) }
        assertEquals(listOf(parent), synced)
    }

    @Test fun atomicPublicationNeverOverwritesAnExistingRecord() {
        val directory = temporary.newFolder().toPath()
        val f = Fixture(directory)
        f.create()
        val original = f.blobs.read()
        try { f.blobs.commitNew(original); fail("Expected no-overwrite publication") }
        catch (_: java.nio.file.FileAlreadyExistsException) { }
        assertArrayEquals(original, f.blobs.read())
        Files.list(directory).use { entries ->
            val names = entries.map { it.fileName.toString() }.toList()
            assertEquals(2, names.size)
            assertTrue(names.contains("vault.bin"))
            assertTrue(names.any { it.startsWith(".vault-") && it.endsWith(".tmp") })
        }
    }

    @Test fun ownedPublicationNeverDeletesMismatchedDeterministicTemporary() {
        val directory = temporary.newFolder().toPath()
        val f = Fixture(directory)
        f.create()
        val record = f.blobs.read()
        Files.delete(directory.resolve("vault.bin"))
        val transactionId = ByteArray(VaultPendingCreation.TRANSACTION_ID_BYTES) { 0x2a }
        val name = ".vault-${transactionId.joinToString("") { "%02x".format(it) }}.tmp"
        val temporary = directory.resolve(name)
        val foreign = ByteArray(VaultEnvelope.BYTES) { 0x55 }
        Files.write(temporary, foreign)
        restrictJvmVaultTemporary(temporary)
        fails(VaultFailureCode.STORAGE) { f.blobs.commitOwned(record, transactionId) }
        assertArrayEquals(foreign, Files.readAllBytes(temporary))
        assertFalse(Files.exists(directory.resolve("vault.bin")))
    }

    @Test fun deterministicTemporaryRequiresPrivateSingleLinkCurrentOwnerAndExactSize() {
        val valid = VaultTemporaryAttributes(true, VaultEnvelope.BYTES.toLong(), 501, 1, 0x180)
        validateVaultTemporaryAttributes(valid, VaultEnvelope.BYTES, 501)
        validateVaultTemporaryAttributesAtMost(valid.copy(size = 0), VaultEnvelope.BYTES, 501)
        fails(VaultFailureCode.STORAGE) {
            validateVaultTemporaryAttributesAtMost(
                valid.copy(size = VaultEnvelope.BYTES + 1L), VaultEnvelope.BYTES, 501,
            )
        }
        for (unsafe in listOf(
            valid.copy(regular = false), valid.copy(size = VaultEnvelope.BYTES + 1L),
            valid.copy(uid = 502), valid.copy(links = 2), valid.copy(mode = 0x184),
        )) fails(VaultFailureCode.STORAGE) {
            validateVaultTemporaryAttributes(unsafe, VaultEnvelope.BYTES, 501)
        }

        val directory = temporary.newFolder().toPath()
        val exactPrefix = directory.resolve(".expected-prefix.tmp")
        val expectedMarker = VaultExpectationCodec.encode(AndroidVaultProfile.STRONGBOX, VaultNetwork.MAINNET)
        Files.write(exactPrefix, expectedMarker + byteArrayOf(0x7f))
        restrictJvmVaultTemporary(exactPrefix)
        fails(VaultFailureCode.STORAGE) {
            inspectJvmVaultTemporary(exactPrefix, VaultExpectationCodec.BYTES)
        }
        assertEquals(VaultExpectationCodec.BYTES + 1L, Files.size(exactPrefix))

        val target = directory.resolve("target")
        Files.write(target, ByteArray(VaultExpectationCodec.BYTES))
        restrictJvmVaultTemporary(target)
        val link = directory.resolve(".expected-link.tmp")
        Files.createSymbolicLink(link, target.fileName)
        fails(VaultFailureCode.STORAGE) {
            inspectJvmVaultTemporary(link, VaultExpectationCodec.BYTES)
        }
        assertTrue(Files.isSymbolicLink(link))
    }

    @Test fun matchingUnsafeTemporaryIsPreservedAndValidExactTemporaryResumes() {
        val directory = temporary.newFolder().toPath()
        val key = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
        val form = AndroidVaultStorageForm.bound(AndroidVaultProfile.STRONGBOX, VaultNetwork.MAINNET)
        val record = encryptedRecord(form, key, ByteArray(VaultEnvelope.PLAINTEXT_BYTES))
        val transactionId = ByteArray(VaultPendingCreation.TRANSACTION_ID_BYTES) { 0x31 }
        val name = ".vault-${transactionId.joinToString("") { "%02x".format(it) }}.tmp"
        val candidate = directory.resolve(name)
        Files.write(candidate, record)
        restrictJvmVaultTemporary(candidate)
        val otherLink = directory.resolve("matching-hardlink")
        Files.createLink(otherLink, candidate)
        val blobs = jvmVaultBlobs(directory)
        fails(VaultFailureCode.STORAGE) { blobs.commitOwned(record, transactionId) }
        assertArrayEquals(record, Files.readAllBytes(candidate))
        assertTrue(Files.exists(otherLink))
        assertFalse(Files.exists(directory.resolve("vault.bin")))

        Files.delete(otherLink)
        Files.setPosixFilePermissions(candidate, setOf(
            java.nio.file.attribute.PosixFilePermission.OWNER_READ,
            java.nio.file.attribute.PosixFilePermission.OWNER_WRITE,
            java.nio.file.attribute.PosixFilePermission.GROUP_READ,
        ))
        fails(VaultFailureCode.STORAGE) { blobs.commitOwned(record, transactionId) }
        assertArrayEquals(record, Files.readAllBytes(candidate))
        assertFalse(Files.exists(directory.resolve("vault.bin")))

        restrictJvmVaultTemporary(candidate)
        blobs.commitOwned(record, transactionId)
        assertArrayEquals(record, blobs.read())
        assertFalse(Files.exists(candidate))
    }

    @Test fun namedTemporaryReplacementAndInspectionFailureNeverDeleteReplacement() {
        val directory = temporary.newFolder().toPath()
        val key = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
        val form = AndroidVaultStorageForm.bound(AndroidVaultProfile.STRONGBOX, VaultNetwork.MAINNET)
        val record = encryptedRecord(form, key, ByteArray(VaultEnvelope.PLAINTEXT_BYTES))
        val transactionId = ByteArray(VaultPendingCreation.TRANSACTION_ID_BYTES) { 0x41 }
        val name = ".vault-${transactionId.joinToString("") { "%02x".format(it) }}.tmp"
        val candidate = directory.resolve(name)
        val foreign = ByteArray(VaultEnvelope.BYTES) { 0x6a }
        val blobs = FileVaultBlobs(
            directory, { _, _ -> fail("Replacement must reject before publication") }, {},
            ::inspectJvmVaultTemporary,
            { path, _ ->
                Files.delete(path)
                Files.write(path, foreign)
                throw VaultFailure(VaultFailureCode.STORAGE)
            },
            ::restrictJvmVaultTemporary,
        )
        Files.write(candidate, record)
        restrictJvmVaultTemporary(candidate)
        fails(VaultFailureCode.STORAGE) { blobs.commitOwned(record, transactionId) }
        assertArrayEquals(foreign, Files.readAllBytes(candidate))

        val secondDirectory = temporary.newFolder().toPath()
        val inspectionFailure = FileVaultBlobs(
            secondDirectory, { _, _ -> fail("Inspection must reject first") }, {},
            { _, _ -> throw VaultFailure(VaultFailureCode.STORAGE) },
            ::requireCurrentJvmVaultTemporary, ::restrictJvmVaultTemporary,
        )
        val second = secondDirectory.resolve(name)
        Files.write(second, record)
        fails(VaultFailureCode.STORAGE) { inspectionFailure.commitOwned(record, transactionId) }
        assertArrayEquals(record, Files.readAllBytes(second))
    }

    @Test fun cancelledReadCannotExportAndWrongCipherCannotBeReused() {
        val f = fixture()
        f.create()
        val cancelled = f.store.prepareSigning(ByteArray(32) { 1 })
        f.lifetime.background()
        fails(VaultFailureCode.CANCELLED) { cancelled.finish(cancelled.cipher, f.lifetime, f.ticket) }
        f.lifetime.resume()
        f.ticket = f.lifetime.reserve()
        val wrong = f.store.prepareSigning(ByteArray(32) { 1 })
        fails(VaultFailureCode.DENIED) { wrong.finish(null, f.lifetime, f.ticket) }
        fails(VaultFailureCode.CANCELLED) { wrong.finish(wrong.cipher, f.lifetime, f.ticket) }
        assertEquals(0, f.native.signatures)
    }

    @Test fun nativeAdmissionAndForegroundCommitRejectStaleOperations() {
        val admission = AndroidRustAdmission()
        val queued = admission.ticket()
        assertEquals(1, admission.dispatch(queued) { 1 })
        admission.transition {}
        assertFalse(admission.isCurrent(queued))
        var dispatched = false
        assertNull(admission.dispatch(queued) { dispatched = true })
        assertFalse(dispatched)
        val lifetime = AndroidVaultLifetime()
        fails(VaultFailureCode.INACTIVE) { lifetime.reserve() }
        lifetime.resume()
        val old = lifetime.reserve()
        fails(VaultFailureCode.BUSY) { lifetime.reserve() }
        lifetime.background()
        lifetime.resume()
        val current = lifetime.reserve()
        lifetime.cancel(old)
        assertTrue(lifetime.isActive(current))
        fails(VaultFailureCode.CANCELLED) { lifetime.commit(old) { fail("Stale commit executed") } }
        assertEquals(7, lifetime.commit(current) { 7 })
    }
}
