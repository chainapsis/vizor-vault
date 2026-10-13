package com.chainapsis.seal

import java.nio.ByteBuffer
import java.nio.file.Path
import java.util.concurrent.atomic.AtomicBoolean

/// Fixed platform identity only. This interface cannot retrieve a key or seed.
internal interface VaultRemovalKeys {
    fun deleteFixed()
    fun requireAbsent()
}

internal interface VaultRemovalFiles : AutoCloseable {
    fun removeCiphertext()
    fun requireCiphertextAbsent()
    fun removeMarker()
    fun requireEmpty()
}

/// Native-only held directory reservation. No pathname, token or step is a
/// Flutter command, and opening this path never prepares storage directories.
internal class NativeVaultRemovalFiles private constructor(private val token: ByteArray) : VaultRemovalFiles {
    private val closed = AtomicBoolean(false)
    @Synchronized private fun step(stage: Int) {
        if (closed.get() || NativeBridge.stepVaultRemovalFiles(token, stage) != 0) throw VaultFailure(VaultFailureCode.STORAGE)
    }
    override fun removeCiphertext() = step(0)
    override fun requireCiphertextAbsent() = step(1)
    override fun removeMarker() = step(2)
    override fun requireEmpty() = step(3)
    @Synchronized override fun close() {
        if (!closed.compareAndSet(false, true)) return
        try {
            if (NativeBridge.closeVaultRemovalFiles(token) !in setOf(0, 2)) throw VaultFailure(VaultFailureCode.STORAGE)
        } finally { token.fill(0) }
    }
    companion object {
        fun open(directory: Path): NativeVaultRemovalFiles {
            val packet = NativeBridge.beginVaultRemovalFiles(directory.toString().encodeToByteArray())
            try {
                if (packet.size != 36 || ByteBuffer.wrap(packet).int != 0 ||
                    packet.asSequence().drop(4).all { it == 0.toByte() }) throw VaultFailure(VaultFailureCode.STORAGE)
                return NativeVaultRemovalFiles(packet.copyOfRange(4, 36))
            } finally { packet.fill(0) }
        }
    }
}

/// Internal irreversible primitive. A native final-action flow must reserve
/// every keyless/presentation owner before passing the process reservation.
internal class AndroidVaultRemoval(
    private val gate: AndroidVaultStorageGate,
    private val keys: VaultRemovalKeys,
    private val files: () -> VaultRemovalFiles,
) {
    fun perform(reservation: AndroidVaultStorageGate.Removal) {
        if (!reservation.belongsTo(gate)) throw VaultFailure(VaultFailureCode.STORAGE)
        try { reservation.commit {
            files().use { storage ->
                storage.removeCiphertext()
                keys.deleteFixed()
                keys.requireAbsent()
                storage.requireCiphertextAbsent()
                storage.removeMarker()
                storage.requireEmpty()
                keys.requireAbsent()
            }
        } } catch (_: Throwable) { throw VaultFailure(VaultFailureCode.STORAGE) }
    }
}
