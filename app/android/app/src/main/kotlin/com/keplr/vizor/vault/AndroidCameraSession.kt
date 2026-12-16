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

    internal fun canDeliverCameraPreflight(): Boolean = host.screenIsInteractive() && !host.custodyUnavailable

    internal fun cameraAllowed(handle: String): Boolean =
        host.isForeground && !host.custodyUnavailable && !activity.sharedSpends.hasCleanupFault &&
            !activity.unifiedScans.hasCleanupFault && !unifiedPrivacyPending && (!activity.unifiedScans.hasOwner || activity.unifiedScans.allowsCamera(handle)) &&
            !activity.addressScans.hasCleanupFault && !addressPrivacyPending &&
            (!activity.sharedSpends.hasOwner || activity.sharedSpends.allowsCamera(handle)) &&
            (!activity.addressScans.hasOwner || activity.addressScans.allowsCamera(handle))
}
