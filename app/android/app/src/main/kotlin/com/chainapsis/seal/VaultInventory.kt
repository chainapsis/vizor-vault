package com.chainapsis.seal

import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import java.nio.file.Path
import java.security.Key
import javax.crypto.SecretKey

internal class VaultInventoryMismatch : Exception()

internal fun requireInventoryKey(key: Key?): SecretKey =
    (key as? SecretKey)?.takeIf { it.algorithm == "AES" } ?: throw VaultInventoryMismatch()

internal enum class VaultInventoryState(val wire: String) {
    EMPTY("empty"), LOCKED("locked"), MISSING("missing"), INCONSISTENT("inconsistent"), CORRUPT("corrupt"), UNAVAILABLE("unavailable"),
    NETWORK_MISMATCH("networkMismatch"),
}

/// LOCKED describes public structure/key metadata only. No ciphertext is
/// authenticated, decrypted or exported by inventory inspection.
internal data class AndroidVaultInventory(
    val state: VaultInventoryState, val profile: AndroidVaultProfile? = null,
    val recoveryEligible: Boolean = false,
) {
    fun wire(): Map<String, Any> = mutableMapOf<String, Any>(
        "version" to 1, "state" to state.wire, "recoveryEligible" to recoveryEligible,
    ).apply {
        profile?.let { put("profile", it.wireId) }
    }
}

internal fun inspectVaultInventory(
    keys: VaultKeys, expectations: VaultExpectations, blobPresent: () -> Boolean,
    blobHeader: () -> Pair<Int, AndroidVaultProfile>,
): AndroidVaultInventory = try {
    val form = expectations.readForm()
    val keyExists = keys.contains()
    val blobExists = blobPresent()
    when {
        !keyExists && !blobExists -> AndroidVaultInventory(
            if (form == null) VaultInventoryState.EMPTY else VaultInventoryState.MISSING)
        form == null -> AndroidVaultInventory(VaultInventoryState.INCONSISTENT)
        keyExists != blobExists -> AndroidVaultInventory(VaultInventoryState.INCONSISTENT)
        !keys.containsExactly(form) -> AndroidVaultInventory(VaultInventoryState.INCONSISTENT)
        else -> {
            val (version, profile) = blobHeader()
            if (version != form.version || profile != form.profile ||
                !AndroidVaultPolicy.accepts(form.profile, keys.observationForInventory(form))) {
                AndroidVaultInventory(VaultInventoryState.INCONSISTENT)
            } else {
                val selected = try {
                    expectations.read() == form.profile
                } catch (failure: VaultFailure) {
                    if (failure.code == VaultFailureCode.NETWORK_MISMATCH) false else throw failure
                }
                if (expectations.readForm() != form) {
                    AndroidVaultInventory(VaultInventoryState.INCONSISTENT)
                } else {
                    AndroidVaultInventory(
                        if (selected) VaultInventoryState.LOCKED else VaultInventoryState.NETWORK_MISMATCH,
                        form.profile,
                        recoveryEligible = true,
                    )
                }
            }
        }
    }
} catch (failure: Exception) {
    AndroidVaultInventory(when {
        failure is VaultInventoryMismatch -> VaultInventoryState.INCONSISTENT
        (failure as? VaultFailure)?.code == VaultFailureCode.CORRUPT -> VaultInventoryState.CORRUPT
        (failure as? VaultFailure)?.code == VaultFailureCode.NETWORK_MISMATCH -> VaultInventoryState.NETWORK_MISMATCH
        else -> VaultInventoryState.UNAVAILABLE
    })
}

internal fun inspectAndroidVaultHeader(path: Path): Pair<Int, AndroidVaultProfile> {
    val descriptor = try { Os.open(path.toString(), OsConstants.O_RDONLY or OsConstants.O_NOFOLLOW or OsConstants.O_NONBLOCK, 0) }
    catch (failure: ErrnoException) {
        throw VaultFailure(if (failure.errno == OsConstants.ELOOP) VaultFailureCode.CORRUPT else VaultFailureCode.UNAVAILABLE)
    }
    try {
        val stat = Os.fstat(descriptor)
        if (!OsConstants.S_ISREG(stat.st_mode) || stat.st_size != VaultEnvelope.BYTES.toLong() ||
            stat.st_uid != Os.getuid() || stat.st_nlink != 1L || stat.st_mode and 0x3F != 0) {
            throw VaultFailure(VaultFailureCode.CORRUPT)
        }
        val header = ByteArray(VaultEnvelope.HEADER_BYTES)
        try {
            if (Os.pread(descriptor, header, 0, header.size, 0L) != header.size) throw VaultFailure(VaultFailureCode.CORRUPT)
            return VaultEnvelope.parseRecordHeader(header)
        } finally { header.fill(0) }
    } finally { Os.close(descriptor) }
}
