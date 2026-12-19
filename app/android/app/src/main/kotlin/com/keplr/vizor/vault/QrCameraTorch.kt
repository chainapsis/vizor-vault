package com.keplr.vizor.vault

import androidx.camera.core.Camera
import androidx.camera.core.TorchState
import androidx.core.content.ContextCompat
import androidx.lifecycle.Observer
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

/** One torch observer per view. Always query the live camera and preview gate. */
internal class QrCameraTorch(
    private val activity: MainActivity,
    private val channel: MethodChannel,
    private val viewId: Int,
    private val boundCamera: () -> Camera?,
    private val canUseTorch: () -> Boolean,
    private val isDisposed: () -> Boolean,
) {
    private val camera get() = boundCamera()
    private val disposed get() = isDisposed()
    private var torchObserver: Observer<Int>? = null
    private var lastTorchState: Pair<Boolean, Boolean>? = null
    // Closed by transient inactivity or focus loss; only a foreground, focused,
    // presentable republish reopens it. Focus loss alone keeps canUseTorch true.
    private var torchFenced = false

    fun observeTorch() {
        val bound = camera ?: return
        // CameraX owns the flash for this bound camera; no separate camera is opened.
        try { bound.cameraControl.enableTorch(false) } catch (_: Exception) { }
        val recipient = WeakReference(this)
        val observer = Observer<Int> { recipient.get()?.publishTorchState() }
        torchObserver = observer
        bound.cameraInfo.torchState.observeForever(observer)
    }

    /**
     * The fence reopens only for a foreground (in canUseTorch), uncovered and
     * focused view, whether on republish, the first frame or a state change.
     * While it stays closed, no availability is shown that setTorch would refuse.
     */
    private fun torchPresentable(): Boolean {
        if (!canUseTorch()) return false
        if (torchFenced && activity.hasWindowFocus()) torchFenced = false
        return !torchFenced
    }

    fun publishTorchState() {
        if (!torchPresentable()) return
        val bound = camera ?: return
        val available = bound.cameraInfo.hasFlashUnit()
        val enabled = available && bound.cameraInfo.torchState.value == TorchState.ON
        val state = available to enabled
        if (lastTorchState == state) return
        lastTorchState = state
        try {
            channel.invokeMethod("torchState", mapOf("version" to 1, "viewId" to viewId,
                "available" to available, "enabled" to enabled))
        } catch (_: Exception) { lastTorchState = null }
    }

    fun setTorch(argument: Any?, result: MethodChannel.Result) {
        if (argument !is Boolean) {
            result.error("invalid_argument", "setTorch takes a boolean.", null)
            return
        }
        val bound = camera
        if (torchFenced || !canUseTorch() || bound == null) {
            result.error("camera_inactive", null, null)
            return
        }
        if (!bound.cameraInfo.hasFlashUnit()) {
            result.error("torch_unavailable", null, null)
            return
        }
        try {
            val change = bound.cameraControl.enableTorch(argument)
            val recipient = WeakReference(this)
            change.addListener({
                try {
                    change.get()
                    recipient.get()?.publishTorchState()
                    result.success(null)
                } catch (_: Exception) { result.error("torch_unavailable", null, null) }
            }, ContextCompat.getMainExecutor(activity))
        } catch (_: Exception) { result.error("torch_unavailable", null, null) }
    }

    fun pauseTorch(completion: (() -> Unit)? = null) {
        torchFenced = true
        val bound = camera
        if (bound == null) { completion?.invoke(); return }
        lastTorchState = null
        try {
            val change = bound.cameraControl.enableTorch(false)
            if (completion != null) {
                change.addListener({
                    try { change.get() } catch (_: Exception) { }
                    completion()
                }, ContextCompat.getMainExecutor(activity))
            }
        } catch (_: Exception) { completion?.invoke() }
    }

    fun republishTorch(refreshPreview: () -> Unit) {
        lastTorchState = null
        refreshPreview()
        publishTorchState()
    }

    fun closeTorch() {
        val bound = camera ?: return
        torchObserver?.let { bound.cameraInfo.torchState.removeObserver(it) }
        torchObserver = null
        // Request OFF before unbinding; CameraX also turns the torch off on unbind.
        try { bound.cameraControl.enableTorch(false) } catch (_: Exception) { }
        if (lastTorchState != null && !disposed) {
            try {
                channel.invokeMethod("torchState", mapOf("version" to 1, "viewId" to viewId,
                    "available" to false, "enabled" to false))
            } catch (_: Exception) { /* Torch metadata never blocks capture cleanup. */ }
        }
        lastTorchState = null
    }
}
