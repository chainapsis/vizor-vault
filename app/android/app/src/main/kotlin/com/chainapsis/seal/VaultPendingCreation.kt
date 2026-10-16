package com.chainapsis.seal

import android.system.Os
import android.system.OsConstants
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.Path
import java.nio.file.StandardCopyOption.ATOMIC_MOVE
import java.nio.file.StandardCopyOption.REPLACE_EXISTING
import java.nio.file.StandardOpenOption.CREATE_NEW
import java.nio.file.StandardOpenOption.READ
import java.nio.file.StandardOpenOption.WRITE
import java.security.MessageDigest
import java.security.SecureRandom

internal enum class VaultPendingCreationState(val wire: Byte) {
    PREPARED(1), AUTHORIZED(2);

    companion object {
        fun fromWire(value: Byte) = entries.singleOrNull { it.wire == value }
            ?: throw VaultFailure(VaultFailureCode.CORRUPT)
    }
}

/** Durable ownership proof for one interrupted Android vault creation. */
internal class VaultPendingCreation(
    val state: VaultPendingCreationState,
    val form: AndroidVaultStorageForm,
    val transactionId: ByteArray,
    val recordDigest: ByteArray,
    val expectation: ByteArray,
    val record: ByteArray,
) {
    init {
        require(form.network != null)
        require(transactionId.size == TRANSACTION_ID_BYTES)
        require(recordDigest.size == DIGEST_BYTES)
        require(expectation.size == VaultExpectationCodec.BYTES)
        require(record.size == VaultEnvelope.BYTES)
    }

    fun sameTransaction(other: VaultPendingCreation): Boolean =
        form == other.form && transactionId.contentEquals(other.transactionId)

    fun sameValue(other: VaultPendingCreation): Boolean =
        state == other.state && sameTransaction(other) && recordDigest.contentEquals(other.recordDigest) &&
            expectation.contentEquals(other.expectation) && record.contentEquals(other.record)

    companion object {
        const val TRANSACTION_ID_BYTES = 32
        const val DIGEST_BYTES = 32
    }
}

internal object VaultPendingCreationCodec {
    private val MAGIC = byteArrayOf(0x53, 0x45, 0x41, 0x4c, 0x54, 0x58, 0x4e, 0)
    private const val VERSION: Byte = 1
    private const val HEADER_BYTES = 16
    private const val BODY_BYTES = HEADER_BYTES + VaultPendingCreation.TRANSACTION_ID_BYTES +
        VaultPendingCreation.DIGEST_BYTES + VaultExpectationCodec.BYTES + VaultEnvelope.BYTES
    const val BYTES = BODY_BYTES + 32

    fun prepared(profile: AndroidVaultProfile, network: VaultNetwork, id: ByteArray) =
        VaultPendingCreation(
            VaultPendingCreationState.PREPARED,
            AndroidVaultStorageForm.bound(profile, network), id.copyOf(),
            ByteArray(32), ByteArray(VaultExpectationCodec.BYTES), ByteArray(VaultEnvelope.BYTES),
        )

    fun authorized(prepared: VaultPendingCreation, record: ByteArray, expectation: ByteArray): VaultPendingCreation {
        if (prepared.state != VaultPendingCreationState.PREPARED ||
            !VaultExpectationCodec.encode(prepared.form.profile, prepared.form.network!!).contentEquals(expectation)) {
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
        VaultEnvelope.parse(record).use { if (!it.matches(prepared.form)) throw VaultFailure(VaultFailureCode.STORAGE) }
        return VaultPendingCreation(
            VaultPendingCreationState.AUTHORIZED, prepared.form, prepared.transactionId.copyOf(),
            digest(record), expectation.copyOf(), record.copyOf(),
        )
    }

    fun encode(value: VaultPendingCreation): ByteArray {
        val network = value.form.network ?: throw VaultFailure(VaultFailureCode.STORAGE)
        val body = ByteBuffer.allocate(BODY_BYTES)
            .put(MAGIC).put(VERSION).put(value.state.wire).put(value.form.profile.tag).put(network.wire)
            .putInt(0).put(value.transactionId).put(value.recordDigest).put(value.expectation).put(value.record)
            .array()
        return body + digest(body)
    }

    fun decode(bytes: ByteArray): VaultPendingCreation {
        if (bytes.size != BYTES) throw VaultFailure(VaultFailureCode.CORRUPT)
        val body = bytes.copyOfRange(0, BODY_BYTES)
        try {
            if (!digest(body).contentEquals(bytes.copyOfRange(BODY_BYTES, BYTES))) {
                throw VaultFailure(VaultFailureCode.CORRUPT)
            }
            val source = ByteBuffer.wrap(body)
            val magic = ByteArray(8).also(source::get)
            if (!magic.contentEquals(MAGIC) || source.get() != VERSION) throw VaultFailure(VaultFailureCode.CORRUPT)
            val state = VaultPendingCreationState.fromWire(source.get())
            val profile = AndroidVaultProfile.fromTag(source.get())
            val networkWire = source.get()
            val network = VaultNetwork.entries.singleOrNull { it.wire == networkWire }
                ?: throw VaultFailure(VaultFailureCode.CORRUPT)
            if (source.int != 0) throw VaultFailure(VaultFailureCode.CORRUPT)
            val id = ByteArray(32).also(source::get)
            val digest = ByteArray(32).also(source::get)
            val expectation = ByteArray(VaultExpectationCodec.BYTES).also(source::get)
            val record = ByteArray(VaultEnvelope.BYTES).also(source::get)
            if (id.all { it == 0.toByte() }) throw VaultFailure(VaultFailureCode.CORRUPT)
            val value = VaultPendingCreation(state, AndroidVaultStorageForm.bound(profile, network), id, digest, expectation, record)
            when (state) {
                VaultPendingCreationState.PREPARED -> if (
                    digest.any { it != 0.toByte() } || expectation.any { it != 0.toByte() } || record.any { it != 0.toByte() }
                ) throw VaultFailure(VaultFailureCode.CORRUPT)
                VaultPendingCreationState.AUTHORIZED -> {
                    if (!this.digest(record).contentEquals(digest) ||
                        !VaultExpectationCodec.encode(profile, network).contentEquals(expectation)) {
                        throw VaultFailure(VaultFailureCode.CORRUPT)
                    }
                    VaultEnvelope.parse(record).use {
                        if (!it.matches(value.form)) throw VaultFailure(VaultFailureCode.CORRUPT)
                    }
                }
            }
            return value
        } finally { body.fill(0) }
    }

    fun digest(bytes: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").digest(bytes)
}

internal interface VaultPendingCreations {
    fun read(): VaultPendingCreation?
    fun prepare(profile: AndroidVaultProfile, network: VaultNetwork): VaultPendingCreation
    fun authorize(prepared: VaultPendingCreation, record: ByteArray, expectation: ByteArray): VaultPendingCreation
    fun deleteExact(value: VaultPendingCreation)
    fun deleteOwnedTemporary(value: VaultPendingCreation) = Unit
}

internal class MemoryVaultPendingCreations : VaultPendingCreations {
    private var current: VaultPendingCreation? = null
    override fun read() = current
    override fun prepare(profile: AndroidVaultProfile, network: VaultNetwork): VaultPendingCreation {
        if (current != null) throw VaultFailure(VaultFailureCode.STORAGE)
        return VaultPendingCreationCodec.prepared(profile, network, randomTransactionId()).also { current = it }
    }
    override fun authorize(prepared: VaultPendingCreation, record: ByteArray, expectation: ByteArray): VaultPendingCreation {
        val actual = current
        if (actual == null || actual.state != VaultPendingCreationState.PREPARED || !actual.sameTransaction(prepared)) {
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
        return VaultPendingCreationCodec.authorized(prepared, record, expectation).also { current = it }
    }
    override fun deleteExact(value: VaultPendingCreation) {
        val actual = current
        if (actual == null || !actual.sameValue(value)) {
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
        current = null
    }
}

internal class FileVaultPendingCreations(
    private val directory: Path,
    private val publish: (Path, Path) -> Unit = ::publishAndroidVaultFile,
    private val syncDirectory: (Path) -> Unit = ::syncVaultDirectory,
    private val validateOwnedFile: (Path, Long) -> Unit = ::validatePendingCreationFile,
    private val validateOwnedIncompleteFile: (Path, Long) -> Unit = ::validateIncompletePendingCreationFile,
    private val restrictTemporary: (Path) -> Unit = ::restrictAndroidVaultTemporary,
) : VaultPendingCreations {
    private val path = directory.resolve("vault.creation.pending")

    override fun read(): VaultPendingCreation? = try {
        if (!Files.exists(path, NOFOLLOW_LINKS)) null
        else VaultPendingCreationCodec.decode(readExact(path))
    } catch (failure: VaultFailure) { throw failure }
    catch (_: Exception) { throw VaultFailure(VaultFailureCode.STORAGE) }

    override fun prepare(profile: AndroidVaultProfile, network: VaultNetwork): VaultPendingCreation {
        val value = VaultPendingCreationCodec.prepared(profile, network, randomTransactionId())
        val temporary = directory.resolve(".creation-${value.transactionId.hexString()}.prepare.tmp")
        writeNew(temporary, VaultPendingCreationCodec.encode(value))
        try {
            publish(temporary, path)
            syncDirectory(directory)
            if (!same(read(), value)) throw VaultFailure(VaultFailureCode.STORAGE)
            return value
        } catch (_: Exception) { throw VaultFailure(VaultFailureCode.STORAGE) }
        finally { Files.deleteIfExists(temporary) }
    }

    override fun authorize(prepared: VaultPendingCreation, record: ByteArray, expectation: ByteArray): VaultPendingCreation {
        val current = read()
        if (current == null || current.state != VaultPendingCreationState.PREPARED || !current.sameTransaction(prepared)) {
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
        val authorized = VaultPendingCreationCodec.authorized(prepared, record, expectation)
        val temporary = updateTemporary(prepared)
        writeNew(temporary, VaultPendingCreationCodec.encode(authorized))
        try {
            // The process-wide creation lock and storage owner exclude another
            // writer; the exact PREPARED read above proves this replacement.
            Files.move(temporary, path, ATOMIC_MOVE, REPLACE_EXISTING)
            syncDirectory(directory)
            if (!same(read(), authorized)) throw VaultFailure(VaultFailureCode.STORAGE)
            return authorized
        } catch (_: Exception) { throw VaultFailure(VaultFailureCode.STORAGE) }
        finally { Files.deleteIfExists(temporary) }
    }

    override fun deleteExact(value: VaultPendingCreation) {
        if (!same(read(), value)) throw VaultFailure(VaultFailureCode.STORAGE)
        try {
            Files.delete(path)
            syncDirectory(directory)
            if (Files.exists(path, NOFOLLOW_LINKS)) throw VaultFailure(VaultFailureCode.STORAGE)
        } catch (_: Exception) { throw VaultFailure(VaultFailureCode.STORAGE) }
    }

    override fun deleteOwnedTemporary(value: VaultPendingCreation) {
        val temporary = updateTemporary(value)
        if (!Files.exists(temporary, NOFOLLOW_LINKS)) return
        // Atomic replacement consumes this name. Its presence beside an
        // AUTHORIZED main journal is therefore not produced by the protocol.
        if (value.state != VaultPendingCreationState.PREPARED) {
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
        try {
            // PREPARED was durable before this exact random name could be
            // created. Under the private-directory/exclusive-writer boundary,
            // a strict file no larger than one journal is the interrupted update,
            // even when force or close left it too short to decode.
            validateOwnedIncompleteFile(temporary, VaultPendingCreationCodec.BYTES.toLong())
            Files.delete(temporary)
            syncDirectory(directory)
            if (Files.exists(temporary, NOFOLLOW_LINKS)) throw VaultFailure(VaultFailureCode.STORAGE)
        } catch (failure: VaultFailure) { throw failure }
        catch (_: Exception) { throw VaultFailure(VaultFailureCode.STORAGE) }
    }

    private fun updateTemporary(value: VaultPendingCreation) =
        directory.resolve(".creation-${value.transactionId.hexString()}.update.tmp")

    private fun writeNew(target: Path, bytes: ByteArray) {
        try {
            FileChannel.open(target, WRITE, CREATE_NEW, NOFOLLOW_LINKS).use { channel ->
                restrictTemporary(target)
                val source = ByteBuffer.wrap(bytes)
                while (source.hasRemaining()) channel.write(source)
                channel.force(true)
            }
        } catch (_: Exception) { throw VaultFailure(VaultFailureCode.STORAGE) }
        finally { bytes.fill(0) }
    }

    private fun readExact(target: Path): ByteArray {
        validateOwnedFile(target, VaultPendingCreationCodec.BYTES.toLong())
        return ByteArray(VaultPendingCreationCodec.BYTES).also { bytes ->
            FileChannel.open(target, READ, NOFOLLOW_LINKS).use { channel ->
                val destination = ByteBuffer.wrap(bytes)
                while (destination.hasRemaining()) if (channel.read(destination) <= 0) throw VaultFailure(VaultFailureCode.CORRUPT)
                if (channel.read(ByteBuffer.allocate(1)) != -1) throw VaultFailure(VaultFailureCode.CORRUPT)
            }
        }
    }

    private fun same(left: VaultPendingCreation?, right: VaultPendingCreation): Boolean =
        left != null && left.sameValue(right)
}

private fun randomTransactionId(): ByteArray = ByteArray(VaultPendingCreation.TRANSACTION_ID_BYTES).also {
    do { SecureRandom().nextBytes(it) } while (it.all { byte -> byte == 0.toByte() })
}

private fun ByteArray.hexString(): String = joinToString("") { "%02x".format(it) }

private fun validatePendingCreationFile(path: Path, size: Long) {
    val descriptor = try {
        Os.open(path.toString(), OsConstants.O_RDONLY or OsConstants.O_NOFOLLOW or OsConstants.O_NONBLOCK, 0)
    } catch (_: Exception) { throw VaultFailure(VaultFailureCode.CORRUPT) }
    try {
        val stat = Os.fstat(descriptor)
        if (!OsConstants.S_ISREG(stat.st_mode) || stat.st_size != size || stat.st_uid != Os.getuid() ||
            stat.st_nlink != 1L || stat.st_mode and 0x3F != 0) {
            throw VaultFailure(VaultFailureCode.CORRUPT)
        }
    } finally { Os.close(descriptor) }
}

private fun validateIncompletePendingCreationFile(path: Path, maximumSize: Long) {
    val descriptor = try {
        Os.open(path.toString(), OsConstants.O_RDONLY or OsConstants.O_NOFOLLOW or OsConstants.O_NONBLOCK, 0)
    } catch (_: Exception) { throw VaultFailure(VaultFailureCode.STORAGE) }
    try {
        val stat = Os.fstat(descriptor)
        if (maximumSize > Int.MAX_VALUE) throw VaultFailure(VaultFailureCode.STORAGE)
        validateVaultTemporaryAttributesAtMost(
            VaultTemporaryAttributes(
                OsConstants.S_ISREG(stat.st_mode), stat.st_size, stat.st_uid, stat.st_nlink, stat.st_mode,
            ),
            maximumSize.toInt(), Os.getuid(),
        )
    } catch (failure: VaultFailure) { throw failure }
    catch (_: Exception) { throw VaultFailure(VaultFailureCode.STORAGE) }
    finally {
        try { Os.close(descriptor) }
        catch (_: Exception) { throw VaultFailure(VaultFailureCode.STORAGE) }
    }
}
