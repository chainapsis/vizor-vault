package com.keplr.vizor.vault

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Rect
import android.graphics.RectF
import android.view.TextureView
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import androidx.camera.view.PreviewView
import androidx.core.graphics.createBitmap
import androidx.core.graphics.get
import androidx.core.graphics.withClip
import kotlin.math.min
import kotlin.math.sqrt

/** One native-only, inert image. It is never a camera or signing permission. */
internal class FrozenPreviewImage(
    val bitmap: Bitmap,
    val transform: Matrix,
    val bounds: Rect,
) : AutoCloseable {
    override fun close() { if (!bitmap.isRecycled) bitmap.recycle() }

    companion object {
        // One ARGB image <= 3.52 MiB, with no full-resolution temporary copy.
        const val MAX_PIXELS = 1280 * 720
        const val MAX_EDGE = 1280
        fun size(width: Int, height: Int): Pair<Int, Int>? {
            if (width <= 0 || height <= 0) return null
            val scale = min(1.0, min(MAX_EDGE.toDouble() / maxOf(width, height),
                sqrt(MAX_PIXELS.toDouble() / (width.toLong() * height))))
            val w = maxOf(1, (width * scale).toInt())
            val h = maxOf(1, (height * scale).toInt())
            return if (w.toLong() * h <= MAX_PIXELS) w to h else null
        }

        fun viewport(preview: View, root: ViewGroup): Rect? {
            if (!preview.isAttachedToWindow || preview.rootView !== root.rootView ||
                preview.width <= 0 || preview.height <= 0 || !preview.isShown) return null
            val visible = Rect()
            if (!preview.getGlobalVisibleRect(visible) || visible.width() != preview.width ||
                visible.height() != preview.height) return null
            val origin = IntArray(2); root.getLocationInWindow(origin)
            val location = IntArray(2); preview.getLocationInWindow(location)
            return Rect(location[0] - origin[0], location[1] - origin[1],
                location[0] - origin[0] + preview.width, location[1] - origin[1] + preview.height).takeIf {
                it.left >= 0 && it.top >= 0 && it.right <= root.width && it.bottom <= root.height
            }
        }

        fun capture(preview: PreviewView, root: ViewGroup): FrozenPreviewImage? {
            if (preview.implementationMode != PreviewView.ImplementationMode.COMPATIBLE ||
                preview.previewStreamState.value != PreviewView.StreamState.STREAMING) return null
            fun textures(view: View): List<TextureView> = when (view) {
                is TextureView -> listOf(view)
                is ViewGroup -> (0 until view.childCount).flatMap { textures(view.getChildAt(it)) }
                else -> emptyList()
            }
            val texture = textures(preview).singleOrNull() ?: return null
            return copyTexture(texture, preview, root)
        }

        /** Caller-owned, bounded destination avoids PreviewView's raw intermediate bitmap. */
        fun copyTexture(texture: TextureView, preview: View, root: ViewGroup): FrozenPreviewImage? {
            val bounds = viewport(preview, root) ?: return null
            if (!texture.isAvailable) return null
            val (w, h) = size(texture.width, texture.height) ?: return null
            val bitmap = try { createBitmap(w, h, Bitmap.Config.ARGB_8888) }
            catch (_: OutOfMemoryError) { return null }
            var owned = true
            try {
                bitmap.eraseColor(Color.TRANSPARENT)
                texture.getBitmap(bitmap)
                // A failed TextureView copy leaves the transparent destination unchanged.
                val nonempty = (0..2).any { y -> (0..2).any { x ->
                    Color.alpha(bitmap[(w - 1) * x / 2, (h - 1) * y / 2]) != 0
                } }
                if (!texture.isAvailable || !nonempty || viewport(preview, root) != bounds) return null
                val matrix = Matrix()
                texture.transformMatrixToGlobal(matrix)
                preview.transformMatrixToLocal(matrix)
                // Match CameraX's bitmap path: texture correction, then the native
                // child scale/translation into the clipped PreviewView viewport.
                matrix.preConcat(texture.getTransform(Matrix()))
                matrix.preScale(texture.width.toFloat() / w, texture.height.toFloat() / h)
                return FrozenPreviewImage(bitmap, matrix, bounds).also { owned = false }
            } catch (_: RuntimeException) {
                return null
            } catch (_: OutOfMemoryError) {
                return null
            } finally { if (owned) bitmap.recycle() }
        }
    }
}

/** A clipped native presentation below privacy covers, independent of old PlatformView disposal. */
internal class FrozenPreviewView(context: android.content.Context) : View(context) {
    private var image: FrozenPreviewImage? = null
    private val bounds = RectF()
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    private val clip = Path()
    init {
        isClickable = false
        isFocusable = false
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        importantForContentCapture = IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
        setWillNotDraw(false)
    }
    fun bind(image: FrozenPreviewImage) { check(this.image == null); this.image = image }
    fun conceal() { visibility = GONE; image = null }
    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val image = image ?: return
        if (image.bitmap.isRecycled) return
        clip.reset()
        val radius = NativeUiRadii.SURFACE * resources.displayMetrics.density
        bounds.set(0f, 0f, width.toFloat(), height.toFloat())
        clip.addRoundRect(bounds, radius, radius, Path.Direction.CW)
        canvas.withClip(clip) { drawBitmap(image.bitmap, image.transform, paint) }
    }
}

internal class AndroidFrozenPreviewHandoff(
    private val scheduler: VaultScheduler,
    private val root: () -> ViewGroup,
    private val currentRoot: (String) -> Any?,
    private val privacyCovered: () -> Boolean,
    private val failed: (String, String) -> Unit,
    private val capture: (PreviewView, ViewGroup) -> FrozenPreviewImage? = FrozenPreviewImage::capture,
) {
    private class Lease(val id: String, val handle: String, val generation: Long, val epoch: Long, val owner: Any) {
        var source: CameraAdmission? = null
        var image: FrozenPreviewImage? = null
        var view: FrozenPreviewView? = null
        var selected: String? = null
        var needsCamera = false
        var selectedAdmission: CameraAdmission? = null
        var timeout: AutoCloseable? = null
        var frameObserver: AutoCloseable? = null
        var layoutObserver: AutoCloseable? = null
    }
    private class Presented(
        val id: String, val source: CameraAdmission, val generation: Long, val selected: String,
        val selectedAdmission: CameraAdmission?, val epoch: Long, val owner: Any,
    )
    private var presented: Presented? = null
    private var epoch = 0L
    private var lease: Lease? = null
    val hasOwner get() = lease != null

    fun begin(id: String, handle: String, generation: Long): Boolean {
        scheduler.requireMain()
        if (lease != null || epoch == Long.MAX_VALUE || generation <= 0) return false
        val owner = currentRoot(id) ?: return false
        presented = null
        lease = Lease(id, handle, generation, ++epoch, owner)
        return true
    }

    fun freeze(admission: CameraAdmission, preview: PreviewView): Boolean {
        scheduler.requireMain()
        val current = lease?.takeIf { it.handle == admission.handle && it.source == null &&
            admission.purpose == CameraPurpose.UNIFIED && live(it) } ?: return false
        val host = root()
        val image = capture(preview, host) ?: return false
        if (!live(current) || lease !== current || privacyCovered()) { image.close(); return false }
        current.source = admission
        current.image = image
        try {
            val bounds = image.bounds
            val view = FrozenPreviewView(host.context).apply { bind(image) }
            current.view = view
            // Covers added later are normal siblings above this child, never a Window/ViewOverlay.
            host.addView(view, FrameLayout.LayoutParams(bounds.width(), bounds.height()).apply {
                leftMargin = bounds.left; topMargin = bounds.top
            })
            val initialWidth = host.width; val initialHeight = host.height
            val layout = View.OnLayoutChangeListener { _, l, t, r, b, _, _, _, _ ->
                if (lease === current && (r - l != initialWidth || b - t != initialHeight)) {
                    clear(current.id); failed(current.id, current.selected ?: current.handle)
                }
            }
            host.addOnLayoutChangeListener(layout)
            current.layoutObserver = AutoCloseable { host.removeOnLayoutChangeListener(layout) }
            // Reuses the existing finite camera-start budget, not a QR lifetime timer.
            current.timeout = scheduler.timeout(CAMERA_START_MILLISECONDS) {
                if (lease === current) {
                    clear(current.id)
                    failed(current.id, current.selected ?: current.handle)
                }
            }
            return true
        } catch (_: RuntimeException) { clear(current.id); return false }
    }

    fun associate(id: String, source: CameraAdmission, selected: String, needsCamera: Boolean): Boolean {
        scheduler.requireMain()
        val current = lease?.takeIf { it.id == id && it.source == source && it.selected == null &&
            it.image != null && it.view?.parent != null && live(it) } ?: return false
        if (unifiedIdentity(selected) == null || selected == current.handle) return false
        current.selected = selected
        current.needsCamera = needsCamera
        return true
    }

    fun observeSelected(admission: CameraAdmission, preview: PreviewView): Boolean {
        scheduler.requireMain()
        val current = lease?.takeIf { it.selected == admission.handle } ?: return true
        if (!current.needsCamera || current.selectedAdmission != null || !live(current) ||
            admission.purpose != CameraPurpose.SHARED_SPEND ||
            preview.implementationMode != PreviewView.ImplementationMode.COMPATIBLE) return false
        current.selectedAdmission = admission
        val state = preview.previewStreamState
        val observer = androidx.lifecycle.Observer<PreviewView.StreamState> { value ->
            if (lease === current && current.selectedAdmission == admission && live(current) &&
                value == PreviewView.StreamState.STREAMING) {
                if (FrozenPreviewImage.viewport(preview, root()) != current.image?.bounds) {
                    clear(current.id); failed(current.id, admission.handle)
                } else releasePresented(current)
            }
        }
        current.frameObserver = AutoCloseable { state.removeObserver(observer) }
        state.observeForever(observer)
        return true
    }

    /** Internal matching selected content/frame receipt; never a camera-stop witness. */
    fun contentPresented(id: String, selected: String): Boolean {
        scheduler.requireMain()
        val current = lease
        if (current == null) return presented?.let {
            it.id == id && it.selected == selected && it.epoch == epoch && it.generation > 0 &&
                it.source.purpose == CameraPurpose.UNIFIED && it.source.handle != selected &&
                (it.selectedAdmission == null || (it.selectedAdmission.handle == selected &&
                    it.selectedAdmission.purpose == CameraPurpose.SHARED_SPEND)) &&
                currentRoot(id) === it.owner && !privacyCovered()
        } == true
        if (current.id != id || current.selected != selected || current.needsCamera || !live(current)) return false
        return releasePresented(current)
    }

    fun cameraDisposed(admission: CameraAdmission) {
        scheduler.requireMain()
        val current = lease?.takeIf { it.selected == admission.handle &&
            (it.selectedAdmission == null || it.selectedAdmission == admission) } ?: return
        clear(current.id)
    }

    fun absent(id: String): Boolean {
        scheduler.requireMain()
        return lease?.id != id
    }

    /** Synchronous main-thread conceal/detach joins all image work before returning absence. */
    fun clear(id: String): Boolean {
        scheduler.requireMain()
        if (presented?.id == id) presented = null
        val current = lease?.takeIf { it.id == id } ?: return true
        current.view?.conceal()
        current.timeout?.close(); current.timeout = null
        current.frameObserver?.close(); current.frameObserver = null
        current.layoutObserver?.close(); current.layoutObserver = null
        val view = current.view
        (view?.parent as? ViewGroup)?.removeView(view)
        if (view?.parent != null) return false
        current.view = null
        root().invalidate()
        current.image?.close(); current.image = null
        if (lease === current) lease = null
        return true
    }

    fun clearAll(): Boolean {
        scheduler.requireMain()
        presented = null
        return lease?.let { clear(it.id) } ?: true
    }
    private fun releasePresented(current: Lease): Boolean {
        if (lease !== current || !live(current) || current.epoch != epoch) return false
        val receipt = Presented(current.id, checkNotNull(current.source), current.generation,
            checkNotNull(current.selected), current.selectedAdmission, current.epoch, current.owner)
        if (!clear(current.id) || !absent(current.id)) return false
        // First visible preview and committed content both establish exact image
        // absence. A later review ACK must still pass the native ready-owner gate.
        presented = receipt
        return true
    }
    private fun live(current: Lease) = !privacyCovered() && currentRoot(current.id) === current.owner

    companion object { const val CAMERA_START_MILLISECONDS = 10_000L }
}
