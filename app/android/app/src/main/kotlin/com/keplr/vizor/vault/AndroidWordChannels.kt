package com.keplr.vizor.vault

import com.keplr.vizor.vault.MainActivity.NativeScope
import com.keplr.vizor.vault.MainActivity.ScopeKind
import io.flutter.embedding.engine.FlutterEngine
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicReference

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
        if (method == "recoveryCheck.verify") {
            receiveRecoveryCheck(engine, arguments, reply)
            return
        }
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

    internal val recoveryCheck = RecoveryCheckSlot()

    private fun receiveRecoveryCheck(engine: Any, arguments: Any?, reply: (Map<String, Any?>) -> Unit) {
        val fields = arguments as? Map<*, *>
        val operation = fields?.get("operation") as? String
        if (fields == null || fields.keys != setOf("version", "operation", "indices") ||
            fields["version"] != 1 || operation == null || !CredentialOperationProtocol.operation(operation)) {
            reply(emptyMap())
            return
        }
        fun response(status: String) = mapOf("version" to 1, "operation" to operation, "status" to status)
        fun failed(code: VaultFailureCode) = reply(response("failed") + ("code" to androidVaultChannelCode(code)))
        fun refusal(): VaultFailureCode? = when {
            host.credentialFlutterEngine !== engine -> VaultFailureCode.CANCELLED
            activity.recoveryCustodyFault() -> VaultFailureCode.STORAGE
            !wordDisplaySafe(engine) -> VaultFailureCode.INACTIVE
            else -> activity.admissionRefusal(Admit.READ)
        }
        val indices = fields["indices"] as? ByteArray
        if (indices == null || indices.size != 48 || indices.indices.step(2).any { (indices[it].toInt() and 255) >= 8 }) {
            failed(VaultFailureCode.INVALID_INPUT)
            return
        }
        refusal()?.let { failed(it); return }
        val ticket = activity.rustAdmission.ticket()
        val work = recoveryCheck.begin(indices) ?: return failed(VaultFailureCode.BUSY)
        try {
            host.probeExecutor.execute {
                val packet = try {
                    work.verify {
                        if (activity.rustAdmission.isCurrent(ticket)) NativeBridge.recoveryCheckVerify(it, it.capacity())
                        else null
                    }
                } catch (_: Throwable) { null }
                activity.runOnUiThread {
                    val current = recoveryCheck.finish(work)
                    try {
                        refusal()?.let { failed(it); return@runOnUiThread }
                        if (!current || !activity.rustAdmission.isCurrent(ticket)) {
                            failed(VaultFailureCode.CANCELLED)
                            return@runOnUiThread
                        }
                        if (packet == null || packet.size != 8) {
                            failed(VaultFailureCode.STORAGE)
                            return@runOnUiThread
                        }
                        val buffer = ByteBuffer.wrap(packet)
                        when (buffer.int) {
                            VaultStatusCode.OK -> when (buffer.int) {
                                1 -> reply(response("matched"))
                                2 -> reply(response("mismatch"))
                                3 -> reply(response("invalidWords"))
                                else -> failed(VaultFailureCode.STORAGE)
                            }
                            VaultStatusCode.INVALID_INPUT -> failed(VaultFailureCode.INVALID_INPUT)
                            VaultStatusCode.PENDING -> failed(VaultFailureCode.BUSY)
                            VaultStatusCode.VIEWING_STALE, VaultStatusCode.VIEWING_UNAVAILABLE,
                            VaultStatusCode.UNAVAILABLE -> failed(VaultFailureCode.UNAVAILABLE)
                            else -> failed(VaultFailureCode.STORAGE)
                        }
                    } finally { packet?.fill(0) }
                }
            }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            recoveryCheck.finish(work)
            failed(VaultFailureCode.UNAVAILABLE)
        }
    }

    fun wordDisplaySafe(engine: Any) = host.credentialFlutterEngine === engine && host.isForeground && host.nativeWindowFocused &&
        host.screenIsInteractive() && !activity.isDestroyed && !activity.isFinishing && activity.window.decorView.isAttachedToWindow && !host.appPrivacyCover.held
}

/** Main-thread admission. Only the worker or cancellation can take the queued input. */
internal class RecoveryCheckSlot {
    private var active: Work? = null

    fun begin(indices: ByteArray): Work? {
        if (active != null) return null
        return Work(indices).also { active = it }
    }

    fun cancel() { active?.cancel() }

    fun finish(work: Work): Boolean {
        if (active !== work) return false
        active = null
        val current = !work.cancelled
        work.cancel()
        return current
    }

    class Work(indices: ByteArray) {
        private val input = AtomicReference<ByteBuffer?>(ByteBuffer.allocateDirect(indices.size).put(indices))
        var cancelled = false
            private set

        fun cancel() {
            cancelled = true
            input.getAndSet(null)?.wipe()
        }

        fun verify(check: (ByteBuffer) -> ByteArray?): ByteArray? {
            val bytes = input.getAndSet(null) ?: return null
            return try {
                bytes.flip()
                check(bytes)
            } finally { bytes.wipe() }
        }

        private fun ByteBuffer.wipe() {
            clear()
            for (i in 0 until capacity()) put(i, 0)
        }
    }
}
