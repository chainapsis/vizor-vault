package com.keplr.vizor.vault

import com.keplr.vizor.vault.MainActivity.NativeScope
import com.keplr.vizor.vault.MainActivity.ScopeKind
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** Wallet actions use the Activity's current session, scopes and presenters across callbacks. */
internal sealed class AndroidWalletActions(activity: MainActivity) : AndroidWalletSession(activity) {
    protected abstract var walletFlowId: String?
    protected abstract var walletFlowKind: Int?
    protected abstract var nativeWalletFlow: NativeWalletAction?
    protected abstract var nativeWalletFlowId: String?
    protected abstract var vaultInspectEpoch: Long
    protected abstract var recoveryFault: Boolean
    protected abstract val biometricFlow: BiometricConfigurationFlow<NativeScope>
    protected abstract var retiredPasscodeChangeId: String?
    protected abstract val credentialFlutterEngine: FlutterEngine?
    protected abstract var launchInventoryObserved: Boolean
    protected abstract val walletSettings: WalletSettingsChannel
    protected abstract fun randomPrivateId(): String
    protected abstract fun screenIsInteractive(): Boolean

    fun handleWalletAction(call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "launchVaultRetirement" -> {
                val id = VaultReviewScanRequest.parse(call.arguments)
                if (id == null) result.error("invalid_argument", "Invalid wallet removal request.", null)
                else activity.presentRetirement(id, result as? CredentialOperationAdmission) { outcome -> outcome.fold(
                    { status ->
                        if (status == VaultRetirementOutcome.REMOVED) {
                            qrPresentation.revokeAll()
                            accountDisplayId = null
                            // Removal clears one encrypted slot; global settings and root stay.
                        }
                        result.success(mapOf("version" to 1, "id" to id, "status" to status.name.lowercase(java.util.Locale.ROOT)))
                    },
                    { failure ->
                        val code = (failure as? VaultFailure)?.code ?: VaultFailureCode.STORAGE
                        if (code == VaultFailureCode.RETIREMENT_REFUSED)
                            result.success(mapOf("version" to 1, "id" to id, "status" to "refused"))
                        else result.error("vault_${code.name.lowercase(java.util.Locale.ROOT)}", "Wallet removal did not complete.", null)
                    },
                ) }
            }
            "cancelVaultRetirement" -> {
                val id = VaultReviewScanRequest.parse(call.arguments)
                if (id == null) result.error("invalid_argument", "Invalid wallet removal cancellation.", null)
                else if (nativeWalletFlowId == id && nativeWalletFlow != null) nativeWalletFlow!!.close { cleanup ->
                    if (cleanup.isSuccess) result.success(mapOf("version" to 1, "id" to id, "status" to "cancelled"))
                    else result.error("vault_storage","Wallet removal closure was not confirmed.", null)
                }
                else result.success(mapOf("version" to 1, "id" to id, "status" to "absent"))
            }
            "revealAccount", "revealReceiveAddress", "revealQuantumSafeAccount" -> {
                val id = AccountReveal.parse(call.arguments)
                if (id == null) result.error("invalid_argument", "Invalid account reveal.", null)
                else revealAccount(id, result) { completion ->
                    when (call.method) {
                        "revealAccount" ->
                            activity.nativeVault.exportAccount(id, AndroidAccountExportKind.ACCOUNT, completion)
                        "revealReceiveAddress" ->
                            activity.nativeVault.exportAccount(id, AndroidAccountExportKind.RECEIVE_ADDRESS, completion)
                        // Same owner, id and concealment; a fresh protected read.
                        else -> activity.nativeVault.revealPqAccountQr(id, completion)
                    }
                }
            }
            "cancelAccountReveal" -> {
                val id = AccountReveal.parse(call.arguments)
                if (id == null) result.error("invalid_argument", "Invalid account cancellation.", null)
                else if (accountDisplayId == id) {
                    accountObservation?.close()
                    qrPresentation.revoke(id)
                    accountDisplayId = null
                    appPrivacyCover.reconsiderSafety()
                    finishScope(ScopeKind.ACCOUNT, id, true) { result.success(mapOf("version" to 1, "status" to "closed")) }
                } else if (accountRevealId != id) result.success(mapOf("version" to 1, "status" to "absent"))
                else {
                    accountObservation?.close()
                    accountRevealId = null
                    activity.nativeVault.cancel { cleanup ->
                        finishScope(ScopeKind.ACCOUNT, id, cleanup.isSuccess) {
                            if (cleanup.isFailure) result.error("vault_storage", "Custody cleanup was not confirmed.", null)
                            else result.success(mapOf("version" to 1, "status" to "closed"))
                        }
                    }
                }
            }
            "readAccountReveal" -> {
                val id = AccountReveal.parse(call.arguments)
                val owner = accountObservation
                if (id == null) result.error("invalid_argument", null, null)
                else if (owner?.id != id || !isForeground || !screenIsInteractive())
                    result.error("vault_cancelled", null, null)
                else try {
                    val value = checkNotNull(owner).read(credentialFlutterEngine)
                    try { result.success(value) } finally { CredentialOperationProtocol.erase(value) }
                } catch (failure: Exception) {
                    result.error(androidVaultChannelCode((failure as? VaultFailure)?.code ?: VaultFailureCode.NATIVE), null, null)
                }
            }
            "launchVaultPasscodeChange" -> {
                val id = VaultReviewScanRequest.parse(call.arguments)
                if (id == null) result.error("invalid_argument", "Invalid passcode change request.", null)
                else presentWalletAction(3, id, admission = result as? CredentialOperationAdmission) { outcome ->
                    outcome.fold(
                        { result.success(mapOf("version" to 1, "id" to id, "status" to "changed")) },
                        { result.error(androidVaultChannelCode((it as? VaultFailure)?.code ?: VaultFailureCode.NATIVE),
                            "Passcode change did not complete.", null) },
                    )
                }
            }
            "cancelVaultPasscodeChange" -> {
                val id = VaultReviewScanRequest.parse(call.arguments)
                if (id == null) result.error("invalid_argument", "Invalid passcode change cancellation.", null)
                else if (walletFlowId == id && walletFlowKind == 3 && walletFlow != null) walletFlow!!.close { outcome ->
                    outcome.fold(
                        { result.success(mapOf("version" to 1, "id" to id, "status" to "cancelled")) },
                        { result.error("vault_storage", "Passcode change closure was not confirmed.", null) },
                    )
                } else result.success(mapOf("version" to 1, "id" to id, "status" to "cancelled"))
            }
            else -> return false
        }
        return true
    }

    fun presentWalletAction(kind: Int, id: String = randomPrivateId(),
        admission: CredentialOperationAdmission? = null, completion: (Result<Unit>) -> Unit) {
        val refusal = activity.admissionRefusal(Admit.START)
        // Rust reports busy last, so busy alone may still resume this exact flow.
        if (admission == null || refusal != null && refusal != VaultFailureCode.BUSY) {
            completion(Result.failure(VaultFailure(refusal ?: VaultFailureCode.INACTIVE)))
            return
        }
        val previous = walletFlow
        val engine = credentialFlutterEngine
        val retained = nativeScope?.takeIf { it.kind == ScopeKind.WALLET && it.id == id }
        fun finish(flow: AndroidWalletFlow, scope: NativeScope, outcome: Result<Unit>) {
            if (walletFlow === flow) {
                walletFlow = null; walletFlowId = null; walletFlowKind = null
                if (kind == 3) retiredPasscodeChangeId = id
            }
            finishScope(scope, verifiedCustodyCleanup(outcome, activity.nativeVault.hasCleanupFault)) { completion(outcome) }
        }
        if (previous != null) {
            if (kind != 3 || walletFlowKind != 3 || walletFlowId != id || retained == null) {
                completion(Result.failure(VaultFailure(VaultFailureCode.BUSY))); return
            }
            try {
                val child = admission.admit(
                    { nativeScope === retained && retained.owner.isCurrent && !activity.isDestroyed && credentialFlutterEngine === engine },
                    { if (walletFlow === previous) previous.close() })
                retained.credential = child
                previous.resume(child) { finish(previous, retained, it) }
            } catch (error: Exception) { completion(Result.failure(error)) }
            return
        }
        if (refusal != null || kind == 3 && retiredPasscodeChangeId == id) {
            completion(Result.failure(VaultFailure(refusal ?: VaultFailureCode.EXPIRED)))
            return
        }
        val scope = try { reserveScope(ScopeKind.WALLET, id) }
            catch (error: Exception) { completion(Result.failure(error)); return }
        if (kind != 3) {
            val owner = try {
                admission.admitNative(
                    { nativeScope === scope && scope.owner.isCurrent && !activity.isDestroyed && credentialFlutterEngine === engine },
                    { if (nativeWalletFlowId == id) nativeWalletFlow?.close() })
            } catch (error: Exception) { finishScope(scope, true) { completion(Result.failure(error)) }; return }
            scope.credential = owner
            lateinit var flow: NativeWalletAction
            flow = NativeWalletAction(activity,
                kind,
                owner) {
                if (nativeWalletFlow === flow) {
                    nativeWalletFlow = null; nativeWalletFlowId = null
                }
                finishScope(scope, verifiedCustodyCleanup(it, activity.nativeVault.hasCleanupFault)) { completion(it) }
            }
            nativeWalletFlow = flow; nativeWalletFlowId = id
            scope.committed = true
            scope.relayedCleanup = true
            flow.present()
            return
        }
        lateinit var flow: AndroidWalletFlow
        val child = try { admission.admit(
            { nativeScope === scope && scope.owner.isCurrent && !activity.isDestroyed && credentialFlutterEngine === engine },
            { if (walletFlowId == id && walletFlowKind == kind) walletFlow?.close() })
        } catch (error: Exception) { finishScope(scope, true) { completion(Result.failure(error)) }; return }
        scope.credential = child
        flow = AndroidWalletFlow(activity, activity.nativeVault, probeExecutor, id, child,
            ownerCurrent = { nativeScope === scope && scope.owner.isCurrent && !activity.isDestroyed && credentialFlutterEngine === engine }) {
            finish(flow, scope, it)
        }
        walletFlow = flow; walletFlowId = id; walletFlowKind = kind
        scope.committed = true
        flow.present()
    }
    private fun revealAccount(
        id: String,
        result: MethodChannel.Result,
        export: ((Result<ByteArray?>) -> Unit) -> Unit,
    ) {
        val scope = try { reserveScope(ScopeKind.ACCOUNT, id) }
            catch (error: Exception) {
                result.error("vault_${AndroidVaultStore.failureCode(error).name.lowercase(java.util.Locale.ROOT)}", "Account reveal is unavailable now.", null)
                return
            }
        val admission = result as? CredentialOperationAdmission
        val engine = credentialFlutterEngine
        if (admission == null || engine == null) {
            finishScope(scope, true) { result.error("vault_unavailable", null, null) }
            return
        }
        scope.credential = try { admission.admitNative(
            { nativeScope === scope && scope.owner.isCurrent && credentialFlutterEngine === engine },
            {
                if (nativeScope === scope) {
                    accountObservation?.close()
                    accountRevealId = null
                    activity.nativeVault.cancel { cleanup ->
                        finishScope(scope, cleanup.isSuccess) {
                            result.error(if (cleanup.isSuccess) "vault_cancelled" else "vault_storage", null, null)
                        }
                    }
                }
            })
        } catch (failure: Exception) {
            finishScope(scope, true) { result.error(androidVaultChannelCode((failure as? VaultFailure)?.code ?: VaultFailureCode.NATIVE), null, null) }
            return
        }
        accountObservation?.close()
        val observation = AccountRevealObservationOwner(id, engine, {
            nativeScope === scope && scope.owner.isCurrent && scope.owner.privateWork?.live == true &&
                accountDisplayId == id && !custodyFault
        })
        accountObservation = observation
        scope.committed = true
        accountRevealId = id
        fun failed(code: VaultFailureCode) {
            observation.close()
            if (accountRevealId == id) accountRevealId = null
            finishScope(scope, code != VaultFailureCode.STORAGE && !activity.nativeVault.hasCleanupFault) {
                result.error(androidVaultChannelCode(code), "Account reveal did not complete.", null)
            }
        }
        val admitted = runCatching { activity.rustAdmission.transition {
            activity.cameraAdmissions.invalidate()?.invoke()
            nativeScope === scope && scope.owner.isCurrent
        } }.getOrElse {
            recoveryFault = true
            failed(VaultFailureCode.STORAGE)
            return
        }
        if (!admitted) {
            failed(VaultFailureCode.CANCELLED)
            return
        }
        export { completion ->
            val failure = completion.exceptionOrNull()
            if (failure != null) { failed((failure as? VaultFailure)?.code ?: VaultFailureCode.NATIVE); return@export }
            if (accountRevealId != id) { failed(VaultFailureCode.CANCELLED); return@export }
            val accepted = completion.getOrThrow()
            val display = runCatching {
                if (scope.owner.privateWork?.phase(PrivateWorkPhase.PRIVATE) != true)
                    throw VaultFailure(VaultFailureCode.CANCELLED)
                if (!isForeground) throw VaultFailure(VaultFailureCode.CANCELLED)
                accepted ?: throw VaultFailure(VaultFailureCode.NATIVE)
            }
            if (display.isFailure) {
                activity.nativeVault.cancel { cleanup -> failed(if (cleanup.isFailure) VaultFailureCode.STORAGE else (display.exceptionOrNull() as? VaultFailure)?.code ?: VaultFailureCode.NATIVE) }
                return@export
            }
            publishAccountDisplayAfterRetirement(
                nativeDisplay = display.getOrThrow(),
                id = id,
                discardResponse = activity.nativeVault::discardResponse,
                deliveryFailure = {
                    when {
                        accountRevealId != id || !isForeground -> VaultFailureCode.CANCELLED
                        else -> null
                    }
                },
                result = object : MethodChannel.Result {
                    override fun success(value: Any?) {
                        observation.completed(value as? Map<*, *> ?: throw VaultFailure(VaultFailureCode.NATIVE))
                        result.success(null)
                    }
                    override fun error(code: String, message: String?, details: Any?) = result.error(code, message, details)
                    override fun notImplemented() = result.notImplemented()
                },
                beforePublish = {
                    accountRevealId = null
                    accountDisplayId = id
                },
                channelFailure = {
                    scope.owner.block()
                    coverAccountDisplay()
                },
                failed = ::failed,
            )
        }
    }

    fun configureVaultBiometrics(
        result: MethodChannel.Result,
        signingPolicy: WalletSigningPolicy? = null,
    ) {
        activity.admissionRefusal(Admit.START)?.let {
            result.error(androidVaultChannelCode(it), "Biometric configuration is unavailable now.", null)
            return
        }
        val prepared = walletSettings.prepare(result, signingPolicy, activity::vaultBiometricsConfigured) ?: return
        val binding = prepared.binding
        val scope = try { reserveScope(ScopeKind.WALLET, randomPrivateId()) }
        catch (_: Exception) {
            binding.close()
            result.error("vault_busy", "Biometric configuration is unavailable now.", null)
            return
        }
        val owner = BiometricConfigurationOwner<NativeScope>(result, binding, prepared.configured, signingPolicy).apply {
            this.scope = scope
        }
        biometricConfiguration = owner
        val admission = result as? CredentialOperationAdmission
        if (admission == null) {
            biometricConfiguration = null
            binding.close()
            finishScope(scope, true) { result.error("vault_unavailable", null, null) }
            return
        }
        owner.operation = try { admission.admit(
            { biometricConfiguration === owner && nativeScope === scope && scope.owner.isCurrent },
            { if (biometricConfiguration === owner) cancelBiometricConfigurationForLifecycle() })
        } catch (failure: Exception) {
            biometricConfiguration = null
            binding.close()
            finishScope(scope, true) { result.error(androidVaultChannelCode((failure as? VaultFailure)?.code ?: VaultFailureCode.NATIVE), null, null) }
            return
        }
        scope.credential = owner.operation
        scope.committed = true
        biometricFlow.start(owner)
    }

    fun writeSlotPresentation(
        name: String,
        avatar: Int,
        expectedSession: ByteArray,
        result: MethodChannel.Result,
        completed: (Throwable?) -> Unit,
    ) {
        val scope = try { reserveScope(ScopeKind.WALLET, randomPrivateId()) }
        catch (_: Exception) {
            expectedSession.fill(0)
            result.error("vault_busy", "Account name is unavailable now.", null)
            return
        }
        val bytes = name.toByteArray(Charsets.UTF_8)
        scope.committed = true
        try {
            activity.nativeVault.writeWalletPresentation(bytes, avatar, expectedSession) { outcome ->
                outcome.getOrNull()?.fill(0)
                finishScope(scope, verifiedCustodyCleanup(outcome, activity.nativeVault.hasCleanupFault)) {
                    completed(outcome.exceptionOrNull())
                }
            }
        } finally {
            bytes.fill(0)
            expectedSession.fill(0)
        }
    }

    fun inspectVaultWithViewing(result: MethodChannel.Result) {
        activity.admissionRefusal(Admit.START)?.let { refusal ->
            if (refusal == VaultFailureCode.STORAGE) appPrivacyCover.observeInventory(PrivacyInventory.UNAVAILABLE)
            result.error(androidVaultChannelCode(refusal), "Vault inspection is unavailable now.", null)
            return
        }
        val requestEpoch = ++vaultInspectEpoch
        val ticket = activity.rustAdmission.ticket()
        val storageTicket = AndroidVaultStorageGate.process.observationTicket()
        probeExecutor.execute {
            val inventory = activity.inspectNativeInventory()
            val readiness = if (inventory.state == VaultInventoryState.LOCKED) {
                inspectVaultNativeEntry()
            } else null
            activity.runOnUiThread {
                if (inspectionInterrupted(requestEpoch, result) { activity.rustAdmission.isCurrent(ticket) &&
                        storageTicket != null && AndroidVaultStorageGate.process.isObservationCurrent(storageTicket) }) return@runOnUiThread
                if (inventory.state != VaultInventoryState.LOCKED) {
                    launchInventoryObserved = true
                    appPrivacyCover.observeInventory(if (inventory.state == VaultInventoryState.EMPTY)
                        PrivacyInventory.EMPTY else PrivacyInventory.UNAVAILABLE)
                    result.success(VaultInspectContract.observed(inventory))
                    return@runOnUiThread
                }
                val nativeEntry = checkNotNull(readiness)
                launchInventoryObserved = true
                when (nativeEntry.first) {
                    VaultInspectContract.NativeEntry.OPENED -> {
                        appPrivacyCover.observeOperationSettlement(PrivacyInventory.OCCUPIED)
                        result.success(VaultInspectContract.opened(inventory))
                        return@runOnUiThread
                    }
                    VaultInspectContract.NativeEntry.UNAVAILABLE -> {
                        appPrivacyCover.observeInventory(PrivacyInventory.UNAVAILABLE)
                        result.error(androidVaultChannelCode(checkNotNull(nativeEntry.second)),
                            "Vault inspection did not complete.", null)
                        return@runOnUiThread
                    }
                    VaultInspectContract.NativeEntry.LOCK_THEN_UNLOCK -> {
                        lockVaultInspectSelection(requestEpoch, result) {
                            presentVaultInspectUnlock(requestEpoch, result)
                        }
                        return@runOnUiThread
                    }
                    VaultInspectContract.NativeEntry.UNLOCK -> Unit
                }
                appPrivacyCover.observeInventory(PrivacyInventory.OCCUPIED)
                presentVaultInspectUnlock(requestEpoch, result)
            }
        }
    }

    private fun inspectVaultNativeEntry(): Pair<VaultInspectContract.NativeEntry, VaultFailureCode?> {
        val viewingFailure = activity.nativeVault.viewingInventoryFailure()
        val selectedWalletReady = runCatching {
            WalletPresentation.binding().also { it.fill(0) }
        }.isSuccess
        return VaultInspectContract.nativeEntry(
            viewingFailure,
            selectedWalletReady,
            activity.sessionSelection.isDraining(),
        ) to viewingFailure
    }

    private fun lockVaultInspectSelection(
        requestEpoch: Long,
        result: MethodChannel.Result,
        completion: () -> Unit,
    ) {
        probeExecutor.execute {
            val locked = releaseWalletFlowNative(ByteArray(0), lockSelectedWallet = true)
            activity.runOnUiThread {
                if (inspectionInterrupted(requestEpoch, result)) return@runOnUiThread
                if (locked.isFailure) result.error("vault_storage", "Vault inspection did not complete.", null)
                else completion()
            }
        }
    }

    /** Relays Rust's refusal. Only a replaced request or storage ticket is native's own interruption. */
    private fun inspectionInterrupted(requestEpoch: Long, result: MethodChannel.Result,
        observed: Int = 0, current: () -> Boolean = { true }): Boolean {
        val refusal = activity.admissionRefusal(Admit.READ, observed)
            ?: VaultFailureCode.INACTIVE.takeUnless { requestEpoch == vaultInspectEpoch && current() } ?: return false
        result.error(androidVaultChannelCode(refusal), "Vault inspection was interrupted.", null)
        return true
    }

    private fun presentVaultInspectUnlock(requestEpoch: Long, result: MethodChannel.Result) {
        appPrivacyCover.observeInventory(PrivacyInventory.OCCUPIED)
        presentWalletAction(1, admission = result as? CredentialOperationAdmission) { outcome ->
            val failure = outcome.exceptionOrNull() as? VaultFailure
            if (requestEpoch != vaultInspectEpoch) {
                // Background/Lock stops the presented unlock; report its terminal
                // cancellation instead of a deferred inactive entry.
                if (outcome.isFailure && (failure?.code == VaultFailureCode.CANCELLED ||
                        failure?.code == VaultFailureCode.INACTIVE)) {
                    result.success(VaultInspectContract.cancelled())
                } else result.error("vault_inactive", "Vault inspection was interrupted.", null)
                return@presentWalletAction
            }
            if (outcome.isFailure) {
                when {
                    failure?.code == VaultFailureCode.CANCELLED && isForeground ->
                        result.success(VaultInspectContract.cancelled())
                    // Background/Lock revocation cancels the presented unlock; report that
                    // terminal cancellation so Dart shows its retry entry, never deferred busy.
                    failure?.code == VaultFailureCode.INACTIVE ->
                        result.success(VaultInspectContract.cancelled())
                    else -> result.error(androidVaultChannelCode(failure?.code ?: VaultFailureCode.NATIVE),
                        "Vault inspection did not complete.", failure?.diagnostic?.wire())
                }
            } else {
                val refreshedTicket = activity.rustAdmission.ticket()
                val refreshedStorageTicket = AndroidVaultStorageGate.process.observationTicket()
                probeExecutor.execute {
                    val refreshed = activity.inspectNativeInventory()
                    val refreshedEntry = if (refreshed.state == VaultInventoryState.LOCKED) {
                        inspectVaultNativeEntry().first
                    } else null
                    activity.runOnUiThread {
                        // The credential prompt may still be leaving the foreground.
                        if (inspectionInterrupted(requestEpoch, result, AdmissionFact.FOREGROUND) {
                                activity.rustAdmission.isCurrent(refreshedTicket) && refreshedStorageTicket != null &&
                                    AndroidVaultStorageGate.process.isObservationCurrent(refreshedStorageTicket) }) return@runOnUiThread
                        if (refreshed.state != VaultInventoryState.LOCKED ||
                            refreshedEntry != VaultInspectContract.NativeEntry.OPENED) {
                            result.error("vault_unavailable", "Vault inspection did not complete.", null)
                        } else {
                            appPrivacyCover.observeInventory(PrivacyInventory.OCCUPIED)
                            result.success(VaultInspectContract.opened(refreshed))
                        }
                    }
                }
            }
        }
    }
}
