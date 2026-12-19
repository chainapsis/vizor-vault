package com.keplr.vizor.vault

/** Only the issued window context and OS effects live here; Rust owns proof policy. */
internal class AppPrivacyCoverGate(
    private val driver: PrivacyTransitionDriver,
    private val faulted: () -> Boolean,
    private val protect: () -> Unit,
    private val release: () -> Unit,
    private val publish: (AppPrivacyTuple) -> Unit,
    private val coverReleased: () -> Unit = {},
) {
    private var context = 0L
    val current: AppPrivacyTuple? get() = snapshot()?.tuple
    val held: Boolean get() = snapshot()?.held ?: true

    init { protect(); bind(attached = false, alreadyInstalled = true) }

    private fun facts(inventory: PrivacyInventory = PrivacyInventory.DEFERRED) =
        inventory.code or if (faulted()) PrivacyCommand.NATIVE_FAULT else 0

    private fun call(event: Int, flags: Int = 0, tuple: AppPrivacyTuple? = null): PrivacyTransitionResult? =
        runCatching { driver.call(event, context, flags, tuple) }.getOrNull()

    private fun snapshot() = if (context == 0L) null else call(PrivacyCommand.SNAPSHOT)

    private fun reprotect(alreadyInstalled: Boolean = false) {
        if (!alreadyInstalled) protect()
        if (context == 0L) return
        val fenced = call(PrivacyCommand.PROTECT, facts() or PrivacyCommand.FORCE)
        if (fenced == null) context = 0L
        else apply(fenced, alreadyInstalled = true)
    }

    private fun apply(result: PrivacyTransitionResult?, alreadyInstalled: Boolean = false) {
        if (result == null) {
            // A one-shot transport failure may have followed a committed Rust
            // effect. Re-establish the physical barrier in Rust without treating
            // an unknown reply as successful removal.
            reprotect(alreadyInstalled)
            return
        }
        if (result.install && !alreadyInstalled) protect()
        // Installation can synchronously settle a word borrow and issue a newer proof.
        if (result.publish && result.owner == context && snapshot()?.tuple == result.tuple)
            publish(result.tuple)
    }

    private fun bind(attached: Boolean, alreadyInstalled: Boolean) {
        val result = runCatching { driver.call(PrivacyCommand.BIND, 0,
            facts() or if (attached) PrivacyCommand.ATTACH else 0, null) }.getOrNull()
        if (result != null) context = result.owner
        apply(result, alreadyInstalled)
    }

    fun attach() { protect(); bind(attached = true, alreadyInstalled = true) }
    fun bindWindow() { protect(); bind(attached = false, alreadyInstalled = true) }
    fun requireProtection(force: Boolean = false) {
        protect()
        if (context == 0L) return
        apply(call(PrivacyCommand.PROTECT,
            facts() or if (force) PrivacyCommand.FORCE else 0), alreadyInstalled = true)
    }
    fun detach() {
        protect()
        if (context != 0L) apply(call(PrivacyCommand.DETACH, facts()), alreadyInstalled = true)
        context = 0L
    }
    fun wordBorrowSettled() {
        if (context != 0L) apply(call(PrivacyCommand.WORD_SETTLED, facts()))
    }
    fun observeInventory(inventory: PrivacyInventory, selectionRetired: Boolean = false) =
        apply(call(PrivacyCommand.OBSERVE, facts(inventory) or
            if (selectionRetired) PrivacyCommand.SELECTION_RETIRED else 0))
    fun selectionTransition(selectionRetired: Boolean = false) =
        observeInventory(PrivacyInventory.DEFERRED, selectionRetired)
    fun observeOperationSettlement(inventory: PrivacyInventory, osSafe: Boolean) =
        apply(call(PrivacyCommand.SETTLE, facts(inventory) or
            if (osSafe) PrivacyCommand.OS_SAFE or PrivacyCommand.SURFACES_SAFE else 0))

    fun ready(tuple: AppPrivacyTuple, engineCurrent: () -> Boolean, osSafe: () -> Boolean,
        nativeSecretSurfacesSafe: () -> Boolean, wordBorrowOpen: () -> Boolean): CredentialOperationReply.Privacy {
        if (!engineCurrent() || context == 0L) return unsafe()
        val captured = context
        fun eligibility(removed: Boolean = false) = facts() or
            (if (engineCurrent() && osSafe()) PrivacyCommand.OS_SAFE else 0) or
            (if (nativeSecretSurfacesSafe()) PrivacyCommand.SURFACES_SAFE else 0) or
            (if (wordBorrowOpen()) PrivacyCommand.WORD_BORROW else 0) or
            (if (removed) PrivacyCommand.DID_REMOVE else 0)
        val begun = call(PrivacyCommand.READY, eligibility(), tuple)
        apply(begun)
        if (captured != context || !engineCurrent()) return unsafe()
        if (begun?.reply != PrivacyCommand.REPLY_REMOVE) return reply(begun)
        val removed = runCatching { release(); true }.getOrDefault(false)
        if (removed) runCatching(coverReleased)
        if (captured != context || !engineCurrent()) return unsafe()
        val finished = call(PrivacyCommand.REMOVED, eligibility(removed), tuple)
        val released = removed && finished?.reply == PrivacyCommand.REPLY_RELEASED && finished.tuple == tuple &&
            finished.owner == captured && finished.flags and (PrivacyCommand.FLAG_HELD or PrivacyCommand.FLAG_ATTACHED) == PrivacyCommand.FLAG_ATTACHED
        if (!released) {
            reprotect()
        } else apply(finished)
        if (finished?.reply == PrivacyCommand.REPLY_RELEASED && !released) return unsafe()
        return reply(finished)
    }
    private fun unsafe() = CredentialOperationReply.Privacy(AppPrivacyReadyStatus.UNSAFE)
    private fun reply(result: PrivacyTransitionResult?) = when (result?.reply) {
        PrivacyCommand.REPLY_RELEASED -> CredentialOperationReply.Privacy(AppPrivacyReadyStatus.RELEASED)
        PrivacyCommand.REPLY_STALE -> CredentialOperationReply.Privacy(AppPrivacyReadyStatus.STALE, snapshot()?.tuple ?: result.tuple)
        else -> unsafe()
    }
}
