package com.keplr.vizor.vault

import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.StandardOpenOption.CREATE_NEW
import java.nio.file.StandardOpenOption.WRITE
import java.nio.file.LinkOption.NOFOLLOW_LINKS

/// The native-selected protocol network (wire values from `vault_signer_network`).
/// Only explicit Settings activation changes it; QR data never selects it.
internal val VaultNetwork.label get() = name.lowercase(java.util.Locale.ROOT)

internal fun VaultNetwork.Companion.fromWire(value: Int): VaultNetwork =
    VaultNetwork.entries.singleOrNull { it.wire.toInt() == value } ?: throw VaultFailure(VaultFailureCode.NATIVE)

internal fun VaultNetwork.Companion.selected(): VaultNetwork = fromWire(NativeBridge.signerNetwork())

/// One custody directory, independent of the selected signing network.
internal object VaultNamespace {
    fun directory(root: Path, name: String): Path = root.resolve(name)
}

/// The current fixed network-bound storage contract; public metadata only.
internal data class AndroidVaultStorageForm(
    val profile: AndroidVaultProfile,
    val network: VaultNetwork,
) {
    val version: Int get() = 2

    fun requireBoundTo(selected: VaultNetwork): AndroidVaultProfile {
        if (network != selected) throw VaultFailure(VaultFailureCode.NETWORK_MISMATCH)
        return profile
    }

    companion object {
        fun bound(profile: AndroidVaultProfile, network: VaultNetwork) = AndroidVaultStorageForm(profile, network)
    }
}

/// Public installation state only. It carries no key, address or account id.
/// Absence is meaningful only when the protected vault is also absent.
internal interface VaultExpectations {
    /// Reads only the canonical Mainnet custody form; invalid forms are not absence.
    fun read(): AndroidVaultProfile?
    /// The fixed canonical custody form, independent of transaction selection.
    /// No foreign-record phrase or conversion path exists.
    fun readForm(): AndroidVaultStorageForm?
    fun commitNew(profile: AndroidVaultProfile)
    fun commitOwned(profile: AndroidVaultProfile, transactionId: ByteArray, expected: ByteArray) {
        if (!VaultExpectationCodec.encode(profile, expectedNetwork(expected)).contentEquals(expected)) {
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
        commitNew(profile)
    }
    fun requireOwnedTemporaryAbsent(transactionId: ByteArray) = Unit
    fun reconcileOwnedTemporary(
        profile: AndroidVaultProfile,
        transactionId: ByteArray,
        expected: ByteArray,
    ) = Unit

    private fun expectedNetwork(expected: ByteArray): VaultNetwork =
        VaultExpectationCodec.decodeForm(expected).network
}

internal object VaultExpectationCodec {
    const val BYTES = 16
    fun encode(profile: AndroidVaultProfile, network: VaultNetwork): ByteArray =
        VAULT_MARKER_HEAD + byteArrayOf(profile.tag, network.wire, 0, 0, 0, 0)
    fun decodeForm(bytes: ByteArray): AndroidVaultStorageForm {
        for (profile in AndroidVaultProfile.entries) for (network in VaultNetwork.entries)
            if (encode(profile, network).contentEquals(bytes)) return AndroidVaultStorageForm.bound(profile, network)
        throw VaultFailure(VaultFailureCode.CORRUPT)
    }
    /// The current bytes retain their network binding unchanged.
    fun decode(bytes: ByteArray, network: VaultNetwork): AndroidVaultProfile =
        decodeForm(bytes).requireBoundTo(network)
}

/// The parent is prepared by FileVaultBlobs before key generation. Inspection
/// never creates it. The fixed marker is published atomically without replace.
internal class FileVaultExpectations(
    private val directory: Path,
    private val publish: (Path, Path) -> Unit = ::publishAndroidVaultFile,
    private val syncDirectory: (Path) -> Unit = ::syncVaultDirectory,
    private val inspectTemporary: (Path, Int) -> VaultTemporaryInspection = ::inspectAndroidVaultTemporary,
    private val requireCurrentTemporary: (Path, VaultTemporaryInspection) -> Unit = ::requireCurrentAndroidVaultTemporary,
    private val restrictTemporary: (Path) -> Unit = ::restrictAndroidVaultTemporary,
    private val inspectIncompleteTemporary: (Path, Int) -> VaultTemporaryInspection = ::inspectIncompleteAndroidVaultTemporary,
) : VaultExpectations {
    private val network = VaultNetwork.MAINNET
    private val path = directory.resolve("vault.expected")
    private fun directoryPresent(): Boolean {
        val descriptor = try { Os.open(directory.toString(), OsConstants.O_RDONLY or OsConstants.O_NOFOLLOW or OsConstants.O_NONBLOCK, 0) }
        catch (failure: ErrnoException) {
            if (failure.errno == OsConstants.ENOENT) return false
            throw VaultFailure(if (failure.errno in setOf(OsConstants.ELOOP, OsConstants.ENOTDIR)) VaultFailureCode.CORRUPT else VaultFailureCode.UNAVAILABLE)
        }
        try {
            val stat = Os.fstat(descriptor)
            if (!OsConstants.S_ISDIR(stat.st_mode) || stat.st_uid != Os.getuid() || stat.st_mode and 0x3F != 0) {
                throw VaultFailure(VaultFailureCode.CORRUPT)
            }
            return true
        } finally { Os.close(descriptor) }
    }
    override fun read(): AndroidVaultProfile? = try { readForm()?.requireBoundTo(network) }
        catch (failure: VaultFailure) { throw failure }
        catch (_: Exception) { throw VaultFailure(VaultFailureCode.UNAVAILABLE) }

    override fun readForm(): AndroidVaultStorageForm? = try { readFormChecked() }
        catch (failure: VaultFailure) { throw failure }
        catch (_: Exception) { throw VaultFailure(VaultFailureCode.UNAVAILABLE) }

    private fun readFormChecked(): AndroidVaultStorageForm? {
        if (!directoryPresent()) return null
        val descriptor = try { Os.open(path.toString(), OsConstants.O_RDONLY or OsConstants.O_NOFOLLOW or OsConstants.O_NONBLOCK, 0) }
        catch (failure: ErrnoException) {
            if (failure.errno == OsConstants.ENOENT) return null
            throw VaultFailure(if (failure.errno in setOf(OsConstants.ELOOP, OsConstants.ENOTDIR)) VaultFailureCode.CORRUPT else VaultFailureCode.UNAVAILABLE)
        }
        try {
            val stat = Os.fstat(descriptor)
            if (!OsConstants.S_ISREG(stat.st_mode) || stat.st_size != VaultExpectationCodec.BYTES.toLong() ||
                stat.st_uid != Os.getuid() || stat.st_nlink != 1L || stat.st_mode and 0x3F != 0) {
                throw VaultFailure(VaultFailureCode.CORRUPT)
            }
            val bytes = ByteArray(VaultExpectationCodec.BYTES)
            try {
                if (Os.pread(descriptor, bytes, 0, bytes.size, 0L) != bytes.size) throw VaultFailure(VaultFailureCode.CORRUPT)
                return VaultExpectationCodec.decodeForm(bytes)
            } finally { bytes.fill(0) }
        } finally { Os.close(descriptor) }
    }
    override fun commitNew(profile: AndroidVaultProfile) {
        commit(profile, null, VaultExpectationCodec.encode(profile, network))
    }

    override fun commitOwned(profile: AndroidVaultProfile, transactionId: ByteArray, expected: ByteArray) {
        if (!VaultExpectationCodec.encode(profile, network).contentEquals(expected)) {
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
        commit(profile, transactionId, expected)
    }

    override fun requireOwnedTemporaryAbsent(transactionId: ByteArray) {
        if (transactionId.size != VaultPendingCreation.TRANSACTION_ID_BYTES) {
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
        val temporary = directory.resolve(
            ".expected-${transactionId.joinToString("") { byte -> "%02x".format(byte) }}.tmp",
        )
        if (Files.exists(temporary, NOFOLLOW_LINKS)) throw VaultFailure(VaultFailureCode.STORAGE)
    }

    override fun reconcileOwnedTemporary(
        profile: AndroidVaultProfile,
        transactionId: ByteArray,
        expected: ByteArray,
    ) {
        if (!VaultExpectationCodec.encode(profile, network).contentEquals(expected) ||
            transactionId.size != VaultPendingCreation.TRANSACTION_ID_BYTES) {
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
        val temporary = directory.resolve(
            ".expected-${transactionId.joinToString("") { byte -> "%02x".format(byte) }}.tmp",
        )
        if (!Files.exists(temporary, NOFOLLOW_LINKS)) return
        val inspection = inspectIncompleteTemporary(temporary, VaultExpectationCodec.BYTES)
        try {
            if (inspection.bytes.size == expected.size && inspection.bytes.contentEquals(expected)) return
            // Only reconciliation of an exact durable AUTHORIZED journal calls
            // this method, after proving the fixed marker is absent. Direct
            // publication remains conservative and never repairs a mismatch.
            requireCurrentTemporary(temporary, inspection)
            Files.delete(temporary)
            syncDirectory(directory)
            if (Files.exists(temporary, NOFOLLOW_LINKS)) throw VaultFailure(VaultFailureCode.STORAGE)
        } catch (failure: VaultFailure) { throw failure }
        catch (_: Exception) { throw VaultFailure(VaultFailureCode.STORAGE) }
        finally { inspection.bytes.fill(0) }
    }

    private fun commit(profile: AndroidVaultProfile, transactionId: ByteArray?, encoded: ByteArray) {
        val bytes = encoded.copyOf()
        val temporary = transactionId?.let {
            if (it.size != VaultPendingCreation.TRANSACTION_ID_BYTES) throw VaultFailure(VaultFailureCode.STORAGE)
            directory.resolve(".expected-${it.joinToString("") { byte -> "%02x".format(byte) }}.tmp")
        } ?: Files.createTempFile(directory, ".expected-", ".tmp")
        var inspection: VaultTemporaryInspection? = null
        fun inspectExact(): VaultTemporaryInspection {
            val checked = inspectTemporary(temporary, VaultExpectationCodec.BYTES)
            try { if (!checked.bytes.contentEquals(bytes)) throw VaultFailure(VaultFailureCode.STORAGE) }
            finally { checked.bytes.fill(0) }
            return checked
        }
        try {
            if (!directoryPresent()) throw VaultFailure(VaultFailureCode.STORAGE)
            if (transactionId != null && Files.exists(temporary, NOFOLLOW_LINKS)) {
                inspection = inspectExact()
            } else {
                val channel = if (transactionId == null) FileChannel.open(temporary, WRITE, NOFOLLOW_LINKS)
                    else FileChannel.open(temporary, WRITE, CREATE_NEW, NOFOLLOW_LINKS)
                channel.use {
                    if (transactionId != null) restrictTemporary(temporary)
                    val source = ByteBuffer.wrap(bytes)
                    while (source.hasRemaining()) it.write(source)
                    it.force(true)
                }
                if (transactionId != null) {
                    inspection = inspectExact()
                }
            }
            inspection?.let { requireCurrentTemporary(temporary, it) }
            publish(temporary, path)
            syncDirectory(directory)
            if (read() != profile) throw VaultFailure(VaultFailureCode.STORAGE)
        } catch (_: Exception) {
            // Never remove the marker or a vault already published before it.
            throw VaultFailure(VaultFailureCode.STORAGE)
        } finally { bytes.fill(0); inspection?.bytes?.fill(0) }
    }
}
