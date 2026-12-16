package com.keplr.vizor.vault

import androidx.camera.core.CameraState
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.lifecycle.Observer
import com.google.common.util.concurrent.ListenableFuture
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference
import java.util.concurrent.Executor
import java.util.concurrent.atomic.AtomicBoolean

/** Framework observers and queued cleanup carry only weak exact-capture recipients. */
internal class CaptureClosedObserver(record: ScanCaptureRecord) : Observer<CameraState> {
    private val recordRef = WeakReference(record)
    override fun onChanged(value: CameraState) {
        if (value.type == CameraState.Type.CLOSED) recordRef.get()?.let { it.observeCameraClosed(it.source) }
    }
}

internal class CaptureCleanupDelivery(actor: QrCameraView, record: ScanCaptureRecord, private val finalizer: Boolean) : Runnable {
    private val actorRef = WeakReference(actor)
    private val recordRef = WeakReference(record)
    override fun run() {
        val record = recordRef.get() ?: return
        val actor = record.promoteResources(actorRef) ?: run { record.failCleanup(); return }
        if (finalizer) actor.finishAppWork(record) else actor.stopCaptureOnMain(record)
    }
}

internal class CaptureProviderDelivery(actor: QrCameraView, record: ScanCaptureRecord,
    private val debt: ScanCaptureRecord.Debt, private val future: ListenableFuture<ProcessCameraProvider>) : Runnable {
    private val actorRef = WeakReference(actor)
    private val recordRef = WeakReference(record)
    override fun run() {
        try {
            val record = recordRef.get() ?: throw VaultFailure(VaultFailureCode.STORAGE)
            val actor = record.promoteResources(actorRef) ?: run { record.failCleanup(); return }
            actor.providerAvailable(future)
        } finally { debt.close() }
    }
}

/** A throwing registration is not proof that its already-admitted callback was discarded. */
internal fun registerCaptureProviderListener(future: ListenableFuture<ProcessCameraProvider>, listener: Runnable,
    executor: Executor, record: ScanCaptureRecord) {
    try { future.addListener(listener, executor) }
    catch (_: Throwable) { record.failCleanup() }
}

internal class CaptureOpenedObserver(actor: QrCameraView) : Observer<CameraState> {
    private val actorRef = WeakReference(actor)
    override fun onChanged(value: CameraState) {
        if (value.type == CameraState.Type.OPEN) actorRef.get()?.cameraOpened()
    }
}

internal enum class CameraDeliveryKind { UNIFIED, UNSUPPORTED, ADDRESS, PROGRESS, NATIVE_ERROR, PREFLIGHT, FATAL }
internal class CameraDelivery(val kind: CameraDeliveryKind, val admission: CameraAdmission,
    var bytes: ByteArray? = null, val text: String? = null, val error: String? = null) {
    fun takeBytes(): ByteArray? = bytes.also { bytes = null }
    fun erase() { bytes?.fill(0); bytes = null }
}

internal class CameraFrameDelivery(actor: QrCameraView, record: ScanCaptureRecord, private val debt: ScanCaptureRecord.Debt,
    private val delivery: CameraDelivery) : Runnable {
    private val actorRef = WeakReference(actor)
    private val recordRef = WeakReference(record)
    override fun run() {
        try {
            val actor = if (delivery.kind == CameraDeliveryKind.FATAL) recordRef.get()?.promoteResources(actorRef)
                else debt.promoteActor(actorRef)
            if (actor != null) actor.receiveFrame(delivery)
            else if (debt.canRun) debt.failCapture()
        } catch (_: Throwable) { debt.failCapture() }
        finally { delivery.erase(); debt.close() }
    }
}

internal class CameraChannelReceipt(private val analyzing: AtomicBoolean) : MethodChannel.Result {
    override fun success(result: Any?) { analyzing.set(false) }
    override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) { analyzing.set(false) }
    override fun notImplemented() { analyzing.set(false) }
}
