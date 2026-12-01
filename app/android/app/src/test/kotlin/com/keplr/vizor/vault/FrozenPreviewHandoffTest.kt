package com.keplr.vizor.vault

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Rect
import android.view.TextureView
import android.view.View
import android.widget.FrameLayout
import androidx.camera.view.PreviewView
import androidx.lifecycle.MutableLiveData
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** Real native view compositing; synthetic pixels, no camera, engine, device or JNI. */
@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class FrozenPreviewHandoffTest {
    private class Scheduler : VaultScheduler {
        val callbacks = mutableListOf<Pair<BooleanArray, () -> Unit>>()
        val budgets = mutableListOf<Long>()
        override fun now() = 0L
        override fun requireMain() = Unit
        override fun worker(body: () -> Unit) = body()
        override fun main(body: () -> Unit) = body()
        override fun timeout(milliseconds: Long, body: () -> Unit): AutoCloseable {
            budgets += milliseconds
            val closed = booleanArrayOf(false); callbacks += closed to body
            return AutoCloseable { closed[0] = true }
        }
        fun fire() { callbacks.toList().forEach { if (!it.first[0]) it.second() } }
    }
    private class Fixture {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        val root = FrameLayout(activity).apply { setBackgroundColor(Color.BLUE) }
        val scheduler = Scheduler()
        val id = "11".repeat(32)
        val neutral = "22".repeat(32)
        val selected = "33".repeat(32)
        val admission = CameraAdmission(1, 10, neutral, 5, CameraPurpose.UNIFIED)
        val next = CameraAdmission(2, 11, selected, 5, CameraPurpose.SHARED_SPEND)
        var owner: Any? = Any()
        var covered = false
        var nullCopy = false
        var copies = 0
        val images = mutableListOf<FrozenPreviewImage>()
        val failures = mutableListOf<String>()
        val helper = AndroidFrozenPreviewHandoff(scheduler, { root }, { if (it == id) owner else null },
            { covered }, { failedId, _ -> failures += failedId }, { _, _ ->
                copies++
                if (nullCopy) null else FrozenPreviewImage(Bitmap.createBitmap(80, 80, Bitmap.Config.ARGB_8888).apply {
                    eraseColor(Color.RED)
                }, Matrix(), Rect(30, 40, 110, 120)).also { images += it }
            })
        init { activity.setContentView(root); layout() }
        fun layout() { root.measure(View.MeasureSpec.makeMeasureSpec(200, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(300, View.MeasureSpec.EXACTLY)); root.layout(0, 0, 200, 300) }
        fun preview() = PreviewView(activity).apply { implementationMode = PreviewView.ImplementationMode.COMPATIBLE }
        fun freeze() { assertTrue(helper.begin(id, neutral, 1)); assertTrue(helper.freeze(admission, preview())); layout() }
        fun pixels(): Bitmap = Bitmap.createBitmap(200, 300, Bitmap.Config.ARGB_8888).also { root.draw(Canvas(it)) }
        fun streaming(preview: PreviewView) {
            (preview.previewStreamState as MutableLiveData<PreviewView.StreamState>).value = PreviewView.StreamState.STREAMING
        }
    }

    @Test fun allocationIsBoundedBeforeCopyEvenForHugeOrInvalidDimensions() {
        assertNull(FrozenPreviewImage.size(0, 2)); assertNull(FrozenPreviewImage.size(-2, 10))
        for ((width, height) in listOf(1920 to 1080, 1080 to 1920, Int.MAX_VALUE to Int.MAX_VALUE, 1 to Int.MAX_VALUE)) {
            val (w, h) = FrozenPreviewImage.size(width, height)!!
            assertTrue(w > 0 && h > 0 && w <= FrozenPreviewImage.MAX_EDGE && h <= FrozenPreviewImage.MAX_EDGE)
            assertTrue(w.toLong() * h <= FrozenPreviewImage.MAX_PIXELS)
        }
    }

    @Test fun nativeImageIsClippedToViewportAndPrivacyCoverDrawsAboveIt() {
        val f = Fixture(); f.freeze()
        assertEquals(1, f.copies)
        assertEquals(Color.RED, f.pixels().getPixel(70, 80))
        assertEquals(Color.BLUE, f.pixels().getPixel(5, 10))
        assertEquals(Color.BLUE, f.pixels().getPixel(70, 180))
        val imageView = f.root.getChildAt(0)
        assertFalse(imageView.isClickable)
        assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS, imageView.importantForAccessibility)
        f.root.addView(View(f.activity).apply { setBackgroundColor(Color.BLACK) }, FrameLayout.LayoutParams(200, 300))
        f.layout()
        assertEquals(Color.BLACK, f.pixels().getPixel(70, 80))
        assertTrue(f.helper.clearAll()); assertTrue(f.helper.absent(f.id))
        assertTrue(f.images.single().bitmap.isRecycled)
        assertEquals(1, f.root.childCount) // privacy cover survives exact image removal
    }

    @Test fun sourceDisposeCannotRemoveImageButExactContentReceiptDoesAndIsIdempotent() {
        val f = Fixture(); f.freeze()
        assertTrue(f.helper.associate(f.id, f.admission, f.selected, false))
        // The old PlatformView is not the image's parent/owner.
        assertEquals(1, f.root.childCount)
        assertFalse(f.helper.contentPresented(f.id, "44".repeat(32)))
        assertFalse(f.helper.absent(f.id))
        assertTrue(f.helper.contentPresented(f.id, f.selected))
        assertTrue(f.helper.absent(f.id)); assertEquals(0, f.root.childCount)
        assertTrue(f.helper.contentPresented(f.id, f.selected))
        f.owner = Any()
        assertFalse(f.helper.contentPresented(f.id, f.selected))
    }

    @Test fun noLeaseDoesNotInventSuccessAndOnlyOneSourceAndSelectedAssociationAreAdmitted() {
        val f = Fixture()
        assertFalse(f.helper.contentPresented(f.id, f.selected))
        f.freeze()
        assertFalse(f.helper.begin(f.id, f.neutral, 2))
        assertFalse(f.helper.freeze(f.admission, f.preview()))
        assertFalse(f.helper.associate(f.id, f.admission.copy(viewId = 90), f.selected, false))
        assertTrue(f.helper.associate(f.id, f.admission, f.selected, false))
        assertFalse(f.helper.associate(f.id, f.admission, f.selected, false))
        assertTrue(f.helper.clear(f.id)); assertFalse(f.helper.contentPresented(f.id, f.selected))
    }

    @Test fun firstVisibleSelectedFrameClearsOnlyItsMatchingLease() {
        val f = Fixture(); f.freeze()
        assertTrue(f.helper.associate(f.id, f.admission, f.selected, true))
        val selectedPreview = f.preview()
        f.root.addView(selectedPreview, FrameLayout.LayoutParams(80, 80).apply { leftMargin = 30; topMargin = 40 })
        f.layout()
        assertTrue(f.helper.observeSelected(f.next, selectedPreview))
        assertFalse(f.helper.absent(f.id))
        assertFalse(f.helper.contentPresented(f.id, f.selected))
        f.streaming(selectedPreview)
        assertTrue(f.helper.absent(f.id)); assertTrue(f.images.single().bitmap.isRecycled)
        assertTrue(f.failures.isEmpty())
        assertTrue(f.helper.contentPresented(f.id, f.selected))
        assertTrue(f.helper.contentPresented(f.id, f.selected))
        assertFalse(f.helper.contentPresented(f.id, "44".repeat(32)))
        f.owner = Any()
        assertFalse(f.helper.contentPresented(f.id, f.selected))
    }

    @Test fun staleFirstFrameAndOldTimeoutCannotTouchASuccessorImage() {
        val f = Fixture(); f.freeze()
        assertTrue(f.helper.associate(f.id, f.admission, f.selected, true))
        val oldPreview = f.preview()
        f.root.addView(oldPreview, FrameLayout.LayoutParams(80, 80).apply { leftMargin = 30; topMargin = 40 })
        f.layout(); assertTrue(f.helper.observeSelected(f.next, oldPreview))
        assertTrue(f.helper.clearAll())
        val staleTimeout = f.scheduler.callbacks.first().second
        assertTrue(f.helper.begin(f.id, f.neutral, 2)); assertTrue(f.helper.freeze(f.admission.copy(token = 9), f.preview()))
        f.layout(); f.streaming(oldPreview); staleTimeout()
        assertFalse(f.helper.absent(f.id)); assertFalse(f.images.last().bitmap.isRecycled)
        assertTrue(f.failures.isEmpty())
        assertTrue(f.helper.clearAll())
    }

    @Test fun nullCopyCannotBecomeAContinuityReceipt() {
        val f = Fixture(); f.nullCopy = true
        assertTrue(f.helper.begin(f.id, f.neutral, 1))
        assertFalse(f.helper.freeze(f.admission, f.preview()))
        assertEquals(0, f.root.childCount)
        assertFalse(f.helper.associate(f.id, f.admission, f.selected, false))
        assertTrue(f.helper.clearAll())
    }

    @Test fun finiteUnrenewedStartBudgetConcealsBeforeFailureAndNeverClaimsReadiness() {
        val f = Fixture(); f.freeze()
        assertTrue(f.helper.associate(f.id, f.admission, f.selected, true))
        assertEquals(listOf(10_000L), f.scheduler.budgets)
        f.scheduler.fire()
        assertTrue(f.helper.absent(f.id)); assertEquals(0, f.root.childCount)
        assertTrue(f.images.single().bitmap.isRecycled); assertEquals(listOf(f.id), f.failures)
        assertFalse(f.helper.contentPresented(f.id, f.selected))
    }

    @Test fun rootResizeInvalidatesPixelsAndPhysicalOwnerReplacementCannotUseOldReceipt() {
        val f = Fixture(); f.freeze()
        f.root.layout(0, 0, 300, 200)
        assertTrue(f.helper.absent(f.id)); assertEquals(listOf(f.id), f.failures)
        assertFalse(f.helper.contentPresented(f.id, f.selected))
    }

    @Test fun copyUsesCallerBoundedBitmapAndRejectsUnchangedTransparentOutput() {
        val f = Fixture()
        var destination: Bitmap? = null
        val texture = object : TextureView(f.activity) {
            override fun isAvailable() = true
            override fun getBitmap(bitmap: Bitmap): Bitmap {
                destination = bitmap
                bitmap.eraseColor(Color.GREEN)
                return bitmap
            }
        }
        f.root.addView(texture, FrameLayout.LayoutParams(180, 140).apply { leftMargin = 10; topMargin = 20 })
        f.layout()
        val copied = FrozenPreviewImage.copyTexture(texture, texture, f.root)!!
        assertSame(destination, copied.bitmap)
        assertEquals(Color.GREEN, copied.bitmap.getPixel(30, 30))
        assertEquals(Rect(10, 20, 190, 160), copied.bounds)
        copied.close()
        val empty = object : TextureView(f.activity) {
            override fun isAvailable() = true
            override fun getBitmap(bitmap: Bitmap) = bitmap
        }
        f.root.removeAllViews(); f.root.addView(empty, FrameLayout.LayoutParams(80, 80)); f.layout()
        assertNull(FrozenPreviewImage.copyTexture(empty, empty, f.root))
    }

    @Test fun temporaryCoverAndAllTerminalSeamsClearEveryNativePixelWithoutRevival() {
        for (seam in listOf("cancel", "background", "screen-off", "cover", "exit", "replacement", "lost-reply")) {
            val f = Fixture(); f.freeze()
            assertTrue(seam, f.helper.associate(f.id, f.admission, f.selected, false))
            f.covered = true
            assertTrue(seam, f.helper.clearAll())
            assertTrue(seam, f.helper.absent(f.id)); assertEquals(seam, 0, f.root.childCount)
            assertTrue(seam, f.images.single().bitmap.isRecycled)
            f.covered = false
            assertFalse(seam, f.helper.contentPresented(f.id, f.selected))
            f.scheduler.fire(); assertTrue(seam, f.failures.isEmpty())
        }
    }
    @Test fun sourceDisposePreservesFreezeButSelectedDisposeConcealsSynchronously() {
        val f = Fixture(); f.freeze()
        f.helper.cameraDisposed(f.admission)
        assertFalse(f.helper.absent(f.id))
        assertTrue(f.helper.associate(f.id, f.admission, f.selected, true))
        f.helper.cameraDisposed(f.admission)
        assertFalse(f.helper.absent(f.id))
        f.helper.cameraDisposed(f.next)
        assertTrue(f.helper.absent(f.id)); assertEquals(0, f.root.childCount)
        assertTrue(f.images.single().bitmap.isRecycled)
    }

    @Test fun nativeTextureCorrectionAndChildTransformAreBothPreservedByBoundedCopy() {
        val f = Fixture()
        val preview = FrameLayout(f.activity)
        f.root.addView(preview, FrameLayout.LayoutParams(80, 80).apply { leftMargin = 10; topMargin = 20 })
        val texture = object : TextureView(f.activity) {
            override fun isAvailable() = true
            override fun getBitmap(bitmap: Bitmap): Bitmap { bitmap.eraseColor(Color.GREEN); return bitmap }
            override fun getTransform(transform: Matrix?): Matrix = (transform ?: Matrix()).apply { setRotate(90f, 40f, 40f) }
        }
        preview.addView(texture, FrameLayout.LayoutParams(80, 80))
        texture.pivotX = 0f; texture.pivotY = 0f
        texture.scaleX = 2f; texture.scaleY = 2f
        texture.translationX = -20f; texture.translationY = -20f
        f.layout()
        val image = FrozenPreviewImage.copyTexture(texture, preview, f.root)!!
        val expected = floatArrayOf(140f, -20f, 140f, 140f)
        val actual = floatArrayOf(0f, 0f, 80f, 0f)
        image.transform.mapPoints(actual)
        assertArrayEquals(expected, actual, .01f)
        image.close()
    }

    @Test fun streamingAbsenceReceiptCannotBeReusedForANewPresentationEpoch() {
        val f = Fixture(); f.freeze()
        assertTrue(f.helper.associate(f.id, f.admission, f.selected, true))
        val preview = f.preview()
        f.root.addView(preview, FrameLayout.LayoutParams(80, 80).apply { leftMargin = 30; topMargin = 40 })
        f.layout(); assertTrue(f.helper.observeSelected(f.next, preview)); f.streaming(preview)
        assertTrue(f.helper.contentPresented(f.id, f.selected))
        assertTrue(f.helper.begin(f.id, f.neutral, 2))
        assertFalse(f.helper.contentPresented(f.id, f.selected))
        assertTrue(f.helper.freeze(f.admission.copy(token = 7), f.preview()))
        assertFalse(f.helper.contentPresented(f.id, f.selected))
        assertFalse(f.helper.absent(f.id))
        assertTrue(f.helper.clearAll())
    }

}
