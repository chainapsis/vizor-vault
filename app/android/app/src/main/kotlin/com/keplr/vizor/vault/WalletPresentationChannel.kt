package com.keplr.vizor.vault

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** Avatar requests enter before the credential gates. Selection and profile
 * requests retain their separate position after the other channel handlers. */
internal class WalletPresentationChannel(
    private val foreground: () -> Boolean,
    private val available: () -> Boolean,
    private val context: () -> AndroidPassphraseContextKind,
    private val network: () -> Int,
    private val write: (String, Int, ByteArray, MethodChannel.Result, (Throwable?) -> Unit) -> Unit,
    private val read: () -> WalletPresentation = { WalletPresentation.read() },
) {
    private enum class Fields { NAME, AVATAR, PROFILE }

    fun handleSelection(call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "selectedWalletDisplayIdentity" -> {
                val request = PresentationRequest.displayIdentity(call.arguments)
                if (!foreground() || request == null) {
                    result.error("vault_inactive", "Wallet presentation is unavailable now.", null)
                } else try {
                    val (shortId, avatar, name) = WalletPresentation.selectedDisplayIdentity(request.first, request.second)
                    result.success(mapOf("version" to 2, "shortId" to shortId, "avatar" to avatar, "name" to name))
                } catch (_: Exception) {
                    result.error("vault_inactive", "Wallet presentation is unavailable now.", null)
                } finally { request.first.fill(0) }
            }
            "selectedWalletSummary" -> {
                val session = PresentationRequest.session(
                    call.arguments, setOf("version", "session"),
                )?.let(PresentationRequest::sessionBytes)
                if (!foreground() || session == null) {
                    result.error("vault_inactive", "Wallet presentation is unavailable now.", null)
                } else try {
                    val (number, count) = WalletPresentation.selectedWalletSummary(session)
                    result.success(mapOf("version" to 2, "number" to number, "count" to count))
                } catch (_: Exception) {
                    result.error("vault_inactive", "Wallet presentation is unavailable now.", null)
                } finally { session.fill(0) }
            }
            "walletSelectionSession" -> {
                if (!PresentationRequest.read(call.arguments)) {
                    result.error("invalid_argument", "Invalid wallet selection session request.", null)
                } else try {
                    result.success(mapOf("version" to 1, "session" to WalletPresentation.selectionSession()))
                } catch (error: Exception) {
                    result.error(androidVaultChannelCode(AndroidVaultStore.failureCode(error)), "Wallet selection is unavailable now.", null)
                }
            }
            "vaultPresentationRead" -> {
                if (!PresentationRequest.slotRead(call.arguments)) result.error("invalid_argument", "Invalid presentation read.", null)
                else readPresentation(result)
            }
            "vaultPresentationWrite" -> {
                val request = PresentationRequest.slotWrite(call.arguments)
                if (request == null) result.error("invalid_argument", "Invalid account name.", null)
                else writePresentation(request.first, request.second, result, request.third)
            }
            else -> return false
        }
        return true
    }

    fun handleAvatar(call: MethodCall, result: MethodChannel.Result): Boolean {
        if (call.method !in setOf("vaultAvatarRead", "vaultAvatarWrite")) return false
        val writing = call.method == "vaultAvatarWrite"
        val request = if (writing) VaultAvatarId.writeV2(call.arguments) else null
        if (if (writing) request == null else !PresentationRequest.slotRead(call.arguments)) {
            result.error("invalid_argument", "Invalid profile image request.", null)
            return true
        }
        if (!available()) {
            result.error("vault_unavailable", "Profile image is unavailable now.", null)
            return true
        }
        try {
            if (context() == AndroidPassphraseContextKind.PASSPHRASE) {
                if (writing) result.error("vault_unavailable", "Profile image is unavailable now.", null)
                else result.success(mapOf("version" to 2, "network" to network(), "avatar" to null, "session" to null))
            } else {
                val selected = read()
                if (request != null) {
                    val avatar = checkNotNull(VaultAvatarId.parse(request.first)).ordinal + 1
                    save(selected.name ?: "", avatar, request.second, result, Fields.AVATAR)
                } else result.success(mapOf(
                    "version" to 2, "network" to network(), "avatar" to selected.avatarId, "session" to selected.session,
                ))
            }
        } catch (_: Exception) {
            result.error("vault_storage", "Profile image could not be accessed.", null)
        }
        return true
    }

    private fun readPresentation(result: MethodChannel.Result) {
        if (!available()) {
            result.error("vault_inactive", "Account name is unavailable now.", null)
            return
        }
        try {
            val selected = WalletPresentation.readForContext(context(), read)
            result.success(mapOf(
                "version" to 2, "network" to network(), "accountName" to selected?.name, "session" to selected?.session,
            ))
        } catch (_: Exception) {
            result.error("vault_storage", "Account name could not be read.", null)
        }
    }

    private fun writePresentation(name: String, session: String, result: MethodChannel.Result, avatar: VaultAvatarId?) {
        try {
            val index = avatar?.let { it.ordinal + 1 } ?: read().avatar
            save(name, index, session, result, if (avatar == null) Fields.NAME else Fields.PROFILE)
        } catch (_: Exception) {
            result.error("vault_storage", "Account name could not be saved.", null)
        }
    }

    private fun save(name: String, avatar: Int, session: String, result: MethodChannel.Result, fields: Fields) {
        if (!available() || context() != AndroidPassphraseContextKind.BASE) {
            result.error("vault_unavailable", "Account name is unavailable now.", null)
            return
        }
        val expected = PresentationRequest.sessionBytes(session)
        if (expected == null) {
            result.error("invalid_argument", "Invalid account session.", null)
            return
        }
        val selected = try { read() } catch (_: Exception) {
            expected.fill(0)
            result.error("vault_storage", "Account settings could not be read.", null)
            return
        }
        if (selected.session != session) {
            expected.fill(0)
            result.error("vault_cancelled", "Account settings changed. Open them again.", null)
            return
        }
        // Activity owns the session bytes from here and delivers only after scope cleanup.
        write(name, avatar, expected, result) { failure ->
            if (failure != null) {
                val code = (failure as? VaultFailure)?.code ?: VaultFailureCode.STORAGE
                result.error(androidVaultChannelCode(code), "Account settings could not be saved.", null)
            } else try {
                val stored = read()
                val reply = mutableMapOf<String, Any?>(
                    "version" to 2, "network" to network(), "session" to stored.session,
                )
                if (fields != Fields.AVATAR) reply["accountName"] = stored.name
                if (fields != Fields.NAME) reply["avatar"] = stored.avatarId
                result.success(reply)
            } catch (_: Exception) {
                result.error("vault_storage", "Account settings could not be read.", null)
            }
        }
    }
}
