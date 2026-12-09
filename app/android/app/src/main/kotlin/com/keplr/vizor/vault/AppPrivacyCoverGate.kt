package com.keplr.vizor.vault

/** OS/window privacy facts only. Releasing pixels cannot settle a custody operation. */
internal class AppPrivacyCoverGate(
    initial: AppPrivacyTuple,
    private val nextCoverEpoch: () -> Long,
    private val nextSelectionEpoch: () -> Long,
    private val protect: () -> Unit,
    private val release: () -> Unit,
    private val publish: (AppPrivacyTuple) -> Unit,
) {
    var current = initial
        private set
    var held = true
        private set
    private var exhausted = false

    init { protect() }

    /** Inactive/background/capture and safe return each invalidate old frame proof. */
    fun requireProtection() = transition(current.state, selectionRetired = false)

    /** Invalidate old frame proof before borrow observers run; the opaque cover is already installed. */
    fun wordBorrowSettled() {
        if (!held || exhausted) return
        try {
            val epoch = nextCoverEpoch()
            check(epoch > current.coverEpoch)
            current = current.copy(coverEpoch = epoch)
            publish(current)
        } catch (_: Exception) { exhausted = true }
    }

    fun nativeState(state: AppPrivacyState, selectionRetired: Boolean = false) {
        if (exhausted || state == current.state && !selectionRetired) return
        if (current.state == AppPrivacyState.LOCKED && state == AppPrivacyState.OPEN && !selectionRetired) {
            // Successful unlock updates a fact without installing a cover or a ready dependency.
            current = current.copy(state = state)
            publish(current)
        } else transition(state, selectionRetired || state != current.state)
    }

    /** Settled foreground operations add no plate, selection retirement or frame dependency. */
    fun observeOperationSettlement(state: AppPrivacyState, safe: Boolean) {
        if (exhausted) return
        val failure = state == AppPrivacyState.UNAVAILABLE || state == AppPrivacyState.LOCK_UNCONFIRMED
        if (held || !safe || failure) transition(state, failure && state != current.state)
        else current = current.copy(state = state)
    }

    private fun transition(state: AppPrivacyState, selectionRetired: Boolean) {
        held = true
        try {
            protect()
            if (exhausted) return
            val cover = nextCoverEpoch()
            val selection = if (selectionRetired) nextSelectionEpoch() else current.selectionEpoch
            check(cover > current.coverEpoch && selection >= current.selectionEpoch &&
                (!selectionRetired || selection > current.selectionEpoch))
            current = AppPrivacyTuple(cover, selection, state)
            publish(current)
        } catch (_: Exception) {
            // A failed/overflowed generation can never accept an old proof.
            exhausted = true
        }
    }

    /** Called only by the exact engine/window adapter after checking OS and native word shields. */
    fun ready(tuple: AppPrivacyTuple, engineCurrent: Boolean, osSafe: Boolean,
        nativeSecretSurfacesSafe: Boolean, wordBorrowOpen: Boolean = false): CredentialOperationReply.Privacy {
        if (!engineCurrent || exhausted || wordBorrowOpen) return status(AppPrivacyReadyStatus.UNSAFE)
        if (tuple != current) return stale()
        if (!osSafe || !nativeSecretSurfacesSafe) {
            if (!held) {
                requireProtection()
                return if (exhausted) status(AppPrivacyReadyStatus.UNSAFE) else stale()
            }
            return status(AppPrivacyReadyStatus.UNSAFE)
        }
        if (held) {
            // Failure leaves the owner covered and cannot grant custody access.
            try { release() } catch (_: Exception) {
                try { protect() } catch (_: Exception) { exhausted = true }
                return status(AppPrivacyReadyStatus.UNSAFE)
            }
            held = false
        }
        return status(AppPrivacyReadyStatus.RELEASED)
    }

    private fun status(value: AppPrivacyReadyStatus) = CredentialOperationReply.Privacy(value)
    private fun stale() = CredentialOperationReply.Privacy(AppPrivacyReadyStatus.STALE, current)
}
