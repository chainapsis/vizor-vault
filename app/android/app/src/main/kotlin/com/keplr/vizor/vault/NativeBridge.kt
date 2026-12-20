package com.keplr.vizor.vault

import java.nio.ByteBuffer

internal object NativeBridge {
    init {
        System.loadLibrary("vault_mobile")
    }

    external fun call(payload: ByteArray): ByteArray
    // Native-only PIN/root custody; never forwarded through MethodChannel.
    external fun walletCall(command: Int, input: ByteBuffer, length: Int): ByteArray?
    external fun credentialToken(ticket: Long): ByteArray?
    external fun credentialBegin(ticket: Long, kind: Int, purpose: Int, parent: Long, method: Int,
        intent: ByteArray, session: ByteArray, nowMs: Long, facts: Int, expectedSigningPolicy: Int,
        clock: ByteArray): ByteArray?
    external fun credentialSubmit(ticket: Long, token: ByteArray, nowMs: Long): ByteArray?
    external fun credentialProbe(ticket: Long, credential: ByteBuffer, credentialLength: Int,
        candidate: ByteBuffer, candidateLength: Int, nowMs: Long): ByteArray?
    external fun credentialWork(ticket: Long): ByteArray?
    external fun credentialWorkDone(ticket: Long, work: Int, status: Int, revision: Int,
        bytes: ByteArray, nowMs: Long): ByteArray?
    external fun credentialPromptDone(ticket: Long, reason: Int, nowMs: Long): ByteArray?
    external fun credentialBiometricDone(ticket: Long, revision: Int, outcome: Int,
        nowMs: Long): ByteArray?
    external fun credentialStep(ticket: Long, nowMs: Long): ByteArray?
    external fun credentialAckAction(ticket: Long, revision: Int, nowMs: Long): ByteArray?
    external fun credentialCancel(ticket: Long, reason: Int, nowMs: Long): ByteArray?
    external fun credentialTakeGrant(ticket: Long, nowMs: Long): ByteArray?
    external fun credentialSnapshot(ticket: Long): ByteArray?
    external fun credentialPrompt(ticket: Long): ByteArray?
    external fun settingsToken(ticket: Long): ByteArray?
    external fun settingsBegin(ticket: Long, operation: Int, target: Int, session: ByteArray,
        nowMs: Long, facts: Int, clock: ByteArray): ByteArray?
    external fun settingsSubmit(ticket: Long, token: ByteArray, nowMs: Long): ByteArray?
    external fun settingsProbe(ticket: Long, credential: ByteBuffer, credentialLength: Int,
        nowMs: Long): ByteArray?
    external fun settingsWork(ticket: Long): ByteArray?
    external fun settingsWorkDone(ticket: Long, work: Int, status: Int, revision: Int,
        bytes: ByteArray, nowMs: Long): ByteArray?
    external fun settingsBiometricDone(ticket: Long, revision: Int, outcome: Int,
        nowMs: Long): ByteArray?
    external fun settingsStep(ticket: Long, nowMs: Long): ByteArray?
    external fun settingsCancel(ticket: Long, reason: Int, nowMs: Long): ByteArray?
    external fun settingsAckAction(ticket: Long, revision: Int, nowMs: Long): ByteArray?
    external fun settingsSnapshot(ticket: Long): ByteArray?
    external fun settingsPrompt(ticket: Long): ByteArray?
    external fun presentationWriteBegin(ticket: Long, session: ByteArray, name: ByteArray,
        avatar: Int, nowMs: Long, facts: Int, clock: ByteArray): ByteArray?
    external fun presentationWriteSnapshot(ticket: Long): ByteArray?
    external fun presentationWriteWork(ticket: Long): ByteArray?
    external fun presentationWriteWorkDone(ticket: Long, work: Int, status: Int, revision: Int,
        bytes: ByteArray, nowMs: Long): ByteArray?
    external fun presentationWriteStep(ticket: Long, nowMs: Long): ByteArray?
    external fun presentationWriteCancel(ticket: Long, reason: Int, nowMs: Long): ByteArray?
    external fun presentationWriteAckAction(ticket: Long, revision: Int, nowMs: Long): ByteArray?
    external fun appearanceBegin(nowMs: Long): ByteArray?
    external fun appearanceFinish(ticket: Long, workStatus: Int, theme: Int, nowMs: Long): ByteArray?
    external fun retirementResult(outcome: Int, targetCurrent: Int): ByteArray?
    external fun urMessageType(fragment: ByteArray): Int
    external fun signerNetwork(): Int
    external fun supportedNetworkUpgradeName(): String
    external fun storageInstall(area: Int, path: ByteArray): Int
    external fun policySettingLogged(setting: Int, op: Int, value: Int, facts: Int, localDay: Int): ByteArray?
    external fun securityEvent(event: Int, facts: Int, arg: Long, localDay: Int): ByteArray?
    external fun securitySignal(source: Int, session: ByteArray, localDay: Int, facts: Int): ByteArray?
    external fun securityLogFlush(): Int
    external fun securityLogRead(session: ByteArray, localDay: Int, facts: Int): ByteArray?
    external fun lifecycleEvent(event: Int, nowMs: Long, facts: Int, arg: Long): ByteArray?
    external fun setupSnapshot(ticket: Long): ByteArray?
    external fun setupBegin(ticket: Long, mode: Int, nowMs: Long, facts: Int): ByteArray?
    external fun setupAction(ticket: Long, action: Int, revision: Int, value: Long, nowMs: Long, facts: Int): ByteArray?
    external fun setupAck(ticket: Long, revision: Int): ByteArray?
    external fun setupEffectsDone(ticket: Long, facts: Int, nowMs: Long): ByteArray?
    external fun setupToken(ticket: Long): ByteArray?
    external fun setupSubmit(ticket: Long, token: ByteArray, indices: ByteBuffer, indicesLength: Int, nowMs: Long): ByteArray?
    external fun setupSave(ticket: Long, revision: Int, work: Int, root: ByteArray, os: ByteArray): ByteArray?
    external fun setupWork(ticket: Long): ByteArray?
    external fun setupWorkDone(ticket: Long, work: Int, status: Int, revision: Int, bytes: ByteArray, nowMs: Long): ByteArray?
    external fun setupErased(ticket: Long, revision: Int, cause: Int, clean: Int, nowMs: Long): ByteArray?
    external fun extraWordSnapshot(ticket: Long): ByteArray?
    external fun extraWordBegin(ticket: Long, nowMs: Long, facts: Int): ByteArray?
    external fun extraWordToken(ticket: Long): ByteArray?
    external fun extraWordSubmit(ticket: Long, token: ByteArray, first: ByteBuffer, firstLength: Int, confirmation: ByteBuffer, confirmationLength: Int, nowMs: Long, facts: Int): ByteArray?
    external fun extraWordSelectedPayload(ticket: Long, root: ByteArray): ByteArray?
    external fun extraWordPrepare(ticket: Long, revision: Int, payload: ByteBuffer, payloadLength: Int, nowMs: Long): ByteArray?
    external fun extraWordCommit(ticket: Long, revision: Int, nowMs: Long): ByteArray?
    external fun extraWordFail(ticket: Long, revision: Int, outcome: Int, nowMs: Long): ByteArray?
    external fun extraWordCancel(ticket: Long, nowMs: Long): ByteArray?
    external fun extraWordClose(ticket: Long, nowMs: Long): ByteArray?
    external fun extraWordAck(ticket: Long, revision: Int, nowMs: Long): ByteArray?
    external fun extraWordEffectsDone(ticket: Long, revision: Int, facts: Int, nowMs: Long): ByteArray?
    external fun additionSnapshot(ticket: Long): ByteArray?
    external fun additionBegin(ticket: Long, painted: Int, nowMs: Long, facts: Int): ByteArray?
    external fun additionStep(ticket: Long, revision: Int, nowMs: Long): ByteArray?
    external fun additionCancel(ticket: Long, nowMs: Long): ByteArray?
    external fun additionAck(ticket: Long, revision: Int, nowMs: Long): ByteArray?
    external fun additionEffectsDone(ticket: Long, revision: Int, facts: Int, nowMs: Long): ByteArray?
    external fun cameraReserve(ticket: Long, viewId: Long, nowMs: Long, facts: Int): ByteArray?
    external fun cameraSnapshot(camera: Long): ByteArray?
    external fun cameraFrame(camera: Long, consumerEpoch: Long, bytes: ByteArray): ByteArray?
    external fun cameraFrameDelivered(camera: Long, claim: Long, delivered: Int): Int
    external fun sessionTransition(event: Int, ticket: Long): ByteArray?
    external fun sessionSnapshot(nativeFault: Int): ByteArray?
    external fun walletContextCheck(stage: Int, input: ByteBuffer, length: Int): ByteArray?
    external fun privacyTransition(event: Int, owner: Long, facts: Int,
        cover: Long, selection: Long, state: Int): ByteArray?
    external fun networkState(): ByteArray
    external fun networkWalletRemoved(): Int
    external fun networkBindCurrent(generation: ByteArray): Int
    external fun networkSwitchBegin(target: Int, generation: ByteArray, authorization: ByteArray): ByteArray
    external fun networkAuthorizationBegin(generation: ByteArray): ByteArray
    external fun networkSwitchPrepare(token: ByteArray, authenticated: ByteArray): Int
    external fun networkSwitchCommit(token: ByteArray): Int
    external fun networkSwitchCancel(token: ByteArray): Int

    // Rust-owned protected slot, network switch, and reveal coordinators.
    external fun protectedBegin(ticket: Long, intent: Int, nowMs: Long, facts: Int): ByteArray?
    external fun protectedSnapshot(ticket: Long): ByteArray?
    external fun protectedBeginWork(ticket: Long, commitSent: Int, nowMs: Long): ByteArray?
    external fun protectedWorkDone(ticket: Long, result: Int, nowMs: Long): ByteArray?
    external fun protectedCancel(ticket: Long, reason: Int, nowMs: Long): ByteArray?
    external fun protectedAck(ticket: Long, revision: Int, nowMs: Long): ByteArray?
    external fun protectedIsSlotFree(): Int
    external fun protectedSwitchBegin(ticket: Long, target: Int, nowMs: Long, facts: Int): ByteArray?
    external fun protectedSwitchSnapshot(ticket: Long): ByteArray?
    external fun protectedSwitchStep(ticket: Long, step: Int, status: Int, nowMs: Long): ByteArray?
    external fun protectedSwitchCancel(ticket: Long, reason: Int, nowMs: Long): ByteArray?
    external fun protectedSwitchAck(ticket: Long, revision: Int, nowMs: Long): ByteArray?
    external fun protectedRevealBegin(ticket: Long, intent: Int, nowMs: Long, facts: Int): ByteArray?
    external fun protectedRevealSnapshot(ticket: Long): ByteArray?
    external fun protectedRevealStep(ticket: Long, step: Int, nowMs: Long): ByteArray?
    external fun protectedRevealStore(ticket: Long, bytes: ByteArray, nowMs: Long): ByteArray?
    external fun protectedRevealRead(ticket: Long, nowMs: Long): ByteArray?
    external fun protectedRevealCancel(ticket: Long, reason: Int, nowMs: Long): ByteArray?
    external fun protectedRevealAck(ticket: Long, revision: Int, nowMs: Long): ByteArray?
    // Post-grant bounded authorized read (kinds 4..=7, including phrase borrow seam).
    external fun credentialAuthorizedRead(ticket: Long, root: ByteArray, intent: ByteArray, nowMs: Long): ByteArray?

    fun signerNetworkName(): String = when (signerNetwork()) {
        1 -> "mainnet"
        2 -> "testnet"
        else -> throw VaultFailure(VaultFailureCode.NATIVE)
    }

    // Closed signing-round custody. All capabilities remain in Kotlin/native
    // memory and must never be serialized over a Flutter channel.
    external fun unifiedScanAdoptAddress(ticket: Long): Int
    external fun unifiedScanAdoptRound(ticket: Long): ByteArray?
    external fun flowState(ticket: Long): Int
    external fun flowProgress(ticket: Long): Long
    external fun flowConsume(ticket: Long, revision: Int): Int
    external fun unifiedReport(ticket: Long, report: Int, value: Int, extra: Int): ByteArray?
    external fun flowCodeNamed(name: String): Int
    external fun flowSelectedRead(ticket: Long, id: String, handle: String): String?
    /** JNI result flags carry LIFECYCLE_FLAG_SELECTED_MAILBOX only for scanProgress/
     *  scanReady while this exact selected request mailbox is live and not retired;
     *  error, revoked, cleanupDelayed and ignored events leave it clear. */
    external fun flowSelectedEvent(ticket: Long, event: ByteArray, handle: String, progress: Long): ByteArray?
    external fun flowNotice(ticket: Long): String?
    external fun roundScanBegin(): ByteArray
    external fun roundScanFrame(scan: ByteArray, fragment: ByteArray): ByteArray
    external fun vaultRoundReview(review: ByteArray): ByteArray
    external fun roundPrepareHidden(hidden: ByteArray): ByteArray?
    external fun roundPreparedReview(candidate: ByteArray): ByteArray?
    external fun roundCommitPrepared(candidate: ByteArray, observedBinding: ByteArray): ByteArray?
    external fun roundApproveObserved(review: ByteArray, observedBinding: ByteArray, nowMs: Long): ByteArray
    external fun vaultRoundFinish(lease: ByteArray, authenticated: ByteBuffer, nowMs: Long): ByteArray
    external fun roundRedisplay(display: ByteArray, acknowledgement: ByteArray, nowMs: Long): ByteArray
    external fun roundResponseFrame(display: ByteArray, acknowledgement: ByteArray, index: Int): ByteArray
    external fun roundPhase(): Int
    external fun vaultDictionary(): ByteArray
    external fun vaultCreate(): ByteArray
    external fun vaultRestore(words: ByteArray): ByteArray
    external fun vaultCompleteRestore(token: ByteArray): ByteArray
    external fun vaultWords(token: ByteArray): ByteArray
    external fun vaultQuizBegin(token: ByteArray): ByteArray
    external fun vaultQuizChoose(token: ByteArray, generation: Long, option: Int): ByteArray
    external fun vaultQuizResume(token: ByteArray, generation: Long): ByteArray
    external fun vaultQuizReturn(token: ByteArray): Int
    external fun vaultCompleteCreation(token: ByteArray): ByteArray
    external fun vaultAbort(token: ByteArray): Int
    external fun vaultExportBegin(kind: Int, intent: ByteArray): ByteArray
    external fun vaultExportFinish(token: ByteArray): ByteArray
    external fun vaultExportCancel(token: ByteArray): Int
    external fun vaultRenderAccount(account: ByteArray): ByteArray
    external fun beginPhraseReveal(): ByteArray
    // Fixed status + 48 secret bytes, native-only; the caller must clear it.
    external fun revealVaultPhrase(handle: ByteArray, authenticated: ByteArray): ByteArray
    external fun flowFragment(ticket: Long, fragment: ByteArray): ByteArray?
    external fun flowSnapshot(ticket: Long): Long
    external fun permissionSnapshot(ticket: Long): ByteArray?
    external fun classifyAddressCandidate(address: ByteArray): ByteArray
    external fun addressVerify(ticket: Long): ByteArray?
    external fun cancelNativeHandle(handle: ByteArray): Int
    // Process registry of private work and its sticky cleanup-fault latch.
    external fun workBegin(kind: Int): Long
    external fun workPhase(ticket: Long, phase: Int): Int
    external fun workRetirement(ticket: Long): Int
    external fun workEnd(ticket: Long): Int
    external fun workFault(kind: Int): Int
    external fun workFaults(): Int
    external fun activityFlags(): Int
    external fun admission(purpose: Int, facts: Int): Int
    external fun workRetained(ticket: Long, facts: Int): Int
    external fun qrDisplay(facts: Int): Int
    external fun vaultValidate(authenticated: ByteArray): Int
    // 0 selected network, 1 invalid, 11 another network.
    external fun vaultNetworkStatus(authenticated: ByteArray): Int
    // Status, then the display of the account QR with Quantum-Safe keys. The
    // protected record of a fresh purpose-6 read stays in this direct buffer.
    external fun vaultPqAccountQr(authenticated: ByteBuffer): ByteArray
    external fun viewingInstallBegin(): ByteArray
    external fun vaultViewingInstallPrepare(token: ByteArray, authenticated: ByteBuffer): Int
    external fun viewingInstallCommit(token: ByteArray): Int
    external fun viewingInstallCancel(token: ByteArray): Int
    external fun viewingInvalidate(): Int
    external fun viewingStatus(): Int
    external fun passphraseBegin(): ByteArray
    external fun passphraseSubmit(
        token: ByteArray,
        first: ByteBuffer,
        firstLength: Int,
        confirmation: ByteBuffer,
        confirmationLength: Int,
    ): Int
    external fun passphrasePrepare(token: ByteArray, protectedRecord: ByteBuffer): Int
    external fun passphraseCommit(token: ByteArray): Int
    external fun passphraseCancel(token: ByteArray): Int
    external fun passphraseStatus(): ByteArray

    fun resetOwner(): Boolean {
        val packet = call("{\"op\":\"reset\"}".encodeToByteArray())
        try { return packet.size <= 128 && org.json.JSONObject(packet.toString(Charsets.UTF_8)).optBoolean("ok", false) }
        finally { packet.fill(0) }
    }
}
