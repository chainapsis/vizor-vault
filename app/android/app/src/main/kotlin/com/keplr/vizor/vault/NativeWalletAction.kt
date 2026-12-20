package com.keplr.vizor.vault

import android.os.Handler
import android.os.Looper

/** Unlock/remove/change credential flow relayed entirely by the Rust credential owner. */
internal class NativeWalletAction(
    private val activity: MainActivity,
    private val kind: Int,
    private val owner: NativeCredentialOperation,
    private val rewindId: String? = null,
    private val onRewound: (() -> Unit)? = null,
    private val lockWallet: () -> Unit = { WalletNative.lockUntilSettled() },
    private var completion: (Result<Unit>) -> Unit,
) : AutoCloseable {
    private val main = Handler(Looper.getMainLooper())
    private var terminal = false
    private var closing = false
    private var finalizing = false
    private var cleanupReceipt: Result<Unit>? = null
    private val waiters = mutableListOf<(Result<Unit>) -> Unit>()

    fun present() {
        if (terminal || closing) return
        val method = try {
            if (kind == 1) WalletCredentialMethod.PIN else
                readSelectedCredentialBinding().use { it.method }
        } catch (failure: Exception) {
            finish(Result.failure(failure), lockUnlock = false); return
        }
        val request = NativeCredentialRequest(
            operation = owner.operation,
            kind = when (kind) {
                1 -> CredentialKind.UNLOCK
                3 -> CredentialKind.CHANGE
                else -> CredentialKind.DELETE
            },
            purpose = when (kind) {
                1 -> CredentialPurpose.UNLOCK
                3 -> CredentialPurpose.CURRENT
                else -> CredentialPurpose.DELETE
            },
            parent = 0, method = method,
            grantUse = NativeCredentialGrantUse.RELEASE,
            onRewind = if (kind == 3) { {
                owner.completed("cancelled", value = mapOf(
                    "version" to 1, "id" to (rewindId ?: ""), "status" to "rewound",
                ))
                if (onRewound != null) {
                    terminal = true
                    finalizing = false
                    onRewound()
                } else finish(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)), lockUnlock = false)
            } } else null,
            onTerminal = { code, grant ->
                grant?.fill(0)
                if (terminal || finalizing) return@NativeCredentialRequest
                if (BuildConfig.BUILD_TYPE == "e2e" && kind == 3 &&
                    (code == CredentialOutcome.COMPLETED_CHANGED || code == CredentialOutcome.COMPLETED_CHANGED_RETIRED)
                ) activity.onDurableCredentialChange { close() }
                val completed = credentialCompleted(code)
                val result = if (completed) Result.success(Unit) else Result.failure(
                    nativeWalletActionFailure(owner, code,
                        AndroidVaultBiometrics.policyChangedFailureCode(activity)))
                finish(result, lockUnlock = kind == 1 && !completed && owner.retireReason != "lock")
            },
        )
        try { owner.start(request) } catch (failure: Exception) {
            finish(Result.failure(failure), lockUnlock = false)
        }
    }

    fun close(done: (Result<Unit>) -> Unit) {
        if (terminal) {
            done(cleanupReceipt ?: Result.failure(VaultFailure(VaultFailureCode.STORAGE)))
            return
        }
        waiters += done
        if (closing) return
        closing = true
        if (!owner.hasPrivateWork) {
            finish(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)), lockUnlock = kind == 1)
        } else if (kind == 3) owner.cancelChild(CredentialReason.USER)
        else owner.revoke { }
    }

    override fun close() = close {}

    private fun finish(result: Result<Unit>, lockUnlock: Boolean) {
        if (terminal || finalizing) return
        finalizing = true
        fun deliver(clean: Boolean) {
            if (terminal) return
            terminal = true
            finalizing = false
            val outcome = if (clean) result else Result.failure(VaultFailure(VaultFailureCode.STORAGE))
            cleanupReceipt = if (clean &&
                (outcome.exceptionOrNull() as? VaultFailure)?.code != VaultFailureCode.STORAGE)
                Result.success(Unit) else Result.failure(VaultFailure(VaultFailureCode.STORAGE))
            completion(outcome)
            val callbacks = waiters.toList()
            waiters.clear()
            callbacks.forEach { it(checkNotNull(cleanupReceipt)) }
        }
        if (!lockUnlock) { deliver(true); return }
        try {
            AndroidCredentialWork.execute {
                val locked = runCatching(lockWallet).isSuccess
                main.post { deliver(locked) }
            }
        } catch (_: Exception) {
            deliver(false)
        }
    }
}
internal fun nativeWalletActionFailure(
    owner: NativeCredentialOperation,
    code: Int,
    policyChangedFailureCode: VaultFailureCode,
): VaultFailure = when {
    code == CredentialOutcome.CANCELLED && owner.systemRevoked -> VaultFailure(VaultFailureCode.INACTIVE)
    owner.removalRefused -> VaultFailure(VaultFailureCode.RETIREMENT_REFUSED)
    else -> credentialFailure(code, owner.explicitUserRevoke, policyChangedFailureCode)
}
