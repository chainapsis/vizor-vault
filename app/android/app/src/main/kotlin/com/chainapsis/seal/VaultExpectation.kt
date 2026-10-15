package com.chainapsis.seal

import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import java.nio.file.Path

/// The build-selected protocol network (wire values from `seal_signer_network`).
/// Storage is bound to it; callers never choose it from Flutter or QR data.
internal enum class VaultNetwork(val wire: Byte, val label: String) {
    MAINNET(1, "mainnet"),
    TESTNET(2, "testnet"),
    ;

    companion object {
        fun fromWire(value: Int): VaultNetwork =
            entries.singleOrNull { it.wire.toInt() == value } ?: throw VaultFailure(VaultFailureCode.NATIVE)

        fun selected(): VaultNetwork = fromWire(NativeBridge.signerNetwork())
    }
}

/// One exact, fixed storage contract. Version 1 is the historical unbound
/// Testnet form; version 2 names its network. It is public metadata only.
internal data class AndroidVaultStorageForm(
    val profile: AndroidVaultProfile,
    val network: VaultNetwork?,
) {
    val version: Int get() = if (network == null) 1 else 2

    fun requireBoundTo(selected: VaultNetwork): AndroidVaultProfile {
        if (network != selected) throw VaultFailure(VaultFailureCode.NETWORK_MISMATCH)
        return profile
    }

    companion object {
        fun legacy(profile: AndroidVaultProfile) = AndroidVaultStorageForm(profile, null)
        fun bound(profile: AndroidVaultProfile, network: VaultNetwork) = AndroidVaultStorageForm(profile, network)
    }
}

/// Public installation state only. It carries no key, address or account id.
/// Absence is meaningful only when the protected vault is also absent.
internal interface VaultExpectations {
    /// The profile of custody bound to this build's network. Unbound legacy or
    /// other-network custody is `NETWORK_MISMATCH`, never absence.
    fun read(): AndroidVaultProfile?
    /// Any recognised fixed form, independent of the running build network.
    /// Only the phrase path may consume a foreign or legacy form.
    fun readForm(): AndroidVaultStorageForm?
    fun commitNew(profile: AndroidVaultProfile)
}

internal object VaultExpectationCodec {
    const val BYTES = 16
    private val domain = byteArrayOf(83, 69, 65, 76, 69, 88, 80, 0)
    fun encode(profile: AndroidVaultProfile, network: VaultNetwork) = ByteArray(BYTES).apply {
        domain.copyInto(this)
        this[9] = 2
        this[10] = profile.tag
        this[11] = network.wire
    }
    fun decodeForm(bytes: ByteArray): AndroidVaultStorageForm {
        if (bytes.size != BYTES || !bytes.copyOfRange(0, 8).contentEquals(domain) || bytes[8] != 0.toByte()) {
            throw VaultFailure(VaultFailureCode.CORRUPT)
        }
        val profile = AndroidVaultProfile.fromTag(bytes[10])
        return when (bytes[9].toInt()) {
            1 -> if ((11..<BYTES).all { bytes[it] == 0.toByte() }) AndroidVaultStorageForm.legacy(profile)
                else throw VaultFailure(VaultFailureCode.CORRUPT)
            2 -> if ((12..<BYTES).all { bytes[it] == 0.toByte() }) {
                val bound = VaultNetwork.entries.singleOrNull { it.wire == bytes[11] }
                    ?: throw VaultFailure(VaultFailureCode.CORRUPT)
                AndroidVaultStorageForm.bound(profile, bound)
            } else throw VaultFailure(VaultFailureCode.CORRUPT)
            else -> throw VaultFailure(VaultFailureCode.CORRUPT)
        }
    }
    /// Version 2 binds the network. The historical version-1 form has no
    /// network and no deployed Android signer record, so it is not adopted.
    fun decode(bytes: ByteArray, network: VaultNetwork): AndroidVaultProfile =
        decodeForm(bytes).requireBoundTo(network)
}

/// The parent is prepared by FileVaultBlobs before key generation. Inspection
/// never creates it. O_EXCL preserves a previous or interrupted expectation.
internal class FileVaultExpectations(private val directory: Path, private val network: VaultNetwork) : VaultExpectations {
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
        val bytes = VaultExpectationCodec.encode(profile, network)
        try {
            if (!directoryPresent()) throw VaultFailure(VaultFailureCode.STORAGE)
            val descriptor = Os.open(path.toString(), OsConstants.O_WRONLY or OsConstants.O_CREAT or OsConstants.O_EXCL or
                OsConstants.O_NOFOLLOW or OsConstants.O_NONBLOCK, 0x180)
            try {
                var written = 0
                while (written < bytes.size) {
                    val count = Os.write(descriptor, bytes, written, bytes.size - written)
                    if (count <= 0) throw VaultFailure(VaultFailureCode.STORAGE)
                    written += count
                }
                Os.fsync(descriptor)
            } finally { Os.close(descriptor) }
            syncVaultDirectory(directory)
            if (read() != profile) throw VaultFailure(VaultFailureCode.STORAGE)
        } catch (_: Exception) {
            // Never remove the marker or a vault already published before it.
            throw VaultFailure(VaultFailureCode.STORAGE)
        } finally { bytes.fill(0) }
    }
}
