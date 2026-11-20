package com.keplr.vizor.vault

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.Canvas
import android.view.View
import android.widget.FrameLayout
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.Shadows.shadowOf
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class E2ERasterPreviewTest {
    @Test fun publicRasterExercisesNormalBoundedNativeCopyWithoutClaimingACameraFrame() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        val root = FrameLayout(activity); activity.setContentView(root)
        val evidence = E2EPreviewHandoffEvidence()
        val admission = CameraAdmission(1, 10, "22".repeat(32), 5, CameraPurpose.UNIFIED)
        val preview = E2ERasterPreview(activity, admission, evidence)
        root.addView(preview.view, FrameLayout.LayoutParams(80, 80))
        root.measure(View.MeasureSpec.makeMeasureSpec(200, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(300, View.MeasureSpec.EXACTLY)); root.layout(0, 0, 200, 300)
        assertNull(FrozenPreviewImage.capture(preview.view, root))
        var delivered = 0; preview.whenSyntheticPresented { delivered++ }
        root.draw(Canvas(Bitmap.createBitmap(200, 300, Bitmap.Config.ARGB_8888)))
        shadowOf(android.os.Looper.getMainLooper()).idle()
        assertEquals(1, delivered)
        val image = FrozenPreviewImage.capture(preview.view, root)!!
        assertEquals(80, image.bitmap.width); assertEquals(80, image.bitmap.height)
        image.close()
        preview.closeSynthetic()
        assertNull(FrozenPreviewImage.capture(preview.view, root))
        val receipt = evidence.snapshot()
        assertFalse(receipt.getBoolean("sensorExercised")); assertFalse(receipt.getBoolean("opticalEvidence"))
        assertFalse(receipt.getBoolean("cameraXStreamingEvidence")); assertFalse(receipt.getBoolean("physicalClosedEvidence"))
        assertEquals(3, receipt.getJSONArray("events").length())
    }

    @Test fun closingBeforePostedDrawWitnessCannotReviveTheOldView() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        val root = FrameLayout(activity); activity.setContentView(root)
        val evidence = E2EPreviewHandoffEvidence()
        val preview = E2ERasterPreview(activity, CameraAdmission(1, 10, "22".repeat(32), 5, CameraPurpose.UNIFIED), evidence)
        root.addView(preview.view, FrameLayout.LayoutParams(80, 80))
        root.measure(View.MeasureSpec.makeMeasureSpec(200, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(300, View.MeasureSpec.EXACTLY)); root.layout(0, 0, 200, 300)
        var delivered = 0; preview.whenSyntheticPresented { delivered++ }
        root.draw(Canvas(Bitmap.createBitmap(200, 300, Bitmap.Config.ARGB_8888)))
        preview.closeSynthetic()
        shadowOf(android.os.Looper.getMainLooper()).idle()
        assertEquals(0, delivered); assertNull(FrozenPreviewImage.capture(preview.view, root))
    }
}
