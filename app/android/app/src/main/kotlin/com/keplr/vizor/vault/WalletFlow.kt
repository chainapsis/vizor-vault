package com.keplr.vizor.vault

import android.app.Activity
import android.os.Handler
import android.os.Looper
import android.view.ViewGroup
import java.nio.ByteBuffer
import java.util.concurrent.Executor

internal fun releaseWalletFlowNative(
    authorization: ByteArray,
    lockSelectedWallet: Boolean,
    cancelAuthorization: (ByteArray) -> Boolean = WalletNative::cancel,
    lockWallet: () -> Boolean = WalletNative::lock,
    now: () -> Long = android.os.SystemClock::elapsedRealtime,
    pause: (Long) -> Unit = Thread::sleep,
): Result<Unit> = runCatching {
    val authorizationReleased = runCatching { cancelAuthorization(authorization) }.getOrDefault(false)
    var walletLocked = true
    if (lockSelectedWallet) {
        val deadline = now() + 120_000
        walletLocked = runCatching(lockWallet).getOrDefault(false)
        while (!walletLocked && now() < deadline) {
            pause(10)
            walletLocked = runCatching(lockWallet).getOrDefault(false)
        }
        if (walletLocked) AndroidViewingBootstrapState.removed()
    }
    if (!authorizationReleased || !walletLocked) throw VaultFailure(VaultFailureCode.STORAGE)
}.also { authorization.fill(0) }

internal fun publishWalletFlowBootstrapOutcome(
    purpose: Int,
    outcome: Result<Unit>,
) {
    if (purpose != 1) return
    if (outcome.isSuccess) AndroidViewingBootstrapState.ready()
    else if ((outcome.exceptionOrNull() as? VaultFailure)?.code == VaultFailureCode.STORAGE) {
        AndroidViewingBootstrapState.invalidated()
    }
}

internal class AndroidWalletFlow(
    private val activity: Activity,
    private val coordinator: AndroidVaultCoordinator,
    private val worker: Executor,
    private val purpose: Int,
    private val walletName: String? = null,
    private val completion: (Result<Unit>) -> Unit,
) : AutoCloseable {
    private val main = Handler(Looper.getMainLooper())
    private var overlay: WalletCredentialOverlay? = null
    private var choice: WalletCredentialChoiceOverlay? = null
    private var authorization = ByteArray(0)
    private var terminal = false
    private var closing = false
    private var finalizing = false
    private val waiters = mutableListOf<(Result<Unit>) -> Unit>()
    fun present() {
        show(purpose)
    }

    private fun show(kind: Int) {
        if (terminal || closing) return
        if (kind == 1) {
            val chooser = WalletCredentialChoiceOverlay(activity, setup = false,
                selected = { method, _ -> choice = null; showCredential(kind, method) },
                cancelled = { choice = null; cancelWork { finish(Result.failure(VaultFailure(VaultFailureCode.CANCELLED))) } })
            choice = chooser
            chooser.present(activity.findViewById<ViewGroup>(android.R.id.content))
            return
        }
        val method = try { selectedCredentialMethod() }
        catch (failure: Exception) { finish(Result.failure(failure)); return }
        showCredential(kind, method)
    }

    private fun showCredential(kind: Int, method: WalletCredentialMethod) {
        if (terminal || closing) return
        val screen = when (kind) {
            3 -> WalletPasscodePurpose.OLD_PASSCODE
            4 -> WalletPasscodePurpose.SET
            5 -> WalletPasscodePurpose.DELETE
            else -> WalletPasscodePurpose.UNLOCK
        }
        var step = kind
        val attempt: (ByteArray, (Result<ByteArray?>) -> Unit) -> Unit = { credential, reply ->
            val submittedStep = step
            coordinator.walletAction(submittedStep, credential, authorization,
                concealExpired = { overlay?.interrupt(VaultFailure(VaultFailureCode.EXPIRED)) }) { result ->
                val packet = result.getOrNull()
                if (packet == null) {
                    reply(
                        Result.failure(
                            result.exceptionOrNull() ?: VaultFailure(VaultFailureCode.NATIVE)
                        )
                    )
                    return@walletAction
                }
                try {
                    if (packet.size != 44) throw VaultFailure(VaultFailureCode.NATIVE)
                    val bytes = ByteBuffer.wrap(packet)

                    val code = bytes.int

                    val wait = bytes.long

                    val token = ByteArray(32).also(bytes::get)
                    if (submittedStep == 3 && (terminal || closing)) {
                        worker.execute {
                            try {
                                WalletNative.cancel(token)
                            } finally {
                                token.fill(0)
                            }
                        }
                        reply(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
                        return@walletAction
                    }
                    authorization.fill(0)
                    authorization = token
                    if (code != 0) WalletReply(
                        code,
                        wait,
                        ByteArray(32),
                        ByteArray(0),
                        ByteArray(0),
                        ByteArray(0)
                    ).use { throw walletRefusal(it) }
                    reply(Result.success(ByteArray(0)))
                } catch (error: Exception) {
                    reply(Result.failure(error))
                } finally {
                    packet.fill(0)
                }
            }
        }
        val completion: (Result<ByteArray?>) -> Unit = { result ->
            overlay = null
            if (terminal) {
                result.getOrNull()?.fill(0)
            } else {
                result.getOrNull()?.fill(0)
                finish(result.map { Unit })
            }
        }
        val next: WalletCredentialOverlay = when (method) {
            WalletCredentialMethod.PIN -> WalletPasscodeOverlay(
                activity, screen, attempt, { done -> cancelWork(done) }, completion, walletName,
                oldPasscodeAccepted = if (kind == 3) { { step = 4 } } else null)
            WalletCredentialMethod.PASSWORD -> WalletPasswordOverlay(
                activity, screen, attempt, { done -> cancelWork(done) }, completion, walletName,
                oldPasswordAccepted = if (kind == 3) { { step = 4 } } else null)
        }
        overlay = next
        when (next) {
            is WalletPasscodeOverlay -> next.present(activity.findViewById<ViewGroup>(android.R.id.content))
            is WalletPasswordOverlay -> next.present(activity.findViewById<ViewGroup>(android.R.id.content))
        }
    }

    private fun selectedCredentialMethod(): WalletCredentialMethod = readSelectedCredentialBinding().let { binding ->
        try { binding.method } finally { binding.close() }
    }

    private fun cancelWork(done: (Result<Unit>) -> Unit) {
        coordinator.cancel { cleanup ->
            val owned = authorization
            authorization = ByteArray(0)
            worker.execute {
                val released = releaseWalletFlowNative(owned, purpose == 1)
                main.post {
                    done(
                        if (cleanup.isSuccess && released.isSuccess) Result.success(Unit) else Result.failure(
                            VaultFailure(VaultFailureCode.STORAGE)
                        )
                    )
                }
            }
        }
    }

    fun close(done: (Result<Unit>) -> Unit) {
        if (terminal) {
            done(Result.success(Unit))
            return
        }
        waiters += done
        if (closing) return
        closing = true
        choice?.let { currentChoice ->
            choice = null
            currentChoice.close()
            return
        }
        val current = overlay
        if (current != null) current.close()
        else cancelWork { cleanup ->
            finish(
                if (cleanup.isSuccess) Result.failure(
                    VaultFailure(
                        VaultFailureCode.CANCELLED
                    )
                ) else Result.failure(VaultFailure(VaultFailureCode.STORAGE))
            )
        }
    }

    override fun close() {
        close {}
    }

    private fun finish(result: Result<Unit>) {
        if (terminal || finalizing) return
        finalizing = true
        // Successful old-PIN authorization is carried only by this exact owner.
        val owned = authorization
        authorization = ByteArray(0)
        worker.execute {
            val cleared =
                runCatching { if (!WalletNative.cancel(owned)) throw VaultFailure(VaultFailureCode.STORAGE) }
            owned.fill(
                0
            )
            main.post {
                if (terminal) return@post
                terminal = true
                val outcome =
                    if (cleared.isSuccess) result else Result.failure(VaultFailure(VaultFailureCode.STORAGE))
                publishWalletFlowBootstrapOutcome(purpose, outcome)
                completion(outcome)
                val callbacks = waiters.toList()
                waiters.clear()
                callbacks.forEach {
                    it(
                        if (cleared.isSuccess && (outcome.exceptionOrNull() as? VaultFailure)?.code != VaultFailureCode.STORAGE) Result.success(
                            Unit
                        ) else Result.failure(VaultFailure(VaultFailureCode.STORAGE))
                    )
                }
            }
        }
    }
}
