package com.keplr.vizor.vault

import android.Manifest
import android.content.pm.PackageManager
import android.view.ViewGroup
import androidx.core.content.ContextCompat
import com.keplr.vizor.vault.MainActivity.NativeScope
import com.keplr.vizor.vault.MainActivity.ScopeKind
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

/** Routes address, signing and unified scans through the same capture and closure barriers. */
internal class AndroidScanSession(private val activity: MainActivity, private val host: Host) {
    // Read live Activity state even when a callback runs after a lifecycle transition.
    interface Host {
        val nativeScope: NativeScope?
        val isForeground: Boolean
        val custodyBusy: Boolean
        val custodyFault: Boolean
        val custodyUnavailable: Boolean
        val accountChannel: MethodChannel?
        val accountHandler: android.os.Handler
        val requestKeepAwake: AndroidRequestKeepAwakeController
        val qrPresentation: QrPresentationController
        val appPrivacyCover: AppPrivacyCover
        val cameraPermission: AndroidCameraPermissionGate
        fun screenIsInteractive(): Boolean
        fun reserveScope(kind: ScopeKind, id: String): NativeScope
        fun finishScope(scope: NativeScope, verified: Boolean, delivery: () -> Unit = {}): Unit
        fun finishScope(kind: ScopeKind, id: String, verified: Boolean, delivery: () -> Unit): Unit
    }

    @Volatile var currentCapture: ScanCaptureRecord? = null
        private set
    private var addressPrivacyId: String? = null
    private var unifiedPrivacyId: String? = null
    val addressPrivacyPending get() = addressPrivacyId != null
    val unifiedPrivacyPending get() = unifiedPrivacyId != null
    var sharedDisplayId: String? = null
        private set

    fun createAddressScans() = AndroidVaultAddressScan(
        activity.nativeVault, SystemVaultScheduler(), { host.isForeground }, { activity.cameraAdmissions.hasOwner },
        { activity.rustAdmission.transition { NativeBridge.beginAddressScan() } },
        { address -> NativeBridge.classifyAddressCandidate(address) },
        { handle -> activity.rustAdmission.transition { activity.cameraAdmissions.beginScan(handle, CameraPurpose.RECEIVE_ADDRESS) } },
        { handle -> activity.rustAdmission.transition { activity.cameraAdmissions.clearHandle(handle)?.invoke() } },
        { handle -> activity.rustAdmission.transition { NativeBridge.cancelNativeHandle(handle) } },
        { id, userCancelled -> addressPrivacyId = id; revokeScan("addressScan", id, userCancelled) },
        { coverReviewDisplay() },
        { NativeBridge.signerNetwork() }, RustPrivateWork(RustPrivateWork.ADDRESS_SCAN),
        { id -> checkNotNull(host.nativeScope?.takeIf { it.kind == ScopeKind.ADDRESS && it.id == id }?.owner?.privateWork) },
    )

    fun createSharedSpends() = AndroidSharedSpendCoordinator(
        SystemVaultScheduler(), activity.nativeVault, { host.isForeground },
        { handle -> activity.rustAdmission.transition { activity.cameraAdmissions.beginScan(handle, CameraPurpose.SHARED_SPEND) } },
        { handle -> activity.rustAdmission.transition { activity.cameraAdmissions.clearHandle(handle)?.invoke() } },
        { value -> deliverSharedSpendEvent(value) },
        beginKeepAwake = host.requestKeepAwake::begin,
        endKeepAwake = { host.requestKeepAwake.end(it) },
        approvalPresentationClear = activity.frozenPreview::absent,
        native = activity.signingRoundNative(),
    )

    fun createUnifiedScans() = AndroidUnifiedScanCoordinator(
        SystemVaultScheduler(),
        object : UnifiedScanNative {
            override fun begin() = activity.rustAdmission.transition { NativeBridge.unifiedScanBegin() }
            override fun messageType(fragment: ByteArray) = NativeBridge.urMessageType(fragment)
            override fun classifyAddress(address: ByteArray) = activity.rustAdmission.transition { NativeBridge.classifyAddressCandidate(address) }
            override fun selectedNetwork() = activity.rustAdmission.transition { NativeBridge.signerNetwork() }
            override fun adoptAddress(neutral: ByteArray, address: ByteArray) = activity.rustAdmission.transition { NativeBridge.unifiedScanAdoptAddress(neutral, address) }
            override fun adoptRound(neutral: ByteArray, fragment: ByteArray) = activity.rustAdmission.transition { NativeBridge.unifiedScanAdoptRound(neutral, fragment) }
            override fun cancel(neutral: ByteArray) = activity.rustAdmission.transition { NativeBridge.cancelNativeHandle(neutral) }
        },
        object : UnifiedScanTarget {
            override fun round(id: String, round: UnifiedRoundAdoption, capture: ScanCaptureRecord,
                activate: Boolean): Result<Map<String, Any?>> = activity.rustAdmission.transition {
                activity.sharedSpends.adoptUnifiedRound(id, round, capture, activate).map { adopted ->
                    mapOf("version" to 1, "id" to id, "handle" to adopted.handle, "phase" to "scanning",
                        "replacementCandidate" to false, "signingRound" to true)
                }
            }
            override fun address(id: String, lease: NativeLease, address: ByteArray,
                stop: UnifiedStoppedTransfer, network: Int): Result<Map<String, Any?>> = activity.rustAdmission.transition {
                val parentWork = host.nativeScope?.takeIf { it.id == id }?.owner?.privateWork
                    ?: throw VaultFailure(VaultFailureCode.STORAGE)
                activity.addressScans.adoptCandidate(id, lease, address, stop, network, parentWork).map { adopted ->
                    mapOf("version" to 1, "id" to id, "handle" to adopted.handle)
                }
            }
            override fun current(id: String, selection: String, handle: String) = when (selection) {
                "request" -> activity.sharedSpends.ownsUnifiedRound(id, handle)
                "address" -> activity.addressScans.owns(id, handle)
                else -> false
            }
            override fun cameraStopped(id: String, handle: String) = activity.rustAdmission.transition {
                activity.sharedSpends.ownsUnifiedRound(id, handle) && activity.sharedSpends.cameraStopped(handle)
            }
            override fun cancel(id: String, selection: String, handle: String?, userCancelled: Boolean, completion: (Result<Unit>) -> Unit) {
                // Address adoption can already have started retirement; its
                // exact alias must still join the outstanding native cleanup.
                val owned = handle != null && when (selection) {
                    "address" -> activity.addressScans.ownsHandle(handle)
                    else -> current(id, selection, handle)
                }
                if (!owned) { completion(Result.success(Unit)); return }
                if (selection == "request") {
                    activity.sharedSpends.terminateRound(id) { completion(it.map { Unit }) }
                } else activity.addressScans.cancelAndDrain(id, userCancelled, completion)
            }
            override fun hidden(id: String, selection: String, completion: (Result<Unit>) -> Unit) {
                if (selection == "request") completion(Result.success(Unit))
                else activity.addressScans.acknowledgeHidden(id) {
                    if (it.isSuccess) clearScanPrivacy(ScopeKind.ADDRESS, id)
                    completion(it.map { Unit })
                }
            }
        },
        { host.isForeground },
        { handle -> activity.rustAdmission.transition { activity.cameraAdmissions.beginScan(handle, CameraPurpose.UNIFIED) } },
        { handle, completion -> activity.cameraAdmissions.stopUnified(handle) { stopped -> activity.rustAdmission.transition { completion(stopped) } } },
        { receipt -> activity.rustAdmission.transition { activity.cameraAdmissions.retireUnifiedStop(receipt) } },
        { id, selection -> activity.rustAdmission.transition {
            val scope = host.nativeScope?.takeIf { it.id == id && it.kind == ScopeKind.UNIFIED && it.owner.isCurrent }
                ?: throw VaultFailure(VaultFailureCode.STORAGE)
            scope.kind = if (selection == "request") ScopeKind.SHARED_SPEND else ScopeKind.ADDRESS
        } },
        { value -> host.accountChannel?.invokeMethod("unifiedScanEvent", value) },
        { id, userCancelled -> unifiedPrivacyId = id; revokeScan("unifiedScan", id, userCancelled) },
        { coverReviewDisplay() },
        { id, verified ->
            host.nativeScope?.takeIf { it.id == id }?.let { scope -> host.finishScope(scope, verified) { clearUnifiedPrivacy(id) } }
        },
        beginKeepAwake = host.requestKeepAwake::begin,
        endKeepAwake = { host.requestKeepAwake.end(it) },
        captureForSource = { id, handle, generation -> currentCapture?.takeIf {
            it.source.id == id && it.source.handle == handle && it.source.generation == generation
        } },
        installConsumer = { record, binding ->
            currentCapture === record && activity.cameraAdmissions.transferConsumer(record.source.admission, binding.handle) != null &&
                record.rebindSelectedConsumer(binding)
        },
        releaseCapture = ::releaseCaptureSlot,
    )

    fun createFrozenPreview() = AndroidFrozenPreviewHandoff(
        SystemVaultScheduler(),
        { activity.findViewById<ViewGroup>(android.R.id.content) },
        { id -> host.nativeScope?.takeIf { it.id == id && it.owner.isCurrent && host.isForeground }?.owner },
        { host.appPrivacyCover.held },
        { id, _ ->
            if (activity.unifiedScans.owns(id)) activity.unifiedScans.presentationFailure(id)
            else host.nativeScope?.takeIf { it.id == id }?.let { scope ->
                if (scope.kind == ScopeKind.SHARED_SPEND) {
                    activity.sharedSpends.terminateRound(id) { }
                    deliverSharedSpendEvent(sharedSpendError(id, "unavailable"))
                } else if (scope.kind == ScopeKind.ADDRESS) activity.addressScans.interrupt()
            }
        },
    )

    private fun deliverSharedSpendEvent(value: Map<String, Any?>) = activity.runOnUiThread {
        if (value["kind"] == "selectedScanStateChanged") {
            host.accountChannel?.invokeMethod("selectedScanStateChanged", value.filterKeys { it != "kind" })
            return@runOnUiThread
        }

        val phase = value["phase"] as? String
        val id = value["id"] as? String
        if (id != null && activity.unifiedScans.passiveSelection(id)) return@runOnUiThread
        if (phase in setOf("revoked", "error") && id != null) {
            if (host.nativeScope?.let { it.kind == ScopeKind.SHARED_SPEND && it.id == id } != true) {
                host.accountChannel?.invokeMethod("sharedSpendEvent", value)
                return@runOnUiThread
            }
            sharedDisplayId?.let(host.qrPresentation::revoke)
            sharedDisplayId = null
            if (activity.sharedSpends.hasOwner) host.accountChannel?.invokeMethod("sharedSpendEvent", value)
            else host.finishScope(ScopeKind.SHARED_SPEND, id, !activity.sharedSpends.hasCleanupFault) {
                host.accountChannel?.invokeMethod("sharedSpendEvent", value)
            }
        } else host.accountChannel?.invokeMethod("sharedSpendEvent", value)
    }

    private fun sharedSpendError(id: String, code: String) = mapOf(
        "version" to 1, "kind" to "sharedSpend", "id" to id,
        "phase" to "error", "result" to mapOf("code" to code),
    )
    private fun sharedSpendError(id: String, failure: VaultFailure) = mapOf(
        "version" to 1, "kind" to "sharedSpend", "id" to id,
        "phase" to "error", "result" to failure.signingErrorResult(),
    )

    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        if (handleScanPresentationCall(call, result)) return true
        if (activity.frozenPreview.hasOwner && call.method == "finishSharedSpend") {
            result.error("vault_busy", "Finish the current step first.", null)
            return true
        }
        if (handleUnifiedCall(call, result)) return true
        if (handleRoundCall(call, result)) return true
        if (handleAddressCloseCall(call, result)) return true
        when (call.method) {
            "startVaultAddressScan" -> {
                val id = VaultReviewScanRequest.parse(call.arguments)
                when {
                    id == null -> result.error("invalid_argument", "Invalid address scan.", null)
                    !host.isForeground -> result.error("vault_inactive", "Address scan is unavailable now.", null)
                    host.custodyFault -> result.error("vault_storage", "Custody cleanup was not confirmed.", null)
                    host.custodyBusy || activity.cameraAdmissions.hasOwner -> result.error("vault_busy", "Address scan is unavailable now.", null)
                    ContextCompat.checkSelfPermission(activity, Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED ->
                        result.error("vault_camera_permission", "Camera permission is required.", null)
                    else -> startAddressScan(id, result)
                }
            }
            "verifyVaultAddress" -> {
                val id = VaultReviewScanRequest.parse(call.arguments)
                if (id == null) result.error("invalid_argument", "Invalid address verification.", null)
                else if (activity.unifiedScans.passiveSelection(id)) result.error("vault_busy", "Finish opening this address check first.", null)
                else if (!retireDirectCapture(id)) result.error("vault_storage", "Camera closure was not confirmed.", null)
                else activity.addressScans.verify(id) { completion -> completion.fold(
                    { verification -> result.success(mapOf("version" to 2, "id" to id, "verification" to verification)) },
                    { failure -> result.error("vault_${((failure as? VaultFailure)?.code ?: VaultFailureCode.NATIVE).name.lowercase(java.util.Locale.ROOT)}", "Address verification did not complete.", null) },
                ) }
            }
            "sharedSpendResponseFrame" -> {
                val source = call.arguments as? Map<*, *>
                val id = source?.takeIf { it.keys == setOf("version", "id", "displayId", "index") }
                    ?.let { VaultReviewScanRequest.parse(mapOf("version" to it["version"], "id" to it["id"])) }
                val displayId = source?.get("displayId") as? String
                val index = source?.get("index") as? Int
                if (id != null && displayId != null && index != null && CameraFramePolicy.isValidHandle(displayId) &&
                    activity.sharedSpends.ownsRound(id)) {
                    val scope = host.nativeScope?.takeIf {
                        it.kind == ScopeKind.SHARED_SPEND && it.id == id && it.owner.isCurrent
                    }
                    if (scope == null) {
                        result.error("vault_cancelled", "The response owner is unavailable.", null)
                        return true
                    }
                    val use = try { scope.owner.acquireUse() } catch (_: Exception) {
                        result.error("vault_cancelled", "The response owner is unavailable.", null)
                        return true
                    }
                    activity.sharedSpends.roundResponseFrame(id, displayId, index, use, {
                        host.nativeScope === scope && scope.kind == ScopeKind.SHARED_SPEND &&
                            scope.id == id && scope.owner.isCurrent
                    }) { reply -> deliverRoundResponseFrame(id, displayId, reply, result) }
                    return true
                }
                result.error("invalid_argument", "Invalid response frame.", null)
            }
            else -> return false
        }
        return true
    }

    fun startAddressScan(id: String, result: MethodChannel.Result) {
        val scope = try { host.reserveScope(ScopeKind.ADDRESS, id) }
            catch (error: Exception) {
                result.error("vault_${AndroidVaultStore.failureCode(error).name.lowercase(java.util.Locale.ROOT)}", "Scan is unavailable now.", null)
                return
            }
        scope.committed = true
        try { activity.addressScans.start(id) { scan ->
            val outcome = scan.map { value -> value.handle }
            fun deliver() = outcome.fold(
                { accepted ->
                    result.success(buildMap {
                        put("version", 1); put("id", id); put("handle", accepted)
                    })
                },
                { error -> result.error("vault_${((error as? VaultFailure)?.code ?: VaultFailureCode.NATIVE).name.lowercase(java.util.Locale.ROOT)}", "Scan did not complete.", null) },
            )
            if (!activity.addressScans.hasOwner) host.finishScope(scope, !host.custodyFault, ::deliver)
            else if (runCatching(::deliver).isFailure) {
                // No start response reached Flutter, so no scan camera/review
                // was admitted there. Close exact native state before releasing.
                fun closed(cleanup: Result<Boolean>) {
                    if (cleanup.isSuccess) clearScanPrivacy(ScopeKind.ADDRESS, id)
                    host.finishScope(scope, cleanup.isSuccess && !host.custodyFault)
                }
                val unpublished = outcome.isFailure || outcome.getOrNull()?.let { accepted ->
                    activity.addressScans.allowsCamera(accepted)
                } == true
                if (!unpublished) {
                    activity.addressScans.cancel(id)
                    host.finishScope(scope, false)
                    return@start
                }
                activity.addressScans.cancel(id)
                activity.addressScans.acknowledgeHidden(id, ::closed)
            }
        } } catch (_: Throwable) {
            host.finishScope(scope, false) { result.error("vault_storage", "Scan ownership was not confirmed.", null) }
        }
    }

    private fun clearScanPrivacy(kind: ScopeKind, id: String) {
        if (kind == ScopeKind.ADDRESS && addressPrivacyId == id) addressPrivacyId = null
        if (addressPrivacyId == null && unifiedPrivacyId == null) host.appPrivacyCover.reconsiderSafety()
    }

    internal fun startSharedSpend(id: String, result: MethodChannel.Result) {
        val retained = host.nativeScope?.takeIf { it.kind == ScopeKind.SHARED_SPEND && it.id == id && activity.sharedSpends.ownsRound(id) }
        val scope = try { retained ?: host.reserveScope(ScopeKind.SHARED_SPEND, id) }
        catch (error: Exception) {
            result.error("vault_${AndroidVaultStore.failureCode(error).name.lowercase(java.util.Locale.ROOT)}", "Signing scan is unavailable now.", null)
            return
        }
        scope.committed = true
        val started = runCatching { activity.rustAdmission.transition { activity.sharedSpends.startRound(id) } }
            .getOrElse { Result.failure(VaultFailure(VaultFailureCode.NATIVE)) }
        started.fold(
            { started -> result.success(mapOf(
                "version" to 1, "id" to id, "handle" to started.handle,
                "phase" to "scanning", "replacementCandidate" to started.replacementCandidate,
                "signingRound" to true,
            )) },
            { failure ->
                val deliver = {
                    result.success(sharedSpendError(id, (failure as? VaultFailure) ?: VaultFailure(VaultFailureCode.NATIVE)))
                }
                if (activity.sharedSpends.hasOwner) deliver() else host.finishScope(scope, !activity.sharedSpends.hasCleanupFault, deliver)
            },
        )
    }

    private fun handleRoundCall(call: MethodCall, result: MethodChannel.Result): Boolean {
        val source = call.arguments as? Map<*, *>
        val id = source?.let { VaultReviewScanRequest.parse(mapOf("version" to it["version"], "id" to it["id"])) }
        val round = id != null && activity.sharedSpends.ownsRound(id)
        val handle = source?.get("handle") as? String
        val capturedRound = id != null && currentCapture?.let { record ->
            val binding = record.selectedBinding
            val scope = host.nativeScope
            record.source.id == id && binding?.transportBounds == SelectedScanTransportBounds.ROUND &&
                scope?.kind == ScopeKind.SHARED_SPEND && scope.id == id &&
                record.source.rootGeneration == scope.captureRootGeneration
        } == true
        val selected = when (call.method) {
            "startSigningScan" -> true
            "acknowledgeSigningScanHidden" -> round ||
                (id != null && handle != null && activity.sharedSpends.ownsUnifiedRound(id, handle)) ||
                capturedRound
            "concealSharedSpendResponse", "redisplaySharedSpendResponse",
            "cancelSharedSpendReview" -> round
            // Terminal cleanup remains a recognized, exact-id operation after
            // onPause has already retired the native owner and capture.
            "terminateSigningOperation" -> true
            "finishSharedSpend" -> round
            "cancelSigningScan" -> true
            else -> false
        }
        if (!selected) return false
        fun invalid() = result.error("invalid_argument", "Invalid signing request.", null)
        fun failed(error: Throwable) {
            val failure = error as? VaultFailure
            val code = failure?.code ?: VaultFailureCode.NATIVE
            if (failure?.nativeStatus != null) {
                val fields = mutableMapOf<String, Any?>("nativeStatus" to failure.nativeStatus)
                failure.diagnostic?.let { fields["diagnostic"] = it.wire() }
                result.error("vault_native_status", "The signing request did not complete.", fields)
                return
            }
            result.error(androidVaultChannelCode(code), vaultChannelMessage(code, "The signing request did not complete."),
                (error as? VaultFailure)?.diagnostic?.wire())
        }
        fun reply(value: Map<String, Any?>) {
            val next = value["ownerId"] as? String
            if (next != null && id != null) {
                host.nativeScope?.takeIf { it.kind == ScopeKind.SHARED_SPEND && it.id == id }?.id = next
            }
            (value["displayId"] as? String)?.let { sharedDisplayId = it }
            result.success(value)
        }
        fun exact(vararg extras: String) = source?.keys == (setOf("version", "id") + extras)
        if (id == null) { invalid(); return true }
        val cleanupId = if (call.method == "cancelSigningScan") {
            (source?.get("handle") as? String)?.let { activity.sharedSpends.roundScanCleanupOwner(id, it) } ?: id
        } else id
        val cleanupScope = host.nativeScope?.takeIf { it.kind == ScopeKind.SHARED_SPEND && it.id == cleanupId }
        fun finishClosed(delivery: () -> Unit) {
            if (cleanupScope != null) host.finishScope(cleanupScope, !activity.sharedSpends.hasCleanupFault, delivery)
            else delivery()
        }
        if (activity.unifiedScans.passiveSelection(id) && call.method !in setOf(
                "cancelSigningScan", "cancelSharedSpendReview", "terminateSigningOperation")) {
            failed(VaultFailure(VaultFailureCode.BUSY)); return true
        }
        if (cleanupScope != null && call.method in setOf("cancelSigningScan", "cancelSharedSpendReview", "terminateSigningOperation") &&
            !activity.frozenPreview.clear(id)) { failed(VaultFailure(VaultFailureCode.STORAGE)); return true }
        when (call.method) {
            "startSigningScan" -> {
                when {
                    !exact() -> invalid()
                    !host.isForeground -> result.success(sharedSpendError(id, "inactive"))
                    host.custodyFault -> result.success(sharedSpendError(id, "storage"))
                    (host.custodyBusy && !round) || activity.cameraAdmissions.hasOwner -> result.success(sharedSpendError(id, "busy"))
                    ContextCompat.checkSelfPermission(activity, Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED ->
                        result.success(sharedSpendError(id, "camera_permission"))
                    else -> startSharedSpend(id, result)
                }
            }
            "acknowledgeSigningScanHidden" -> {
                val handle = source?.get("handle") as? String
                if (!exact("handle") || handle == null || !CameraFramePolicy.isValidHandle(handle)) invalid()
                else if (!retireDirectCapture(id, handle)) failed(VaultFailure(VaultFailureCode.STORAGE))
                else {
                    val scope = cleanupScope
                    if (scope == null) failed(VaultFailure(VaultFailureCode.CANCELLED))
                    else {
                        val acquired = runCatching { scope.owner.acquireUse() }
                        val use = acquired.getOrNull()
                        if (use == null) failed(checkNotNull(acquired.exceptionOrNull()))
                        else try {
                            activity.sharedSpends.acknowledgeRoundHidden(id, handle,
                                { host.nativeScope === scope && scope.owner.isCurrent && scope.id == id }) { outcome ->
                                if (outcome.isFailure && !activity.sharedSpends.hasOwner && host.nativeScope === scope) {
                                    // Native terminal cleanup is confirmed. Release this use before
                                    // closing its exact root, whose drain may wait for the use.
                                    use.close()
                                    host.finishScope(scope, !activity.sharedSpends.hasCleanupFault) { outcome.fold(::reply, ::failed) }
                                } else try { outcome.fold(::reply, ::failed) } finally { use.close() }
                            }
                        } catch (error: Throwable) {
                            use.close()
                            throw error
                        }
                    }
                }
            }
            "finishSharedSpend" -> {
                val review = source?.get("reviewId") as? String
                val binding = source?.get("binding") as? String
                if (!exact("reviewId", "binding") || review == null || !CameraFramePolicy.isValidHandle(review) ||
                    binding == null || !CameraFramePolicy.isValidHandle(binding)) invalid()
                else {
                    val admission = result as? CredentialOperationAdmission
                    val scope = cleanupScope
                    if (admission == null || scope == null) failed(VaultFailure(VaultFailureCode.CANCELLED))
                    else activity.sharedSpends.finishRound(id, review, binding, admitted = {
                        scope.credential = admission.admit(
                            { host.nativeScope === scope && scope.owner.isCurrent && scope.id == id },
                            {
                                if (host.nativeScope === scope && scope.id == id) activity.nativeVault.cancel { cleanup ->
                                    if (cleanup.isFailure) result.error("vault_storage", null, null)
                                }
                            })
                    }) { outcome ->
                        outcome.fold(::reply) { error ->
                            val refusal = (error as? VaultFailure)?.takeIf { admission.owner != null }?.signingRefusal(id)
                            if (refusal != null) reply(refusal) else failed(error)
                        }
                    }
                }
            }
            "concealSharedSpendResponse" -> {
                val display = source?.get("displayId") as? String
                if (!exact("displayId") || display == null || !CameraFramePolicy.isValidHandle(display)) invalid()
                else {
                    activity.sharedSpends.concealRound(id, display) { concealed ->
                        if (concealed) { host.qrPresentation.revoke(display); if (sharedDisplayId == display) sharedDisplayId = null }
                        result.success(mapOf("version" to 1, "id" to id, "status" to if (concealed) "hidden" else "absent"))
                    }
                }
            }
            "redisplaySharedSpendResponse" -> if (!exact()) invalid() else activity.sharedSpends.redisplayRound(id).fold(::reply, ::failed)
            "cancelSigningScan" -> {
                val handle = source?.get("handle") as? String
                if (activity.sharedSpends.hasCleanupFault) failed(VaultFailure(VaultFailureCode.STORAGE))
                else if (exact() && !round && !capturedRound) {
                    finishClosed { result.success(SigningScanCancelOutcome(SigningScanCancelStatus.ABSENT, false).wire(id)) }
                }
                else if (exact("handle") && handle != null && CameraFramePolicy.isValidHandle(handle) &&
                    !round && !capturedRound && host.nativeScope == null && !activity.sharedSpends.hasOwner &&
                    !activity.sharedSpends.hasCleanupFault && currentCapture?.let { record ->
                        record.source.id == id && record.closedAndDrained && record.presentationReleased &&
                            !record.hasCleanupFault && (record.selectedBinding?.handle ?: record.source.handle) == handle &&
                            (record.source.admission.purpose == CameraPurpose.SHARED_SPEND ||
                                record.selectedBinding?.transportBounds == SelectedScanTransportBounds.ROUND)
                    } == true) {
                    result.success(SigningScanCancelOutcome(SigningScanCancelStatus.ABSENT, false).wire(id))
                }
                else if (!exact("handle") || handle == null || !CameraFramePolicy.isValidHandle(handle) ||
                    (!round && !capturedRound && cleanupId == id && !activity.sharedSpends.ownsUnifiedRound(id, handle))) invalid()
                else if (cleanupScope != null && currentCapture?.let { it.source.rootGeneration == cleanupScope.captureRootGeneration &&
                    it.source.id == id && (it.selectedBinding?.handle ?: it.source.handle) != handle } == true &&
                    !activity.sharedSpends.ownsUnifiedRound(id, handle)) {
                    result.success(SigningScanCancelOutcome(SigningScanCancelStatus.ABSENT, false).wire(id))
                }
                else {
                    val scope = cleanupScope
                    val acquired = runCatching { scope?.owner?.acquireUse() }
                    if (acquired.isFailure) failed(checkNotNull(acquired.exceptionOrNull()))
                    else {
                        val use = acquired.getOrNull()
                        val capture = currentCapture
                        val ownerCurrent = {
                            scope != null && host.nativeScope === scope && scope.owner.isCurrent &&
                                scope.id == cleanupId && currentCapture === capture &&
                                capture?.hasCleanupFault != true
                        }
                        try {
                            joinCaptureCancellation<SigningScanCancelOutcome>(id, handle, { record, done ->
                                if (record != null) activity.sharedSpends.cancelCapturedRoundScan(id, handle, record, ownerCurrent, done)
                                else activity.sharedSpends.cancelRoundScan(id, handle, ownerCurrent, done)
                            }) { outcome ->
                                // Revalidate after BOTH cleanup halves settle, while the
                                // exact storage use still fences this delivery. Failures
                                // remain failures; only successful retention is reconciled.
                                val reconciled = try {
                                    outcome.fold({ cancelled ->
                                        if (capture?.hasCleanupFault == true) Result.failure(VaultFailure(VaultFailureCode.STORAGE))
                                        else activity.sharedSpends.reconcileRoundScanCancellation(id, handle, cancelled, ownerCurrent)
                                    }, { Result.failure(it) })
                                } finally { use?.close() }
                                reconciled.fold({ cancelled ->
                                    val deliver = { result.success(cancelled.wire(id)) }
                                    if (activity.sharedSpends.hasOwner) deliver() else finishClosed(deliver)
                                }, ::failed)
                            }
                        } catch (error: Throwable) { use?.close(); failed(error) }
                    }
                }
            }
            "cancelSharedSpendReview" -> {
                val review = source?.get("reviewId") as? String
                if (!exact("reviewId") || review == null || !CameraFramePolicy.isValidHandle(review)) invalid()
                else activity.sharedSpends.cancelRoundReview(id, review) { outcome -> outcome.fold(
                    { retained ->
                        val deliver = { result.success(mapOf("version" to 1, "id" to id, "status" to "cancelled", "retained" to retained)) }
                        if (activity.sharedSpends.hasOwner) deliver() else finishClosed(deliver)
                    }, ::failed,
                ) }
            }
            "terminateSigningOperation" -> if (!exact()) invalid() else joinCaptureCancellation(id, null,
                { _, done -> activity.sharedSpends.terminateRound(id, done) }) { outcome -> outcome.fold(
                { closed ->
                    val deliver = { result.success(mapOf("version" to 1, "id" to id, "status" to if (closed) "closed" else "absent")) }
                    if (!closed && activity.sharedSpends.hasOwner) deliver() else finishClosed {
                        sharedDisplayId?.let(host.qrPresentation::revoke); sharedDisplayId = null
                        deliver()
                    }
                }, ::failed,
            ) }
        }
        return true
    }

    private fun clearUnifiedPrivacy(id: String) {
        if (unifiedPrivacyId == id) unifiedPrivacyId = null
        if (unifiedPrivacyId == null && addressPrivacyId == null) host.appPrivacyCover.reconsiderSafety()
    }

    private fun handleAddressCloseCall(call: MethodCall, result: MethodChannel.Result): Boolean {
        if (call.method !in setOf("cancelVaultAddressScan", "acknowledgeVaultAddressScanHidden")) return false
        val id = VaultReviewScanRequest.parse(call.arguments)
        if (id == null) {
            result.error("invalid_argument", if (call.method == "cancelVaultAddressScan")
                "Invalid address cancellation." else "Invalid hidden acknowledgement.", null)
            return true
        }
        if (call.method == "cancelVaultAddressScan") {
            val scope = host.nativeScope?.takeIf { it.kind == ScopeKind.ADDRESS && it.id == id }
            if (scope == null) { result.success(mapOf("version" to 1, "status" to "absent")); return true }
            val owned = activity.addressScans.hasOwner
            joinCaptureCancellation(id, null, { _, done -> activity.addressScans.cancelAndDrain(id, userCancelled = true) { done(it.map { owned }) } }) { cleanup ->
                cleanup.fold({ result.success(mapOf("version" to 1, "status" to if (it) "revoked" else "absent")) },
                    { result.error("vault_storage", "Private address closure was not confirmed.", null) })
            }
        } else {
            val scope = host.nativeScope?.takeIf { it.kind == ScopeKind.ADDRESS && it.id == id }
            activity.addressScans.acknowledgeHidden(id) { cleanup ->
                // Check the capture against its live scope before terminal
                // delivery releases that scope for the next observation.
                val captureClosed = cleanup.isSuccess && retireDirectCapture(id)
                val deliver = {
                    if (cleanup.isFailure) result.error("vault_storage", "Private address closure was not confirmed.", null)
                    else if (!captureClosed || scope?.owner?.privateWork?.faulted == true) result.error("vault_storage", "Camera closure was not confirmed.", null)
                    else result.success(mapOf("version" to 1, "status" to if (cleanup.getOrThrow()) "closed" else "absent"))
                }
                if (captureClosed) clearScanPrivacy(ScopeKind.ADDRESS, id)
                if (scope != null) host.finishScope(scope, captureClosed, deliver) else deliver()
            }
        }
        return true
    }

    private fun handleScanPresentationCall(call: MethodCall, result: MethodChannel.Result): Boolean {
        if (call.method != "acknowledgeScanPresentation") return false
        val command = UnifiedScanCommand.parse(call.method, call.arguments)
        if (command == null) { result.error("invalid_argument", "Invalid scan presentation.", null); return true }
        val record = currentCapture?.takeIf { it.source.id == command.id }
        val scope = host.nativeScope?.takeIf { it.id == command.id && it.captureRootGeneration == record?.source?.rootGeneration }
        val hidden = record != null && (scope != null || record.presentationReleased) && record.acknowledgeHidden(command.id, command.handle!!, command.selection!!) && releaseCaptureSlot(record)
        if (hidden) result.success(mapOf("version" to 1, "id" to command.id, "handle" to command.handle,
            "selection" to command.selection, "status" to "hidden"))
        else result.error("vault_storage", "Scan presentation closure was not confirmed.", null)
        return true
    }

    private fun handleUnifiedCall(call: MethodCall, result: MethodChannel.Result): Boolean {
        if (call.method !in UnifiedScanCommand.methods) return false
        val command = UnifiedScanCommand.parse(call.method, call.arguments)
        if (command == null) { result.error("invalid_argument", "Invalid scan request.", null); return true }
        fun failed(failure: Throwable) {
            val code = when (failure) {
                is VaultFailure -> failure.code
                is VaultBeginRejection -> failure.code
                else -> VaultFailureCode.STORAGE
            }
            result.error(androidVaultChannelCode(code), vaultChannelMessage(code, "Scan did not complete."), null)
        }
        fun deliver(outcome: Result<Map<String, Any?>>) {
            outcome.fold({ value ->
                try { result.success(value) }
                catch (_: Exception) { activity.unifiedScans.unpublished(command.id) }
            }, ::failed)
        }
        when (call.method) {
            "startUnifiedScan" -> {
                val failure = when {
                    !host.isForeground -> VaultFailureCode.INACTIVE
                    host.custodyFault -> VaultFailureCode.STORAGE
                    host.custodyBusy || activity.cameraAdmissions.hasOwner -> VaultFailureCode.BUSY
                    else -> null
                }
                if (failure != null) failed(VaultFailure(failure))
                else if (ContextCompat.checkSelfPermission(activity, Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
                    result.error("vault_camera_permission", "Camera permission is required.", null)
                } else {
                    val scope = try { host.reserveScope(ScopeKind.UNIFIED, command.id) }
                    catch (error: Exception) { failed(error); return true }
                    scope.committed = true
                    val started = activity.rustAdmission.transition { activity.unifiedScans.start(command.id, checkNotNull(command.purpose)) }
                    if (started.isFailure && !activity.unifiedScans.hasOwner) host.finishScope(scope, !activity.unifiedScans.hasCleanupFault)
                    deliver(started)
                }
            }
            "adoptUnifiedScan" -> activity.rustAdmission.transition { activity.unifiedScans.adopt(command, ::deliver) }
            "readSelectedScanState", "consumeSelectedScanState" -> {
                val record = currentCapture?.takeIf { it.source.id == command.id && it.selectedBinding?.handle == command.handle }
                val binding = record?.selectedBinding
                val mailbox = record?.selectedMailbox
                val value = runCatching { if (call.method == "readSelectedScanState") {
                    if (binding == null || mailbox == null) mapOf("version" to 1, "id" to command.id, "handle" to command.handle, "status" to "absent")
                    else mailbox.read(binding)
                } else if (binding == null || mailbox == null) mapOf("version" to 1, "id" to command.id,
                    "handle" to command.handle, "revision" to command.revision, "status" to "changed")
                else mailbox.consume(binding, command.revision!!)
                }
                value.fold(result::success, ::failed)
            }
            "acknowledgeUnifiedScanSelection" -> deliver(activity.rustAdmission.transition { activity.unifiedScans.selection(command) })
            "cancelUnifiedScan" -> activity.rustAdmission.transition { activity.unifiedScans.cancel(command, ::deliver) }
            "acknowledgeUnifiedScanCancelledHidden" -> activity.rustAdmission.transition { activity.unifiedScans.cancelledHidden(command, ::deliver) }
        }
        return true
    }

    fun coverReviewDisplay(userCancelled: Boolean = false) {
        activity.frozenPreview.clearAll()
        if (!userCancelled || !host.isForeground || !host.screenIsInteractive() || host.appPrivacyCover.held) host.appPrivacyCover.protectForOsTransition()
    }
    private fun revokeScan(kind: String, id: String, userCancelled: Boolean) {
        coverReviewDisplay(userCancelled)
        host.accountChannel?.invokeMethod("privacyRevoked", mapOf("version" to 1, "kind" to kind, "id" to id))
    }

    fun interruptScanOwners(preserveShared: Boolean = false) {
        host.requestKeepAwake.revokeAll()
        val passive = activity.unifiedScans.passiveSelection(host.nativeScope?.id.orEmpty())
        activity.unifiedScans.interrupt()
        if (!passive) {
            if (!preserveShared) activity.sharedSpends.interrupt()
            activity.addressScans.interrupt()
        }
    }

    fun handlePermission(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "permission") {
            result.notImplemented()
        } else if (call.arguments != null) {
            result.error("invalid_argument", "permission takes no arguments.", null)
        } else if (!host.isForeground) {
            result.error("camera_inactive", "Camera request is not active.", null)
        } else if (
            ContextCompat.checkSelfPermission(activity, Manifest.permission.CAMERA) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            result.success(true)
        } else if (host.custodyBusy) {
            result.error("camera_resource_limit", "Camera request is busy.", null)
        } else {
            val ticket = try { host.cameraPermission.reserve { outcome ->
                outcome.fold({ result.success(it) }, { error ->
                    val code = if ((error as? VaultFailure)?.code == VaultFailureCode.INACTIVE)
                        "camera_inactive" else "camera_unavailable"
                    result.error(code, "Camera request did not complete.", null)
                })
            } } catch (error: Exception) {
                val code = if ((error as? VaultFailure)?.code == VaultFailureCode.BUSY)
                    "camera_resource_limit" else "camera_unavailable"
                result.error(code, "Camera request could not start.", null)
                return
            }
            try {
                if (!host.cameraPermission.arm(ticket.requestCode)) {
                    host.cameraPermission.fail(ticket.requestCode)
                    return
                }
                host.accountHandler.postDelayed(
                    { host.cameraPermission.expire(ticket.requestCode) },
                    AndroidCameraPermissionGate.ARM_WINDOW_MS,
                )
                val reply = object : MethodChannel.Result {
                    override fun success(value: Any?) {
                        val accepted = value as? Map<*, *>
                        if (accepted?.keys != setOf("version", "accepted") ||
                            accepted["version"] !is Int || accepted["version"] != 1 ||
                            accepted["accepted"] != true ||
                            !host.cameraPermission.markLaunched(ticket.requestCode)) {
                            host.cameraPermission.fail(ticket.requestCode)
                            return
                        }
                        try {
                            activity.requestPermissions(arrayOf(Manifest.permission.CAMERA), ticket.requestCode)
                        } catch (_: Exception) {
                            host.cameraPermission.fail(ticket.requestCode)
                        }
                    }

                    override fun error(code: String, message: String?, details: Any?) {
                        host.cameraPermission.fail(ticket.requestCode)
                    }

                    override fun notImplemented() {
                        host.cameraPermission.fail(ticket.requestCode)
                    }
                }
                val channel = host.accountChannel
                if (channel == null) host.cameraPermission.fail(ticket.requestCode)
                else channel.invokeMethod(
                    "cameraPermissionTicketArmed",
                    mapOf("version" to 1),
                    reply,
                )
            }
            catch (_: Exception) {
                host.cameraPermission.fail(ticket.requestCode)
            }
        }
    }

    fun completePermission(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        val cameraIndex = permissions.indexOf(Manifest.permission.CAMERA)
        val granted =
            cameraIndex >= 0 &&
                grantResults.getOrNull(cameraIndex) == PackageManager.PERMISSION_GRANTED
        host.cameraPermission.complete(requestCode, granted)
    }

    internal fun createCaptureRecord(admission: CameraAdmission, resources: ScanCaptureResources): ScanCaptureRecord? {
        val scope = host.nativeScope ?: return null
        if (!scope.owner.isCurrent || !activity.isCameraActive(admission) || currentCapture?.presentationReleased == false) return null
        val sourceGeneration = if (admission.purpose == CameraPurpose.UNIFIED)
            activity.unifiedScans.captureSourceGeneration(admission.handle) ?: return null else admission.generation
        val record = ScanCaptureRecord(ScanCaptureSource(scope.captureRootGeneration, scope.id, admission.handle,
            sourceGeneration, admission), resources)
        if (!activity.cameraAdmissions.associateRecord(admission, record)) return null
        currentCapture = record
        if (admission.purpose == CameraPurpose.SHARED_SPEND && !activity.sharedSpends.attachCapture(scope.id, admission.handle, record)) {
            record.failCleanup()
        }
        return record
    }

    internal fun acquireCaptureUse(record: ScanCaptureRecord): AndroidVaultStorageGate.Use? {
        val scope = host.nativeScope ?: return null
        if (currentCapture !== record || scope.captureRootGeneration != record.source.rootGeneration || !scope.owner.isCurrent) return null
        return scope.owner.acquireUse()
    }

    /** firstVideoFrame metadata only. Do not reuse this read-only check for scan/start/ACK admission. */
    internal fun cameraPreviewPresentation(record: ScanCaptureRecord, physical: CameraAdmission,
        viewId: Int): CapturePreviewPresentation? {
        if (android.os.Looper.myLooper() != android.os.Looper.getMainLooper()) return null
        val scope = host.nativeScope ?: return null
        if (currentCapture !== record || record.source.admission !== physical || physical.viewId != viewId ||
            scope.captureRootGeneration != record.source.rootGeneration || scope.id != record.source.id || !scope.owner.isCurrent ||
            activity.cameraAdmissions.recordFor(physical) !== record || !host.isForeground || host.custodyUnavailable ||
            activity.sharedSpends.hasCleanupFault || activity.unifiedScans.hasCleanupFault || activity.addressScans.hasCleanupFault ||
            unifiedPrivacyId != null || addressPrivacyId != null ||
            host.appPrivacyCover.held) return null
        val consumer = activity.cameraAdmissions.currentConsumer(physical) ?: return null
        if (consumer.token != physical.token || consumer.viewId != viewId || consumer.generation != physical.generation) return null
        return record.previewPresentation
    }

    internal fun cancelCaptureConsumer(record: ScanCaptureRecord, admission: CameraAdmission, reason: VaultFailureCode) {
        if (currentCapture !== record || host.nativeScope?.captureRootGeneration != record.source.rootGeneration ||
            activity.cameraAdmissions.recordFor(admission) !== record) return
        when (admission.purpose) {
            CameraPurpose.UNIFIED -> activity.unifiedScans.cameraFailure(admission.handle, reason)
            CameraPurpose.SHARED_SPEND -> activity.sharedSpends.cancelHandle(admission.handle)
            CameraPurpose.RECEIVE_ADDRESS -> activity.addressScans.cancelHandle(admission.handle)
        }
    }

    internal fun captureCleanupFailed(record: ScanCaptureRecord) {
        if (currentCapture !== record) return
        host.nativeScope?.takeIf { it.captureRootGeneration == record.source.rootGeneration }?.owner?.block()
        val recipient = WeakReference(activity)
        val exactRecord = WeakReference(record)
        activity.runOnUiThread {
            val owner = recipient.get()
            val capture = exactRecord.get()
            if (owner != null && capture != null) owner.scanSession.deliverCaptureFault(capture)
        }
    }

    private fun deliverCaptureFault(record: ScanCaptureRecord) {
        if (currentCapture !== record || host.nativeScope?.captureRootGeneration != record.source.rootGeneration) return
        if (record.source.admission.purpose == CameraPurpose.UNIFIED)
            activity.unifiedScans.cameraFailure(record.source.handle, VaultFailureCode.STORAGE)
    }

    private fun <T> joinCaptureCancellation(id: String, handle: String?,
        nativeCleanup: (ScanCaptureRecord?, (Result<T>) -> Unit) -> Unit, completion: (Result<T>) -> Unit) {
        val scope = host.nativeScope
        val record = currentCapture?.takeIf { it.source.id == id && it.source.rootGeneration == scope?.captureRootGeneration &&
            (handle == null || it.selectedBinding?.handle == handle || it.source.admission.purpose == CameraPurpose.SHARED_SPEND && it.source.handle == handle) }
        if (record == null) { nativeCleanup(null, completion); return }
        var captureResult: Result<Unit>? = null
        var nativeResult: Result<T>? = null
        var delivered = false
        fun deliverIfJoined() {
            if (delivered || captureResult == null || nativeResult == null) return
            delivered = true
            val capture = captureResult!!
            completion(if (capture.isFailure) Result.failure(capture.exceptionOrNull()!!) else nativeResult!!)
        }
        val closed: (Result<Unit>) -> Unit = { outcome -> activity.runOnUiThread { captureResult = outcome; deliverIfJoined() } }
        val binding = record.selectedBinding
        val address = record.selectedAddressHandle
        try {
            if (binding != null) record.cancelSelected(binding, closed)
            else if (address != null) record.cancelSelectedAddress(record.source, address, closed)
            else record.close(closed)
        }
        catch (failure: Exception) { captureResult = Result.failure(failure) }
        nativeCleanup(record) { outcome -> activity.runOnUiThread { nativeResult = outcome; deliverIfJoined() } }
    }

    private fun retireDirectCapture(id: String, handle: String? = null): Boolean {
        val record = currentCapture?.takeIf { it.source.id == id } ?: return true
        val scope = host.nativeScope ?: return false
        if (scope.captureRootGeneration != record.source.rootGeneration) return false
        if (handle != null && handle != (record.selectedBinding?.handle ?: record.source.handle)) return false
        if (record.source.admission.purpose == CameraPurpose.UNIFIED) return record.closedAndDrained
        return record.acknowledgeDirectHidden(record.source) && releaseCaptureSlot(record)
    }

    private fun releaseCaptureSlot(record: ScanCaptureRecord): Boolean {
        if (currentCapture !== record || !record.presentationReleased) return false
        val current = activity.cameraAdmissions.recordFor(record.source.admission)
        if (current === record) { if (!activity.cameraAdmissions.complete(record.source.admission)) return false }
        else if (activity.cameraAdmissions.hasOwner) return false
        val scope = host.nativeScope?.takeIf { it.captureRootGeneration == record.source.rootGeneration }
        val terminal = scope?.pendingFinish
        if (scope != null && terminal != null) { scope.pendingFinish = null; host.finishScope(scope, terminal) }
        return true
    }

    internal fun canDeliverCameraPreflight(): Boolean = host.screenIsInteractive() && !host.custodyUnavailable

    internal fun cameraAllowed(handle: String): Boolean =
        host.isForeground && !host.custodyUnavailable && !activity.sharedSpends.hasCleanupFault &&
            !activity.unifiedScans.hasCleanupFault && unifiedPrivacyId == null && (!activity.unifiedScans.hasOwner || activity.unifiedScans.allowsCamera(handle)) &&
            !activity.addressScans.hasCleanupFault && addressPrivacyId == null &&
            (!activity.sharedSpends.hasOwner || activity.sharedSpends.allowsCamera(handle)) &&
            (!activity.addressScans.hasOwner || activity.addressScans.allowsCamera(handle))

    private fun vaultChannelMessage(code: VaultFailureCode, fallback: String): String = when (code) {
        VaultFailureCode.UNSUPPORTED_REQUEST ->
            "Vizor Vault cannot read this request type. Update Vizor Vault, then scan a new request."
        VaultFailureCode.UNSUPPORTED_VERSION ->
            "Vizor Vault cannot read this request version. Update Vizor Vault, then scan a new request."
        else -> fallback
    }
}
