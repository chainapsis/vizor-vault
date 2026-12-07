package com.keplr.vizor.vault

import android.app.Activity
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Insets
import android.os.Build
import android.os.Looper
import android.os.SystemClock
import android.text.InputType
import android.text.method.PasswordTransformationMethod
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.view.ViewGroup
import android.view.ViewTreeObserver
import android.view.WindowInsets
import android.view.accessibility.AccessibilityNodeInfo
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.ImageButton
import android.widget.LinearLayout
import android.widget.NumberPicker
import android.widget.ScrollView
import android.widget.TextView
import java.io.File
import java.lang.reflect.Proxy
import java.time.YearMonth
import java.util.Locale
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import javax.crypto.Cipher
import kotlin.math.roundToInt
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowDialog

/** Real native input views with public synthetic dictionary data; no JNI, auth or device. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [30, 35])
class RecoveryInputPresentationTest {
    class EditingActivity : Activity() {
        override fun hasWindowFocus() = true
    }
    private val errorCopy = "Type a full word, or choose a suggestion."

    @org.robolectric.annotation.GraphicsMode(org.robolectric.annotation.GraphicsMode.Mode.NATIVE)
    @Test fun nativeWindowStyleRestoresFlutterChromeWithoutChangingWindowFlags() {
        for (dark in listOf(false, true)) {
            val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
            val activity = controller.get()
            @Suppress("DEPRECATION")
            activity.resources.updateConfiguration(Configuration(activity.resources.configuration).apply {
                uiMode = (uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or
                    if (dark) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO
            }, activity.resources.displayMetrics)
            val root = FrameLayout(activity)
            activity.setContentView(root)
            val window = activity.window
            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE or WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            window.statusBarColor = Color.rgb(45, 67, 89)
            window.isStatusBarContrastEnforced = true
            val insets = requireNotNull(window.insetsController)
            val light = android.view.WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS
            val navigation = android.view.WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS
            insets.setSystemBarsAppearance(navigation, light or navigation)
            val originalColor = window.statusBarColor
            val originalAppearance = insets.systemBarsAppearance
            val originalFlags = window.attributes.flags
            val surface = FrameLayout(AppAppearance.themedContext(activity))
            nativeVizorWindowStyle(surface, activity)
            try {
                root.addView(surface)
                assertTrue(surface.isAttachedToWindow)
                assertEquals(Color.TRANSPARENT, window.statusBarColor)
                assertFalse(window.isStatusBarContrastEnforced)
                assertEquals(if (dark) 0 else light, insets.systemBarsAppearance and light)
                assertEquals(originalAppearance and navigation, insets.systemBarsAppearance and navigation)
                assertEquals(originalFlags, window.attributes.flags)
                root.removeView(surface)
                assertEquals(originalColor, window.statusBarColor)
                assertTrue(window.isStatusBarContrastEnforced)
                assertEquals(originalAppearance, insets.systemBarsAppearance)
                assertEquals(originalFlags, window.attributes.flags)
            } finally { controller.pause().stop().destroy() }
        }
    }

    @Suppress("DEPRECATION")
    @Test fun mountedPrivacyCoversFollowSystemAppearanceInPlace() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        activity.window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        val root = FrameLayout(activity)
        activity.setContentView(root)
        fun night(value: Int) {
            activity.resources.updateConfiguration(Configuration(activity.resources.configuration).apply {
                uiMode = (uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or value
            }, activity.resources.displayMetrics)
        }
        night(Configuration.UI_MODE_NIGHT_NO)
        val cover = nativeVizorPrivacyCover(activity)
        root.addView(cover, ViewGroup.LayoutParams(-1, -1))
        addNativeVizorCoverMark(cover)
        val mark = cover.getChildAt(0)
        val flags = activity.window.attributes.flags
        val coverIdentity = System.identityHashCode(cover)
        try {
                for ((mode, colors) in listOf(
                    Configuration.UI_MODE_NIGHT_YES to ("#1B1F1F" to "#FFFFFF"),
                    Configuration.UI_MODE_NIGHT_NO to ("#F7F7F7" to "#141818"),
                )) {
                    night(mode)
                    refreshNativeAppearanceTree(root)
                    val background = (cover.background as android.graphics.drawable.ColorDrawable).color
                    assertEquals(Color.parseColor(colors.first), background)
                    assertEquals(255, Color.alpha(background))
                    assertEquals(1f, cover.alpha)
                    assertTrue(cover.isClickable)
                    assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS,
                        cover.importantForAccessibility)
                    assertEquals(flags, activity.window.attributes.flags)
                    assertEquals(coverIdentity, System.identityHashCode(cover))
                    assertSame(root, cover.parent)
                    assertSame(mark, cover.getChildAt(0))
                }
        } finally {
            root.removeView(cover)
            controller.pause().stop().destroy()
        }
    }

    @Suppress("DEPRECATION")
    @Config(shadows = [LockTestDictionaryBridge::class])
    @Test fun publicNativeBodyRolesKeepEveryScaledLineBoxAfterCopyUpdates() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = controller.get()
        val fonts = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java).invoke(activity.assets, fonts.absolutePath) as Int) != 0)
        try {
            for (scale in listOf(1f, 2f)) {
                activity.resources.updateConfiguration(Configuration(activity.resources.configuration).apply { fontScale = scale }, activity.resources.displayMetrics)
                for ((size, leading) in listOf(15f to 22f, 14f to 21f, 14f to 20f)) {
                    val label = NativeVizorText(activity, size, leading).apply {
                        layoutParams = FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
                        typeface = android.graphics.Typeface.createFromAsset(activity.assets, "flutter_assets/assets/fonts/Geist-Regular.ttf")
                    }
                    for (copy in listOf("First line\nSecond line", "Updated copy\nStill two lines")) {
                        label.text = copy
                        label.measure(View.MeasureSpec.makeMeasureSpec(390, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED))
                        label.layout(0, 0, label.measuredWidth, label.measuredHeight)
                        val expected = kotlin.math.round(android.util.TypedValue.applyDimension(android.util.TypedValue.COMPLEX_UNIT_SP, leading, activity.resources.displayMetrics)).toInt()
                        assertEquals(2, label.lineCount)
                        assertEquals("SDK=${android.os.Build.VERSION.SDK_INT} scale=$scale size=$size leading=$leading span=$expected lines=${(0 until label.lineCount).map { label.layout.getLineBottom(it) - label.layout.getLineTop(it) }} paint=${label.paint.fontMetricsInt}", expected * 2, label.height)
                        for (line in 0 until label.lineCount) assertEquals(expected, label.layout.getLineBottom(line) - label.layout.getLineTop(line))
                        assertEquals(copy, label.text.toString())
                    }
                }
            }
        } finally { controller.pause().stop().destroy(); check(fonts.delete()) }
    }

    @Test fun filledNativeGlyphsKeepExistingPublicPresentationAndCloseAction() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        val context = controller.get()
        val ink = Color.parseColor("#007F49")
        val density = context.resources.displayMetrics.density
        fun dp(value: Int) = (value * density).toInt()
        try {
            val glyph = nativeVizorGlyph(context, NativeVizorGlyph.SHIELD, ink, circled = true)
            assertEquals(R.drawable.vault_icon_shield, shadowOf(glyph.drawable).createdFromResId)
            assertEquals(ink, glyph.imageTintList!!.defaultColor)
            assertEquals(dp(24), glyph.drawable.intrinsicWidth)
            assertEquals(dp(24), glyph.drawable.intrinsicHeight)
            assertEquals(dp(18), glyph.paddingLeft)
            assertFalse(glyph.isSaveEnabled)
            assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO, glyph.importantForAccessibility)
            var closed = 0
            val close = nativeSecretWordClose(context, "Close", Color.WHITE, ink) { closed++ }
            assertEquals(dp(22), close.drawable.intrinsicWidth)
            assertEquals(dp(22), close.drawable.intrinsicHeight)
            assertEquals(dp(11), close.paddingLeft)
            assertEquals(ink, close.imageTintList!!.defaultColor)
            assertEquals("Close", close.contentDescription)
            assertEquals(R.id.vault_native_phrase_close, close.id)
            assertFalse(close.isSaveEnabled)
            assertTrue(close.filterTouchesWhenObscured)
            close.performClick()
            assertEquals(1, closed)
        } finally { controller.pause().stop().destroy() }
    }

    @Test fun publicSerifTitlesUseTheBoardLineBoxesWithoutClipping() = checkTitleLeading(1f)
    @Test fun largeSerifTitlesKeepWordFitAndScaledLeadingWithoutClipping() = checkTitleLeading(2f)

    @org.robolectric.annotation.GraphicsMode(org.robolectric.annotation.GraphicsMode.Mode.NATIVE)
    @Test fun primaryButtonUsesTheSpecifiedSolidPressedFill() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = controller.get()
        try {
            val background = nativeVizorPrimaryBackground(activity)
            background.state = intArrayOf(android.R.attr.state_enabled)
            assertEquals(Color.parseColor("#2E3232"), drawableFill(background))
            background.state = intArrayOf(android.R.attr.state_enabled, android.R.attr.state_pressed)
            assertEquals(Color.parseColor("#862D4E"), drawableFill(background))
            val text = nativeVizorPrimaryText(activity)
            assertEquals(
                Color.parseColor("#F7F7F7"),
                text.getColorForState(
                    intArrayOf(android.R.attr.state_enabled, android.R.attr.state_pressed),
                    Color.TRANSPARENT,
                ),
            )
        } finally {
            controller.pause().stop().destroy()
        }
    }

    @Test fun statusTitleCapLeavesContentHeaderBodyAndButtonsAtSystemScale() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = controller.get()
        val fonts = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java).invoke(activity.assets, fonts.absolutePath) as Int) != 0)
        try {
            for (scale in listOf(1f, 1.3f, 1.5005f, 2f, 3f)) {
                activity.resources.updateConfiguration(Configuration(activity.resources.configuration).apply { fontScale = scale }, activity.resources.displayMetrics)
                fun platformSp(size: Float) = android.util.TypedValue.applyDimension(android.util.TypedValue.COMPLEX_UNIT_SP, size, activity.resources.displayMetrics)
                fun measureTitle(size: Float, role: NativeVizorTitleRole = NativeVizorTitleRole.STANDARD) = NativeVizorTitle(activity, size, role).apply {
                    text = "Ready"; typeface = NativeVizorStyle(activity).title
                    measure(View.MeasureSpec.makeMeasureSpec(1000, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED))
                    layout(0, 0, measuredWidth, measuredHeight)
                }
                val status = measureTitle(28f, NativeVizorTitleRole.STATUS)
                // Android35 nonlinear SP can already be below42px at fontScale2;
                // the cap must never enlarge the platform's requested text.
                val expectedStatus = platformSp(28f).coerceAtMost(42f * activity.resources.displayMetrics.density)
                assertEquals(expectedStatus, status.textSize, 0.1f)
                assertTrue(status.textSize <= 42f * activity.resources.displayMetrics.density)
                assertEquals(platformSp(28f), measureTitle(28f).textSize, 0.1f)
                assertEquals(platformSp(24f), measureTitle(24f).textSize, 0.1f)
                assertEquals(platformSp(15f), NativeVizorText(activity, 15f, 22f).textSize, 0.1f)
                assertEquals(platformSp(16f), Button(activity).apply { textSize = 16f }.textSize, 0.1f)
                assertEquals("Ready", status.text.toString())
            }
        } finally { controller.pause().stop().destroy(); check(fonts.delete()) }
    }

    @org.robolectric.annotation.GraphicsMode(org.robolectric.annotation.GraphicsMode.Mode.NATIVE)
    @Test fun statusTitleCapPreservesWordBoundariesAndLineBoxesAtCompactWidth() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = controller.get()
        val fonts = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java).invoke(activity.assets, fonts.absolutePath) as Int) != 0)
        activity.resources.updateConfiguration(Configuration(activity.resources.configuration).apply { fontScale = 2f }, activity.resources.displayMetrics)
        try {
            val copy = "Protecting your vault"
            val title = NativeVizorTitle(activity, 28f, NativeVizorTitleRole.STATUS).apply {
                text = copy; typeface = NativeVizorStyle(activity).title
            }
            title.measure(View.MeasureSpec.makeMeasureSpec(288, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED))
            title.layout(0, 0, title.measuredWidth, title.measuredHeight)
            assertTrue(title.textSize <= 42f * activity.resources.displayMetrics.density)
            // The320dp compact product viewport has16dp content insets.
            // Native hinting rounds advance widths to pixels; the actual line
            // boundaries below must still preserve every complete word.
            assertTrue(title.paint.measureText("Protecting") <= title.width + 1f)
            assertEquals(android.text.Layout.BREAK_STRATEGY_BALANCED, title.breakStrategy)
            assertEquals(android.text.Layout.HYPHENATION_FREQUENCY_NONE, title.hyphenationFrequency)
            assertEquals("lnum", title.fontFeatureSettings)
            val leading = kotlin.math.round(title.textSize * 32f / 28f).toInt()
            for (line in 0 until title.lineCount) {
                assertEquals(leading, title.layout.getLineBottom(line) - title.layout.getLineTop(line))
                val end = title.layout.getLineEnd(line)
                assertTrue(end == copy.length || copy[end - 1].isWhitespace() || copy[end].isWhitespace())
                assertEquals(0, title.layout.getEllipsisCount(line))
            }
            assertEquals(copy, title.text.toString())
        } finally { controller.pause().stop().destroy(); check(fonts.delete()) }
    }

    private fun checkTitleLeading(scale: Float) {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = controller.get()
        val fonts = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
            .invoke(activity.assets, fonts.absolutePath) as Int) != 0)
        activity.resources.updateConfiguration(Configuration(activity.resources.configuration).apply {
            fontScale = scale
        }, activity.resources.displayMetrics)
        try {
            for ((size, copy) in listOf(24f to "Enter your secret passphrase", 28f to "Write down your recovery words")) {
                val title = NativeVizorTitle(activity, size).apply {
                    typeface = NativeVizorStyle(activity).title
                    text = copy
                }
                title.measure(View.MeasureSpec.makeMeasureSpec(if (scale == 1f) 358 else 288, View.MeasureSpec.EXACTLY),
                    View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED))
                title.layout(0, 0, title.measuredWidth, title.measuredHeight)
                val expected = kotlin.math.round(title.textSize * (size + 4f) / size).toInt()
                // TextView.getLineHeight reports font metrics, not paragraph spans.
                assertEquals(expected * title.lineCount, title.height)
                for (line in 0 until title.lineCount) {
                    val layout = title.layout
                    assertEquals(expected, layout.getLineBottom(line) - layout.getLineTop(line))
                    val ink = android.graphics.Rect()
                    title.paint.getTextBounds(copy, layout.getLineStart(line), layout.getLineEnd(line), ink)
                    assertTrue("Title ink must remain above the line bottom", layout.getLineBaseline(line) + ink.bottom <= layout.getLineBottom(line))
                    assertTrue("Title ink must remain below the line top", layout.getLineBaseline(line) + ink.top >= layout.getLineTop(line))
                    assertEquals(0, layout.getEllipsisCount(line))
                }
                assertEquals(android.text.Layout.BREAK_STRATEGY_BALANCED, title.breakStrategy)
                assertEquals(android.text.Layout.HYPHENATION_FREQUENCY_NONE, title.hyphenationFrequency)
                assertEquals(copy, title.text.toString())
            }
        } finally {
            controller.pause().stop().destroy()
            check(fonts.delete())
        }
    }

    @Test fun passphraseOverlayUsesAlignedCopySurfaceAndPrivateFields() = checkPassphrasePresentation(false)
    @Test fun passphraseOverlayKeepsPrivateFieldsAndHintsInDarkAppearance() = checkPassphrasePresentation(true)

    private fun checkPassphrasePresentation(dark: Boolean) {
        val activityController = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = activityController.get()
        val fontAssets = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
            .invoke(activity.assets, fontAssets.absolutePath) as Int) != 0)
        @Suppress("DEPRECATION")
        activity.resources.updateConfiguration(
            Configuration(activity.resources.configuration).apply {
                fontScale = 2f
                uiMode = (uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or
                    if (dark) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO
            },
            activity.resources.displayMetrics,
        )
        var completions = 0
        val coordinator = AndroidVaultCoordinator({ error("No protected storage") }, AndroidRustAdmission(),
            RoundScheduler(), Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                arrayOf(VaultNativeSessions::class.java)) { _, _, _ -> error("No native session") } as VaultNativeSessions,
            { error("No custody owner") }, {})
        val overlay = AndroidPassphraseOverlay(activity, "presentation", coordinator, { true }) { completions++ }
        activity.setContentView(overlay)
        try {
            val warning = overlay.findViewWithTag<View>(R.string.native_passphrase_space_warning)
            val announcements = mutableListOf<String>()
            val manager = activity.getSystemService(android.view.accessibility.AccessibilityManager::class.java)
            shadowOf(manager).setEnabled(true)
            (warning.parent as ViewGroup).accessibilityDelegate = object : View.AccessibilityDelegate() {
                override fun onRequestSendAccessibilityEvent(host: ViewGroup, child: View,
                    event: android.view.accessibility.AccessibilityEvent): Boolean {
                    if (event.eventType == android.view.accessibility.AccessibilityEvent.TYPE_ANNOUNCEMENT) {
                        announcements.add(event.text.joinToString(""))
                    }
                    return false
                }
            }
            settle(overlay, width = 320, height = 568)
            overlay.dispatchApplyWindowInsets(
                WindowInsets.Builder()
                    .setInsets(WindowInsets.Type.systemBars(), Insets.of(0, 24, 0, 32))
                    .setInsets(WindowInsets.Type.ime(), Insets.of(0, 0, 0, 160))
                    .build(),
            )
            measureAndLayout(overlay, width = 320, height = 568)
            val heading = descendants(overlay).filterIsInstance<TextView>()
                .single { it.isAccessibilityHeading && it.text.toString() == activity.getString(R.string.native_passphrase_title) }
            assertTrue(heading is NativeVizorText)
            assertEquals(Gravity.CENTER, heading.gravity)
            assertEquals("Open hidden vault", heading.text.toString())
            assertEquals(Int.MAX_VALUE, heading.maxLines)
            assertNull(heading.ellipsize)
            assertFalse(descendants(overlay).filterIsInstance<TextView>().any {
                it.text.toString() == "Any extra word opens a vault. A typo opens an empty one."
            })
            val introduction = descendants(overlay).filterIsInstance<TextView>().single {
                it.text.toString() == "Your 24 words plus an extra word open a hidden vault. The extra word isn't stored, and a typo opens an empty vault."
            }
            assertEquals(Gravity.CENTER, introduction.gravity)
            val fields = descendants(overlay).filterIsInstance<EditText>()
            assertEquals(View.GONE, warning.visibility)
            fields[0].setText(" alpha")
            assertEquals(View.VISIBLE, warning.visibility)
            fields[0].append(" beta ")
            fields[1].setText("different ")
            assertEquals(1, announcements.size)
            assertEquals(activity.getString(R.string.native_passphrase_space_warning), announcements.single())
            fields[0].setText("alpha beta")
            assertEquals(View.GONE, warning.visibility)
            fields[0].setText("alpha\u3000")
            assertEquals(View.VISIBLE, warning.visibility)
            assertEquals(2, announcements.size)
            fields.forEach { it.editableText.clear() }
            assertEquals(View.GONE, warning.visibility)
            assertEquals(listOf("Extra word", "Confirm extra word"), fields.map {
                ((it.parent as ViewGroup).getChildAt(0) as TextView).text.toString()
            })
            assertEquals(listOf("Extra word", "Enter it again"), fields.map { it.hint.toString() })
            assertEquals(listOf("Extra word", "Confirm extra word"), fields.map { it.contentDescription.toString() })
            assertEquals(28, (fields[0].parent as View).top - introduction.bottom)
            assertEquals(12, (fields[1].parent as View).top - (fields[0].parent as View).bottom)
            fields.forEach { field ->
                val label = (field.parent as ViewGroup).getChildAt(0) as NativeVizorText
                assertEquals(field.id, label.labelFor)
                assertEquals(21f, label.lineBoxSp, 0f)
                val purpose = field.contentDescription
                field.setText("public-test-input")
                val accessibility = field.createAccessibilityNodeInfo()
                assertNull(accessibility.text)
                assertEquals(purpose, accessibility.contentDescription)
                assertEquals(purpose, accessibility.hintText)
                assertTrue(accessibility.isPassword)
                field.editableText.clear()
                assertTrue(field.inputType and InputType.TYPE_TEXT_VARIATION_PASSWORD != 0)
                assertTrue(field.inputType and InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS != 0)
                assertTrue(field.imeOptions and EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING != 0)
                assertTrue(field.transformationMethod is PasswordTransformationMethod)
                assertEquals(1, field.maxLines)
                assertFalse(field.isSaveEnabled)
                assertEquals(View.IMPORTANT_FOR_AUTOFILL_NO, field.importantForAutofill)
                assertEquals(View.IMPORTANT_FOR_CONTENT_CAPTURE_NO, field.importantForContentCapture)
                assertNotNull(field.background)
                assertEquals(TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, 17f,
                    activity.resources.displayMetrics), field.textSize, 0.01f)
                val card = field.parent as LinearLayout
                assertEquals(16, card.paddingLeft)
                assertEquals(10, card.paddingTop)
                assertEquals(8, card.paddingRight)
                assertEquals(8, card.paddingBottom)
                assertTrue(card.measuredWidth > 0 && card.measuredHeight > 0)
                val pixels = android.graphics.Bitmap.createBitmap(card.measuredWidth,
                    card.measuredHeight, android.graphics.Bitmap.Config.ARGB_8888)
                try { card.draw(android.graphics.Canvas(pixels)) } finally { pixels.recycle() }
                val outline = android.graphics.Outline()
                card.background.getOutline(outline)
                assertEquals(16f, outline.radius, 0.01f)
                assertTrue(card.background.isStateful)
            }
            val buttons = descendants(overlay).filterIsInstance<Button>()
            val submit = buttons.single { it.text.toString() == "Open" }
            val cancel = overlay.findViewById<ImageButton>(R.id.vault_native_passphrase_cancel)
            assertEquals("Cancel", cancel.contentDescription)
            val dock = submit.parent.parent as LinearLayout
            val header = cancel.parent as FrameLayout
            val scroll = descendants(overlay).filterIsInstance<ScrollView>().single()
            val scrollParams = scroll.layoutParams as LinearLayout.LayoutParams
            assertSame(scroll.parent, header.parent)
            assertTrue(header.bottom <= scroll.top)
            assertTrue(cancel.right <= header.width / 2)
            assertEquals(48, cancel.height)
            assertSame(scroll.parent, dock.parent)
            assertFalse(descendants(scroll).contains(submit))
            assertFalse(descendants(scroll).contains(cancel))
            assertEquals(View.OVER_SCROLL_IF_CONTENT_SCROLLS, scroll.overScrollMode)
            assertEquals(0, scrollParams.height)
            assertEquals(1f, scrollParams.weight)
            assertTrue(scroll.bottom <= dock.top)
            assertTrue(dock.bottom <= overlay.height - overlay.paddingBottom)
            assertEquals(160, overlay.paddingBottom)
            assertEquals(1, dock.childCount)
            val status = overlay.findViewById<TextView>(R.id.vault_native_passphrase_status)
            val directSubmit = AndroidPassphraseOverlay::class.java.getDeclaredMethod("submit").apply { isAccessible = true }
            assertFalse(submit.isEnabled)
            directSubmit.invoke(overlay)
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals("Enter an extra word.", status.text.toString())
            assertEquals(22f, (status as NativeVizorText).lineBoxSp, 0f)
            assertEquals(0f, status.letterSpacing, 0.000001f)
            val statusSlot = status.parent as FrameLayout
            assertEquals(0, statusSlot.minimumHeight)
            assertEquals(12, (statusSlot.layoutParams as LinearLayout.LayoutParams).topMargin)
            assertEquals(0, (status.layoutParams as FrameLayout.LayoutParams).marginStart)
            val showStatus = AndroidPassphraseOverlay::class.java.getDeclaredMethod("showStatus",
                String::class.java, Boolean::class.javaPrimitiveType, Boolean::class.javaPrimitiveType).apply { isAccessible = true }
            showStatus.invoke(overlay, activity.getString(R.string.native_passphrase_mismatch), true, true)
            assertEquals(22f, status.lineBoxSp, 0f)
            assertEquals(34, statusSlot.minimumHeight)
            assertEquals(0, (statusSlot.layoutParams as LinearLayout.LayoutParams).topMargin)
            assertEquals(4, (status.layoutParams as FrameLayout.LayoutParams).marginStart)
            showStatus.invoke(overlay, activity.getString(R.string.native_passphrase_required), true, false)
            assertEquals(22f, status.lineBoxSp, 0f)
            assertEquals(0, statusSlot.minimumHeight)
            assertEquals(12, (statusSlot.layoutParams as LinearLayout.LayoutParams).topMargin)
            assertEquals(0, (status.layoutParams as FrameLayout.LayoutParams).marginStart)
            assertNull(status.background)
            assertNotNull(status.compoundDrawablesRelative[0])
            assertEquals(Color.parseColor(if (dark) "#ED9FA7" else "#963E49"), status.currentTextColor)
            assertTrue(fields[0].hasFocus())
            assertTrue(shadowOf(activity.getSystemService(InputMethodManager::class.java)).isSoftInputVisible)
            assertEquals(0, completions)
            status.text = ""
            fields[1].requestFocus()
            fields[1].onEditorAction(EditorInfo.IME_ACTION_DONE)
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals("Enter an extra word.", status.text.toString())
            assertTrue(fields[0].hasFocus())
            assertEquals(0, completions)
            assertFalse(submit.isEnabled)
            fields[0].setText("alpha")
            assertFalse(submit.isEnabled)
            fields[1].setText("different")
            assertFalse(submit.isEnabled)
            directSubmit.invoke(overlay)
            assertEquals(activity.getString(R.string.native_passphrase_mismatch), status.text.toString())
            assertEquals(0, completions)
            fields[1].setText("alpha")
            assertTrue(submit.isEnabled)
            fields[1].setText("different")
            assertFalse(submit.isEnabled)
            fields[0].editableText.clear()
            assertFalse(submit.isEnabled)
            status.text = ""
            directSubmit.invoke(overlay)
            assertEquals("Enter an extra word.", status.text.toString())
            assertTrue(fields[0].hasFocus())
            fields[1].onEditorAction(EditorInfo.IME_ACTION_DONE)
            submit.performClick()
            assertEquals(0, completions)
            assertEquals(View.VISIBLE, fields[0].visibility)
            assertEquals(9, fields[1].length())
            fields[0].setText(" ")
            fields[1].setText(" ")
            assertTrue(submit.isEnabled)
            fields[1].editableText.clear()
            assertFalse(submit.isEnabled)
            directSubmit.invoke(overlay)
            assertEquals(0, completions)

            // Pending accepted input cannot be submitted again, even with erased controls.
            AndroidPassphraseOverlay::class.java.getDeclaredField("accepted")
                .apply { isAccessible = true }.setBoolean(overlay, true)
            fields.forEach { it.editableText.clear() }
            AndroidPassphraseOverlay::class.java.getDeclaredMethod("showFinishing")
                .apply { isAccessible = true }.invoke(overlay)
            assertFalse(submit.isEnabled)
            assertTrue(fields.all { !it.isEnabled && it.visibility == View.VISIBLE })
            assertTrue(cancel.isEnabled)
            assertEquals(View.VISIBLE, submit.visibility)
            assertEquals("Open", submit.text.toString())
            assertEquals("Finishing on this phone…", submit.stateDescription)
            assertEquals(View.VISIBLE, descendants(overlay).filterIsInstance<android.widget.ProgressBar>().single().visibility)
            assertEquals(View.GONE, status.visibility)
            directSubmit.invoke(overlay)

            overlay.close()
            assertFalse(submit.isEnabled)
            assertEquals(0, dock.childCount)
            assertNull(cancel.parent)
            fields.forEach { it.setText("x") }
            assertFalse(submit.isEnabled)
        } finally {
            activityController.pause().stop().destroy()
            check(fontAssets.delete())
        }
    }

    @Test fun nativeEntryKeepsTheCoverOpaqueAndCancelsWithoutRetainingOutgoingContent() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        try {
            val activity = controller.get()
            for ((dark, color) in listOf(false to "#F7F7F7", true to "#1B1F1F")) {
                @Suppress("DEPRECATION")
                activity.resources.updateConfiguration(Configuration(activity.resources.configuration).apply {
                    uiMode = (uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or
                        if (dark) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO
                }, activity.resources.displayMetrics)
                assertEquals(Color.parseColor(if (dark) "#F7F7F7" else "#2E3232"),
                    NativeVizorStyle(activity).control)
                val cover = nativeVizorPrivacyCover(activity)
                activity.setContentView(cover)
                assertEquals(Color.parseColor(color),
                    (cover.background as android.graphics.drawable.ColorDrawable).color)
                assertTrue(cover.isOpaque)
                assertEquals(1f, cover.alpha)
                addNativeVizorCoverMark(cover)
                assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS, cover.importantForAccessibility)
                assertEquals(1, cover.childCount)
                val mark = cover.getChildAt(0) as ImageView
                assertNotNull(mark.drawable)
                assertFalse(mark.isSaveEnabled)
                val markLayout = mark.layoutParams as FrameLayout.LayoutParams
                val density = cover.resources.displayMetrics.density
                assertEquals((88 * density).toInt(), markLayout.width)
                assertEquals((88 * density).toInt(), markLayout.height)
                assertEquals(Gravity.CENTER, markLayout.gravity)
                assertEquals(ImageView.ScaleType.MATRIX, mark.scaleType)
                withAnimatorScale(1f) {
                    NativeEntryMotion.showContent(cover)
                    assertEquals(1f, cover.alpha)
                    assertTrue(cover.isOpaque)
                    assertEquals(0f, mark.alpha)
                    assertEquals(24f * cover.resources.displayMetrics.density, mark.translationY)
                    assertEquals(200L, mark.animate().duration)
                    shadowOf(Looper.getMainLooper()).idleFor(java.time.Duration.ofMillis(250))
                    assertEquals("Entry must not reveal without an actual draw callback", 0f, mark.alpha)
                    NativeEntryMotion.cancel(cover)
                    cover.removeAllViews()
                    shadowOf(Looper.getMainLooper()).idleFor(java.time.Duration.ofMillis(250))
                    assertEquals(1f, cover.alpha)
                    assertEquals(0f, mark.translationY)
                    assertNull(mark.parent)
                    assertEquals(0, cover.childCount)
                }
            }
        } finally { controller.pause().stop().destroy() }
    }

    @Test fun reducedMotionShowsNativeContentImmediatelyWithoutFadingTheOpaqueRoot() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        try {
            val cover = nativeVizorPrivacyCover(controller.get())
            val content = View(controller.get())
            cover.addView(content)
            withAnimatorScale(0f) {
                NativeEntryMotion.showContent(cover)
                assertEquals(1f, content.alpha)
                assertEquals(1f, cover.alpha)
                assertTrue(cover.isOpaque)
            }
        } finally { controller.pause().stop().destroy() }
    }

    private fun withAnimatorScale(scale: Float, block: () -> Unit) {
        val type = android.animation.ValueAnimator::class.java
        val read = type.getDeclaredMethod("getDurationScale")
        val write = type.getDeclaredMethod("setDurationScale", Float::class.javaPrimitiveType)
        val previous = read.invoke(null)
        write.invoke(null, scale)
        try { block() } finally { write.invoke(null, previous) }
    }

    @Test fun phraseExpiryCopyPromisesOnlyAutomaticClosure() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        try {
            assertEquals(
                "This screen closes automatically.",
                controller.get().getString(R.string.native_phrase_expiry),
            )
        } finally {
            controller.pause().stop().destroy()
        }
    }

    @Test fun numericNativeCopyKeepsAsciiDigitsUnderArabicLocale() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        try {
            val configuration = Configuration(controller.get().resources.configuration).apply {
                setLocale(Locale.forLanguageTag("ar"))
            }
            val localized = controller.get().createConfigurationContext(configuration).resources
            assertEquals(
                "Time remaining 5:07",
                localized.nativeFormat(R.string.native_recovery_time_remaining, 5, 7),
            )
        } finally {
            controller.pause().stop().destroy()
        }
    }

    @Test fun removalCopyKeepsAuthenticationRefusalSeparateFromPassphraseRecoveryRequirement() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        try {
            val activity = controller.get()
            assertEquals("Removal not completed. Nothing was removed. Try again or keep this vault.",
                activity.getString(R.string.native_retirement_not_completed))
            assertEquals("Only this phone’s copy is removed. Any other copies are unchanged. " +
                "Restoring a hidden vault also needs its exact extra word.",
                activity.getString(R.string.native_retirement_scope))
        } finally { controller.pause().stop().destroy() }
    }

    private fun assertNoInputTimer(root: View) {
        assertFalse(descendants(root).filterIsInstance<TextView>().any {
            it.text.startsWith("Time remaining ")
        })
    }

    private fun assertPrivateInput(input: EditText, purpose: String = "Word input") {
        val node = input.createAccessibilityNodeInfo()
        assertNull(node.text)
        assertNull(node.hintText)
        assertNull(node.error)
        assertEquals(purpose, node.contentDescription)
        assertFalse(input.isSaveEnabled)
        assertFalse(input.onTextContextMenuItem(android.R.id.copy))
        assertFalse(input.isLongClickable)
        assertFalse(input.isTextSelectable)
        assertFalse(input.performLongClick())
        assertTrue(input.inputType and InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS != 0)
        assertEquals(View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS,
            input.importantForAutofill)
        assertEquals(View.IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS,
            input.importantForContentCapture)
        val drag = org.robolectric.util.ReflectionHelpers.callConstructor(android.view.DragEvent::class.java)
        for (action in listOf(android.view.DragEvent.ACTION_DRAG_STARTED, android.view.DragEvent.ACTION_DROP)) {
            org.robolectric.util.ReflectionHelpers.setField(drag, "mAction", action)
            assertFalse(input.onDragEvent(drag))
        }
        for (callback in listOf(input.customSelectionActionModeCallback,
            input.customInsertionActionModeCallback)) {
            assertNotNull(callback)
            assertFalse(callback!!.onCreateActionMode(null, null))
            assertFalse(callback.onPrepareActionMode(null, null))
            assertFalse(callback.onActionItemClicked(null, null))
        }
        assertTrue(input.imeOptions and android.view.inputmethod.EditorInfo.IME_FLAG_NO_EXTRACT_UI != 0)
        assertTrue(input.imeOptions and android.view.inputmethod.EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING != 0)
        val editor = EditorInfo()
        input.onCreateInputConnection(editor)
        assertTrue(editor.imeOptions and EditorInfo.IME_FLAG_NO_EXTRACT_UI != 0)
    }

    private fun settle(root: View, width: Int = 375, height: Int = 812) {
        repeat(3) {
            shadowOf(Looper.getMainLooper()).idle()
            measureAndLayout(root, width, height)
            ViewTreeObserver::class.java.getDeclaredMethod("dispatchOnDraw").apply {
                isAccessible = true
            }.invoke(root.viewTreeObserver)
        }
    }

    private fun measureAndLayout(root: View, width: Int, height: Int) {
        root.measure(View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(height, View.MeasureSpec.EXACTLY))
        root.layout(0, 0, width, height)
    }

    private fun descendants(view: View): List<View> = listOf(view) +
        if (view is ViewGroup) (0 until view.childCount).flatMap { descendants(view.getChildAt(it)) } else emptyList()

    private fun drawableFill(drawable: android.graphics.drawable.Drawable): Int = when (drawable) {
        is android.graphics.drawable.StateListDrawable -> drawableFill(drawable.current)
        is android.graphics.drawable.RippleDrawable -> drawableFill(drawable.getDrawable(0))
        is android.graphics.drawable.GradientDrawable -> checkNotNull(drawable.color).defaultColor
        else -> error("Unexpected drawable ${drawable.javaClass.name}")
    }

    private fun contrastRatio(foreground: Int, background: Int): Double {
        fun channel(value: Int): Double {
            val normalized = value / 255.0
            return if (normalized <= 0.04045) normalized / 12.92
            else Math.pow((normalized + 0.055) / 1.055, 2.4)
        }
        fun luminance(color: Int): Double =
            0.2126 * channel(Color.red(color)) +
                0.7152 * channel(Color.green(color)) +
                0.0722 * channel(Color.blue(color))
        val high = maxOf(luminance(foreground), luminance(background))
        val low = minOf(luminance(foreground), luminance(background))
        return (high + 0.05) / (low + 0.05)
    }

    private fun repositoryFontAssets(): File = File.createTempFile("vault-recovery-test-fonts-", ".apk").apply {
        ZipOutputStream(outputStream()).use { zip ->
            for (name in listOf("Geist-Regular.ttf", "Geist-Medium.ttf", "Geist-SemiBold.ttf",
                "GeistMono-Regular.ttf", "YoungSerif-Medium.ttf",
                "material-symbols/MaterialSymbolsRounded.ttf")) {
                zip.putNextEntry(ZipEntry("assets/flutter_assets/assets/fonts/$name"))
                File("../../assets/fonts/$name").inputStream().use { it.copyTo(zip) }
                zip.closeEntry()
            }
        }
    }
}
