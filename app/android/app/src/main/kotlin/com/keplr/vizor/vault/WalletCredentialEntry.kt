package com.keplr.vizor.vault

internal enum class WalletPasscodePurpose { UNLOCK, SET, DELETE, OLD_PASSCODE, REAUTHORIZE }

/** Native input steps only. This owns no view, attempt budget, grant or worker. */
internal class WalletCredentialEntry(
    purpose: WalletPasscodePurpose,
    method: WalletCredentialMethod,
) : AutoCloseable {
    var purpose = purpose
        private set
    var method = method
        private set
    private var firstPin: ByteArray? = null
    private var pending = false
    private var closed = false

    val confirmingPin: Boolean get() = firstPin != null
    val isPending: Boolean get() = pending

    sealed interface Input {
        data object Invalid : Input
        data object Unavailable : Input
        data object ConfirmPin : Input
        data object ConfirmationMismatch : Input
        /** The caller owns this buffer until its last worker borrow ends. */
        class Submit(val credential: ByteArray) : Input
    }

    /** Consumes and wipes both input allocations, including every refusal. */
    fun consume(primary: ByteArray, confirmation: ByteArray?): Input {
        try {
            if (closed || pending) return Input.Unavailable
            if (walletCredentialMethod(primary) != method) return Input.Invalid
            if (method == WalletCredentialMethod.PIN) {
                if (confirmation != null) return Input.Invalid
                if (purpose == WalletPasscodePurpose.SET) {
                    val first = firstPin
                    if (first == null) {
                        firstPin = primary.copyOf()
                        return Input.ConfirmPin
                    }
                    val matches = equalCredential(first, primary)
                    eraseFirstPin()
                    if (!matches) return Input.ConfirmationMismatch
                }
            } else if (purpose == WalletPasscodePurpose.SET) {
                if (confirmation == null ||
                    walletCredentialMethod(confirmation) != WalletCredentialMethod.PASSWORD) {
                    return Input.Invalid
                }
                if (!equalCredential(primary, confirmation)) return Input.ConfirmationMismatch
            } else if (confirmation != null) return Input.Invalid
            val submitted = primary.copyOf()
            pending = true
            return Input.Submit(submitted)
        } finally {
            primary.fill(0)
            confirmation?.fill(0)
        }
    }

    /** Only the existing native comparison callback may advance current→set. */
    fun settled(accepted: Boolean): Boolean {
        if (closed || !pending) return false
        pending = false
        if (accepted && purpose == WalletPasscodePurpose.OLD_PASSCODE) {
            purpose = WalletPasscodePurpose.SET
            return true
        }
        return false
    }

    /** Confirm Back returns to a fresh Set under the same native owner. */
    fun backToSet(): Boolean {
        if (closed || pending || firstPin == null) return false
        eraseFirstPin()
        return true
    }

    /** Method selection is available only before an ordinary unlock submit. */
    fun switchTo(next: WalletCredentialMethod): Boolean {
        if (closed || pending || purpose != WalletPasscodePurpose.UNLOCK || next == method) return false
        eraseFirstPin()
        method = next
        return true
    }

    private fun eraseFirstPin() {
        firstPin?.fill(0)
        firstPin = null
    }

    override fun close() {
        closed = true
        eraseFirstPin()
        // An adopted submission belongs to its worker, not this presentation.
        // Revoking input must not wipe a live worker borrow.
    }

    private fun equalCredential(first: ByteArray, second: ByteArray): Boolean {
        var difference = first.size xor second.size
        for (index in 0 until maxOf(first.size, second.size)) {
            difference = difference or ((first.getOrNull(index)?.toInt() ?: 0) xor
                (second.getOrNull(index)?.toInt() ?: 0))
        }
        return difference == 0
    }
}
