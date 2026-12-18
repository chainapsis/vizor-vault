package com.keplr.vizor.vault

import android.view.Window
import android.view.WindowManager
import java.nio.ByteBuffer
import java.nio.CharBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
import java.nio.charset.StandardCharsets
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.NoSuchFileException
import java.nio.file.OpenOption
import java.nio.file.Path
import java.nio.file.StandardCopyOption
import java.nio.file.StandardOpenOption
import java.time.Clock
import java.time.YearMonth

/** Transport bounds only. Rust's vault-name rule (SECURITY.md) judges the content. */
internal object VaultAccountName {
    const val MAX_UTF8_BYTES = 128

    fun withinTransportBounds(value: String): String? {
        val encoded = try {
            StandardCharsets.UTF_8.newEncoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
                .encode(CharBuffer.wrap(value))
        } catch (_: CharacterCodingException) { return null }
        return value.takeIf { encoded.remaining() <= MAX_UTF8_BYTES }
    }
}

internal object PresentationRequest {
    private val sessionPattern = Regex("^[0-9a-f]{16}$")

    fun lockWallet(arguments: Any?): Boolean? {
        if (read(arguments)) return false
        val source = arguments as? Map<*, *> ?: return null
        if (source.keys != setOf("version", "publicFramePainted") ||
            !read(source - "publicFramePainted")) return null
        return source["publicFramePainted"] as? Boolean
    }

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
        val name = (source["name"] as? String)?.let(VaultAccountName::withinTransportBounds) ?: return null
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
    fun displayIdentity(arguments: Any?): Pair<ByteArray, ULong>? {
        val source = arguments as? Map<*, *> ?: return null
        val session = session(source, setOf("version", "session", "viewingGeneration")) ?: return null
        val wire = source["viewingGeneration"] as? String ?: return null
        if (wire.length !in 1..20) return null
        val generation = wire.toULongOrNull()?.takeIf { it > 0uL && it.toString() == wire } ?: return null
        return (sessionBytes(session) ?: return null) to generation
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

internal enum class PresentationCommitDurability { CONFIRMED, UNCERTAIN }

/** On-disk identity of one experimental ON/OFF setting. Each owns its value and pending files. */
internal enum class ExperimentalPreference(val fileName: String, magic: String, pending: String) {
    ONE_TIME_ADDRESS_VERIFICATION("one-time-address-verification", "VZOTAV1", "VZOTAVP1");

    val magic = magic.toByteArray(StandardCharsets.US_ASCII)
    val pending = pending.toByteArray(StandardCharsets.US_ASCII)
}

internal enum class ExperimentalPreferenceFaultPoint {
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

    /** Command 14 setup metadata: origin (1 created or 2 restored) + YYYY-MM. */
    fun setupCommand(origin: Int, month: String): ByteArray {
        if (origin !in 1..2 || !isCanonical(month)) throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        return byteArrayOf(origin.toByte()) + month.toByteArray(Charsets.US_ASCII)
    }
}

/** App-wide presentation and experimental policies, independent of wallet metadata. */
internal class AndroidVaultPresentationStore(
    private val directory: Path,
    private val experimentalFault: (ExperimentalPreferenceFaultPoint) -> Unit = {},
    private val deleteIfExists: (Path) -> Boolean = Files::deleteIfExists,
) {
    private val autoLockPath = directory.resolve("auto-lock.v1")
    private fun valuePath(preference: ExperimentalPreference) = directory.resolve(preference.fileName)
    private fun pendingPath(preference: ExperimentalPreference) =
        directory.resolve("${preference.fileName}.pending")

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
    fun readExperimental(preference: ExperimentalPreference): Boolean {
        if (hasExperimentalPending(preference)) throw VaultPresentationStorageException()
        return readExperimentalValue(preference) ?: false
    }

    private fun readExperimentalValue(preference: ExperimentalPreference): Boolean? {
        val bytes = readExperimentalBytes(preference) ?: return null
        return try { ExperimentalPreferenceCodec.decode(preference.magic, bytes) }
        finally { bytes.fill(0) }
    }

    @Synchronized
    fun beginExperimentalMutation(preference: ExperimentalPreference) {
        // An explicit retry may replace the same canonical pending marker.
        hasExperimentalPending(preference)
        writeAtomically(
            pendingPath(preference),
            preference.pending.copyOf(),
            beforeRename = { experimentalFault(ExperimentalPreferenceFaultPoint.BEFORE_PENDING_RENAME) },
            beforeDirectorySync = { experimentalFault(ExperimentalPreferenceFaultPoint.BEFORE_PENDING_DIRECTORY_SYNC) },
        )
    }

    @Synchronized
    fun writeExperimental(preference: ExperimentalPreference, enabled: Boolean): Boolean {
        if (!hasExperimentalPending(preference)) throw VaultPresentationStorageException()
        readExperimentalBytes(preference)?.fill(0)
        writeAtomically(
            valuePath(preference),
            ExperimentalPreferenceCodec.encode(preference.magic, enabled),
            beforeRename = { experimentalFault(ExperimentalPreferenceFaultPoint.BEFORE_VALUE_RENAME) },
            beforeDirectorySync = { experimentalFault(ExperimentalPreferenceFaultPoint.BEFORE_VALUE_DIRECTORY_SYNC) },
        )
        val observed = readExperimentalValue(preference) ?: throw VaultPresentationStorageException()
        if (observed != enabled) throw VaultPresentationStorageException()
        return observed
    }

    @Synchronized
    fun commitExperimentalMutation(preference: ExperimentalPreference): PresentationCommitDurability {
        if (!hasExperimentalPending(preference)) throw VaultPresentationStorageException()
        var unlinked = false
        return try {
            experimentalFault(ExperimentalPreferenceFaultPoint.BEFORE_PENDING_UNLINK)
            if (!deleteIfExists(pendingPath(preference))) {
                throw VaultPresentationStorageException()
            }
            unlinked = true
            experimentalFault(ExperimentalPreferenceFaultPoint.AFTER_PENDING_UNLINK)
            experimentalFault(ExperimentalPreferenceFaultPoint.BEFORE_COMMIT_DIRECTORY_SYNC)
            syncDirectory()
            PresentationCommitDurability.CONFIRMED
        } catch (_: Exception) {
            if (unlinked || pendingMarkerIsAbsent(preference)) PresentationCommitDurability.UNCERTAIN
            else throw VaultPresentationStorageException()
        }
    }

    private fun readExperimentalBytes(preference: ExperimentalPreference): ByteArray? =
        readExactPresentationRecord(valuePath(preference), preference.magic.size + 1)

    private fun hasExperimentalPending(preference: ExperimentalPreference): Boolean {
        val bytes = readExactPresentationRecord(pendingPath(preference), preference.pending.size) ?: return false
        return try {
            if (!bytes.contentEquals(preference.pending)) {
                throw VaultPresentationStorageException()
            }
            true
        } finally {
            bytes.fill(0)
        }
    }

    private fun pendingMarkerIsAbsent(preference: ExperimentalPreference): Boolean = try {
        !hasExperimentalPending(preference)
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

    private object ExperimentalPreferenceCodec {
        fun encode(magic: ByteArray, enabled: Boolean): ByteArray =
            magic + if (enabled) 1.toByte() else 0.toByte()

        fun decode(magic: ByteArray, bytes: ByteArray): Boolean {
            if (bytes.size != magic.size + 1 || !bytes.copyOfRange(0, magic.size).contentEquals(magic)) {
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

/** Keeps the window awake until the last visible presentation owner leaves. */
internal class AndroidIdlePreferenceController(
    private val read: () -> Boolean,
    private val write: (Boolean) -> Unit,
    private val scheduler: VaultScheduler,
) {
    private var prior: Boolean? = null
    private val owners = mutableSetOf<String>()
    private val secretOwners = mutableSetOf<Any>()

    @Synchronized fun begin(owner: String): Boolean {
        scheduler.requireMain()
        if (owners.add(owner)) ensureGrant()
        return true
    }

    @Synchronized fun beginSecret(owner: Any) {
        scheduler.requireMain()
        if (secretOwners.add(owner)) ensureGrant()
    }

    @Synchronized fun endSecret(owner: Any): Boolean {
        scheduler.requireMain()
        if (!secretOwners.remove(owner)) return false
        restoreIfUnowned()
        return true
    }

    @Synchronized fun end(owner: String): Boolean {
        scheduler.requireMain()
        if (!owners.remove(owner)) return false
        restoreIfUnowned()
        return true
    }

    private fun ensureGrant() {
        if (prior == null) prior = read()
        if (!read()) write(true)
    }

    private fun restoreIfUnowned() {
        if (owners.isNotEmpty() || secretOwners.isNotEmpty()) return
        val captured = prior
        prior = null
        captured?.let { if (read() != it) write(it) }
    }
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

/** Holds the lease and the brightness to restore. Rust decides who may show. */
internal class QrPresentationController(private val effects: QrPresentationEffects,
    private val decide: (facts: Int) -> Int = { NativeBridge.qrDisplay(it) }) {
    private data class Lease(val id: String, val snapshot: QrPresentationEffects.Snapshot)
    private var lease: Lease? = null

    @Synchronized
    fun begin(id: String, facts: Int): Boolean {
        val held = lease
        val shown = decide(if (held != null && held.id != id) facts or QrDisplay.HELD else facts)
        if (shown and QrDisplay.SHOW == 0) return false
        if (held == null) lease = Lease(id, effects.begin(id, shown and QrDisplay.BRIGHT != 0))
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
