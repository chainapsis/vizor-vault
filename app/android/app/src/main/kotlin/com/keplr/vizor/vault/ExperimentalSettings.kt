package com.keplr.vizor.vault

internal interface ExperimentalPreferenceStore {
    fun read(): Boolean
    fun begin()
    fun write(enabled: Boolean): Boolean
    fun commit(): PresentationCommitDurability
}

/** One experimental ON/OFF setting. No custody access: serialize preference publication with native admission. */
internal class ExperimentalSettings(
    private val store: ExperimentalPreferenceStore,
    private val admission: AndroidRustAdmission,
    private val isIdle: () -> Boolean,
    private val unavailableCode: VaultFailureCode,
    private val state: State = State(),
    private val nativeSet: (Int) -> Int,
) {
    // Value-only process state never retains an Activity or its native owners.
    internal class State {
        var initialized = false
        var acknowledged = false
        var unavailable = false
    }

    // A setting fault does not block ordinary requests once native OFF is known.
    fun bootstrap(): Boolean = admission.withPolicyBarrier {
        if (state.unavailable) {
            if (!state.initialized) state.initialized = nativeSet(0) == 0
            return@withPolicyBarrier state.initialized
        }
        if (state.initialized) return@withPolicyBarrier true
        var failed = false
        val enabled = try { store.read() } catch (_: Exception) { failed = true; false }
        if (nativeSet(if (enabled) 1 else 0) != 0) return@withPolicyBarrier false
        state.acknowledged = enabled
        state.unavailable = failed
        state.initialized = true
        true
    }

    fun read(): Boolean = admission.withPolicyBarrier {
        if (!bootstrap()) throw VaultFailure(VaultFailureCode.BUSY)
        if (state.unavailable) fail()
        state.acknowledged
    }

    fun set(enabled: Boolean): Boolean = admission.withPolicyBarrier {
        // A rejected attempt must not change policy, persistence or tickets.
        if (!isIdle()) throw VaultFailure(VaultFailureCode.BUSY)
        if (!bootstrap()) throw VaultFailure(VaultFailureCode.BUSY)
        when (nativeSet(0)) {
            0 -> Unit
            4 -> throw VaultFailure(VaultFailureCode.BUSY)
            else -> fail()
        }
        state.acknowledged = false
        state.unavailable = true
        try {
            store.begin()
            check(store.write(enabled) == enabled)
            check(nativeSet(if (enabled) 1 else 0) == 0)
            // Both CONFIRMED and UNCERTAIN mean unlink already committed.
            store.commit()
            state.acknowledged = enabled
            state.unavailable = false
            enabled
        } catch (_: Exception) {
            // Keep PENDING. Cold bootstrap cannot republish an uncommitted ON.
            state.initialized = nativeSet(0) == 0
            fail()
        }
    }

    private fun fail(): Nothing = throw VaultFailure(unavailableCode)
}

/**
 * Whether a request may start. Each setting whose publication failed is published again
 * first, as on iOS. Only the one-time setting has to be known: until the post-quantum
 * setting reaches Rust, Rust keeps it off and refuses post-quantum requests itself.
 */
internal fun experimentalSettingsAdmitStart(oneTime: ExperimentalSettings, postQuantum: ExperimentalSettings): Boolean {
    postQuantum.bootstrap()
    return oneTime.bootstrap()
}
