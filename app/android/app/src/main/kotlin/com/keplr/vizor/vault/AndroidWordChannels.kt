package com.keplr.vizor.vault

import com.keplr.vizor.vault.MainActivity.NativeScope
import com.keplr.vizor.vault.MainActivity.ScopeKind
import io.flutter.embedding.engine.FlutterEngine

/** Routes recovery and extra-word input, setup quizzes and authorized phrase display.
 * The activity host retains the live scopes, input owners and display borrow.
 */
internal class AndroidWordChannels(
    private val activity: MainActivity,
    private val host: AndroidSetupSession.Host,
) {
    fun receiveInput(flutterEngine: FlutterEngine, method: String, arguments: Any?, reply: (Map<String, Any?>) -> Unit) {
        if (method.startsWith("extraWord.")) receiveExtraWordInput(method, arguments, reply)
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
        val owner = host.wordDisplay
        if (owner == null) reply(WordDisplayReply.Failed(request, WordDisplayFailure.STALE_READ))
        else owner.receive(flutterEngine, request, method.endsWith(".consume"), reply)
    }

    private fun receiveExtraWordInput(method: String, arguments: Any?, reply: (Map<String, Any?>) -> Unit) {
        val fields = arguments as? Map<*, *>
        val id = fields?.get("id") as? String ?: "0".repeat(64)
        val keys = if (method == "extraWord.submit") setOf("version", "id", "token", "primary", "confirmation")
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
        if (method == "extraWord.begin") {
            when {
                !host.isForeground || !host.screenIsInteractive() -> { fail(VaultFailureCode.INACTIVE); return }
                host.appPrivacyCover.held -> { fail(VaultFailureCode.UNAVAILABLE); return }
            }
            if (host.extraWordInput != null) { fail(VaultFailureCode.BUSY); return }
            val scope = try { host.reserveScope(ScopeKind.PASSPHRASE, id) }
                catch (error: Exception) { reply(ExtraWordRelay.failure(id, error)); return }
            scope.committed = true
            val owner = try {
                ExtraWordRelay(activity, host, id, scope).also { relay ->
                    host.extraWordInput = relay
                    scope.owner.privateWork?.transfer { reason ->
                        relay.onScopeRetired(reason)
                    }
                }
            } catch (error: Exception) {
                host.finishScope(scope, true) { reply(ExtraWordRelay.failure(id, error)) }
                return
            }
            try { owner.begin(reply) }
            catch (error: Exception) {
                if (host.extraWordInput === owner) host.extraWordInput = null
                host.finishScope(scope, true) { reply(ExtraWordRelay.failure(id, error)) }
            }
            return
        }
        val owner = host.extraWordInput?.takeIf { it.id == id }
        if (owner == null) {
            if (method == "extraWord.cancel" && !host.custodyFault)
                reply(mapOf("version" to 1, "id" to id, "status" to "absent"))
            else fail(VaultFailureCode.CANCELLED)
            return
        }
        when (method) {
            "extraWord.submit" -> {
                // Channel decoder wipes input after this synchronous relay copies
                // into direct buffers. Cover loss is reported by Rust facts.
                owner.submit(fields, reply)
            }
            "extraWord.await" -> owner.awaitOpened(reply)
            "extraWord.cancel" -> {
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

    internal fun presentPhrase(id: String, admission: CredentialOperationAdmission? = null,
        completion: (Result<Unit>) -> Unit) {
        val engine = host.credentialFlutterEngine
        if (admission == null || engine == null) {
            completion(Result.failure(VaultFailure(VaultFailureCode.UNAVAILABLE))); return
        }
        val scope = try { host.reserveScope(ScopeKind.PHRASE, id) }
            catch (error: Exception) { completion(Result.failure(error)); return }
        val child = try { admission.admitNative(
            { host.nativeScope === scope && scope.owner.isCurrent && host.credentialFlutterEngine === engine },
            { if (host.nativeScope === scope) host.wordDisplay?.interrupt() })
        } catch (failure: Exception) { host.finishScope(scope, true) { completion(Result.failure(failure)) }; return }
        scope.credential = child
        scope.committed = true
        val request = WordDisplayRequest(id)
        val securityLogTicket = activity.beginPhraseViewLog()
        var phrasePublished = false
        var authorized = false
        lateinit var display: WordDisplayOwner
        display = WordDisplayOwner(host.privateWorkEffects, request, engine,
            admission = {
                when {
                    host.nativeScope !== scope || !scope.owner.isCurrent || host.wordDisplay !== display -> WordDisplayFailure.STALE_READ
                    !authorized -> WordDisplayFailure.DENIED
                    host.custodyFault -> WordDisplayFailure.CLEANUP_UNCERTAIN
                    !wordDisplaySafe(engine) -> WordDisplayFailure.INACTIVE
                    else -> null
                }
            },
            read = { reply ->
                host.idlePreferences.beginSecret(display)
                activity.nativeVault.consumePhrase(id) { result ->
                    reply(result.mapCatching { packet ->
                        val words = AndroidPhraseWords(checkNotNull(packet))
                        WordDisplayReply.Words(request, phraseDictionary, words::wordIndex, words::close,
                            published = {
                                phrasePublished = true
                                activity.endPhraseViewLog(securityLogTicket)
                            })
                    })
                }
            },
            closeNative = { _, done ->
                if (!phrasePublished) activity.cancelPhraseViewLog(securityLogTicket)
                if (host.wordDisplay === display) host.phraseAuthorizationReady = null
                activity.nativeVault.closePhrase(id) { cleanup ->
                    val clean = cleanup.isSuccess && !host.custodyFault
                    if (!clean) host.phraseFault = true
                    host.finishScope(scope, clean) { host.idlePreferences.endSecret(display); done(clean) }
                }
            }, settled = ::wordBorrowSettled)
        host.wordDisplay = display
        host.phraseStarting = true
        try {
            val deadline = protectedActionDeadline(android.os.SystemClock.elapsedRealtime())
                ?: throw VaultFailure(VaultFailureCode.EXPIRED)
            activity.nativeVault.revealPhrase(id, deadline,
                { failure -> display.close(wordDisplayEnd(failure)) },
                { publish -> awaitPhrasePrivacy(engine, display) { authorized = true; publish() } }) { result ->
                if (result.isFailure) {
                    if (!child.completedSuccessfully) completion(result.map { Unit })
                    display.close(wordDisplayEnd(result.exceptionOrNull()))
                }
            }
        } catch (error: Exception) {
            if (!child.completedSuccessfully) completion(Result.failure(error))
            display.close(wordDisplayEnd(error))
        } finally { host.phraseStarting = false }
    }

    private val phraseDictionary by lazy { consumeRecoveryDictionary(NativeBridge.vaultDictionary()) }
    fun wordDisplaySafe(engine: Any) = host.credentialFlutterEngine === engine && host.isForeground && host.nativeWindowFocused &&
        host.screenIsInteractive() && !activity.isDestroyed && !activity.isFinishing && activity.window.decorView.isAttachedToWindow && !host.appPrivacyCover.held
    private fun awaitPhrasePrivacy(engine: Any, display: WordDisplayOwner, publish: () -> Unit) {
        if (host.credentialFlutterEngine !== engine || host.wordDisplay !== display || display.isTerminal)
            throw VaultFailure(VaultFailureCode.CANCELLED)
        // The coordinator keeps its original grant, selected owner, deadline and timer.
        host.phraseAuthorizationReady = {
            if (host.wordDisplay === display && !display.isTerminal && !host.custodyFault && wordDisplaySafe(engine)) {
                host.phraseAuthorizationReady = null
                val root = host.nativeScope?.takeIf { it.kind == ScopeKind.PHRASE && it.id == display.request.id }?.owner
                if (root?.privateWork?.phase(PrivateWorkPhase.PRIVATE) == true) publish()
            }
        }
        host.phraseAuthorizationReady?.invoke()
    }
    private fun wordBorrowSettled(clean: Boolean) {
        if (!clean) host.appPrivacyCover.observeInventory(PrivacyInventory.UNAVAILABLE)
        host.appPrivacyCover.wordBorrowSettled()
    }
    fun wordDisplayEnd(error: Throwable?): WordDisplayEnd = when ((error as? VaultFailure)?.code) {
        VaultFailureCode.EXPIRED -> WordDisplayEnd.EXPIRED
        VaultFailureCode.CANCELLED -> WordDisplayEnd.CANCELLED
        else -> WordDisplayEnd.INTERRUPTED
    }
}
