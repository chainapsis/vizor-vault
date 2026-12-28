package com.keplr.vizor.vault
import com.keplr.vizor.vault.MainActivity.NativeScope
import com.keplr.vizor.vault.MainActivity.ScopeKind
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

internal fun MethodChannel.Result.retirementLaunchFailure(id: String, code: VaultFailureCode) {
    if (code == VaultFailureCode.RETIREMENT_REFUSED)
        success(mapOf("version" to 1, "id" to id, "status" to "refused"))
    else error(androidVaultChannelCode(code), "Wallet removal did not complete.", null)
}

/** Wallet actions use the Activity's current session, scopes and presenters across callbacks. */
internal sealed class AndroidWalletActions(activity: MainActivity) : AndroidWalletSession(activity) {
    protected abstract var walletFlowId: String?
    protected abstract var walletFlowKind: Int?
    protected abstract var vaultInspectEpoch: Long
    protected abstract var recoveryFault: Boolean
    protected abstract var retiredPasscodeChangeId: String?
    protected abstract val credentialFlutterEngine: FlutterEngine?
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
                        val raw = when (status) {
                            VaultRetirementOutcome.REMOVED -> CredentialOutcome.COMPLETED_CHANGED
                            VaultRetirementOutcome.CANCELLED -> CredentialOutcome.CANCELLED
                            else -> CredentialOutcome.ABSENT
                        }
                        val mapped = mapRustRetirementOutcome(raw, targetCurrent = true)
                        if (mapped == RetirementOutcome.REMOVED) {
                            qrPresentation.revokeAll()
                            accountDisplayId = null
                        }
                        if (retirementOutcomeIsError(mapped)) {
                            result.error("vault_storage", "Wallet removal did not complete.", null)
                        } else {
                            result.success(mapOf("version" to 1, "id" to id, "status" to retirementOutcomeName(mapped)))
                        }
                    },
                    { failure ->
                        val code = (failure as? VaultFailure)?.code ?: VaultFailureCode.STORAGE
                        result.retirementLaunchFailure(id, code)
                    },
                ) }
            }
            "cancelVaultRetirement" -> {
                val id = VaultReviewScanRequest.parse(call.arguments)
                if (id == null) result.error("invalid_argument", "Invalid wallet removal cancellation.", null)
                else if (walletFlowId == id && walletFlowKind == 5 && walletFlow != null) walletFlow!!.close { cleanup ->
                    val mapped = mapRustRetirementOutcome(
                        if (cleanup.isSuccess) CredentialOutcome.CANCELLED else CredentialOutcome.CLEANUP_UNCERTAIN,
                        targetCurrent = true,
                    )
                    if (retirementOutcomeIsError(mapped))
                        result.error("vault_storage", "Wallet removal closure was not confirmed.", null)
                    else result.success(mapOf("version" to 1, "id" to id, "status" to retirementOutcomeName(mapped)))
                }
                else {
                    val mapped = mapRustRetirementOutcome(CredentialOutcome.ABSENT, targetCurrent = false)
                    result.success(mapOf("version" to 1, "id" to id, "status" to retirementOutcomeName(mapped)))
                }
            }
            "revealAccount", "revealReceiveAddress", "revealQuantumSafeAccount" -> {
                val id = AccountReveal.parse(call.arguments)
                if (id == null) result.error("invalid_argument", "Invalid account reveal.", null)
                else {
                    val intent = when (call.method) {
                        "revealAccount" -> ProtectedIntent.ACCOUNT_REVEAL
                        "revealReceiveAddress" -> ProtectedIntent.RECEIVE_ADDRESS_REVEAL
                        else -> ProtectedIntent.QUANTUM_ACCOUNT_REVEAL
                    }
                    revealAccount(id, intent, result) { onAuthorized, roundTripRaw, completion ->
                        when (call.method) {
                            "revealAccount" ->
                                activity.nativeVault.exportAccount(id, AndroidAccountExportKind.ACCOUNT, onAuthorized, roundTripRaw, completion)
                            "revealReceiveAddress" ->
                                activity.nativeVault.exportAccount(id, AndroidAccountExportKind.RECEIVE_ADDRESS, completion = completion)
                            // Same owner, id and concealment; a fresh protected read.
                            else -> activity.nativeVault.revealPqAccountQr(id, onAuthorized, completion)
                        }
                    }
                }
            }
            "cancelAccountReveal" -> {
                val id = AccountReveal.parse(call.arguments)
                if (id == null) result.error("invalid_argument", "Invalid account cancellation.", null)
                else if (accountDisplayId == id) {
                    closeAccountObservation()
                    qrPresentation.revoke(id)
                    accountDisplayId = null
                    finishScope(ScopeKind.ACCOUNT, id, true) {
                        appPrivacyCover.reconsiderSafety()
                        result.success(mapOf("version" to 1, "status" to "closed"))
                    }
                } else if (accountRevealId != id) result.success(mapOf("version" to 1, "status" to "absent"))
                else {
                    closeAccountObservation()
                    accountRevealId = null
                    activity.nativeVault.cancel { cleanup ->
                        finishScope(ScopeKind.ACCOUNT, id, cleanup.isSuccess) {
                            if (cleanup.isFailure) result.error("vault_storage", "Custody cleanup was not confirmed.", null)
                            else {
                                appPrivacyCover.reconsiderSafety()
                                result.success(mapOf("version" to 1, "status" to "closed"))
                            }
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
        if (admission == null || refusal != null && refusal != VaultFailureCode.BUSY) {
            completion(Result.failure(VaultFailure(refusal ?: VaultFailureCode.INACTIVE)))
            return
        }
        if (refusal != null || kind == 3 && retiredPasscodeChangeId == id || walletFlow != null) {
            completion(Result.failure(VaultFailure(refusal ?: VaultFailureCode.BUSY)))
            return
        }
        val engine = credentialFlutterEngine
        val scope = try { reserveScope(ScopeKind.WALLET, id) }
            catch (error: Exception) { completion(Result.failure(error)); return }
        fun finish(outcome: Result<Unit>) {
            if (walletFlowId == id) { walletFlow = null; walletFlowId = null; walletFlowKind = null }
            if (kind == 3) retiredPasscodeChangeId = id
            var finalOutcome = outcome
            val failureCode = (outcome.exceptionOrNull() as? VaultFailure)?.code
            if (failureCode == VaultFailureCode.CUSTODY_CORRUPT || failureCode == VaultFailureCode.CUSTODY_MISSING) {
                val invalidated = runCatching { activity.rustAdmission.transition { NativeBridge.viewingInvalidate() == 0 } }
                    .getOrDefault(false)
                if (!invalidated) {
                    scope.owner.block()
                    finalOutcome = Result.failure(VaultFailure(VaultFailureCode.STORAGE))
                }
            }
            finishScope(scope, verifiedCustodyCleanup(finalOutcome, activity.nativeVault.hasCleanupFault)) { completion(finalOutcome) }
        }
        lateinit var flow: NativeWalletAction
        val owner = try {
            admission.admitNative(
                { nativeScope === scope && scope.owner.isCurrent && !activity.isDestroyed && credentialFlutterEngine === engine },
                { if (walletFlowId == id) flow.close() })
        } catch (error: Exception) {
            finishScope(scope, true) { completion(Result.failure(error)) }
            return
        }
        scope.credential = owner
        flow = NativeWalletAction(activity, kind, owner) { finish(it) }
        walletFlow = flow; walletFlowId = id; walletFlowKind = kind
        scope.committed = true
        scope.relayedCleanup = true
        flow.present()
    }
    private fun revealAccount(
        id: String,
        intent: Int,
        result: MethodChannel.Result,
        export: (onAuthorized: () -> Unit, roundTripRaw: (ByteArray) -> ByteArray, (Result<ByteArray?>) -> Unit) -> Unit,
    ) {
        val admission = result as? CredentialOperationAdmission
        val engine = credentialFlutterEngine
        if (admission == null || engine == null) {
            result.error("vault_unavailable", null, null)
            return
        }
        closeAccountObservation()
        val revealWork = privateWorkEffects.begin(PrivateWorkCode.CREDENTIAL) {
            if (accountRevealId == id) accountObservation?.cancel(ProtectedReason.BACKGROUND)
        } ?: run { result.error("vault_busy", null, null); return }
        lateinit var scope: NativeScope
        val relay = NativeRevealRelay(
            id = id,
            ticket = revealWork.ticket,
            engine = engine,
            nowMs = android.os.SystemClock::elapsedRealtime,
            apply = { res -> activity.runOnUiThread { activity.lifecycleDriver.applyResult(res) } },
            current = {
                nativeScope === scope && scope.owner.isCurrent && scope.owner.privateWork?.live == true &&
                    accountDisplayId == id && !custodyFault
            },
        )
        // Register the Rust protected reveal BEFORE reserveScope acquires VAULT_FACT_ROOT.
        val begun = relay.begin(intent, activity.admissionFacts())
        if (!begun.acceptedFor(relay.ticket)) {
            relay.close()
            revealWork.end(begun.releaseConfirmed())
            result.error(androidVaultChannelCode(protectedFailureCode(begun.reply)), null, null)
            return
        }
        revealWork.protectedDeadline = relay::submittedDeadline
        relay.onFailure = { ticket, code -> activity.window.decorView.post { activity.nativeVault.protectedFailed(ticket, code) } }
        scope = try { reserveScope(ScopeKind.ACCOUNT, id, Admit.OWNED, existingWork = revealWork) }
            catch (error: Exception) {
                relay.close()
                revealWork.end(true)
                result.error("vault_${AndroidVaultStore.failureCode(error).name.lowercase(java.util.Locale.ROOT)}", "Account reveal is unavailable now.", null)
                return
            }
        scope.credential = try { admission.admitNative(
            { nativeScope === scope && scope.owner.isCurrent && credentialFlutterEngine === engine },
            {
                if (nativeScope === scope) {
                    closeAccountObservation()
                    accountRevealId = null
                    activity.nativeVault.cancel { cleanup ->
                        finishScope(scope, cleanup.isSuccess) {
                            result.error(if (cleanup.isSuccess) "vault_cancelled" else "vault_storage", null, null)
                        }
                    }
                }
            }, sharedWork = revealWork)
        } catch (failure: Exception) {
            relay.close()
            finishScope(scope, true) { result.error(androidVaultChannelCode((failure as? VaultFailure)?.code ?: VaultFailureCode.NATIVE), null, null) }
            return
        }
        accountObservation = relay
        scope.committed = true
        accountRevealId = id
        fun failed(code: VaultFailureCode) {
            if (runCatching { relay.renderFailed(code == VaultFailureCode.STORAGE) }.isFailure) scope.owner.block()
            if (accountObservation === relay) accountObservation = null
            relay.close()
            if (accountRevealId == id) accountRevealId = null
            finishScope(scope, code != VaultFailureCode.STORAGE && !activity.nativeVault.hasCleanupFault) {
                result.error(androidVaultChannelCode(code), "Account reveal did not complete.", null)
            }
        }
        val admitted = runCatching { activity.rustAdmission.transition {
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
        export(
            { if (intent != ProtectedIntent.RECEIVE_ADDRESS_REVEAL) relay.step(RevealStep.AUTHORIZED) },
            { raw ->
                if (intent == ProtectedIntent.ACCOUNT_REVEAL) {
                    relay.store(raw.copyOf())
                    relay.readRaw(engine)
                } else raw.copyOf()
            },
        ) { completion ->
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
                        val map = value as? Map<*, *> ?: throw VaultFailure(VaultFailureCode.NATIVE)
                        val bytes = map["display"] as? ByteArray ?: throw VaultFailure(VaultFailureCode.NATIVE)
                        if (intent == ProtectedIntent.ACCOUNT_REVEAL) relay.stageRendered(bytes.copyOf())
                        else relay.store(bytes.copyOf())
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
        val prepared = walletSettings.prepare(result, signingPolicy) {
            AndroidVaultBiometrics.configuredForSettings(activity, it)
        } ?: return
        val binding = prepared.binding
        val admission = result as? CredentialOperationAdmission
        if (admission == null) {
            binding.close()
            result.error("vault_unavailable", null, null)
            return
        }
        val scope = try { reserveScope(ScopeKind.WALLET, randomPrivateId()) }
        catch (_: Exception) {
            binding.close()
            result.error("vault_busy", "Biometric configuration is unavailable now.", null)
            return
        }
        val settingsEffects = AndroidSettingsEffects(activity, binding)
        val session = try { WalletPresentation.read().copySessionBytes() } catch (_: Exception) {
            settingsEffects.close()
            finishScope(scope, true) { result.error("vault_unavailable", null, null) }
            return
        }
        val operationKind = when {
            signingPolicy != null -> SettingsOperation.POLICY
            prepared.configured -> SettingsOperation.DISABLE
            else -> SettingsOperation.ENABLE
        }
        val target = signingPolicy?.wire?.toInt() ?: 0
        val op = try {
            admission.admitSlot<NativeSettingsOperation> { workEffects, effects, current, settled, reply ->
                NativeSettingsOperation(
                    workEffects = workEffects,
                    operationId = admission.operation,
                    initialReply = reply,
                    current = { current() && nativeScope === scope && scope.owner.isCurrent },
                    safe = { isForeground && screenIsInteractive() },
                    protect = { appPrivacyCover.reconsiderSafety() },
                    revoked = { _, _ -> },
                    cancelParent = {},
                    settled = {
                        settingsEffects.close()
                        settled(it)
                    },
                    effects = effects,
                    settingsEffects = settingsEffects,
                    onTerminal = { outcome ->
                        val verified = outcome != SettingsOutcome.CLEANUP_UNCERTAIN &&
                            outcome != SettingsOutcome.STORAGE && !activity.nativeVault.hasCleanupFault
                        finishScope(scope, verified) {
                            when (outcome) {
                                SettingsOutcome.COMPLETED ->
                                    result.success(mapOf("version" to 1, "status" to "configured"))
                                SettingsOutcome.CANCELLED, SettingsOutcome.ABSENT,
                                SettingsOutcome.STALE, SettingsOutcome.STALE_OPERATION ->
                                    result.success(mapOf("version" to 1, "status" to "cancelled"))
                                SettingsOutcome.BUSY ->
                                    result.error("vault_busy", "Biometric configuration is unavailable now.", null)
                                SettingsOutcome.INACTIVE ->
                                    result.error("vault_inactive", "Biometric configuration is unavailable now.", null)
                                SettingsOutcome.EXPIRED ->
                                    result.error("vault_expired", "Biometric configuration timed out.", null)
                                SettingsOutcome.UNAVAILABLE ->
                                    result.error("vault_unavailable", "Biometric configuration is unavailable now.", null)
                                SettingsOutcome.DENIED ->
                                    result.error("vault_denied", "Biometric configuration was denied.", null)
                                SettingsOutcome.INVALID_REQUEST ->
                                    result.error("invalid_argument", "Invalid biometric configuration.", null)
                                else ->
                                    result.error("vault_storage", "Biometric configuration cleanup was not confirmed.", null)
                            }
                        }
                    },
                )
            }
        } catch (failure: Exception) {
            session.fill(0)
            settingsEffects.close()
            finishScope(scope, true) {
                result.error(androidVaultChannelCode((failure as? VaultFailure)?.code ?: VaultFailureCode.NATIVE), null, null)
            }
            return
        }
        scope.committed = true
        op.start(operationKind, target, session)
    }
    fun writeSlotPresentation(
        name: String,
        avatar: Int,
        expectedSession: ByteArray,
        result: MethodChannel.Result,
        completed: (Throwable?) -> Unit,
    ) {
        val registry = credentialOperations
        if (registry == null) {
            expectedSession.fill(0)
            result.error("vault_unavailable", "Account name is unavailable now.", null)
            return
        }
        val scope = try { reserveScope(ScopeKind.WALLET, randomPrivateId()) }
        catch (_: Exception) {
            expectedSession.fill(0)
            result.error("vault_busy", "Account name is unavailable now.", null)
            return
        }
        val bytes = name.toByteArray(Charsets.UTF_8)
        val op = try {
            registry.admitSlot<NativePresentationWriteOperation> { workEffects, effects, _, settled ->
                lateinit var holder: NativePresentationWriteOperation
                holder = NativePresentationWriteOperation(
                    workEffects = workEffects,
                    effects = effects,
                    onTerminal = { outcome ->
                        settled(holder)
                        val verified = outcome != PresentationWriteOutcome.CLEANUP_UNCERTAIN &&
                            outcome != PresentationWriteOutcome.STORAGE && !activity.nativeVault.hasCleanupFault
                        finishScope(scope, verified) {
                            if (presentationWriteIsFailure(outcome)) {
                                completed(VaultFailure(when (outcome) {
                                    PresentationWriteOutcome.CANCELLED, PresentationWriteOutcome.ABSENT,
                                    PresentationWriteOutcome.STALE -> VaultFailureCode.CANCELLED
                                    PresentationWriteOutcome.BUSY -> VaultFailureCode.BUSY
                                    PresentationWriteOutcome.INACTIVE -> VaultFailureCode.INACTIVE
                                    PresentationWriteOutcome.EXPIRED -> VaultFailureCode.EXPIRED
                                    PresentationWriteOutcome.INVALID_REQUEST -> VaultFailureCode.INVALID_INPUT
                                    else -> VaultFailureCode.STORAGE
                                }))
                            } else {
                                // Both COMPLETED and CHANGED (11) are durable successes for the user.
                                completed(null)
                            }
                        }
                    },
                )
                holder
            }
        } catch (failure: Exception) {
            bytes.fill(0)
            expectedSession.fill(0)
            finishScope(scope, true) {
                completed(failure)
            }
            return
        }
        scope.committed = true
        op.start(expectedSession, bytes, avatar)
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
                    appPrivacyCover.observeInventory(if (inventory.state == VaultInventoryState.EMPTY)
                        PrivacyInventory.EMPTY else PrivacyInventory.UNAVAILABLE)
                    result.success(VaultInspectContract.observed(inventory))
                    return@runOnUiThread
                }
                val nativeEntry = checkNotNull(readiness)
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
            val locked = try {
                WalletNative.lockUntilSettled()
                Result.success(Unit)
            } catch (_: Exception) { Result.failure(VaultFailure(VaultFailureCode.STORAGE)) }
            activity.runOnUiThread {
                if (inspectionInterrupted(requestEpoch, result)) return@runOnUiThread
                if (locked.isFailure) result.error("vault_storage", "Vault inspection did not complete.", null)
                else completion()
            }
        }
    }
    /** Relays Rust's refusal. Only a replaced request or storage ticket is native's own interruption. */
    private fun inspectionInterrupted(requestEpoch: Long, result: MethodChannel.Result,
        unlock: NativeCredentialOperation? = null, current: () -> Boolean = { true }): Boolean {
        val refusal = (if (unlock == null) activity.admissionRefusal(Admit.READ)
            else activity.unlockInspectionRefusal(unlock))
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
                val unlock = (result as? CredentialOperationAdmission)?.nativeOwner
                if (unlock == null) result.error("vault_inactive", "Vault inspection was interrupted.", null)
                else inspectAfterUnlock(requestEpoch, result, unlock, activity.sessionSelection.state())
            }
        }
    }

    private fun inspectAfterUnlock(
        requestEpoch: Long,
        result: MethodChannel.Result,
        unlock: NativeCredentialOperation,
        selection: SessionTransitionResult,
    ) {
        val resume = unlock.unlockResume
        val ticket = activity.rustAdmission.ticket()
        val storageTicket = AndroidVaultStorageGate.process.observationTicket()
        probeExecutor.execute {
            val inventory = activity.inspectNativeInventory()
            val entry = if (inventory.state == VaultInventoryState.LOCKED) inspectVaultNativeEntry().first else null
            activity.runOnUiThread {
                unlock.finishUnlockInspection { active ->
                    if (!active || requestEpoch != vaultInspectEpoch) {
                        result.success(VaultInspectContract.cancelled())
                        return@finishUnlockInspection
                    }
                    if (inspectionInterrupted(requestEpoch, result, unlock)) return@finishUnlockInspection
                    val current = activity.sessionSelection.state()
                    val validRead = activity.rustAdmission.isCurrent(ticket) && storageTicket != null &&
                        AndroidVaultStorageGate.process.isObservationCurrent(storageTicket)
                    when {
                        selection.status != 0 || current.status != 0 || current.faulted ->
                            result.error("vault_storage", "Vault inspection did not complete.", null)
                        current.walletEpoch != selection.walletEpoch || current.generation != selection.generation ||
                            current.revision != selection.revision ->
                            result.success(VaultInspectContract.cancelled())
                        // Returning to the foreground may invalidate both observation tickets.
                        // Only a new resume can trigger another read of this same unlocked session.
                        !validRead && unlock.unlockResume != resume ->
                            inspectAfterUnlock(requestEpoch, result, unlock, selection)
                        !validRead -> result.success(VaultInspectContract.cancelled())
                        entry != VaultInspectContract.NativeEntry.OPENED ->
                            result.error("vault_unavailable", "Vault inspection did not complete.", null)
                        else -> {
                            appPrivacyCover.observeInventory(PrivacyInventory.OCCUPIED)
                            result.success(VaultInspectContract.opened(inventory))
                        }
                    }
                }
            }
        }
    }
}
