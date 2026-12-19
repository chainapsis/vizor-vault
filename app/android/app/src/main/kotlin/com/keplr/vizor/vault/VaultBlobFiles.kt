package com.keplr.vizor.vault

import android.system.Os
import android.system.OsConstants
import java.nio.file.Path

internal data class VaultTemporaryAttributes(
    val regular: Boolean,
    val size: Long,
    val uid: Int,
    val links: Long,
    val mode: Int,
)

internal data class VaultTemporaryIdentity(val device: Long, val inode: Long)
internal data class VaultTemporaryInspection(val bytes: ByteArray, val identity: VaultTemporaryIdentity)

internal fun validateVaultTemporaryAttributesAtMost(
    attributes: VaultTemporaryAttributes,
    maximumSize: Int,
    currentUid: Int,
) {
    if (!attributes.regular || attributes.size < 0 || attributes.size > maximumSize.toLong() ||
        attributes.uid != currentUid ||
        attributes.links != 1L || attributes.mode and 0x3F != 0) {
        throw VaultFailure(VaultFailureCode.STORAGE)
    }
}

private fun inspectAndroidVaultTemporaryAtMost(path: Path, maximumSize: Int): VaultTemporaryInspection {
    val descriptor = try {
        Os.open(path.toString(), OsConstants.O_RDONLY or OsConstants.O_NOFOLLOW or OsConstants.O_NONBLOCK, 0)
    } catch (_: Exception) { throw VaultFailure(VaultFailureCode.STORAGE) }
    var bytes: ByteArray? = null
    try {
        val stat = Os.fstat(descriptor)
        validateVaultTemporaryAttributesAtMost(VaultTemporaryAttributes(
            OsConstants.S_ISREG(stat.st_mode), stat.st_size, stat.st_uid, stat.st_nlink, stat.st_mode,
        ), maximumSize, Os.getuid())
        val contents = ByteArray(stat.st_size.toInt())
        bytes = contents
        if (Os.pread(descriptor, contents, 0, contents.size, 0L) != contents.size ||
            Os.pread(descriptor, ByteArray(1), 0, 1, contents.size.toLong()) != 0) {
            contents.fill(0)
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
        val named = Os.lstat(path.toString())
        if (named.st_dev != stat.st_dev || named.st_ino != stat.st_ino) {
            contents.fill(0)
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
        return VaultTemporaryInspection(contents, VaultTemporaryIdentity(stat.st_dev, stat.st_ino))
    } catch (_: Exception) {
        bytes?.fill(0)
        throw VaultFailure(VaultFailureCode.STORAGE)
    }
    finally {
        try { Os.close(descriptor) }
        catch (_: Exception) {
            bytes?.fill(0)
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
    }
}

internal fun inspectAndroidVaultTemporary(path: Path, expectedSize: Int): VaultTemporaryInspection =
    inspectAndroidVaultTemporaryAtMost(path, expectedSize).also {
        if (it.bytes.size != expectedSize) {
            it.bytes.fill(0)
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
    }

internal fun inspectIncompleteAndroidVaultTemporary(path: Path, maximumSize: Int): VaultTemporaryInspection =
    inspectAndroidVaultTemporaryAtMost(path, maximumSize)

internal fun requireCurrentAndroidVaultTemporary(path: Path, inspection: VaultTemporaryInspection) {
    val named = try { Os.lstat(path.toString()) }
    catch (_: Exception) { throw VaultFailure(VaultFailureCode.STORAGE) }
    if (named.st_dev != inspection.identity.device || named.st_ino != inspection.identity.inode) {
        throw VaultFailure(VaultFailureCode.STORAGE)
    }
}

internal fun restrictAndroidVaultTemporary(path: Path) {
    try { Os.chmod(path.toString(), 0x180) }
    catch (_: Exception) { throw VaultFailure(VaultFailureCode.STORAGE) }
}

internal fun syncVaultDirectory(path: Path) {
    val descriptor = Os.open(path.toString(), OsConstants.O_RDONLY or OsConstants.O_NOFOLLOW, 0)
    try {
        if (!OsConstants.S_ISDIR(Os.fstat(descriptor).st_mode)) throw VaultFailure(VaultFailureCode.STORAGE)
        Os.fsync(descriptor)
    } finally { Os.close(descriptor) }
}
