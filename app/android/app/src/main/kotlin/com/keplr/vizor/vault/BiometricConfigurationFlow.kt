package com.keplr.vizor.vault

import android.os.Handler
import android.os.SystemClock
import io.flutter.plugin.common.MethodChannel
import java.nio.ByteBuffer

internal class BiometricConfigurationOwner<Scope : Any>(
    val result: MethodChannel.Result,
    val binding: WalletCredentialBinding,
    val wasConfigured: Boolean,
    val signingPolicy: WalletSigningPolicy? = null,
) {
    val settled = java.util.concurrent.atomic.AtomicBoolean(false)
    var revoked = false
    var authorization = ByteArray(0)
    var authorizationDeadline: Long? = null
    val publicationLifetime = AndroidVaultLifetime { SystemClock.elapsedRealtime() }.also { it.resume() }
    var publicationTicket: AndroidVaultLifetime.Ticket? = null
    var policyCommitted = false
    var authorizationExpiry: Runnable? = null
    val attemptState = BiometricConfigurationAttemptState()
    var credentialOverlay: CredentialSecurityOwner? = null
    var operation: CredentialOperationOwner? = null
    var prompt: AutoCloseable? = null
    var promptGeneration = 0L
    var scope: Scope? = null
    var selectedSession: ByteArray? = null
    var removalFallback: AndroidVaultBiometrics.Outcome? = null
    var biometricCommitted = false
}

/** The activity owns the storage scope and final commit. Each callback rechecks
 * the live owner rather than retaining a snapshot of the active selection. */
internal class BiometricConfigurationFlow<Scope : Any>(
    private val activity: MainActivity,
    private val accountHandler: Handler,
    private val active: () -> BiometricConfigurationOwner<Scope>?,
    private val currentScope: () -> Scope?,
    private val scopeIsCurrent: (Scope) -> Boolean,
    private val settleBiometricConfiguration: (BiometricConfigurationOwner<Scope>, String) -> Unit,
    private val latchBiometricCleanupFault: () -> Unit,
) {
    private val biometricConfiguration get() = active()

    fun start(owner: BiometricConfigurationOwner<Scope>) {
        if (owner.signingPolicy != null) {
            presentBiometricConfigurationCredential(owner)
            return
        }
        try {
            owner.selectedSession = activity.currentBiometricSelection().also {
                if (it.size != 8 || it.all { byte -> byte == 0.toByte() })
                    throw VaultFailure(VaultFailureCode.UNAVAILABLE)
            }
            val deadline = walletAuthorizationDeadline(SystemClock.elapsedRealtime())
            owner.authorizationDeadline = deadline
            owner.publicationTicket = owner.publicationLifetime.reserve(deadline)
            scheduleBiometricAuthorizationExpiry(owner)
            beginBiometricSettingsPrompt(owner)
        } catch (_: Exception) { settleBiometricConfiguration(owner, "cancelled") }
    }

    private fun presentBiometricConfigurationCredential(owner: BiometricConfigurationOwner<Scope>) {
        val binding = owner.binding
        val attempt: (ByteArray, (Result<ByteArray?>) -> Unit) -> Unit = { credential, reply ->
            val attemptDeadline = owner.authorizationDeadline
                ?: walletAuthorizationDeadline(SystemClock.elapsedRealtime())
            owner.attemptState.start()
            val received: (Result<ByteArray?>) -> Unit = received@{ outcome ->
                if (biometricConfiguration !== owner || owner.settled.get()) {
                    val clean = releaseStaleBiometricAuthorization(outcome.getOrNull(), WalletNative::release)
                    if (!clean) latchBiometricCleanupFault()
                    val deferredStatus = owner.attemptState.finish()
                    try { reply(Result.failure(VaultFailure(if (clean) VaultFailureCode.CANCELLED
                        else VaultFailureCode.STORAGE))) }
                    finally { deferredStatus?.let { settleBiometricConfiguration(owner, it) } }
                    return@received
                }
                val packet = outcome.getOrNull()
                val replyOutcome = if (packet == null) Result.failure(outcome.exceptionOrNull()
                    ?: VaultFailure(VaultFailureCode.NATIVE))
                else try {
                    if (packet.size != 44) throw VaultFailure(VaultFailureCode.NATIVE)
                    val source = ByteBuffer.wrap(packet)
                    val status = source.int
                    val wait = source.long
                    val token = ByteArray(32).also(source::get)
                    if (status != 0) {
                        token.fill(0)
                        WalletReply(status, wait, ByteArray(32), ByteArray(0), ByteArray(0),
                            ByteArray(0)).use { throw walletRefusal(it) }
                    }
                    owner.authorization.fill(0)
                    owner.authorization = token
                    owner.authorizationDeadline = attemptDeadline
                    if (owner.publicationTicket == null)
                        owner.publicationTicket = owner.publicationLifetime.reserve(attemptDeadline)
                    scheduleBiometricAuthorizationExpiry(owner)
                    Result.success(null)
                } catch (failure: Exception) {
                    Result.failure(failure)
                } finally { packet.fill(0) }
                val deferredStatus = owner.attemptState.finish()
                try { reply(replyOutcome) }
                finally {
                    deferredStatus?.let { settleBiometricConfiguration(owner, it) }
                }
            }
            try {
                val fallback = owner.removalFallback
                if (fallback != null) activity.nativeVault.authorizeBiometricRemovalFallback(
                    owner.binding, fallback, credential, attemptDeadline, received)
                else activity.nativeVault.walletAction(3, credential, deadline = attemptDeadline,
                    biometricPresented = { ready -> owner.credentialOverlay?.prepareBiometrics(ready) ?: ready(false) },
                    completion = received)
            } catch (failure: Exception) {
                val deferredStatus = owner.attemptState.finish()
                try { reply(Result.failure(failure)) }
                finally {
                    deferredStatus?.let { settleBiometricConfiguration(owner, it) }
                }
            }
        }
        val completed: (Result<ByteArray?>) -> Unit = { outcome ->
            owner.credentialOverlay = null
            if ((outcome.exceptionOrNull() as? VaultFailure)?.code == VaultFailureCode.STORAGE)
                latchBiometricCleanupFault()
            if (outcome.isFailure || biometricConfiguration !== owner ||
                !biometricAuthorizationIsFresh(owner)) {
                settleBiometricConfiguration(owner, "cancelled")
            } else if (owner.signingPolicy != null || owner.wasConfigured && owner.removalFallback != null) {
                settleBiometricConfiguration(owner, "configured")
            } else settleBiometricConfiguration(owner, "cancelled")
        }
        owner.credentialOverlay = checkNotNull(owner.operation).credential(CredentialSecurityRequest(
            checkNotNull(owner.operation).operation, WalletPasscodePurpose.REAUTHORIZE, binding.method,
            deadline = { owner.authorizationDeadline },
            current = {
                biometricConfiguration === owner && !owner.settled.get() && !owner.revoked &&
                    owner.scope?.let { scopeIsCurrent(it) } == true &&
                    runCatching { readSelectedCredentialBinding().use { selected ->
                        selected.method == binding.method && selected.walletId.contentEquals(binding.walletId)
                    } }.getOrDefault(false)
            }, attempt = attempt, cancel = { done ->
                if (biometricConfiguration === owner && owner.scope === currentScope()) activity.nativeVault.cancel(done)
                else done(if (activity.nativeVault.hasCleanupFault) Result.failure(VaultFailure(VaultFailureCode.STORAGE)) else Result.success(Unit))
            }, completed = completed,
        ))
    }

    private fun beginBiometricSettingsPrompt(owner: BiometricConfigurationOwner<Scope>) {
        if (!selectionIsCurrent(owner) || owner.settled.get()) {
            settleBiometricConfiguration(owner, "cancelled")
            return
        }
        val generation = ++owner.promptGeneration
        val completed: (AndroidVaultBiometrics.Outcome) -> Unit = completed@{ outcome ->
            if (biometricConfiguration !== owner || owner.settled.get() || owner.promptGeneration != generation)
                return@completed
            owner.promptGeneration++
            owner.prompt = null
            if (outcome == AndroidVaultBiometrics.Outcome.STORAGE) latchBiometricCleanupFault()
            if (!selectionIsCurrent(owner)) settleBiometricConfiguration(owner, "cancelled")
            else if (outcome == AndroidVaultBiometrics.Outcome.SUCCESS)
                settleBiometricConfiguration(owner, "configured")
            else if (owner.wasConfigured && allowsBiometricRemovalFallback(outcome)) {
                owner.removalFallback = outcome
                presentBiometricConfigurationCredential(owner)
            } else settleBiometricConfiguration(owner, "cancelled")
        }
        val prompt = if (owner.wasConfigured) activity.authenticateVaultBiometricsForRemoval(owner.binding, completed)
            else activity.enrollVaultBiometrics(owner.binding, current = {
                !owner.settled.get() && selectionIsCurrent(owner)
            }, completed)
        if (biometricConfiguration === owner && !owner.settled.get() && owner.promptGeneration == generation)
            owner.prompt = prompt
        else if (runCatching { prompt?.close() }.isFailure) latchBiometricCleanupFault()
    }

    fun selectionIsCurrent(owner: BiometricConfigurationOwner<Scope>,
        deadline: Long? = owner.authorizationDeadline): Boolean {
        if (biometricConfiguration !== owner || owner.revoked ||
            !walletAuthorizationIsFresh(deadline, SystemClock.elapsedRealtime()) ||
            owner.scope?.let { scopeIsCurrent(it) } != true) return false
        return try {
            readSelectedCredentialBinding().use { current ->
                if (current.method != owner.binding.method || !current.walletId.contentEquals(owner.binding.walletId))
                    return false
            }
            owner.selectedSession?.let { expected ->
                val selected = activity.currentBiometricSelection()
                try { if (!selected.contentEquals(expected)) return false }
                finally { selected.fill(0) }
            }
            true
        } catch (_: Exception) { false }
    }

    fun cancelForLifecycle() {
        val owner = biometricConfiguration ?: return
        owner.publicationLifetime.background()
        owner.revoked = true
        owner.credentialOverlay?.let {
            it.interrupt(VaultFailure(VaultFailureCode.CANCELLED))
            return
        }
        settleBiometricConfiguration(owner, "cancelled")
    }

    private fun biometricAuthorizationIsFresh(owner: BiometricConfigurationOwner<Scope>): Boolean =
        walletAuthorizationIsFresh(owner.authorizationDeadline, SystemClock.elapsedRealtime())

    private fun scheduleBiometricAuthorizationExpiry(owner: BiometricConfigurationOwner<Scope>) {
        owner.authorizationExpiry?.let(accountHandler::removeCallbacks)
        val deadline = owner.authorizationDeadline ?: return
        val expiry = Runnable {
            if (biometricConfiguration === owner && !owner.settled.get() &&
                !walletAuthorizationIsFresh(deadline, SystemClock.elapsedRealtime())) {
                owner.operation?.retire("expired")
                settleBiometricConfiguration(owner, "cancelled")
            }
        }
        owner.authorizationExpiry = expiry
        accountHandler.postDelayed(
            expiry,
            (deadline - SystemClock.elapsedRealtime()).coerceAtLeast(0),
        )
    }
}
