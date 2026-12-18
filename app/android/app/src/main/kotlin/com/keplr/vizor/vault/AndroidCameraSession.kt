package com.keplr.vizor.vault

import android.Manifest
import android.content.pm.PackageManager
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

/**
 * Keeps camera permission, the physical capture and its release on the same
 * scan session. Read the current privacy state at each presentation check.
 */
internal sealed class AndroidCameraSession(
    protected val activity: MainActivity,
    protected val host: AndroidScanSession.Host,
) {
    abstract val addressPrivacyPending: Boolean
    abstract val unifiedPrivacyPending: Boolean

    @Volatile var currentCapture: ScanCaptureRecord? = null
        private set
    private var permissionResult: MethodChannel.Result? = null
    private var permissionCompleted = false
    private var permissionAction: Pair<Long, Int>? = null

    fun handlePermission(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "permission") {
            result.notImplemented()
            return
        }
        if (call.arguments != null) {
            result.error("invalid_argument", "permission takes no arguments.", null)
            return
        }
        val pending = permissionResult != null
        if (!pending) {
            permissionResult = result
            permissionCompleted = false
            permissionAction = null
        }
        val status = if (
            ContextCompat.checkSelfPermission(activity, Manifest.permission.CAMERA) ==
            PackageManager.PERMISSION_GRANTED
        ) CameraOsStatus.AUTHORIZED else CameraOsStatus.NOT_DETERMINED
        val outcome = activity.lifecycleDriver.permissionEvent(
            LifecycleEvent.PERMISSION_REQUEST,
            status.toLong(),
            activity.admissionFacts(),
        )
        when {
            outcome.reply != 0 -> if (pending) deliverPermissionCode(outcome.reply, result)
                else completePermissionReply(outcome.reply)
            pending -> if (outcome.status != VaultStatusCode.OK)
                deliverPermissionCode(LifecycleReply.PERMISSION_UNAVAILABLE, result)
            outcome.status != VaultStatusCode.OK ->
                completePermissionReply(LifecycleReply.PERMISSION_UNAVAILABLE)
        }
    }

    fun completePermission(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        val snapshot = activity.lifecycleDriver.permissionSnapshot(0)
        if (snapshot.ticket == 0L || snapshot.requestCode != requestCode) return
        val cameraIndex = permissions.indexOf(Manifest.permission.CAMERA)
        val granted =
            cameraIndex >= 0 &&
                grantResults.getOrNull(cameraIndex) == PackageManager.PERMISSION_GRANTED
        activity.lifecycleDriver.permissionEvent(
            if (granted) LifecycleEvent.PERMISSION_GRANTED else LifecycleEvent.PERMISSION_DENIED,
            snapshot.ticket,
        )
    }

    fun permissionChanged() {
        val snapshot = activity.lifecycleDriver.permissionSnapshot(0)
        if (snapshot.ticket == 0L) return
        val action = snapshot.ticket to snapshot.phase
        when (snapshot.phase) {
            PermissionPhase.ARM -> if (permissionAction != action) {
                permissionAction = action
                sendPermissionArmed(snapshot.ticket)
            }
            PermissionPhase.PROMPT -> if (permissionAction != action) {
                permissionAction = action
                launchPermission(snapshot.ticket, snapshot.requestCode)
            }
            PermissionPhase.COMPLETE, PermissionPhase.REVOKED ->
                if (snapshot.outcome != 0) completePermissionReply(snapshot.outcome)
        }
        val after = activity.lifecycleDriver.permissionSnapshot(0)
        if (after.ticket == snapshot.ticket && after.phase == snapshot.phase &&
            after.outcome == snapshot.outcome) {
            activity.lifecycleDriver.permissionEvent(LifecycleEvent.EFFECTS_DONE, snapshot.ticket)
        }
    }

    private fun sendPermissionArmed(ticket: Long) {
        val fail = { activity.lifecycleDriver.permissionEvent(LifecycleEvent.PERMISSION_FAILED, ticket) }
        val channel = host.accountChannel
        if (channel == null) { fail(); return }
        try {
            channel.invokeMethod("cameraPermissionTicketArmed", mapOf("version" to 1),
                object : MethodChannel.Result {
                    override fun success(value: Any?) {
                        val accepted = value as? Map<*, *>
                        val ok = accepted?.keys == setOf("version", "accepted") &&
                            accepted["version"] is Int && accepted["version"] == 1 &&
                            accepted["accepted"] == true
                        activity.lifecycleDriver.permissionEvent(
                            if (ok) LifecycleEvent.PERMISSION_ARMED else LifecycleEvent.PERMISSION_FAILED,
                            ticket,
                        )
                    }
                    override fun error(code: String, message: String?, details: Any?) { fail() }
                    override fun notImplemented() { fail() }
                }
            )
        } catch (_: Exception) { fail() }
    }

    private fun launchPermission(ticket: Long, requestCode: Int) {
        if (requestCode !in 0x5e00..0xffff) {
            activity.lifecycleDriver.permissionEvent(LifecycleEvent.PERMISSION_FAILED, ticket)
            return
        }
        try {
            activity.requestPermissions(arrayOf(Manifest.permission.CAMERA), requestCode)
        } catch (_: Exception) {
            activity.lifecycleDriver.permissionEvent(LifecycleEvent.PERMISSION_FAILED, ticket)
        }
    }

    private fun completePermissionReply(code: Int) {
        if (permissionCompleted) return
        val result = permissionResult ?: return
        permissionCompleted = true
        permissionResult = null
        deliverPermissionCode(code, result)
    }

    private fun deliverPermissionCode(code: Int, result: MethodChannel.Result) {
        runCatching {
            when (code) {
                LifecycleReply.PERMISSION_GRANTED -> result.success(true)
                LifecycleReply.PERMISSION_DENIED -> result.success(false)
                LifecycleReply.BUSY ->
                    result.error("camera_resource_limit", "Camera request is busy.", null)
                LifecycleReply.INTERRUPTED ->
                    result.error("camera_inactive", "Camera request is not active.", null)
                else -> result.error("camera_unavailable", "Camera request did not complete.", null)
            }
        }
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
            activity.cameraAdmissions.recordFor(physical) !== record || activity.admissionRefusal(Admit.CAMERA) != null ||
            unifiedPrivacyPending || addressPrivacyPending ||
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

    protected fun deliverCaptureFault(record: ScanCaptureRecord) {
        if (currentCapture !== record || host.nativeScope?.captureRootGeneration != record.source.rootGeneration) return
        if (record.source.admission.purpose == CameraPurpose.UNIFIED)
            activity.unifiedScans.cameraFailure(record.source.handle, VaultFailureCode.STORAGE)
    }

    protected fun <T> joinCaptureCancellation(id: String, handle: String?,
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

    protected fun retireDirectCapture(id: String, handle: String? = null): Boolean {
        val record = currentCapture?.takeIf { it.source.id == id } ?: return true
        val scope = host.nativeScope ?: return false
        if (scope.captureRootGeneration != record.source.rootGeneration) return false
        if (handle != null && handle != (record.selectedBinding?.handle ?: record.source.handle)) return false
        if (record.source.admission.purpose == CameraPurpose.UNIFIED) return record.closedAndDrained
        return record.acknowledgeDirectHidden(record.source) && releaseCaptureSlot(record)
    }

    protected fun releaseCaptureSlot(record: ScanCaptureRecord): Boolean {
        if (currentCapture !== record || !record.presentationReleased) return false
        val current = activity.cameraAdmissions.recordFor(record.source.admission)
        if (current === record) { if (!activity.cameraAdmissions.complete(record.source.admission)) return false }
        else if (activity.cameraAdmissions.hasOwner) return false
        val scope = host.nativeScope?.takeIf { it.captureRootGeneration == record.source.rootGeneration }
        val terminal = scope?.pendingFinish
        if (scope != null && terminal != null) { scope.pendingFinish = null; host.finishScope(scope, terminal) }
        return true
    }

    internal fun canDeliverCameraPreflight(): Boolean = host.screenIsInteractive() &&
        activity.admissionRefusal(Admit.CAMERA, AdmissionFact.FOREGROUND) == null

    internal fun cameraAllowed(handle: String): Boolean =
        activity.admissionRefusal(Admit.CAMERA) == null && !unifiedPrivacyPending && (!activity.unifiedScans.hasOwner || activity.unifiedScans.allowsCamera(handle)) &&
            !addressPrivacyPending &&
            (!activity.sharedSpends.hasOwner || activity.sharedSpends.allowsCamera(handle)) &&
            (!activity.addressScans.hasOwner || activity.addressScans.allowsCamera(handle))
}
