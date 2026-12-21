package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.nio.file.Files
import java.nio.file.Path
import javax.crypto.KeyGenerator
import org.junit.Assert.assertArrayEquals

internal fun syntheticRoundResponse(): ByteArray = ByteArray(64) { 9 }

/** Synthetic displays use 21 x 21 modules, packed MSB first with seven zero padding bits. */
private fun syntheticDisplay(metadata: String, count: Int): ByteArray {
    val json = metadata.encodeToByteArray()
    val frame = ByteArray(56) { 0x55 }.apply { this[lastIndex] = 0x80.toByte() }
    return ByteBuffer.allocate(4 + json.size + count * frame.size).apply {
        putInt(json.size)
        put(json)
        repeat(count) { put(frame) }
    }.array()
}

internal fun syntheticReceiveAddressDisplay(): ByteArray = syntheticDisplay(
    """{"ok":true,"kind":"receiveAddress","network":"testnet","address":"utest1${"q".repeat(76)}","frameSize":21,""" +
        """"quantumSafe":{"address":"tutest1${"q".repeat(40)}","frameSize":21}}""",
    2,
)

internal fun syntheticPqAccountQrDisplay(): ByteArray = syntheticDisplay(
    """{"ok":true,"kind":"account","protocolVersion":1,"network":"testnet","accountIndex":0,""" +
        """"frameSizes":[21,21],"coarserFrameSizes":[[21,21,21,21],[21,21,21,21,21,21,21,21]],"quantumStorage":true}""",
    14,
)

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

internal fun inspectJvmVaultTemporary(path: Path, expectedSize: Int): VaultTemporaryInspection =
    inspectIncompleteJvmVaultTemporary(path, expectedSize).also {
        if (it.bytes.size != expectedSize) {
            it.bytes.fill(0)
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
    }

internal fun requireCurrentJvmVaultTemporary(path: Path, inspection: VaultTemporaryInspection) {
    val device = (Files.getAttribute(path, "unix:dev", java.nio.file.LinkOption.NOFOLLOW_LINKS) as Number).toLong()
    val inode = (Files.getAttribute(path, "unix:ino", java.nio.file.LinkOption.NOFOLLOW_LINKS) as Number).toLong()
    if (inspection.identity != VaultTemporaryIdentity(device, inode)) throw VaultFailure(VaultFailureCode.STORAGE)
}

internal fun identifyJvmWalletFile(path: Path): VaultTemporaryIdentity = VaultTemporaryIdentity(
    (Files.getAttribute(path, "unix:dev", java.nio.file.LinkOption.NOFOLLOW_LINKS) as Number).toLong(),
    (Files.getAttribute(path, "unix:ino", java.nio.file.LinkOption.NOFOLLOW_LINKS) as Number).toLong(),
)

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
            false, 0, -1, false, false,
        )
    }
}


internal fun syntheticReceiveAddress() = "utest1fvzgk52v3fykp5lxcm6vcwxwwy0saa2wmfx98y32jxh2rsflug44ehs99n25fupfh5h823w69epmzq52qjrg7g2yk4agf9dnxg3tnue6".encodeToByteArray()

internal fun addressClassification(category: Int = 1, network: Int = 2, kind: Int = 1, mask: Int = 1,
    status: Int = 0): ByteArray = ByteBuffer.allocate(20).putInt(status)
    .putInt(if (status == 0) category else 0).putInt(if (status == 0 && category <= 2) network else 0)
    .putInt(if (status == 0 && category <= 2) kind else 0).putInt(if (status == 0 && category <= 2) mask else 0).array()

internal fun addressVerificationPacket(address: ByteArray = syntheticReceiveAddress(), verdict: Int = 1,
    orchardState: Int = 1, receiverMask: Int = 1, unsupportedMask: Int = 0,
    saplingState: Int = 0, transparentState: Int = 0, searchLimit: Int = 0, activeNetwork: Int = 2,
    detectedNetwork: Int = 2, kind: Int = 1, status: Int = 0): ByteArray = ByteBuffer.allocate(560).apply {
    putInt(status)
    if (status == 0) {
        putInt(verdict).putInt(kind).putInt(activeNetwork).putInt(detectedNetwork).putInt(receiverMask)
            .putInt(orchardState).putInt(saplingState).putInt(transparentState).putInt(unsupportedMask).putInt(searchLimit)
            .putInt(address.size).put(address)
    }
}.array()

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
    val exportTokenReferences = mutableListOf<ByteArray>()
    var signingStatus = 0
    var afterSigning: (() -> Unit)? = null
    var validationStatus: Int? = null
    var signatures = 0
    var spendReviews = 0
    var spendSignatures = 0
    var independentBatchReviews = 0
    var independentBatchSignatures = 0
    var enforceViewingForReviews = false
    var spendBuffersWereDirect = true
    val spendBuffers = mutableListOf<ByteBuffer>()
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
    var networkPreparation: ((ByteArray, ByteArray) -> Int)? = null
    override fun networkPrepare(token: ByteArray, payload: ByteArray): Int =
        networkPreparation?.invoke(token, payload) ?: throw VaultFailure(VaultFailureCode.NATIVE)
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
        exports++
        return packet(if (exportStatus == 0) byteArrayOf(0xa1.toByte(), 0x01) else byteArrayOf(), exportStatus)
            .also(exportPackets::add)
    }
    override fun cancelHandle(handle: ByteArray): Int {
        cancelledHandles.add(handle.copyOf())
        if (cancelThrows) throw IllegalStateException()
        if (cancelStatus != 0) return cancelStatus
        if (activeScan?.contentEquals(handle) != true) return 2
        activeScan = null
        return 0
    }
    var roundFinishes = 0
    var afterRoundFinish: (() -> Unit)? = null
    val roundPackets = mutableListOf<ByteArray>()
    override fun roundFinish(lease: ByteArray, payload: ByteBuffer): ByteArray {
        roundFinishes++
        signatures++
        spendBuffersWereDirect = spendBuffersWereDirect && payload.isDirect
        val bytes = ByteArray(payload.remaining()).also(payload::get)
        assert(bytes.contentEquals(expected))
        bytes.fill(0)
        spendBuffers.add(payload)
        afterSigning?.invoke()
        val result = packet(syntheticRoundResponse(), signingStatus)
        roundPackets.add(result)
        afterRoundFinish?.invoke()
        return result
    }
    var pqAccountQrCalls = 0
    var pqAccountQrRecordsMatched = true
    var pqAccountQrPacketOverride: ByteArray? = null
    val pqAccountQrPackets = mutableListOf<ByteArray>()
    val pqAccountQrBuffers = mutableListOf<ByteBuffer>()
    override fun pqAccountQr(payload: ByteBuffer): ByteArray {
        pqAccountQrCalls++
        val bytes = ByteArray(payload.remaining()).also(payload.duplicate()::get)
        pqAccountQrRecordsMatched = pqAccountQrRecordsMatched && payload.isDirect && bytes.contentEquals(expected)
        bytes.fill(0)
        pqAccountQrBuffers.add(payload)
        return (pqAccountQrPacketOverride?.copyOf() ?: packet(syntheticPqAccountQrDisplay()))
            .also(pqAccountQrPackets::add)
    }
    var viewingReady = false
    var viewingPrepares = 0
    var viewingBuffer: ByteBuffer? = null
    var passphraseBuffer: ByteBuffer? = null
    var viewingInvalidates = 0
    var viewingCancelStatus = 0
    var viewingInstallPending = false
    val viewingCancelReferences = mutableListOf<ByteArray>()
    val viewingInvalidateStatuses = ArrayDeque<Int>()
    var passphrasePrepares = 0
    var passphrasePrepareStatus = 0
    var passphraseBufferWasDirect = true
    override fun viewingInstallBegin() = packet(ByteArray(32) { 0x55 }).also {
        viewingInstallPending = true
    }
    override fun viewingInstallPrepare(token: ByteArray, payload: ByteBuffer): Int {
        viewingPrepares++
        viewingBuffer = payload
        return 0
    }
    override fun viewingInstallCommit(token: ByteArray): Int {
        viewingInstallPending = false
        viewingReady = true
        return 0
    }
    override fun viewingInstallCancel(token: ByteArray): Int {
        assertArrayEquals(ByteArray(32) { 0x55 }, token)
        viewingCancelReferences.add(token)
        if (viewingCancelStatus == 0) viewingInstallPending = false
        return viewingCancelStatus
    }
    override fun viewingInvalidate(): Int {
        viewingInvalidates++
        val status = viewingInvalidateStatuses.removeFirstOrNull() ?: 0
        if (status == 0) viewingReady = false
        return status
    }
    override fun viewingStatus(): Int = if (viewingReady) 0 else 14
    override fun passphrasePrepare(token: ByteArray, payload: ByteBuffer): Int {
        passphrasePrepares++
        passphraseBuffer = payload
        passphraseBufferWasDirect = passphraseBufferWasDirect && payload.isDirect
        secretReferences.add(ByteArray(payload.remaining()).also(payload::get))
        return passphrasePrepareStatus
    }
    private fun packet(bytes: ByteArray, code: Int = 0) =
        ByteBuffer.allocate(4 + bytes.size).putInt(code).put(bytes).array()
}
