package com.chainapsis.seal

import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import java.nio.file.Path

/// Public installation state only. It carries no key, address or account id.
/// Absence is meaningful only when the protected vault is also absent.
internal interface VaultExpectations {
    fun read(): AndroidVaultProfile?
    fun commitNew(profile: AndroidVaultProfile)
}

internal object VaultExpectationCodec {
    const val BYTES = 16
    private val domain = byteArrayOf(83, 69, 65, 76, 69, 88, 80, 0)
    fun encode(profile: AndroidVaultProfile) = ByteArray(BYTES).apply {
        domain.copyInto(this)
        this[9] = 1
        this[10] = profile.tag
    }
    fun decode(bytes: ByteArray): AndroidVaultProfile {
        if (bytes.size != BYTES || !bytes.copyOfRange(0, 8).contentEquals(domain) ||
            bytes[8] != 0.toByte() || bytes[9] != 1.toByte() || (11..<BYTES).any { bytes[it] != 0.toByte() }) {
            throw VaultFailure(VaultFailureCode.CORRUPT)
        }
        return AndroidVaultProfile.fromTag(bytes[10])
    }
}

/// The parent is prepared by FileVaultBlobs before key generation. Inspection
/// never creates it. O_EXCL preserves a previous or interrupted expectation.
internal class FileVaultExpectations(private val directory: Path) : VaultExpectations {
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
    override fun read(): AndroidVaultProfile? = try { readChecked() }
        catch (failure: VaultFailure) { throw failure }
        catch (_: Exception) { throw VaultFailure(VaultFailureCode.UNAVAILABLE) }

    private fun readChecked(): AndroidVaultProfile? {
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
                return VaultExpectationCodec.decode(bytes)
            } finally { bytes.fill(0) }
        } finally { Os.close(descriptor) }
    }
    override fun commitNew(profile: AndroidVaultProfile) {
        val bytes = VaultExpectationCodec.encode(profile)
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
