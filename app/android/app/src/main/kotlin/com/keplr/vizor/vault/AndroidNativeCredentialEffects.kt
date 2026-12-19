package com.keplr.vizor.vault

import android.os.Handler
import android.os.Looper

/** Process-lived single worker for Rust credential effects; Activity teardown never drops cancel. */
internal object AndroidCredentialWork {
    private val worker = java.util.concurrent.Executors.newSingleThreadExecutor()
    fun execute(block: () -> Unit) { worker.execute(block) }
}

/** Native-only OS/file effects for the Rust credential owner. No decision is made here. */
internal class AndroidNativeCredentialEffects(
    private val activity: MainActivity,
    private val main: Handler = Handler(Looper.getMainLooper()),
) : NativeCredentialEffects {
    private var biometricWalletId: ByteArray? = null

    override fun now(): Long = android.os.SystemClock.elapsedRealtime()
    override fun facts(): Int = activity.credentialFacts()
    override fun clock(): ByteArray = activity.credentialClock()
    override fun main(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) block() else main.post(block)
    }
    override fun schedule(delayMs: Long, block: () -> Unit): AutoCloseable {
        val task = Runnable { block() }
        main.postDelayed(task, delayMs.coerceAtLeast(0L))
        return AutoCloseable { main.removeCallbacks(task) }
    }
    override fun wake() = activity.lifecycleDriver.wake()
    override fun worker(block: () -> Unit) = AndroidCredentialWork.execute(block)
    override fun apply(result: LifecycleResult) = activity.credentialApply(result)
    override fun ensureStorage(): Boolean = AndroidWalletStorage.ensureInstalled(activity)
    override fun ensureSecurityLog(): Boolean =
        WalletSecurityLog.forApp(activity).ensureInstalled()
    override fun releaseGrant(token: ByteArray): Boolean = WalletNative.release(token)
    override fun readRoot(profile: AndroidVaultProfile?): ByteArray = activity.credentialReadRoot(profile)
    override fun readPolicy(identity: ByteArray): ByteArray = activity.credentialReadPolicy(identity)
    override fun selectedSession(): ByteArray = WalletPresentation.selectionSessionBytes()

    override fun presentBiometric(completed: (Int) -> Unit): AutoCloseable? {
        val binding = try {
            readSelectedCredentialBinding()
        } catch (_: Exception) {
            completed(CredentialBiometric.STORAGE)
            return null
        }
        biometricWalletId?.fill(0)
        biometricWalletId = binding.walletId.copyOf()
        val signal = try {
            AndroidVaultBiometrics.authenticateCredential(activity, binding) { outcome ->
                completed(biometricResult(outcome))
            }
        } catch (_: Exception) {
            completed(CredentialBiometric.STORAGE)
            null
        } finally {
            binding.close()
        }
        return signal?.let { AutoCloseable { it.cancel() } }
    }

    override fun retireBiometric(): Boolean {
        val owned = biometricWalletId ?: try {
            val binding = readSelectedCredentialBinding()
            try { binding.walletId.copyOf() } finally { binding.close() }
        } catch (_: Exception) { return false }
        return try {
            AndroidVaultBiometrics.disable(activity, owned)
            true
        } catch (_: Exception) {
            false
        } finally {
            if (biometricWalletId === owned) {
                biometricWalletId?.fill(0)
                biometricWalletId = null
            }
            owned.fill(0)
        }
    }

    override fun removeEnrollment(identity: ByteArray): Boolean {
        val walletId = walletIdFromIdentity(identity) ?: return false
        return try {
            AndroidVaultBiometrics.disable(activity, walletId)
            true
        } catch (_: Exception) {
            false
        } finally {
            walletId.fill(0)
        }
    }

    private fun walletIdFromIdentity(identity: ByteArray): ByteArray? {
        if (identity.size != 17 ||
            identity[0].toInt() !in setOf(WalletCredentialMethod.PIN.wire.toInt(),
                WalletCredentialMethod.PASSWORD.wire.toInt())) return null
        val walletId = identity.copyOfRange(1, 17)
        if (walletId.all { it == 0.toByte() }) {
            walletId.fill(0); return null
        }
        return walletId
    }

    private fun biometricResult(outcome: AndroidVaultBiometrics.Outcome): Int = when (outcome) {
        AndroidVaultBiometrics.Outcome.SUCCESS -> CredentialBiometric.SUCCESS
        AndroidVaultBiometrics.Outcome.CANCELLED -> CredentialBiometric.CANCELLED
        AndroidVaultBiometrics.Outcome.UNAVAILABLE -> CredentialBiometric.UNAVAILABLE
        AndroidVaultBiometrics.Outcome.LOCKED_OUT -> CredentialBiometric.LOCKED_OUT
        AndroidVaultBiometrics.Outcome.INVALIDATED -> CredentialBiometric.INVALIDATED
        AndroidVaultBiometrics.Outcome.STORAGE -> CredentialBiometric.STORAGE
        AndroidVaultBiometrics.Outcome.NOT_CONFIGURED -> CredentialBiometric.NOT_CONFIGURED
    }
}
