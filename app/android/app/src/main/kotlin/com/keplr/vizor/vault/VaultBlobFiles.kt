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

internal fun syncVaultDirectory(path: Path) {
    val descriptor = Os.open(path.toString(), OsConstants.O_RDONLY or OsConstants.O_NOFOLLOW, 0)
    try {
        if (!OsConstants.S_ISDIR(Os.fstat(descriptor).st_mode)) throw VaultFailure(VaultFailureCode.STORAGE)
        Os.fsync(descriptor)
    } finally { Os.close(descriptor) }
}
