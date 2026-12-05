package com.keplr.vizor.vault

import io.flutter.plugin.common.MethodChannel

/** One native word-screen observation; it never reserves credential admission or returns words. */
internal class PhraseViewTerminalOwner(
    val id: String,
    private val engine: Any,
    private val cancel: () -> Unit,
) {
    private var terminal: Result<Unit>? = null
    private var waiter: MethodChannel.Result? = null
    private var consumed = false
    private var detached = false

    fun await(candidate: Any?, reply: MethodChannel.Result) {
        if (candidate !== engine || detached || consumed) {
            reply.error("vault_cancelled", null, null); return
        }
        if (waiter != null) { reply.error("vault_busy", null, null); return }
        waiter = reply
        deliver()
    }

    /** Only the original native screen's erase, dismiss and custody cleanup callback settles this. */
    fun finish(result: Result<Unit>) {
        if (terminal != null) return
        terminal = result.fold({ Result.success(Unit) }, {
            val failure = it as? VaultFailure
            Result.failure(VaultFailure(failure?.code ?: VaultFailureCode.NATIVE,
                cancelledByUser = failure?.cancelledByUser == true))
        })
        deliver()
    }

    fun detach(candidate: Any) {
        if (candidate !== engine || detached) return
        detached = true
        if (terminal == null) cancel()
    }

    private fun deliver() {
        val result = terminal ?: return
        val reply = waiter ?: return
        waiter = null
        consumed = true
        runCatching { deliverPhraseViewResult(id, result, reply) }
    }
}
