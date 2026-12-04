package com.keplr.vizor.vault

import android.app.Activity
import android.os.Handler
import android.os.Looper
import android.view.ViewGroup
import java.nio.ByteBuffer
import java.util.concurrent.Executor
import java.util.concurrent.atomic.AtomicBoolean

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

internal fun releaseWalletFlowAuthorization(
    authorization: ByteArray,
    worker: Executor,
    cancelAuthorization: (ByteArray) -> Boolean = WalletNative::cancel,
    blockCustody: () -> Unit = AndroidVaultStorageGate.process::block,
    completed: (Result<Unit>) -> Unit,
) {
    val settled = AtomicBoolean(false)
    fun finish(result: Result<Unit>) {
        if (settled.compareAndSet(false, true)) completed(result)
    }
    val release = {
        val result = try {
            if (!cancelAuthorization(authorization)) throw VaultFailure(VaultFailureCode.STORAGE)
            Result.success(Unit)
        } catch (_: Exception) {
            runCatching(blockCustody)
            Result.failure(VaultFailure(VaultFailureCode.STORAGE))
        } finally {
            authorization.fill(0)
        }
        finish(result)
    }
    try {
        worker.execute(release)
    } catch (_: Exception) {
        authorization.fill(0)
        runCatching(blockCustody)
        finish(Result.failure(VaultFailure(VaultFailureCode.STORAGE)))
    }
}

internal fun walletFlowAuthorizationDeadline(step: Int, retained: Long?, now: Long): Long? =
    when (step) {
        3 -> walletAuthorizationDeadline(now)
        4 -> retained
        else -> null
    }

internal class AndroidWalletFlow(
    private val activity: Activity,
    private val coordinator: AndroidVaultCoordinator,
    private val worker: Executor,
    private val purpose: Int,
    private val walletName: String? = null,
    private val entryPresented: (() -> Unit)? = null,
    private val retainEntryWaiting: ((WalletEntryWaitingPlate) -> Boolean)? = null,
    private val completion: (Result<Unit>) -> Unit,
) : AutoCloseable {
    private val main = Handler(Looper.getMainLooper())
    private var overlay: WalletCredentialOverlay? = null
    private var authorization = ByteArray(0)
    private var authorizationDeadline: Long? = null
    private var terminal = false
    private var closing = false
    private var finalizing = false
    private var cleanupReceipt: Result<Unit>? = null
    private val waiters = mutableListOf<(Result<Unit>) -> Unit>()
    fun present() {
        show(purpose)
    }

    private fun show(kind: Int) {
        if (terminal || closing) return
        if (kind == 1) {
            showCredential(kind, WalletCredentialMethod.PIN)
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
            val actionDeadline = walletFlowAuthorizationDeadline(
                submittedStep,
                authorizationDeadline,
                android.os.SystemClock.elapsedRealtime(),
            )
            if (submittedStep == 3) authorizationDeadline = actionDeadline
            coordinator.walletAction(submittedStep, credential, authorization,
                concealExpired = { overlay?.interrupt(VaultFailure(VaultFailureCode.EXPIRED)) },
                deadline = actionDeadline,
                biometricPresented = {
                    if (kind == 1 && !terminal && !closing) overlay?.showUnlockBiometrics()
                },
            ) { result ->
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
        var switchingCredential = false
        lateinit var next: WalletCredentialOverlay
        val switchCredential: (() -> Unit)? = if (kind == 1) {
            {
                if (overlay === next && !next.blocksUserBack && !terminal && !closing) {
                    switchingCredential = true
                    next.close()
                }
            }
        } else null
        val completion: (Result<ByteArray?>) -> Unit = { result ->
            overlay = null
            result.getOrNull()?.fill(0)
            if (!terminal) {
                if (switchingCredential && !closing &&
                    (result.exceptionOrNull() as? VaultFailure)?.code == VaultFailureCode.CANCELLED) {
                    showCredential(kind, if (method == WalletCredentialMethod.PIN)
                        WalletCredentialMethod.PASSWORD else WalletCredentialMethod.PIN)
                } else finish(result.map { Unit })
            }
        }
        val retainWaiting: ((WalletEntryWaitingPlate) -> Boolean)? = if (kind == 1) {
            { plate -> !switchingCredential && !closing && !terminal && retainEntryWaiting?.invoke(plate) == true }
        } else null
        next = when (method) {
            WalletCredentialMethod.PIN -> WalletPasscodeOverlay(
                activity, screen, attempt, { done -> cancelWork(done) }, completion, walletName,
                oldPasscodeAccepted = if (kind == 3) { { step = 4 } } else null,
                switchCredential = switchCredential, retainEntryWaiting = retainWaiting)
            WalletCredentialMethod.PASSWORD -> WalletPasswordOverlay(
                activity, screen, attempt, { done -> cancelWork(done) }, completion, walletName,
                oldPasswordAccepted = if (kind == 3) { { step = 4 } } else null,
                switchCredential = switchCredential, retainEntryWaiting = retainWaiting)
        }
        overlay = next
        when (next) {
            is WalletPasscodeOverlay -> next.present(activity.findViewById<ViewGroup>(android.R.id.content))
            is WalletPasswordOverlay -> next.present(activity.findViewById<ViewGroup>(android.R.id.content))
        }
        // The opaque native root is installed before the event allows Flutter's
        // first frame. The reply never participates in authentication or cleanup.
        if (kind == 1) entryPresented?.invoke()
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
            done(cleanupReceipt ?: Result.failure(VaultFailure(VaultFailureCode.STORAGE)))
            return
        }
        waiters += done
        if (closing) return
        closing = true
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
        authorizationDeadline = null
        releaseWalletFlowAuthorization(owned, worker) { cleared ->
            val deliver = deliver@{
                if (terminal) return@deliver
                terminal = true
                val outcome =
                    if (cleared.isSuccess) result else Result.failure(VaultFailure(VaultFailureCode.STORAGE))
                cleanupReceipt =
                    if (cleared.isSuccess && (outcome.exceptionOrNull() as? VaultFailure)?.code != VaultFailureCode.STORAGE)
                        Result.success(Unit)
                    else Result.failure(VaultFailure(VaultFailureCode.STORAGE))
                publishWalletFlowBootstrapOutcome(purpose, outcome)
                completion(outcome)
                val callbacks = waiters.toList()
                waiters.clear()
                callbacks.forEach { it(checkNotNull(cleanupReceipt)) }
            }
            if (Looper.myLooper() == Looper.getMainLooper()) deliver() else main.post { deliver() }
        }
    }
}
