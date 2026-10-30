package com.chainapsis.seal

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

internal enum class VaultAvatarId(val wire: String) {
    PROFILE_01("01"), PROFILE_02("02"), PROFILE_03("03"), PROFILE_04("04"), PROFILE_05("05"),
    PROFILE_06("06"), PROFILE_07("07"), PROFILE_08("08"), PROFILE_09("09"), PROFILE_10("10"),
    PROFILE_11("11"), PROFILE_12("12"), PROFILE_13("13"), PROFILE_14("14"), PROFILE_15("15");

    companion object {
        private val byWire = entries.associateBy(VaultAvatarId::wire)
        fun parse(value: String): VaultAvatarId? = byWire[value]
        fun isValid(value: String): Boolean = parse(value) != null
        fun write(arguments: Any?): String? {
            val source = arguments as? Map<*, *> ?: return null
            if (source.keys != setOf("version", "avatar") ||
                source["version"] !is Int || source["version"] != 1) return null
            return (source["avatar"] as? String)?.let(::parse)?.wire
        }
    }
}

internal enum class VaultHomeImageId(val wire: String) {
    LETTER("letter"), RONIN("ronin"), DRAGON("dragon"), WARDEN("warden"), SEER("seer"), CAMP("camp");

    companion object {
        private val byWire = entries.associateBy(VaultHomeImageId::wire)
        fun isValid(value: String): Boolean = byWire.containsKey(value)
        fun write(arguments: Any?): String? {
            val source = arguments as? Map<*, *> ?: return null
            if (source.keys != setOf("version", "homeImage") ||
                source["version"] !is Int || source["version"] != 1) return null
            return (source["homeImage"] as? String)?.takeIf(::isValid)
        }
    }
}

internal data class VaultAvatarContext(
    val network: VaultNetwork,
    val networkEpoch: Long,
    val kind: AndroidPassphraseContextKind,
    val admission: Long,
    val storage: Long,
    val foreground: Long,
)

/** Public asset metadata only; callers fence each store access and reply with native state. */
internal class AndroidVaultAvatarChannel(
    private val capture: () -> VaultAvatarContext?,
    private val admission: AndroidRustAdmission,
    private val storageGate: AndroidVaultStorageGate,
    private val inventoryLocked: () -> Boolean,
    private val store: () -> AndroidVaultPresentationStore,
    private val worker: (() -> Unit) -> Unit,
    private val main: (() -> Unit) -> Unit,
) {
    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        val homeImage = when (call.method) {
            "vaultAvatarRead", "vaultAvatarWrite" -> false
            "vaultHomeImageRead", "vaultHomeImageWrite" -> true
            else -> return false
        }
        val writing = call.method == "vaultAvatarWrite" || call.method == "vaultHomeImageWrite"
        val selected = if (!writing) null else if (homeImage) VaultHomeImageId.write(call.arguments)
            else VaultAvatarId.write(call.arguments)
        val label = if (homeImage) "Home image" else "Profile image"
        if (if (writing) selected == null else !PresentationRequest.read(call.arguments)) {
            result.error("invalid_argument", "Invalid ${label.lowercase()} request.", null)
            return true
        }
        fun unavailable() = result.error("vault_unavailable", "$label is unavailable now.", null)
        fun storageFailure() = result.error("vault_storage", "$label could not be accessed.", null)
        fun reply(context: VaultAvatarContext, value: String?) = result.success(mapOf(
            "version" to 1, "network" to if (context.network == VaultNetwork.MAINNET) 0 else 1,
            (if (homeImage) "homeImage" else "avatar") to value,
        ))
        try {
            val context = capture()
            if (context == null || context.kind == AndroidPassphraseContextKind.UNAVAILABLE) {
                unavailable(); return true
            }
            if (context.kind == AndroidPassphraseContextKind.PASSPHRASE) {
                if (writing) unavailable()
                else if (!guarded(context) {
                    reply(context, if (homeImage) VaultHomeImageId.LETTER.wire else null)
                }) unavailable()
                return true
            }
            var selectedStore: AndroidVaultPresentationStore? = null
            var identity: VaultPresentationIdentity? = null
            if (!guarded(context) {
                val selected = store()
                selectedStore = selected
                identity = selected.openExisting()
            }) { unavailable(); return true }
            val currentStore = checkNotNull(selectedStore)
            val generation = identity?.generation?.copyOf()
            // Only inventory runs asynchronously. Tiny bounded metadata I/O and
            // publication run together under the existing native admission fence.
            worker {
                val locked = runCatching(inventoryLocked).getOrDefault(false)
                main {
                    try {
                        if (!guarded(context) {
                            val current = currentStore.openExisting()
                            if (!locked || !sameGeneration(generation, current?.generation)) {
                                unavailable()
                            } else {
                                val bound = current ?: currentStore.bootstrapExisting()
                                val value = if (homeImage) {
                                    if (writing) currentStore.writeHomeImage(bound, checkNotNull(selected))
                                    else currentStore.readHomeImage(bound)
                                } else {
                                    if (writing) currentStore.writeAvatar(bound, checkNotNull(selected))
                                    else currentStore.readAvatar(bound)
                                }
                                reply(context, value)
                            }
                        }) unavailable()
                    } catch (_: Exception) { storageFailure() }
                }
            }
        } catch (_: Exception) { storageFailure() }
        return true
    }

    private fun guarded(expected: VaultAvatarContext, body: () -> Unit): Boolean =
        admission.dispatch(expected.admission) {
            if (capture() != expected) false
            else storageGate.acquireObservation().use {
                if (!storageGate.isObservationCurrent(expected.storage)) false else { body(); true }
            }
        } ?: false

    private fun sameGeneration(first: ByteArray?, second: ByteArray?): Boolean =
        if (first == null || second == null) first == null && second == null else first.contentEquals(second)
}
