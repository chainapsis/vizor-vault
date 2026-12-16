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
        if (method == "wordDisplay.setup.advance" || method == "quizDisplay.setup.choose")
            receiveSetupDisplay(flutterEngine, method, request, reply)
        else {
            val owner = host.wordDisplay
            if (request.setup && host.setupFlow?.snapshot()?.get("phase") == SetupBackupPhase.QUIZ_READY.wire)
                reply(WordDisplayReply.Failed(request, WordDisplayFailure.STALE_READ))
            else if (owner == null) reply(WordDisplayReply.Failed(request, WordDisplayFailure.STALE_READ))
            else owner.receive(flutterEngine, request, method.endsWith(".consume"), reply)
        }
    }

    private fun receiveExtraWordInput(method: String, arguments: Any?, reply: (Map<String, Any?>) -> Unit) {
        val fields = arguments as? Map<*, *>
        val id = fields?.get("id") as? String ?: "0".repeat(64)
        val keys = if (method == "extraWord.submit") setOf("version", "id", "token", "primary", "confirmation")
            else setOf("version", "id")
        fun fail(code: VaultFailureCode) = reply(ExtraWordInputOwner.failure(id, VaultFailure(code)))
        if (fields == null || fields.keys != keys || fields["version"] != 1 || !CredentialOperationProtocol.operation(id)) {
            fail(VaultFailureCode.STORAGE); return
        }
        if (method == "extraWord.begin") {
            when {
                !host.isForeground || !host.screenIsInteractive() -> { fail(VaultFailureCode.INACTIVE); return }
                host.appPrivacyCover.held -> { fail(VaultFailureCode.UNAVAILABLE); return }
                host.custodyFault -> { fail(VaultFailureCode.STORAGE); return }
                host.custodyBusy || host.extraWordInput?.hasWork == true -> { fail(VaultFailureCode.BUSY); return }
            }
            val scope = try { host.reserveScope(ScopeKind.PASSPHRASE, id) }
                catch (error: Exception) { reply(ExtraWordInputOwner.failure(id, error)); return }
            var reported = false
            val owner = ExtraWordInputOwner(id, activity.nativeVault, { host.isForeground && host.screenIsInteractive() }) { outcome ->
                if (!reported) {
                    reported = true
                    host.finishScope(scope, verifiedCustodyCleanup(outcome, activity.nativeVault.hasCleanupFault)) {
                        host.appPrivacyCover.reconsiderSafety()
                    }
                }
            }
            host.extraWordInput = owner
            scope.committed = true
            try { owner.begin(reply) }
            catch (error: Exception) {
                owner.close { reply(ExtraWordInputOwner.failure(id, error)) }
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
                if (host.appPrivacyCover.held) {
                    owner.close { fail(VaultFailureCode.INACTIVE) }
                } else owner.submit(fields, reply)
            }
            "extraWord.await" -> owner.awaitOpened(reply)
            "extraWord.cancel" -> {
                if (host.custodyFault) { fail(VaultFailureCode.STORAGE); return }
                owner.close { outcome ->
                    if (outcome.isFailure) fail(VaultFailureCode.STORAGE)
                    else reply(mapOf("version" to 1, "id" to id, "status" to "closed"))
                }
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
        val owner = host.recoveryOwner
        val scope = host.setupScope
        if (parent == null || owner == null || scope == null || parent.id != request.id ||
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
                reply(request.reply(if (owner.cancelInput(request.operation)) "closed" else "absent"))
                return
            }
            if (activity.recoveryCustodyFault()) throw VaultFailure(VaultFailureCode.STORAGE)
            if (!wordDisplaySafe(engine)) throw VaultFailure(VaultFailureCode.INACTIVE)
            when (method) {
                "recoveryInput.begin" -> reply(request.reply("input", mapOf("token" to owner.beginInput(request.operation))))
                "recoveryInput.submit" -> {
                    val accepted = owner.submitInput(request.operation, checkNotNull(request.token), checkNotNull(request.indices))
                    reply(request.reply(if (accepted) "accepted" else "invalidWords"))
                }
            }
        } catch (error: Exception) { failed(AndroidVaultStore.failureCode(error)) }
    }

    fun installSetupWordDisplay(snapshot: Map<String, Any>, scope: NativeScope,
        overlay: AndroidRecoveryOwner, parent: SetupFlowOwner) {
        if (host.wordDisplay?.isTerminal == false) throw VaultFailure(VaultFailureCode.BUSY)
        val engine = host.credentialFlutterEngine ?: throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        val quiz = snapshot["phase"] == SetupBackupPhase.QUIZ_READY.wire
        val request = WordDisplayRequest(parent.id, parent.generation, snapshot["revision"] as Long,
            if (quiz) snapshot["round"] as Int else null)
        lateinit var display: WordDisplayOwner
        display = WordDisplayOwner(host.privateWorkEffects, request, engine,
            admission = {
                val current = parent.snapshot()
                when {
                    host.setupFlow !== parent || host.setupScope !== scope || host.nativeScope !== scope || !scope.owner.isCurrent ||
                        host.wordDisplay !== display || parent.isTerminal || current["phase"] != (if (quiz) "quizReady" else "wordsReady") ||
                        current["revision"] != request.revision -> WordDisplayFailure.STALE_READ
                    activity.recoveryCustodyFault() -> WordDisplayFailure.CLEANUP_UNCERTAIN
                    !wordDisplaySafe(engine) -> WordDisplayFailure.INACTIVE
                    else -> null
                }
            }, read = { reply ->
                parent.displayReadStarted(request)
                if (quiz) host.idlePreferences.beginSecret(parent)
                if (!quiz) host.idlePreferences.beginSecret(display)
                reply(runCatching { if (quiz) overlay.consumePublicQuiz(request) else overlay.consumePublicWords(request) }
                    .onFailure { if (quiz) parent.recordQuizFailure((it as? VaultFailure)?.code) })
            },
            closeNative = { reason, done ->
                if (reason == WordDisplayEnd.SUSPENDED) {
                    parent.suspendDisplay()
                    val clean = runCatching(overlay::suspendDisplay).isSuccess
                    host.idlePreferences.endSecret(display)
                    host.idlePreferences.endSecret(parent)
                    done(clean)
                    if (!clean) parent.cancel(VaultFailureCode.STORAGE)
                    return@WordDisplayOwner
                }
                if (quiz) {
                    // The read's own indices were wiped after synchronous packet encoding.
                    // Do not erase the successor that Rust prepared during choose.
                    if (reason != WordDisplayEnd.CONTINUED) parent.recordQuizCleanup(reason, true)
                    done(true)
                    if (reason != WordDisplayEnd.CONTINUED) parent.cancel(if (reason == WordDisplayEnd.CANCELLED)
                        VaultFailureCode.CANCELLED else if (reason == WordDisplayEnd.EXPIRED) VaultFailureCode.EXPIRED
                        else VaultFailureCode.RECOVERY_INTERRUPTED)
                    return@WordDisplayOwner
                }
                val erased = runCatching(overlay::clearPublicWords).isSuccess
                if (!erased) host.recoveryFault = true
                if (parent.quizProtected && !erased) {
                    parent.recordQuizCleanup(WordDisplayEnd.INTERRUPTED, false)
                    host.idlePreferences.endSecret(display)
                    done(false)
                    parent.cancel(VaultFailureCode.STORAGE)
                    return@WordDisplayOwner
                }
                if (reason == WordDisplayEnd.CONTINUED && erased) {
                    host.idlePreferences.endSecret(display)
                    done(true)
                }
                else parent.cancel(if (reason == WordDisplayEnd.EXPIRED) VaultFailureCode.EXPIRED
                    else if (reason == WordDisplayEnd.CANCELLED) VaultFailureCode.CANCELLED
                    else VaultFailureCode.RECOVERY_INTERRUPTED) {
                    host.idlePreferences.endSecret(display)
                    done(erased && !host.recoveryFault && !activity.nativeVault.hasCleanupFault && it["code"] != "vault_storage")
                }
            }, settled = ::wordBorrowSettled)
        host.wordDisplay = display
        if (quiz) display.receive(engine, request, false) { ended ->
            if (ended is WordDisplayReply.Failed) parent.cancel(VaultFailureCode.RECOVERY_INTERRUPTED)
        }
    }

    private fun receiveSetupDisplay(engine: Any, method: String, request: WordDisplayRequest,
        reply: (WordDisplayReply) -> Unit) {
        val identity = request.copy(slot = null)
        fun reject(code: WordDisplayFailure) = reply(WordDisplayReply.Failed(identity, code))
        val parent = host.setupFlow
        val scope = host.setupScope
        val overlay = host.recoveryOwner
        if (parent == null || scope == null || overlay == null || request.id != parent.id || request.generation != parent.generation) {
            reject(WordDisplayFailure.STALE_READ); return
        }
        parent.displayFailure(identity)?.let { reject(it); return }
        if (host.nativeScope !== scope || !scope.owner.isCurrent || activity.recoveryCustodyFault()) {
            reject(WordDisplayFailure.CLEANUP_UNCERTAIN); return
        }
        if (!wordDisplaySafe(engine)) { reject(WordDisplayFailure.INACTIVE); return }
        if (parent.quizAdvancePending) { reject(WordDisplayFailure.BUSY); return }
        val display = host.wordDisplay
        try {
            if (method == "quizDisplay.setup.choose") {
                if (request.round == null || request.slot == null) { reject(WordDisplayFailure.INVALID_REQUEST); return }
                if (display?.request != identity || !display.delivered || parent.quizReadAnswered) {
                    reject(WordDisplayFailure.STALE_READ); return
                }
                parent.reserveQuizAnswer(identity)
                overlay.choosePublicQuiz(overlay.quizGeneration, request.slot - 1)
                reply(WordDisplayReply.Answered(identity, !overlay.quizWrong, overlay.quizTriesLeft))
            } else if (request.round == null) {
                if (display?.request != identity || !display.delivered || parent.quizProtected || !parent.hasTerminationObserver) {
                    reject(WordDisplayFailure.STALE_READ); return
                }
                parent.protectQuizBeforeWordsRelease(identity)
                host.idlePreferences.beginSecret(parent)
                display.close(WordDisplayEnd.CONTINUED) { clean ->
                    if (clean && host.setupFlow === parent && !parent.isTerminal) parent.wordsReleased(identity)
                    else parent.cancel(VaultFailureCode.STORAGE)
                    reply(WordDisplayReply.Retired(identity, !clean))
                }
            } else {
                if (!parent.hasTerminationObserver || !parent.quizProtected) { reject(WordDisplayFailure.STALE_READ); return }
                val first = display?.request != identity && display?.isTerminal != false
                if (!first && (display?.request != identity || !display.delivered || !parent.quizReadAnswered)) {
                    reject(WordDisplayFailure.STALE_READ); return
                }
                parent.beginQuizAdvance(identity)
                fun advance(clean: Boolean) {
                    try {
                        if (!clean) {
                            parent.cancel(VaultFailureCode.STORAGE)
                            reject(WordDisplayFailure.CLEANUP_UNCERTAIN); return
                        }
                        if (host.setupFlow !== parent) { reject(WordDisplayFailure.STALE_READ); return }
                        parent.displayFailure(identity)?.let { reject(it); return }
                        if (!wordDisplaySafe(engine)) { reject(WordDisplayFailure.INACTIVE); return }
                        if (!first) overlay.advancePublicQuiz()
                        // Public publication can synchronously install the global cover and
                        // retire this parent. Never deliver or install its successor after that.
                        if (host.setupFlow !== parent || parent.isTerminal || host.nativeScope !== scope ||
                            !scope.owner.isCurrent) {
                            reject(WordDisplayFailure.STALE_READ); return
                        }
                        if (!wordDisplaySafe(engine)) { reject(WordDisplayFailure.INACTIVE); return }
                        val snapshot = parent.snapshot()
                        if (snapshot["phase"] == SetupBackupPhase.QUIZ_READY.wire) {
                            installSetupWordDisplay(snapshot, scope, overlay, parent)
                            val successor = checkNotNull(host.wordDisplay)
                            successor.receive(engine, successor.request, true, reply)
                        } else {
                            check(snapshot["phase"] in setOf(SetupBackupPhase.CONFIRMED.wire, SetupBackupPhase.EXHAUSTED.wire))
                            host.idlePreferences.endSecret(parent)
                            reply(WordDisplayReply.Advanced(WordDisplayRequest(parent.id, parent.generation,
                                snapshot["revision"] as Long), if (snapshot["phase"] == SetupBackupPhase.CONFIRMED.wire)
                                SetupBackupPhase.CONFIRMED else SetupBackupPhase.EXHAUSTED))
                        }
                    } finally { parent.endQuizAdvance() }
                }
                if (first) advance(true) else checkNotNull(display).close(WordDisplayEnd.CONTINUED, ::advance)
            }
        } catch (error: Exception) {
            parent.endQuizAdvance()
            parent.cancel(AndroidVaultStore.failureCode(error))
            reject(wordDisplayFailure(error))
        }
    }

    internal fun presentPhrase(id: String, admission: CredentialOperationAdmission? = null,
        completion: (Result<Unit>) -> Unit) {
        when {
            !host.isForeground -> { completion(Result.failure(VaultFailure(VaultFailureCode.INACTIVE))); return }
            host.custodyFault -> { completion(Result.failure(VaultFailure(VaultFailureCode.STORAGE))); return }
            host.custodyBusy -> { completion(Result.failure(VaultFailure(VaultFailureCode.BUSY))); return }
        }
        val engine = host.credentialFlutterEngine
        if (admission == null || engine == null) {
            completion(Result.failure(VaultFailure(VaultFailureCode.UNAVAILABLE))); return
        }
        val scope = try { host.reserveScope(ScopeKind.PHRASE, id) }
            catch (error: Exception) { completion(Result.failure(error)); return }
        val child = try { admission.admit(
            { host.nativeScope === scope && scope.owner.isCurrent && host.credentialFlutterEngine === engine },
            { if (host.nativeScope === scope) host.wordDisplay?.interrupt() })
        } catch (failure: Exception) { host.finishScope(scope, true) { completion(Result.failure(failure)) }; return }
        scope.credential = child
        scope.committed = true
        val request = WordDisplayRequest(id)
        val securityLogTicket = activity.captureSecurityLogTicket()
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
                                securityLogTicket?.let { ticket ->
                                    WalletSecurityLog.forApp(activity).record(ticket, SecurityEventKind.PHRASE_VIEWED) {
                                        activity.securityLogWorkerCurrent(ticket)
                                    }
                                }
                            })
                    })
                }
            },
            closeNative = { _, done ->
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
            activity.nativeVault.revealPhrase(id, android.os.SystemClock.elapsedRealtime() + 120_000,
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
