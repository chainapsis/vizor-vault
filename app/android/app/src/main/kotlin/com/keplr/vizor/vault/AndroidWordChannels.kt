package com.keplr.vizor.vault

import com.keplr.vizor.vault.MainActivity.NativeScope
import com.keplr.vizor.vault.MainActivity.ScopeKind
import io.flutter.embedding.engine.FlutterEngine

/** Routes recovery and passphrase-account input, setup quizzes and setup word display.
 * The activity host retains the live scopes, input owners and display borrow.
 */
internal class AndroidWordChannels(
    private val activity: MainActivity,
    private val host: AndroidSetupSession.Host,
) {
    fun receiveInput(flutterEngine: FlutterEngine, method: String, arguments: Any?, reply: (Map<String, Any?>) -> Unit) {
        if (method.startsWith("passphraseAccount.")) receivePassphraseAccountInput(method, arguments, reply)
        else receiveRecoveryInput(flutterEngine, method, arguments, reply)
    }

    fun receiveDisplay(flutterEngine: Any, method: String, request: WordDisplayRequest, reply: (WordDisplayReply) -> Unit) {
        if (method.startsWith("wordDisplay.setup.") || method == "quizDisplay.setup.choose") {
            val parent = host.setupFlow
            if (parent == null || request.id != parent.id || request.generation != parent.generation) {
                reply(WordDisplayReply.Failed(request, WordDisplayFailure.STALE_READ)); return
            }
            parent.receiveDisplay(method, request, reply)
            return
        }
        reply(WordDisplayReply.Failed(request, WordDisplayFailure.INVALID_REQUEST))
    }

    private fun receivePassphraseAccountInput(method: String, arguments: Any?, reply: (Map<String, Any?>) -> Unit) {
        val fields = arguments as? Map<*, *>
        val id = fields?.get("id") as? String ?: "0".repeat(64)
        val keys = if (method == "passphraseAccount.submit") setOf("version", "id", "token", "primary", "confirmation")
            else setOf("version", "id")
        fun fail(code: VaultFailureCode) = reply(mapOf(
            "version" to 1, "id" to id, "status" to "failed",
            "code" to when (code) {
                VaultFailureCode.BUSY -> "vault_busy"
                VaultFailureCode.INACTIVE -> "vault_inactive"
                VaultFailureCode.CANCELLED -> "vault_cancelled"
                VaultFailureCode.EXPIRED -> "vault_expired"
                VaultFailureCode.DENIED -> "vault_denied"
                VaultFailureCode.UNAVAILABLE -> "vault_unavailable"
                else -> "vault_storage"
            },
        ))
        if (fields == null || fields.keys != keys || fields["version"] != 1 || !CredentialOperationProtocol.operation(id)) {
            fail(VaultFailureCode.STORAGE); return
        }
        if (method == "passphraseAccount.begin") {
            when {
                !host.isForeground || !host.screenIsInteractive() -> { fail(VaultFailureCode.INACTIVE); return }
                host.appPrivacyCover.held -> { fail(VaultFailureCode.UNAVAILABLE); return }
            }
            if (host.passphraseAccountInput != null) { fail(VaultFailureCode.BUSY); return }
            val scope = try { host.reserveScope(ScopeKind.PASSPHRASE, id) }
                catch (error: Exception) { reply(PassphraseAccountRelay.failure(id, error)); return }
            scope.committed = true
            val owner = try {
                PassphraseAccountRelay(activity, host, id, scope).also { relay ->
                    host.passphraseAccountInput = relay
                    scope.owner.privateWork?.transfer { reason ->
                        relay.onScopeRetired(reason)
                    }
                }
            } catch (error: Exception) {
                host.finishScope(scope, true) { reply(PassphraseAccountRelay.failure(id, error)) }
                return
            }
            try { owner.begin(reply) }
            catch (error: Exception) {
                if (host.passphraseAccountInput === owner) host.passphraseAccountInput = null
                host.finishScope(scope, true) { reply(PassphraseAccountRelay.failure(id, error)) }
            }
            return
        }
        val owner = host.passphraseAccountInput?.takeIf { it.id == id }
        if (owner == null) {
            if (method == "passphraseAccount.cancel" && !host.custodyFault)
                reply(mapOf("version" to 1, "id" to id, "status" to "absent"))
            else fail(VaultFailureCode.CANCELLED)
            return
        }
        when (method) {
            "passphraseAccount.submit" -> {
                // Channel decoder wipes input after this synchronous relay copies
                // into direct buffers. Cover loss is reported by Rust facts.
                owner.submit(fields, reply)
            }
            "passphraseAccount.await" -> owner.awaitOpened(reply)
            "passphraseAccount.cancel" -> {
                if (host.custodyFault) { fail(VaultFailureCode.STORAGE); return }
                owner.cancelInput(reply)
            }
            else -> fail(VaultFailureCode.STORAGE)
        }
    }

    private fun receiveRecoveryInput(engine: Any, method: String, arguments: Any?,
        reply: (Map<String, Any?>) -> Unit) {
        val request = RecoveryInputRequest.parse(method, arguments)
        if (request == null) { reply(emptyMap()); return }
        fun failed(code: VaultFailureCode) = reply(request.reply("failed", mapOf("code" to
            if (code in setOf(VaultFailureCode.BUSY, VaultFailureCode.INACTIVE, VaultFailureCode.CANCELLED,
                VaultFailureCode.EXPIRED, VaultFailureCode.DENIED, VaultFailureCode.UNAVAILABLE))
                androidVaultChannelCode(code) else "vault_storage")))
        val parent = host.setupFlow
        val scope = host.setupScope
        if (parent == null || scope == null || parent.id != request.id ||
            parent.generation != request.generation) {
            if (method == "recoveryInput.cancel") reply(request.reply("absent"))
            else failed(VaultFailureCode.CANCELLED)
            return
        }
        val frame = parent.snapshot()
        if (frame["phase"] != SetupBackupPhase.RESTORE_INPUT.wire || frame["revision"] != request.revision ||
            parent.isTerminal || host.credentialFlutterEngine !== engine || host.nativeScope !== scope || !scope.owner.isCurrent) {
            failed(VaultFailureCode.CANCELLED); return
        }
        try {
            if (method == "recoveryInput.cancel") {
                reply(parent.recoveryInputCancel(request))
                return
            }
            if (activity.recoveryCustodyFault()) throw VaultFailure(VaultFailureCode.STORAGE)
            if (!wordDisplaySafe(engine)) throw VaultFailure(VaultFailureCode.INACTIVE)
            when (method) {
                "recoveryInput.begin" -> reply(parent.recoveryInputBegin(engine, request))
                "recoveryInput.submit" -> reply(parent.recoveryInputSubmit(request))
            }
        } catch (error: Exception) { failed(AndroidVaultStore.failureCode(error)) }
    }

    fun wordDisplaySafe(engine: Any) = host.credentialFlutterEngine === engine && host.isForeground && host.nativeWindowFocused &&
        host.screenIsInteractive() && !activity.isDestroyed && !activity.isFinishing && activity.window.decorView.isAttachedToWindow && !host.appPrivacyCover.held
}
