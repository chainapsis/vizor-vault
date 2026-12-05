package com.keplr.vizor.vault

import android.view.Window
import android.view.WindowManager
import java.nio.ByteBuffer
import java.nio.charset.StandardCharsets
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.NoSuchFileException
import java.nio.file.OpenOption
import java.nio.file.Path
import java.nio.file.StandardCopyOption
import java.nio.file.StandardOpenOption
import java.text.Normalizer
import java.time.Clock
import java.time.YearMonth

internal object VaultAccountName {
    const val MAX_UTF8_BYTES = 128

    fun canonical(value: String): String? {
        if (value.isEmpty()) return ""
        if (value != value.trim() || value.isBlank()) return null
        val normalized = Normalizer.normalize(value, Normalizer.Form.NFC)
        if (normalized != value || value.toByteArray(StandardCharsets.UTF_8).size > MAX_UTF8_BYTES) return null
        if (value.any(::isUnsafe)) return null
        return value
    }

    private fun isUnsafe(character: Char): Boolean = when (Character.getType(character)) {
        Character.CONTROL.toInt(), Character.FORMAT.toInt(), Character.LINE_SEPARATOR.toInt(),
        Character.PARAGRAPH_SEPARATOR.toInt(), Character.SURROGATE.toInt(),
        Character.PRIVATE_USE.toInt(), Character.UNASSIGNED.toInt() -> true
        else -> false
    }
}

internal object PresentationRequest {
    private val sessionPattern = Regex("^[0-9a-f]{16}$")

    fun read(arguments: Any?): Boolean {
        val source = arguments as? Map<*, *> ?: return false
        return source.keys == setOf("version") && source["version"] is Int && source["version"] == 1
    }

    fun slotRead(arguments: Any?): Boolean {
        val source = arguments as? Map<*, *> ?: return false
        return source.keys == setOf("version") && source["version"] is Int && source["version"] == 2
    }

    fun slotWrite(arguments: Any?): Triple<String, String, VaultAvatarId?>? {
        val source = arguments as? Map<*, *> ?: return null
        if ((source.keys != setOf("version", "name", "session") &&
             source.keys != setOf("version", "name", "session", "avatar")) ||
            source["version"] !is Int || source["version"] != 2) return null
        val name = (source["name"] as? String)?.let(VaultAccountName::canonical) ?: return null
        val session = (source["session"] as? String)?.takeIf(sessionPattern::matches) ?: return null
        val avatar = if (source.containsKey("avatar")) {
            VaultAvatarId.parse(source["avatar"] as? String ?: return null) ?: return null
        } else null
        return Triple(name, session, avatar)
    }

    fun session(arguments: Any?, expectedKeys: Set<String>): String? {
        val source = arguments as? Map<*, *> ?: return null
        if (source.keys != expectedKeys || source["version"] !is Int || source["version"] != 2) return null
        return (source["session"] as? String)?.takeIf(sessionPattern::matches)
    }

    fun sessionBytes(value: String): ByteArray? = value.takeIf(sessionPattern::matches)?.let { hex ->
        ByteArray(8) { index -> hex.substring(index * 2, index * 2 + 2).toInt(16).toByte() }
    }

    fun beginQr(arguments: Any?): Pair<String, Boolean>? {
        val source = arguments as? Map<*, *> ?: return null
        if (source.keys != setOf("version", "id", "boostBrightness") || source["version"] !is Int || source["version"] != 1) return null
        val id = source["id"] as? String ?: return null
        val boost = source["boostBrightness"] as? Boolean ?: return null
        return id.takeIf(::isId)?.let { it to boost }
    }

    fun endQr(arguments: Any?): String? {
        val source = arguments as? Map<*, *> ?: return null
        if (source.keys != setOf("version", "id") || source["version"] !is Int || source["version"] != 1) return null
        return (source["id"] as? String)?.takeIf(::isId)
    }

    private fun isId(id: String) = id.length == 64 && id.all { it in '0'..'9' || it in 'a'..'f' }
}

internal class VaultPresentationStorageException : Exception()

internal enum class QrAutoClosePolicy { UNTIMED, TIMED }

internal data class QrAutoClosePreferenceObservation(
    val policy: QrAutoClosePolicy,
    val retryRequired: Boolean,
) {
    val enabled: Boolean get() = policy == QrAutoClosePolicy.TIMED

    companion object {
        val OFF = QrAutoClosePreferenceObservation(QrAutoClosePolicy.UNTIMED, false)
        val ON = QrAutoClosePreferenceObservation(QrAutoClosePolicy.TIMED, false)
        val UNAVAILABLE = QrAutoClosePreferenceObservation(QrAutoClosePolicy.TIMED, true)
    }
}

internal enum class QrAutoCloseCommitDurability { CONFIRMED, UNCERTAIN }

internal sealed interface QrAutoClosePreferenceCommit {
    val observation: QrAutoClosePreferenceObservation

    data class Committed(
        override val observation: QrAutoClosePreferenceObservation,
        val durability: QrAutoCloseCommitDurability,
    ) : QrAutoClosePreferenceCommit

    data class Unchanged(
        override val observation: QrAutoClosePreferenceObservation,
    ) : QrAutoClosePreferenceCommit

    data class Unresolved(
        override val observation: QrAutoClosePreferenceObservation =
            QrAutoClosePreferenceObservation.UNAVAILABLE,
    ) : QrAutoClosePreferenceCommit
}

internal enum class QrAutoCloseStoreFaultPoint { BEFORE_UNLINK, AFTER_UNLINK, BEFORE_DIRECTORY_SYNC }

internal enum class OneTimeAddressVerificationStoreFaultPoint {
    BEFORE_PENDING_RENAME,
    BEFORE_PENDING_DIRECTORY_SYNC,
    BEFORE_VALUE_RENAME,
    BEFORE_VALUE_DIRECTORY_SYNC,
    BEFORE_PENDING_UNLINK,
    AFTER_PENDING_UNLINK,
    BEFORE_COMMIT_DIRECTORY_SYNC,
}

internal object VaultSetupMonth {
    fun local(clock: Clock = Clock.systemDefaultZone()): String = YearMonth.now(clock).toString()
    fun isCanonical(value: String): Boolean =
        value.matches(Regex("^[0-9]{4}-(0[1-9]|1[0-2])$")) && value.substring(0, 4).toInt() in 1..9999
}

/** App-wide QR and address-verification policies, independent of wallet metadata. */
internal class AndroidVaultPresentationStore(
    private val directory: Path,
    private val qrFault: (QrAutoCloseStoreFaultPoint) -> Unit = {},
    private val oneTimeAddressVerificationFault: (OneTimeAddressVerificationStoreFaultPoint) -> Unit = {},
    private val deleteIfExists: (Path) -> Boolean = Files::deleteIfExists,
) : QrAutoClosePreferenceStore {
    private val qrAutoClosePath = directory.resolve("qr-auto-close.v1")
    private val autoLockPath = directory.resolve("auto-lock.v1")
    private val oneTimeAddressVerificationPath = directory.resolve("one-time-address-verification")
    private val oneTimeAddressVerificationPendingPath =
        directory.resolve("one-time-address-verification.pending")

    @Synchronized fun readAutoLockDelay(): Int {
        try {
            val parent = try {
                Files.readAttributes(directory, java.nio.file.attribute.BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
            } catch (_: NoSuchFileException) { return AutoLockDelay.DEFAULT }
            if (!parent.isDirectory || Files.isSymbolicLink(directory)) throw VaultPresentationStorageException()
            val attributes = try {
                Files.readAttributes(autoLockPath, java.nio.file.attribute.BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
            } catch (_: NoSuchFileException) { return AutoLockDelay.DEFAULT }
            if (!attributes.isRegularFile || attributes.size() != 8L || Files.isSymbolicLink(autoLockPath)) throw VaultPresentationStorageException()
            val bytes = Files.newByteChannel(autoLockPath, setOf<OpenOption>(StandardOpenOption.READ, LinkOption.NOFOLLOW_LINKS)).use { channel ->
                val buffer = ByteBuffer.allocate(9)
                while (buffer.hasRemaining() && channel.read(buffer) > 0) { }
                buffer.flip()
                ByteArray(buffer.remaining()).also(buffer::get)
            }
            return try {
                if (bytes.size != 8 || !bytes.copyOfRange(0, 7).contentEquals("VZAUTO1".toByteArray(StandardCharsets.US_ASCII))) throw VaultPresentationStorageException()
                bytes.last().toInt().also { if (!AutoLockDelay.valid(it)) throw VaultPresentationStorageException() }
            } finally { bytes.fill(0) }
        } catch (failure: VaultPresentationStorageException) { throw failure }
        catch (_: Exception) { throw VaultPresentationStorageException() }
    }

    @Synchronized fun writeAutoLockDelay(delay: Int): Int {
        check(AutoLockDelay.valid(delay))
        writeAtomically(autoLockPath, "VZAUTO1".toByteArray(StandardCharsets.US_ASCII) + delay.toByte())
        return readAutoLockDelay().also { if (it != delay) throw VaultPresentationStorageException() }
    }

    @Synchronized
    fun readOneTimeAddressVerification(): Boolean {
        if (hasOneTimeAddressVerificationPending()) throw VaultPresentationStorageException()
        val bytes = readOneTimeAddressVerificationBytes() ?: return false
        return try { OneTimeAddressVerificationCodec.decode(bytes) }
        finally { bytes.fill(0) }
    }

    @Synchronized
    fun beginOneTimeAddressVerificationMutation() {
        // An explicit retry may replace the same canonical pending marker.
        hasOneTimeAddressVerificationPending()
        writeAtomically(
            oneTimeAddressVerificationPendingPath,
            ONE_TIME_ADDRESS_VERIFICATION_PENDING.copyOf(),
            beforeRename = {
                oneTimeAddressVerificationFault(
                    OneTimeAddressVerificationStoreFaultPoint.BEFORE_PENDING_RENAME,
                )
            },
            beforeDirectorySync = {
                oneTimeAddressVerificationFault(
                    OneTimeAddressVerificationStoreFaultPoint.BEFORE_PENDING_DIRECTORY_SYNC,
                )
            },
        )
    }

    @Synchronized
    fun writeOneTimeAddressVerification(enabled: Boolean): Boolean {
        if (!hasOneTimeAddressVerificationPending()) throw VaultPresentationStorageException()
        readOneTimeAddressVerificationBytes()?.fill(0)
        writeAtomically(
            oneTimeAddressVerificationPath,
            OneTimeAddressVerificationCodec.encode(enabled),
            beforeRename = {
                oneTimeAddressVerificationFault(
                    OneTimeAddressVerificationStoreFaultPoint.BEFORE_VALUE_RENAME,
                )
            },
            beforeDirectorySync = {
                oneTimeAddressVerificationFault(
                    OneTimeAddressVerificationStoreFaultPoint.BEFORE_VALUE_DIRECTORY_SYNC,
                )
            },
        )
        return enabled
    }

    @Synchronized
    fun commitOneTimeAddressVerificationMutation(): QrAutoCloseCommitDurability {
        if (!hasOneTimeAddressVerificationPending()) throw VaultPresentationStorageException()
        var unlinked = false
        return try {
            oneTimeAddressVerificationFault(
                OneTimeAddressVerificationStoreFaultPoint.BEFORE_PENDING_UNLINK,
            )
            if (!deleteIfExists(oneTimeAddressVerificationPendingPath)) {
                throw VaultPresentationStorageException()
            }
            unlinked = true
            oneTimeAddressVerificationFault(
                OneTimeAddressVerificationStoreFaultPoint.AFTER_PENDING_UNLINK,
            )
            oneTimeAddressVerificationFault(
                OneTimeAddressVerificationStoreFaultPoint.BEFORE_COMMIT_DIRECTORY_SYNC,
            )
            syncDirectory()
            QrAutoCloseCommitDurability.CONFIRMED
        } catch (_: Exception) {
            if (unlinked || pendingMarkerIsAbsent()) QrAutoCloseCommitDurability.UNCERTAIN
            else throw VaultPresentationStorageException()
        }
    }

    private fun readOneTimeAddressVerificationBytes(): ByteArray? =
        readExactPresentationRecord(
            oneTimeAddressVerificationPath,
            OneTimeAddressVerificationCodec.BYTES,
        )

    private fun hasOneTimeAddressVerificationPending(): Boolean {
        val bytes = readExactPresentationRecord(
            oneTimeAddressVerificationPendingPath,
            ONE_TIME_ADDRESS_VERIFICATION_PENDING.size,
        ) ?: return false
        return try {
            if (!bytes.contentEquals(ONE_TIME_ADDRESS_VERIFICATION_PENDING)) {
                throw VaultPresentationStorageException()
            }
            true
        } finally {
            bytes.fill(0)
        }
    }

    private fun pendingMarkerIsAbsent(): Boolean = try {
        !hasOneTimeAddressVerificationPending()
    } catch (_: VaultPresentationStorageException) {
        false
    }

    private fun readExactPresentationRecord(path: Path, expectedBytes: Int): ByteArray? {
        val directoryAttributes = try {
            Files.readAttributes(
                directory,
                java.nio.file.attribute.BasicFileAttributes::class.java,
                LinkOption.NOFOLLOW_LINKS,
            )
        } catch (_: NoSuchFileException) {
            return null
        } catch (_: Exception) {
            throw VaultPresentationStorageException()
        }
        if (!directoryAttributes.isDirectory || Files.isSymbolicLink(directory)) {
            throw VaultPresentationStorageException()
        }
        val attributes = try {
            Files.readAttributes(
                path,
                java.nio.file.attribute.BasicFileAttributes::class.java,
                LinkOption.NOFOLLOW_LINKS,
            )
        } catch (_: NoSuchFileException) {
            return null
        } catch (_: Exception) {
            throw VaultPresentationStorageException()
        }
        if (!attributes.isRegularFile || attributes.size() != expectedBytes.toLong() ||
            Files.isSymbolicLink(path)) {
            throw VaultPresentationStorageException()
        }
        return try {
            val options = setOf<OpenOption>(StandardOpenOption.READ, LinkOption.NOFOLLOW_LINKS)
            Files.newByteChannel(path, options).use { channel ->
                val buffer = ByteBuffer.allocate(expectedBytes + 1)
                while (buffer.hasRemaining() && channel.read(buffer) > 0) { }
                buffer.flip()
                if (buffer.remaining() != expectedBytes) {
                    throw VaultPresentationStorageException()
                }
                ByteArray(buffer.remaining()).also(buffer::get)
            }
        } catch (failure: VaultPresentationStorageException) {
            throw failure
        } catch (_: Exception) {
            throw VaultPresentationStorageException()
        }
    }

    @Synchronized
    override fun readQrAutoClosePreference(): QrAutoClosePreferenceObservation = when (readQrAutoCloseRaw()) {
        QrAutoCloseRaw.ABSENT -> QrAutoClosePreferenceObservation.OFF
        QrAutoCloseRaw.CANONICAL_ON -> QrAutoClosePreferenceObservation.ON
        QrAutoCloseRaw.UNAVAILABLE -> QrAutoClosePreferenceObservation.UNAVAILABLE
    }

    @Synchronized
    override fun enableQrAutoClose(): QrAutoClosePreferenceCommit {
        if (readQrAutoCloseRaw() == QrAutoCloseRaw.CANONICAL_ON) {
            return QrAutoClosePreferenceCommit.Unchanged(QrAutoClosePreferenceObservation.ON)
        }
        return try {
            writeAtomically(qrAutoClosePath, QR_AUTO_CLOSE_ON.copyOf())
            QrAutoClosePreferenceCommit.Committed(
                QrAutoClosePreferenceObservation.ON,
                QrAutoCloseCommitDurability.CONFIRMED,
            )
        } catch (_: Exception) {
            when (readQrAutoCloseRaw()) {
                QrAutoCloseRaw.CANONICAL_ON -> QrAutoClosePreferenceCommit.Committed(
                    QrAutoClosePreferenceObservation.ON,
                    QrAutoCloseCommitDurability.UNCERTAIN,
                )
                QrAutoCloseRaw.ABSENT ->
                    QrAutoClosePreferenceCommit.Unchanged(QrAutoClosePreferenceObservation.OFF)
                QrAutoCloseRaw.UNAVAILABLE -> QrAutoClosePreferenceCommit.Unresolved()
            }
        }
    }

    @Synchronized
    override fun disableQrAutoClose(): QrAutoClosePreferenceCommit {
        when (readQrAutoCloseRaw()) {
            QrAutoCloseRaw.ABSENT ->
                return QrAutoClosePreferenceCommit.Unchanged(QrAutoClosePreferenceObservation.OFF)
            QrAutoCloseRaw.UNAVAILABLE -> return QrAutoClosePreferenceCommit.Unresolved()
            QrAutoCloseRaw.CANONICAL_ON -> Unit
        }
        return try {
            validateDirectoryForQrPreference()
            qrFault(QrAutoCloseStoreFaultPoint.BEFORE_UNLINK)
            if (!deleteIfExists(qrAutoClosePath)) return resolveQrDisableFailure()
            qrFault(QrAutoCloseStoreFaultPoint.AFTER_UNLINK)
            qrFault(QrAutoCloseStoreFaultPoint.BEFORE_DIRECTORY_SYNC)
            syncDirectory()
            QrAutoClosePreferenceCommit.Committed(
                QrAutoClosePreferenceObservation.OFF,
                QrAutoCloseCommitDurability.CONFIRMED,
            )
        } catch (_: Exception) {
            resolveQrDisableFailure()
        }
    }

    private fun resolveQrDisableFailure(): QrAutoClosePreferenceCommit = when (readQrAutoCloseRaw()) {
        QrAutoCloseRaw.ABSENT -> QrAutoClosePreferenceCommit.Committed(
            QrAutoClosePreferenceObservation(QrAutoClosePolicy.UNTIMED, true),
            QrAutoCloseCommitDurability.UNCERTAIN,
        )
        QrAutoCloseRaw.CANONICAL_ON ->
            QrAutoClosePreferenceCommit.Unchanged(QrAutoClosePreferenceObservation.ON)
        QrAutoCloseRaw.UNAVAILABLE -> QrAutoClosePreferenceCommit.Unresolved()
    }

    private fun validateDirectoryForQrPreference() {
        val attributes = try {
            Files.readAttributes(directory, java.nio.file.attribute.BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
        } catch (_: Exception) {
            throw VaultPresentationStorageException()
        }
        if (!attributes.isDirectory || Files.isSymbolicLink(directory)) throw VaultPresentationStorageException()
    }

    private fun readQrAutoCloseRaw(): QrAutoCloseRaw {
        val attributes = try {
            Files.readAttributes(qrAutoClosePath, java.nio.file.attribute.BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
        } catch (_: NoSuchFileException) {
            return QrAutoCloseRaw.ABSENT
        } catch (_: Exception) {
            return QrAutoCloseRaw.UNAVAILABLE
        }
        if (!attributes.isRegularFile || attributes.size() != QR_AUTO_CLOSE_ON.size.toLong() ||
            Files.isSymbolicLink(qrAutoClosePath)) return QrAutoCloseRaw.UNAVAILABLE
        return try {
            val options = setOf<OpenOption>(StandardOpenOption.READ, LinkOption.NOFOLLOW_LINKS)
            Files.newByteChannel(qrAutoClosePath, options).use { channel ->
                val buffer = ByteBuffer.allocate(QR_AUTO_CLOSE_ON.size + 1)
                while (buffer.hasRemaining() && channel.read(buffer) > 0) { }
                buffer.flip()
                if (buffer.remaining() != QR_AUTO_CLOSE_ON.size) return QrAutoCloseRaw.UNAVAILABLE
                val bytes = ByteArray(buffer.remaining()).also(buffer::get)
                if (bytes.contentEquals(QR_AUTO_CLOSE_ON)) QrAutoCloseRaw.CANONICAL_ON
                else QrAutoCloseRaw.UNAVAILABLE
            }
        } catch (_: NoSuchFileException) {
            QrAutoCloseRaw.ABSENT
        } catch (_: Exception) {
            QrAutoCloseRaw.UNAVAILABLE
        }
    }

    private fun writeAtomically(
        path: Path,
        bytes: ByteArray,
        beforeRename: () -> Unit = {},
        beforeDirectorySync: () -> Unit = {},
    ) {
        try {
            if (Files.exists(directory) && (Files.isSymbolicLink(directory) || !Files.isDirectory(directory))) {
                throw VaultPresentationStorageException()
            }
            Files.createDirectories(directory)
            if (Files.isSymbolicLink(directory)) throw VaultPresentationStorageException()
            val temporary = directory.resolve(".${path.fileName}.${java.util.UUID.randomUUID()}.tmp")
            try {
                java.nio.channels.FileChannel.open(
                    temporary,
                    StandardOpenOption.CREATE_NEW,
                    StandardOpenOption.WRITE,
                ).use { channel ->
                    var source = ByteBuffer.wrap(bytes)
                    while (source.hasRemaining()) channel.write(source)
                    channel.force(true)
                }
                beforeRename()
                Files.move(temporary, path, StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
                beforeDirectorySync()
                syncDirectory()
            } finally { Files.deleteIfExists(temporary) }
        } catch (failure: VaultPresentationStorageException) {
            throw failure
        } catch (_: Exception) {
            throw VaultPresentationStorageException()
        } finally { bytes.fill(0) }
    }

    private fun syncDirectory() {
        java.nio.channels.FileChannel.open(directory, StandardOpenOption.READ).use { it.force(true) }
    }

    private enum class QrAutoCloseRaw { ABSENT, CANONICAL_ON, UNAVAILABLE }

    private companion object {
        val QR_AUTO_CLOSE_ON = "VZQRAUTO1".toByteArray(StandardCharsets.US_ASCII)
        val ONE_TIME_ADDRESS_VERIFICATION_PENDING =
            "VZOTAVP1".toByteArray(StandardCharsets.US_ASCII)
    }

    private object OneTimeAddressVerificationCodec {
        private val magic = "VZOTAV1".toByteArray(StandardCharsets.US_ASCII)
        const val BYTES = 8

        fun encode(enabled: Boolean): ByteArray = magic + if (enabled) 1.toByte() else 0.toByte()

        fun decode(bytes: ByteArray): Boolean {
            if (bytes.size != BYTES || !bytes.copyOfRange(0, magic.size).contentEquals(magic)) {
                throw VaultPresentationStorageException()
            }
            return when (bytes.last()) {
                0.toByte() -> false
                1.toByte() -> true
                else -> throw VaultPresentationStorageException()
            }
        }
    }
}

internal interface QrPresentationEffects {
    data class Snapshot(
        val keepScreenOn: Boolean,
        val brightness: Float,
        val appliedBrightness: Float?,
        val idleOwner: String? = null,
    )
    fun begin(id: String, boostBrightness: Boolean): Snapshot
    fun end(snapshot: Snapshot)
}

internal fun notePresentationActivity(arguments: Any?, foreground: Boolean,
    idle: AndroidIdlePreferenceController, result: io.flutter.plugin.common.MethodChannel.Result) {
    when {
        !PresentationRequest.read(arguments) -> result.error("invalid_argument", "Invalid presentation activity.", null)
        else -> {
            if (foreground) idle.noteUserActivity()
            result.success(mapOf("version" to 1, "status" to "noted"))
        }
    }
}

internal class AndroidIdlePreferenceController(
    private val read: () -> Boolean,
    private val write: (Boolean) -> Unit,
    private val scheduler: VaultScheduler,
) {
    private var prior: Boolean? = null
    private val owners = mutableSetOf<String>()
    private val secretOwners = mutableSetOf<Any>()
    private var lastActivity = scheduler.now()
    private var timer: AutoCloseable? = null
    private var timerGeneration = 0L
    private var granted = false

    @Synchronized fun noteUserActivity() {
        scheduler.requireMain()
        lastActivity = scheduler.now()
        cancelTimer()
        if (owners.isNotEmpty()) grantIfCurrent()
    }

    @Synchronized fun begin(owner: String): Boolean {
        scheduler.requireMain()
        if (owner in owners) return true
        owners += owner
        cancelTimer()
        grantIfCurrent()
        return true
    }

    @Synchronized fun beginSecret(owner: Any) {
        scheduler.requireMain()
        secretOwners += owner
        ensureGrant()
    }

    @Synchronized fun endSecret(owner: Any): Boolean {
        scheduler.requireMain()
        if (!secretOwners.remove(owner)) return false
        if (secretOwners.isEmpty()) {
            cancelTimer()
            if (owners.isEmpty()) restorePrior() else grantIfCurrent()
        }
        return true
    }

    @Synchronized fun end(owner: String): Boolean {
        scheduler.requireMain()
        if (!owners.remove(owner)) return false
        if (owners.isEmpty()) {
            cancelTimer()
            restorePrior()
        }
        return true
    }

    private fun grantIfCurrent() {
        val remaining = IDLE_GRANT_MS - (scheduler.now() - lastActivity).coerceAtLeast(0)
        if (remaining <= 0) { restorePrior(); return }
        ensureGrant()
        val generation = ++timerGeneration
        timer = scheduler.timeout(remaining) {
            synchronized(this) {
                scheduler.requireMain()
                if (generation != timerGeneration || owners.isEmpty()) return@synchronized
                timer = null
                if (scheduler.now() - lastActivity < IDLE_GRANT_MS) grantIfCurrent()
                else {
                    ++timerGeneration
                    restorePrior()
                }
            }
        }
    }

    private fun ensureGrant() {
        if (!granted) prior = read()
        if (!read()) write(true)
        granted = true
    }

    private fun restorePrior() {
        if (secretOwners.isNotEmpty()) { ensureGrant(); return }
        val captured = prior
        prior = null
        granted = false
        captured?.let { if (read() != it) write(it) }
    }

    private fun cancelTimer() {
        ++timerGeneration
        timer?.close()
        timer = null
    }

    private companion object { const val IDLE_GRANT_MS = 120_000L }
}

internal class AndroidRequestKeepAwakeController(private val idle: AndroidIdlePreferenceController) {
    private var id: String? = null
    @Synchronized fun begin(id: String): Boolean {
        this.id?.let { return it == id }
        if (!idle.begin("request:$id")) return false
        this.id = id
        return true
    }
    @Synchronized fun end(id: String): Boolean {
        if (this.id != id) return false
        this.id = null
        return idle.end("request:$id")
    }
    @Synchronized fun revokeAll(): Boolean {
        val current = id ?: return false
        id = null
        return idle.end("request:$current")
    }
}

internal class AndroidWindowQrPresentationEffects(
    private val window: Window,
    private val idle: AndroidIdlePreferenceController = AndroidIdlePreferenceController(
        { window.attributes.flags and WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0 },
        { enabled -> if (enabled) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON) else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON) },
        SystemVaultScheduler(),
    ),
) : QrPresentationEffects {
    override fun begin(id: String, boostBrightness: Boolean): QrPresentationEffects.Snapshot {
        val previousKeep = window.attributes.flags and WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0
        val previousBrightness = window.attributes.screenBrightness
        idle.begin("qr:$id")
        val applied = if (boostBrightness) 1.0f else null
        if (applied != null) window.attributes = window.attributes.apply { screenBrightness = applied }
        return QrPresentationEffects.Snapshot(previousKeep, previousBrightness, applied, "qr:$id")
    }

    override fun end(snapshot: QrPresentationEffects.Snapshot) {
        snapshot.appliedBrightness?.let { applied ->
            if (window.attributes.screenBrightness == applied) {
                window.attributes = window.attributes.apply { screenBrightness = snapshot.brightness }
            }
        }
        snapshot.idleOwner?.let(idle::end)
    }
}

internal class QrPresentationController(private val effects: QrPresentationEffects) {
    private data class Lease(val id: String, val snapshot: QrPresentationEffects.Snapshot)
    private var lease: Lease? = null

    @Synchronized
    fun begin(id: String, boostBrightness: Boolean, accountDisplayId: String? = null,
              authorized: (String) -> Boolean): Boolean {
        val existing = lease
        if (existing != null) return existing.id == id && authorized(id)
        if (!authorized(id)) return false
        lease = Lease(id, effects.begin(id, boostBrightness && id != accountDisplayId))
        return true
    }

    @Synchronized
    fun end(id: String): Boolean {
        val existing = lease ?: return false
        if (existing.id != id) return false
        lease = null
        effects.end(existing.snapshot)
        return true
    }

    @Synchronized
    fun revoke(id: String) { end(id) }

    @Synchronized
    fun revokeAll() {
        val existing = lease ?: return
        lease = null
        effects.end(existing.snapshot)
    }
}
