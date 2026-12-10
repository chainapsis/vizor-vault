package com.keplr.vizor.vault

/** Exact-purpose security ownership. A parked observer owns no transport/credential permit. */
internal class WordDisplayOwner(
    private val workEffects: PrivateWorkEffects,
    val request: WordDisplayRequest,
    private val engine: Any,
    private val admission: () -> WordDisplayFailure?,
    private val read: ((Result<WordDisplayReply.Words>) -> Unit) -> Unit,
    private val closeNative: (WordDisplayEnd, (Boolean) -> Unit) -> Unit,
    private val settled: (Boolean) -> Unit,
) {
    private var observer: ((WordDisplayReply) -> Unit)? = null
    private var observed = false
    private var consumed = false
    private var closing = false
    private var end: WordDisplayEnd? = null
    private var terminal: WordDisplayReply.Ended? = null
    private var privateWork: PrivateWorkRegistration? = null
    private var readPending = false
    private var nativeCleanup: Boolean? = null
    private val waiters = mutableListOf<(Boolean) -> Unit>()
    var borrowed = false
        private set
    var delivered = false
        private set
    val isTerminal get() = terminal != null
    val cleanupUncertain get() = terminal?.uncertain == true
    fun interrupt() = close(WordDisplayEnd.INTERRUPTED)

    fun receive(candidate: Any, actual: WordDisplayRequest, consume: Boolean, reply: (WordDisplayReply) -> Unit) {
        if (candidate !== engine || actual != request) { reply(WordDisplayReply.Failed(actual, WordDisplayFailure.STALE_READ)); return }
        if (!consume) {
            if (observed) { reply(WordDisplayReply.Failed(actual, WordDisplayFailure.BUSY)); return }
            observed = true
            observer = reply
            deliverTerminal()
            return
        }
        if (!observed || consumed || closing || terminal != null) {
            reply(WordDisplayReply.Failed(actual, WordDisplayFailure.STALE_READ)); return
        }
        admission()?.let {
            reply(WordDisplayReply.Failed(actual, it))
            close(when (it) {
                WordDisplayFailure.EXPIRED -> WordDisplayEnd.EXPIRED
                WordDisplayFailure.CAPTURE -> WordDisplayEnd.CAPTURE
                WordDisplayFailure.EXPOSURE -> WordDisplayEnd.EXPOSURE
                WordDisplayFailure.INACTIVE -> WordDisplayEnd.INTERRUPTED
                else -> WordDisplayEnd.CANCELLED
            })
            return
        }
        if (processBorrow != null) {
            reply(WordDisplayReply.Failed(actual, WordDisplayFailure.BUSY))
            close(WordDisplayEnd.CANCELLED)
            return
        }
        privateWork = workEffects.begin(RustPrivateWork.SECRET_REVEAL) { interrupt() }
        if (privateWork == null) {
            reply(WordDisplayReply.Failed(request, WordDisplayFailure.BUSY))
            close(WordDisplayEnd.CANCELLED)
            return
        }
        consumed = true
        borrowed = true
        processBorrow = this
        readPending = true
        try {
            read { result ->
                try {
                    val words = result.getOrNull()
                    val failure = if (closing || terminal != null) WordDisplayFailure.STALE_READ
                        else if (privateWork?.live != true) WordDisplayFailure.STALE_READ
                        else admission() ?: result.exceptionOrNull()?.let(::wordDisplayFailure)
                    if (failure != null || words == null) {
                        words?.erase?.invoke()
                        reply(WordDisplayReply.Failed(request, failure ?: WordDisplayFailure.UNAVAILABLE))
                        close(when (failure) {
                            WordDisplayFailure.EXPIRED -> WordDisplayEnd.EXPIRED
                            WordDisplayFailure.CAPTURE -> WordDisplayEnd.CAPTURE
                            WordDisplayFailure.EXPOSURE -> WordDisplayEnd.EXPOSURE
                            else -> WordDisplayEnd.INTERRUPTED
                        })
                    } else {
                        delivered = true
                        try { reply(words) } finally { words.erase() }
                    }
                } finally { readPending = false; finishWhenDrained() }
            }
        } catch (failure: Exception) {
            readPending = false
            reply(WordDisplayReply.Failed(request, wordDisplayFailure(failure)))
            close(WordDisplayEnd.INTERRUPTED)
        }
    }

    fun close(reason: WordDisplayEnd, completion: ((Boolean) -> Unit)? = null) {
        terminal?.let { completion?.invoke(!it.uncertain); return }
        completion?.let(waiters::add)
        // A specific native cause survives a later generic interruption and cleanup failure.
        if (end == null || end !in setOf(WordDisplayEnd.EXPOSURE, WordDisplayEnd.CAPTURE, WordDisplayEnd.EXPIRED) &&
            reason in setOf(WordDisplayEnd.EXPOSURE, WordDisplayEnd.CAPTURE, WordDisplayEnd.EXPIRED)) end = reason
        if (closing) return
        closing = true
        delivered = false
        try { closeNative(checkNotNull(end), ::finish) } catch (_: Exception) { finish(false) }
    }

    private fun finish(clean: Boolean) {
        if (nativeCleanup != null) return
        nativeCleanup = clean
        finishWhenDrained()
    }
    private fun finishWhenDrained() {
        if (terminal != null) return
        if (readPending) return
        val nativeClean = nativeCleanup ?: return
        val clean = privateWork?.end(confirmed = nativeClean) ?: nativeClean
        privateWork = null
        borrowed = false
        delivered = false
        if (processBorrow === this) processBorrow = null
        terminal = WordDisplayReply.Ended(request, checkNotNull(end), !clean)
        settled(clean)
        deliverTerminal()
        val callbacks = waiters.toList(); waiters.clear()
        callbacks.forEach { runCatching { it(clean) } }
    }
    private fun deliverTerminal() {
        val result = terminal ?: return
        val callback = observer ?: return
        observer = null
        runCatching { callback(result) }
    }
    companion object { private var processBorrow: WordDisplayOwner? = null }
}

internal fun wordDisplayFailure(error: Throwable): WordDisplayFailure = when ((error as? VaultFailure)?.code) {
    VaultFailureCode.DENIED, VaultFailureCode.PASSCODE_MISMATCH -> WordDisplayFailure.DENIED
    VaultFailureCode.CANCELLED -> WordDisplayFailure.STALE_READ
    VaultFailureCode.BUSY -> WordDisplayFailure.BUSY
    VaultFailureCode.INACTIVE, VaultFailureCode.PHRASE_INTERRUPTED, VaultFailureCode.RECOVERY_INTERRUPTED -> WordDisplayFailure.INACTIVE
    VaultFailureCode.EXPIRED -> WordDisplayFailure.EXPIRED
    VaultFailureCode.STORAGE -> WordDisplayFailure.CLEANUP_UNCERTAIN
    else -> WordDisplayFailure.UNAVAILABLE
}
