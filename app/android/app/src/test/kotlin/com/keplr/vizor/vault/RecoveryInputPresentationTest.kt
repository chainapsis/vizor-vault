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
    @Test fun readOnlyPhraseFitsOneUnbrokenWordAtNarrowWidth() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        try {
            val cell = object : NativeSecretWordCell(
                controller.get(), 23, android.graphics.Typeface.DEFAULT, 0, 0, 0,
                inPhraseCard = true, readOnlyPhrase = true,
            ) {
                override fun word() = "squirrel"
            }
            val cellType = NativeSecretWordCell::class.java
            val wordPaint = cellType.getDeclaredField("wordPaint").apply { isAccessible = true }.get(cell) as android.graphics.Paint
            val numberPaint = cellType.getDeclaredField("numberPaint").apply { isAccessible = true }.get(cell) as android.graphics.Paint
            assertEquals(-0.2f / 17f, wordPaint.letterSpacing, 0.0001f)
            assertEquals(-0.31f / 16f, numberPaint.letterSpacing, 0.0001f)
            fun height(width: Int): Int {
                cell.measure(View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
                    View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED))
                return cell.measuredHeight
            }
            assertEquals(height(200), height(55))
            assertEquals("Word 24", cell.createAccessibilityNodeInfo().contentDescription)
            assertNull(cell.createAccessibilityNodeInfo().text)
        } finally {
            controller.pause().stop().destroy()
        }
    }

    @Test fun readOnlyWordGridStepsDownToOneColumnAtFontScale2WithoutSqueezingWords() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = controller.get()
        try {
            for (setup in listOf(false, true)) for (scale in listOf(1f, 2f)) {
                activity.resources.updateConfiguration(Configuration(activity.resources.configuration).apply {
                    fontScale = scale
                }, activity.resources.displayMetrics)
                val cells = List(24) { position ->
                    object : NativeSecretWordCell(activity, position, android.graphics.Typeface.DEFAULT, 0, 0, 0,
                        inPhraseCard = true, readOnlyPhrase = true, setupBackup = setup) {
                        override fun word() = "squirrel"
                    }
                }
                val card = NativeSeedPhraseCard(activity, null, cells, readOnlyPhrase = true, setupBackup = setup)
                measureAndLayout(card, 327, 3000)
                val grid = descendants(card).filterIsInstance<NativeSecretWordGrid>().single()
                assertEquals(if (scale == 1f) 8 else 24, grid.childCount)
                assertEquals(if (scale == 1f) 3 else 1, (grid.getChildAt(0) as ViewGroup).childCount)
                assertEquals((1..24).map { "Word $it" }, cells.map { it.createAccessibilityNodeInfo().contentDescription })
                if (scale == 2f) {
                    val cell = cells.first()
                    val paint = NativeSecretWordCell::class.java.getDeclaredField("wordPaint")
                        .apply { isAccessible = true }.get(cell) as android.graphics.Paint
                    val wordX = NativeSecretWordCell::class.java.getDeclaredMethod("getWordX")
                        .apply { isAccessible = true }.invoke(cell) as Float
                    assertTrue("Complete word must fit at full horizontal scale",
                        paint.measureText("squirrel") <= cell.width - wordX)
                }
            }
        } finally { controller.pause().stop().destroy() }
    }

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
    @Test fun mountedPrivacyCoversAndLockFailureGuidanceFollowSystemAppearanceInPlace() {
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
            for (showGuidance in listOf(false, true)) {
                val guidance = if (showGuidance) NativeVizorText(activity, 16f, 24f).apply {
                    setText(R.string.native_wallet_lock_unconfirmed)
                    setTextColor(NativeVizorStyle(activity).heading)
                }.also {
                    cover.removeAllViews()
                    cover.addView(it, FrameLayout.LayoutParams(-1, -2))
                } else null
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
                    if (guidance != null) {
                        assertSame(guidance, cover.getChildAt(0))
                        assertEquals(Color.parseColor(colors.second), guidance.currentTextColor)
                        assertEquals(activity.getString(R.string.native_wallet_lock_unconfirmed),
                            guidance.text.toString())
                    } else assertSame(mark, cover.getChildAt(0))
                }
            }
        } finally {
            root.removeView(cover)
            controller.pause().stop().destroy()
        }
    }

    @Suppress("DEPRECATION")
    @Test fun openPasswordSurfaceFollowsSystemAppearanceWithoutReplacingPrivateInput() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        activity.window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        fun setNightMode(night: Int) {
            activity.resources.updateConfiguration(Configuration(activity.resources.configuration).apply {
                uiMode = (uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or night
            }, activity.resources.displayMetrics)
        }
        setNightMode(Configuration.UI_MODE_NIGHT_NO)
        val overlay = WalletPasswordOverlay(
            activity,
            WalletPasscodePurpose.UNLOCK,
            { value, done -> value.fill(0); done(Result.success(null)) },
            { done -> done(Result.success(Unit)) },
            {},
            walletName = "Public Fixture",
        )
        val root = FrameLayout(activity)
        activity.setContentView(root)
        overlay.present(root)
        val input = descendants(overlay).filterIsInstance<SecurePasswordEditText>().single()
        input.setText("PublicFixture1!")
        input.requestFocus()
        val overlayIdentity = System.identityHashCode(overlay)
        val inputIdentity = System.identityHashCode(input)
        val ownerIdentity = System.identityHashCode(root)

        try {
            assertEquals(Color.parseColor("#F7F7F7"),
                (overlay.background as android.graphics.drawable.ColorDrawable).color)
            for ((night, color) in listOf(
                Configuration.UI_MODE_NIGHT_YES to "#1B1F1F",
                Configuration.UI_MODE_NIGHT_NO to "#F7F7F7",
            )) {
                setNightMode(night)
                refreshNativeAppearanceTree(root)
                assertEquals(Color.parseColor(color),
                    (overlay.background as android.graphics.drawable.ColorDrawable).color)
                assertEquals(overlayIdentity, System.identityHashCode(overlay))
                assertEquals(inputIdentity, System.identityHashCode(input))
                assertEquals(ownerIdentity, System.identityHashCode(overlay.parent))
                assertEquals("PublicFixture1!", input.text.toString())
                assertTrue(input.hasFocus())
                assertTrue(activity.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE != 0)
            }
        } finally {
            overlay.interrupt(VaultFailure(VaultFailureCode.CANCELLED))
            controller.pause().stop().destroy()
        }
    }

    @Suppress("DEPRECATION")
    @Config(shadows = [LockTestDictionaryBridge::class])
    @Test fun openNativeSensitiveSurfacesFollowSystemAppearanceInPlace() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        val fonts = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
            .invoke(activity.assets, fonts.absolutePath) as Int) != 0)
        activity.window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        val root = FrameLayout(activity)
        activity.setContentView(root)
        val ownerIdentity = System.identityHashCode(root)
        fun setNightMode(night: Int) {
            activity.resources.updateConfiguration(Configuration(activity.resources.configuration).apply {
                uiMode = (uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or night
            }, activity.resources.displayMetrics)
        }
        fun assertPalette(surface: View, retained: View, expectedGround: String, expectedHeading: String) {
            refreshNativeAppearanceTree(root)
            assertEquals(Color.parseColor(expectedGround),
                (surface.background as android.graphics.drawable.ColorDrawable).color)
            assertEquals(Color.parseColor(expectedHeading), (retained as? TextView)?.currentTextColor
                ?: (retained as ImageView).imageTintList!!.defaultColor)
            assertEquals(ownerIdentity, System.identityHashCode(surface.parent))
            assertTrue(activity.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE != 0)
        }
        val coordinator = AndroidVaultCoordinator({ error("No protected storage") }, AndroidRustAdmission(),
            RoundScheduler(), Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                arrayOf(VaultNativeSessions::class.java)) { _, _, _ -> error("No native session") } as VaultNativeSessions,
            { error("No custody owner") }, {})

        try {
            setNightMode(Configuration.UI_MODE_NIGHT_NO)
            val pin = WalletPasscodeOverlay(activity, WalletPasscodePurpose.UNLOCK,
                { _, _ -> error("No credential attempt") }, { it(Result.success(Unit)) }, {})
            pin.present(root)
            val pinKey = descendants(pin).filterIsInstance<Button>().single { it.text.toString() == "1" }
            WalletPasscodeOverlay::class.java.getDeclaredMethod("renderFeedback", VaultFailure::class.java)
                .apply { isAccessible = true }.invoke(pin, VaultFailure(VaultFailureCode.PASSCODE_MISMATCH))
            val pinMessage = descendants(pin).filterIsInstance<TextView>().single {
                it.text.toString() == activity.getString(R.string.native_wallet_no_match)
            }
            val pinIdentity = System.identityHashCode(pin)
            val pinKeyIdentity = System.identityHashCode(pinKey)
            for ((night, colors) in listOf(
                Configuration.UI_MODE_NIGHT_YES to ("#1B1F1F" to "#FFFFFF"),
                Configuration.UI_MODE_NIGHT_NO to ("#F7F7F7" to "#141818"),
            )) {
                setNightMode(night)
                assertPalette(pin, pinKey, colors.first, colors.second)
                assertEquals(if (night == Configuration.UI_MODE_NIGHT_YES) VaultFoundationTokens.Dark.danger
                    else VaultFoundationTokens.Light.danger,
                    pinMessage.currentTextColor)
                assertEquals(pinIdentity, System.identityHashCode(pin))
                assertEquals(pinKeyIdentity, System.identityHashCode(pinKey))
            }
            pin.close()
            shadowOf(Looper.getMainLooper()).idle()

            setNightMode(Configuration.UI_MODE_NIGHT_NO)
            val recoverySession = AndroidRecoverySession(SyntheticRecoveryNative(), SystemClock::elapsedRealtime,
                AndroidRecoverySession.Mode.RESTORE)
            val recovery = AndroidRecoveryOverlay(activity, recoverySession, AndroidVaultProfile.entries.first(),
                coordinator, publicPhase = { _, _ -> }) {}
            recovery.present(root)
            val recoveryInput = recovery.findViewById<EditText>(R.id.vault_native_recovery_word_input)
            recoveryInput.setText("pub")
            recoveryInput.requestFocus()
            val recoveryIdentity = System.identityHashCode(recovery)
            val recoveryInputIdentity = System.identityHashCode(recoveryInput)
            for ((night, colors) in listOf(
                Configuration.UI_MODE_NIGHT_YES to ("#1B1F1F" to "#FFFFFF"),
                Configuration.UI_MODE_NIGHT_NO to ("#F7F7F7" to "#141818"),
            )) {
                setNightMode(night)
                assertPalette(recovery, recoveryInput, colors.first, colors.second)
                assertEquals(recoveryIdentity, System.identityHashCode(recovery))
                assertEquals(recoveryInputIdentity, System.identityHashCode(recoveryInput))
                assertEquals("pub", recoveryInput.text.toString())
                assertTrue(recoveryInput.hasFocus())
            }
            recovery.close()
            shadowOf(Looper.getMainLooper()).idle()

            setNightMode(Configuration.UI_MODE_NIGHT_NO)
            val passphrase = AndroidPassphraseOverlay(activity, "public-appearance", coordinator, { true }) {}
            root.addView(passphrase, ViewGroup.LayoutParams(-1, -1))
            val passphraseInput = descendants(passphrase).filterIsInstance<EditText>().first()
            passphraseInput.setText("public input")
            passphraseInput.requestFocus()
            val passphraseIdentity = System.identityHashCode(passphrase)
            val passphraseInputIdentity = System.identityHashCode(passphraseInput)
            for ((night, colors) in listOf(
                Configuration.UI_MODE_NIGHT_YES to ("#1B1F1F" to "#FFFFFF"),
                Configuration.UI_MODE_NIGHT_NO to ("#F7F7F7" to "#141818"),
            )) {
                setNightMode(night)
                assertPalette(passphrase, passphraseInput, colors.first, colors.second)
                assertEquals(passphraseIdentity, System.identityHashCode(passphrase))
                assertEquals(passphraseInputIdentity, System.identityHashCode(passphraseInput))
                assertEquals("public input", passphraseInput.text.toString())
                assertTrue(passphraseInput.hasFocus())
            }
            passphraseInput.text.clear()
            root.removeView(passphrase)
            passphrase.close()

            setNightMode(Configuration.UI_MODE_NIGHT_NO)
            val phrase = AndroidPhraseOverlay(activity, "public-phrase-appearance", coordinator, { true }) {}
            val packet = ByteArray(52).also { it[51] = 102 }
            AndroidPhraseOverlay::class.java.getDeclaredField("words").apply { isAccessible = true }
                .set(phrase, AndroidPhraseWords(packet))
            AndroidPhraseOverlay::class.java.getDeclaredMethod("render").apply { isAccessible = true }.invoke(phrase)
            root.addView(phrase, ViewGroup.LayoutParams(-1, -1))
            val phraseTitle = phrase.findViewById<TextView>(R.id.vault_native_phrase_title)
            val phraseIdentity = System.identityHashCode(phrase)
            val phraseTitleIdentity = System.identityHashCode(phraseTitle)
            for ((night, colors) in listOf(
                Configuration.UI_MODE_NIGHT_YES to ("#1B1F1F" to "#FFFFFF"),
                Configuration.UI_MODE_NIGHT_NO to ("#F7F7F7" to "#141818"),
            )) {
                setNightMode(night)
                assertPalette(phrase, phraseTitle, colors.first, colors.second)
                assertEquals(phraseIdentity, System.identityHashCode(phrase))
                assertEquals(phraseTitleIdentity, System.identityHashCode(phraseTitle))
            }
            root.removeView(phrase)
            phrase.close()

            setNightMode(Configuration.UI_MODE_NIGHT_NO)
            val departing = FrameLayout(activity)
            root.addView(departing, ViewGroup.LayoutParams(-1, -1))
            val waitingTitle = TextView(activity).apply {
                text = "Opening Public Fixture"
                setTextColor(Color.parseColor("#141818"))
            }
            departing.addView(waitingTitle, ViewGroup.LayoutParams(240, 48))
            settle(root, 375, 812)
            val waiting = requireNotNull(WalletEntryWaitingPlate.take(
                departing,
                waitingTitle,
                null,
                Color.parseColor("#F7F7F7"),
            ))
            root.removeView(departing)
            root.addView(waiting, ViewGroup.LayoutParams(-1, -1))
            val waitingIdentity = System.identityHashCode(waiting)
            val waitingTitleIdentity = System.identityHashCode(waitingTitle)
            for ((night, colors) in listOf(
                Configuration.UI_MODE_NIGHT_YES to ("#1B1F1F" to "#FFFFFF"),
                Configuration.UI_MODE_NIGHT_NO to ("#F7F7F7" to "#141818"),
            )) {
                setNightMode(night)
                assertPalette(waiting, waitingTitle, colors.first, colors.second)
                assertEquals(waitingIdentity, System.identityHashCode(waiting))
                assertEquals(waitingTitleIdentity, System.identityHashCode(waitingTitle))
            }
            root.removeView(waiting)
        } finally {
            controller.pause().stop().destroy()
            check(fonts.delete())
        }
    }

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
            val glyph = nativeVizorGlyph(context, NativeVizorGlyph.LOCK, ink, circled = true)
            assertEquals(R.drawable.vault_icon_lock, shadowOf(glyph.drawable).createdFromResId)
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
    @Test fun seedPhraseIntroductionUsesFoundationTitleWithoutClipping() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = controller.get()
        val fonts = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
            .invoke(activity.assets, fonts.absolutePath) as Int) != 0)
        try {
            val introduction = NativeSeedPhraseIntroduction(activity, setup = true)
            measureAndLayout(introduction, 288, 240)
            val title = descendants(introduction).filterIsInstance<NativeVizorText>()
                .single { it.text.toString() == "Your secret passphrase" }
            assertEquals("Your secret passphrase", title.text.toString())
            assertEquals(VaultFoundationTokens.title.typeface(), title.typeface)
            assertEquals(30f, title.textSize)
            assertEquals(2, title.lineCount)
            val layout = title.layout
            for (line in 0 until layout.lineCount) {
                assertEquals(0, layout.getEllipsisCount(line))
                val end = layout.getLineEnd(line)
                if (line + 1 < layout.lineCount) {
                    assertTrue(title.text[end - 1].isWhitespace() || title.text[end].isWhitespace())
                }
            }
            assertEquals(title.text.length, layout.getLineEnd(layout.lineCount - 1))
            assertTrue(layout.height <= title.height - title.compoundPaddingTop - title.compoundPaddingBottom)
        } finally {
            controller.pause().stop().destroy()
            check(fonts.delete())
        }
    }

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

    @Test fun invalidRestoreInputReturnsToOrdinaryGuidanceAfterEditing() = checkPresentation(false, false)
    @Test fun invalidRestoreInputUsesDarkErrorInk() = checkPresentation(false, true)
    @Test fun backupQuizHasFivePrivateChoicesAndAVisibleRetry() = checkPresentation(true, false)
    @Test fun backupQuizUsesTheDarkOverlay() = checkPresentation(true, true)
    @Test fun compactRestoreKeepsTheWholeTitleAndAUsableViewport() =
        checkPresentation(false, false, fontScale = 2f)
    @Test fun compactConfirmationKeepsAViewportWithLargeTextKeyboardAndDock() =
        checkPresentation(true, false, fontScale = 2f)

    @Test fun thirdCorrectWordWaitsForExplicitBackupConfirmation() =
        checkPresentation(true, false, completeConfirmation = true)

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

    @Test fun walletDigitKeysRemainTalkBackOperableWithoutPublishingDigitActivationEvents() {
        val activityController = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = activityController.get()
        val fontAssets = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
            .invoke(activity.assets, fontAssets.absolutePath) as Int) != 0)
        val parent = FrameLayout(activity)
        activity.setContentView(parent)
        val overlay = WalletPasscodeOverlay(
            activity,
            WalletPasscodePurpose.UNLOCK,
            { pin, completed ->
                pin.fill(0)
                completed(Result.success(ByteArray(0)))
            },
            { completed -> completed(Result.success(Unit)) },
            {},
        )
        try {
            overlay.present(parent)
            val one = descendants(overlay).filterIsInstance<Button>().single { it.text.toString() == "1" }
            val node = one.createAccessibilityNodeInfo()
            assertNull(node.text)
            assertEquals("1", node.contentDescription)
            assertTrue(node.isClickable)

            val event = android.view.accessibility.AccessibilityEvent.obtain(
                android.view.accessibility.AccessibilityEvent.TYPE_VIEW_CLICKED,
            )
            event.text.add("1")
            event.contentDescription = "1"
            one.accessibilityDelegate.onInitializeAccessibilityEvent(one, event)
            assertTrue(event.text.isEmpty())
            assertEquals(activity.getString(R.string.native_wallet_enter), event.contentDescription)
            if (Build.VERSION.SDK_INT >= 34) {
                assertTrue(one.isAccessibilityDataSensitive)
                assertTrue(event.isAccessibilityDataSensitive)
                assertTrue(node.isAccessibilityDataSensitive)
            }
            event.recycle()
        } finally {
            overlay.close()
            shadowOf(Looper.getMainLooper()).idle()
            activityController.pause().stop().destroy()
            check(fontAssets.delete())
        }
    }

    @Test @Config(sdk = [33])
    fun walletDigitActivationNeverPublishesThePressedSourceButTalkBackStillEntersDigits() {
        val activityController = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = activityController.get()
        val fonts = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
            .invoke(activity.assets, fonts.absolutePath) as Int) != 0)
        val parent = FrameLayout(activity)
        activity.setContentView(parent)
        val manager = activity.getSystemService(android.view.accessibility.AccessibilityManager::class.java)
        shadowOf(manager).setEnabled(true)
        val overlay = WalletPasscodeOverlay(activity, WalletPasscodePurpose.UNLOCK,
            { _, _ -> error("One digit must not authorize anything") },
            { done -> done(Result.success(Unit)) }, {})
        try {
            overlay.present(parent)
            val key = descendants(overlay).filterIsInstance<Button>().single { it.text.toString() == "1" }
            val emitted = mutableListOf<Int>()
            (key.parent as ViewGroup).accessibilityDelegate = object : View.AccessibilityDelegate() {
                override fun onRequestSendAccessibilityEvent(host: ViewGroup, child: View,
                    event: android.view.accessibility.AccessibilityEvent): Boolean {
                    if (child === key) emitted.add(event.eventType)
                    return false
                }
            }
            key.sendAccessibilityEvent(android.view.accessibility.AccessibilityEvent.TYPE_VIEW_ACCESSIBILITY_FOCUSED)
            assertEquals(listOf(android.view.accessibility.AccessibilityEvent.TYPE_VIEW_ACCESSIBILITY_FOCUSED), emitted)
            emitted.clear()
            listOf(android.view.accessibility.AccessibilityEvent.TYPE_VIEW_CLICKED,
                android.view.accessibility.AccessibilityEvent.TYPE_VIEW_FOCUSED,
                android.view.accessibility.AccessibilityEvent.TYPE_VIEW_SELECTED).forEach { type ->
                    key.sendAccessibilityEvent(type)
                    val unchecked = android.view.accessibility.AccessibilityEvent.obtain(type)
                    key.accessibilityDelegate.sendAccessibilityEventUnchecked(key, unchecked)
                    unchecked.recycle()
                }
            assertTrue("Activation events still identify the digit through their source node", emitted.isEmpty())
            assertEquals("1", key.createAccessibilityNodeInfo().contentDescription)
            assertTrue(key.performAccessibilityAction(android.view.accessibility.AccessibilityNodeInfo.ACTION_CLICK, null))
            assertTrue(emitted.none { it == android.view.accessibility.AccessibilityEvent.TYPE_VIEW_CLICKED })
            val count = descendants(overlay).single {
                it.contentDescription?.toString() == activity.getString(R.string.native_wallet_digits_entered, 1)
            }
            assertEquals(View.ACCESSIBILITY_LIVE_REGION_POLITE, count.accessibilityLiveRegion)
        } finally {
            overlay.close()
            shadowOf(Looper.getMainLooper()).idle()
            activityController.pause().stop().destroy()
            check(fonts.delete())
        }
    }

    @Test fun unlockHasNoCloseWhileDeleteUsesBackAndTheCanonicalDefaultLabel() {
        val activityController = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = activityController.get()
        val fontAssets = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
            .invoke(activity.assets, fontAssets.absolutePath) as Int) != 0)
        val parent = FrameLayout(activity)
        activity.setContentView(parent)
        try {
            fun overlay(purpose: WalletPasscodePurpose, name: String? = null) = WalletPasscodeOverlay(
                activity,
                purpose,
                { pin, done -> pin.fill(0); done(Result.success(ByteArray(0))) },
                { done -> done(Result.success(Unit)) },
                {},
                name,
            ).also { it.present(parent) }

            val unlock = overlay(WalletPasscodePurpose.UNLOCK)
            assertTrue(descendants(unlock).filterIsInstance<ImageButton>().isEmpty())
            val unlockHeadings = descendants(unlock).filterIsInstance<TextView>()
                .filter { it.isShown && it.isAccessibilityHeading && it.text.isNotEmpty() }
            assertEquals(listOf("Vizor Vault"), unlockHeadings.map { it.text.toString() })
            val unlockCopy = descendants(unlock).filterIsInstance<TextView>().map { it.text.toString() }
            assertTrue("Enter a vault’s PIN" in unlockCopy)
            assertFalse(unlockCopy.any { it.contains("Each PIN") || it.contains("up to 5") })
            unlock.close()
            shadowOf(Looper.getMainLooper()).idle()

            val deletion = overlay(WalletPasscodePurpose.DELETE)
            val back = descendants(deletion).filterIsInstance<ImageButton>().single()
            assertEquals(activity.getString(R.string.native_wallet_back), back.contentDescription)
            assertTrue(descendants(deletion).filterIsInstance<TextView>().any {
                it.text == "This removes this vault from this phone."
            })
            val deletionHeadings = descendants(deletion).filterIsInstance<TextView>()
                .filter { it.isShown && it.isAccessibilityHeading && it.text.isNotEmpty() }
            assertEquals(listOf("Enter this vault’s PIN"), deletionHeadings.map { it.text.toString() })
            deletion.close()
            shadowOf(Looper.getMainLooper()).idle()
        } finally {
            activityController.pause().stop().destroy()
            check(fontAssets.delete())
        }
    }

    @Test fun wrongPasscodeDelayIsVisibleFromThatAttemptAndKeepsTheBoardFormat() {
        val activityController = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = activityController.get()
        val fontAssets = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
            .invoke(activity.assets, fontAssets.absolutePath) as Int) != 0)
        val parent = FrameLayout(activity)
        activity.setContentView(parent)
        val overlay = WalletPasscodeOverlay(
            activity,
            WalletPasscodePurpose.UNLOCK,
            { pin, done ->
                pin.fill(0)
                WalletReply(
                    outcome = 1,
                    waitMs = 3_600_000,
                    token = ByteArray(32),
                    counter = ByteArray(0),
                    document = ByteArray(0),
                    extra = ByteArray(0),
                ).use { done(Result.failure(walletRefusal(it))) }
            },
            { done -> done(Result.success(Unit)) },
            {},
        )
        try {
            overlay.present(parent)
            val buttons = descendants(overlay).filterIsInstance<Button>()
            for (digit in 1..6) buttons.single { it.text == digit.toString() }.performClick()
            shadowOf(Looper.getMainLooper()).idle()

            val waitingCopy = descendants(overlay).filterIsInstance<TextView>().map { it.text.toString() }
            assertTrue("Try again in 60:00" in waitingCopy)
            assertTrue(activity.getString(R.string.native_wallet_pin_wait_note) in waitingCopy)
            assertFalse("Enter a vault’s PIN" in waitingCopy)
            assertTrue(buttons.filter { it.text.toString().toIntOrNull() != null }.all { !it.isEnabled })
            val style = NativeVizorStyle(activity)
            buttons.filter { it.text.toString().toIntOrNull() != null }.forEach { digit ->
                assertEquals(style.secondary, digit.currentTextColor)
                assertTrue(contrastRatio(digit.currentTextColor, style.raised) >= 4.5)
            }
        } finally {
            overlay.close()
            shadowOf(Looper.getMainLooper()).idle()
            activityController.pause().stop().destroy()
            check(fontAssets.delete())
        }
    }

    @Test fun unlockOffersOnlyPasscodeInputAndNoSetupControl() {
        val activityController = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = activityController.get()
        val fontAssets = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
            .invoke(activity.assets, fontAssets.absolutePath) as Int) != 0)
        val parent = FrameLayout(activity)
        activity.setContentView(parent)
        var attempts = 0
        val overlay = WalletPasscodeOverlay(activity, WalletPasscodePurpose.UNLOCK,
            { pin, _ -> pin.fill(0); attempts++ },
            { done -> done(Result.success(Unit)) }, {})
        try {
            overlay.present(parent)
            val buttons = descendants(overlay).filterIsInstance<Button>()
            assertFalse(buttons.any { it.text == "Create or restore a wallet" })
            assertEquals((0..9).toSet(), buttons.mapNotNull { it.text.toString().toIntOrNull() }.toSet())
            buttons.single { it.text == "1" }.performClick()
            assertEquals(0, attempts)
        } finally {
            overlay.close()
            shadowOf(Looper.getMainLooper()).idle()
            activityController.pause().stop().destroy()
            check(fontAssets.delete())
        }
    }

    @Test fun everyPINPurposeKeepsWholeWordsAndFullSizeKeysAtBothSizes() {
        val activityController = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = activityController.get()
        val fontAssets = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
            .invoke(activity.assets, fontAssets.absolutePath) as Int) != 0)
        val parent = FrameLayout(activity)
        activity.setContentView(parent)
        try {
            for ((width, height, scale) in listOf(Triple(393, 852, 1f), Triple(320, 740, 2f))) {
                @Suppress("DEPRECATION")
                activity.resources.updateConfiguration(
                    Configuration(activity.resources.configuration).apply {
                        fontScale = scale
                        screenWidthDp = width
                    },
                    activity.resources.displayMetrics,
                )
                for (purpose in WalletPasscodePurpose.entries) {
                    val overlay = WalletPasscodeOverlay(activity, purpose,
                        { pin, _ -> pin.fill(0) }, { done -> done(Result.success(Unit)) }, {},
                        "A long public fixture wallet name for this display test",
                    )
                    overlay.present(parent)
                    settle(overlay, width, height)
                    val labels = descendants(overlay).filterIsInstance<TextView>()
                        .filter { it.isShown && it !is Button && it.text.isNotEmpty() }
                    assertTrue(labels.isNotEmpty())
                    labels.forEach { label ->
                        assertEquals(TextView.AUTO_SIZE_TEXT_TYPE_NONE, label.autoSizeTextType)
                        val layout = checkNotNull(label.layout)
                        assertTrue(layout.lineCount > 0)
                        assertEquals(label.text.length, layout.getLineEnd(layout.lineCount - 1))
                        for (line in 0 until layout.lineCount) assertEquals(0, layout.getEllipsisCount(line))
                    }
                    val prompt = labels.single { it is NativeVizorText && it.lineBoxSp == VaultFoundationTokens.title.lineHeightSp }
                    val scaledPrompt = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP,
                        VaultFoundationTokens.title.sizeSp, overlay.resources.displayMetrics)
                    if (scale == 1f) assertEquals(scaledPrompt, prompt.textSize, 0.5f)
                    val floor = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, 16f, overlay.resources.displayMetrics)
                    assertTrue(prompt.textSize >= floor - 0.5f)
                    val promptLayout = checkNotNull(prompt.layout)
                    val copy = prompt.text.toString()
                    for (line in 1 until promptLayout.lineCount) {
                        val offset = promptLayout.getLineStart(line)
                        assertTrue("$purpose splits a word at $width / $scale",
                            copy[offset - 1].isWhitespace() || copy[offset].isWhitespace())
                    }
                    val keys = descendants(overlay).filterIsInstance<Button>()
                    assertEquals(11, keys.size)
                    val keyDp = 76
                    val size = kotlin.math.round(keyDp * activity.resources.displayMetrics.density).toInt()
                    assertTrue(keys.all { it.width == size && it.height == size })
                    keys.filter { it.text.toString().toIntOrNull() != null }.forEach { key ->
                        val metrics = key.paint.fontMetrics
                        assertEquals("'tnum'", key.fontFeatureSettings)
                        assertTrue(metrics.descent - metrics.ascent <= key.height + 1f)
                    }
                    overlay.close()
                    shadowOf(Looper.getMainLooper()).idle()
                }
            }
        } finally {
            activityController.pause().stop().destroy()
            check(fontAssets.delete())
        }
    }

    @Test fun unlockKeepsEveryDigitReachableWithoutASetupFooterAtCompactLargeText() {
        val activityController = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = activityController.get()
        val fontAssets = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
            .invoke(activity.assets, fontAssets.absolutePath) as Int) != 0)
        @Suppress("DEPRECATION")
        activity.resources.updateConfiguration(
            Configuration(activity.resources.configuration).apply { fontScale = 2f },
            activity.resources.displayMetrics,
        )
        val parent = FrameLayout(activity)
        activity.setContentView(parent)
        val overlay = WalletPasscodeOverlay(
            activity,
            WalletPasscodePurpose.UNLOCK,
            { pin, done ->
                pin.fill(0)
                done(Result.success(ByteArray(0)))
            },
            { done -> done(Result.success(Unit)) },
            {},
        )
        try {
            overlay.present(parent)
            measureAndLayout(overlay, 320, 740)
            val buttons = descendants(overlay).filterIsInstance<Button>()
            assertFalse(buttons.any { it.text == "Create or restore a wallet" })
            val digits = buttons.filter { it.text.toString().toIntOrNull() != null }
            assertEquals(10, digits.size)
            assertTrue(digits.all { it.width > 0 && it.height > 0 && it.bottom <= overlay.height })
        } finally {
            overlay.close()
            shadowOf(Looper.getMainLooper()).idle()
            activityController.pause().stop().destroy()
            check(fontAssets.delete())
        }
    }

    @Test fun unlockForcedCloseWaitsForAcceptedReadAndRejectsItsLateCallback() {
        val activityController = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = activityController.get()
        val fontAssets = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
            .invoke(activity.assets, fontAssets.absolutePath) as Int) != 0)
        val parent = FrameLayout(activity)
        activity.setContentView(parent)
        var attemptReply: ((Result<ByteArray?>) -> Unit)? = null
        var cleanup: ((Result<Unit>) -> Unit)? = null
        var completed = false
        val overlay = WalletPasscodeOverlay(
            activity,
            WalletPasscodePurpose.UNLOCK,
            { pin, done ->
                assertEquals(6, pin.size)
                attemptReply = done
            },
            { done -> cleanup = done },
            { completed = true },
        )
        try {
            overlay.present(parent)
            val buttons = descendants(overlay).filterIsInstance<Button>()
            for (digit in 1..6) buttons.single { it.text == digit.toString() }.performClick()
            assertNotNull(attemptReply)

            assertFalse(buttons.any { it.text == "Create or restore a wallet" })
            assertNull(cleanup)
            // Lifecycle/owner cleanup still conceals and drains immediately.
            overlay.close()
            assertEquals(View.INVISIBLE, overlay.visibility)
            assertNotNull(cleanup)

            val late = byteArrayOf(41, 42, 43)
            attemptReply!!(Result.success(late))
            shadowOf(Looper.getMainLooper()).idle()
            assertTrue(late.all { it == 0.toByte() })
            assertFalse(completed)

            cleanup!!(Result.success(Unit))
            shadowOf(Looper.getMainLooper()).idle()
            assertTrue(completed)
            assertNull(overlay.parent)
        } finally {
            overlay.close()
            shadowOf(Looper.getMainLooper()).idle()
            activityController.pause().stop().destroy()
            check(fontAssets.delete())
        }
    }

    @Test fun setupEntryIsAbsentFromEveryPINPurpose() {
        val activityController = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = activityController.get()
        val fontAssets = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
            .invoke(activity.assets, fontAssets.absolutePath) as Int) != 0)
        val parent = FrameLayout(activity)
        activity.setContentView(parent)
        try {
            for (purpose in listOf(
                WalletPasscodePurpose.UNLOCK,
                WalletPasscodePurpose.SET,
                WalletPasscodePurpose.OLD_PASSCODE,
                WalletPasscodePurpose.DELETE,
                WalletPasscodePurpose.REAUTHORIZE,
            )) {
                val overlay = WalletPasscodeOverlay(
                    activity,
                    purpose,
                    { pin, done ->
                        pin.fill(0)
                        done(Result.success(ByteArray(0)))
                    },
                    { done -> done(Result.success(Unit)) },
                    {},
                    "Public fixture",
                )
                overlay.present(parent)
                assertTrue(descendants(overlay).filterIsInstance<Button>().none {
                    it.text == "Create or restore a wallet"
                })
                overlay.close()
                shadowOf(Looper.getMainLooper()).idle()
            }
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

    @Test fun nativeExitRemovesThePrivateSurfaceBeforeThePublicGroundCoverRevealsFlutter() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        try {
            val activity = controller.get()
            val parent = FrameLayout(activity)
            val privateSurface = FrameLayout(activity).apply {
                setBackgroundColor(NativeVizorStyle(activity).ground)
                addView(View(activity))
            }
            parent.addView(privateSurface)
            activity.setContentView(parent)
            withAnimatorScale(1f) {
                val returnCover = NativeEntryMotion.installFlutterReturnCover(privateSurface)
                assertNotNull(returnCover)
                assertSame(parent, returnCover?.parent)
                assertEquals(0f, privateSurface.getChildAt(0).alpha)
                parent.removeView(privateSurface)
                assertNull(privateSurface.parent)
                assertSame(parent, returnCover?.parent)
                NativeEntryMotion.revealFlutter(returnCover)
                assertEquals(220L, returnCover?.animate()?.duration)
                shadowOf(Looper.getMainLooper()).idleFor(java.time.Duration.ofMillis(250))
                assertNull(returnCover?.parent)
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

    @Test fun wordPrivacyNoticeIsScreenReaderOnlyOnceBeforeSecretViewsAttach() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = controller.get()
        val parent = FrameLayout(activity)
        activity.setContentView(parent)
        val manager = parent.context.getSystemService(android.view.accessibility.AccessibilityManager::class.java)
        shadowOf(manager).setEnabled(true)
        assertTrue("The announcing view must use an enabled accessibility manager", manager.isEnabled)
        assertTrue("The announcing parent must be attached to the real activity window", parent.isAttachedToWindow)
        assertNotNull(parent.parent)
        val announcements = mutableListOf<String>()
        (parent.parent as ViewGroup).accessibilityDelegate = object : View.AccessibilityDelegate() {
            override fun onRequestSendAccessibilityEvent(host: ViewGroup, child: View,
                event: android.view.accessibility.AccessibilityEvent): Boolean {
                if (child === parent && event.eventType == android.view.accessibility.AccessibilityEvent.TYPE_ANNOUNCEMENT) {
                    assertEquals(0, parent.childCount)
                    announcements.add(event.text.joinToString(""))
                }
                return false
            }
        }
        try {
            val notice = NativeWordPrivacyNotice()
            notice.beforeReveal(parent)
            parent.addView(View(activity))
            notice.beforeReveal(parent)
            assertEquals(listOf("This screen hides your secret passphrase from TalkBack."), announcements)
            assertTrue(descendants(parent).filterIsInstance<TextView>().isEmpty())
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

    @Test fun wrongPasswordFeedbackStaysInsideTheKeyboardViewportAt320WithEnlargedText() {
        val controller = Robolectric.buildActivity(EditingActivity::class.java).setup().visible()
        val activity = controller.get()
        activity.resources.updateConfiguration(Configuration(activity.resources.configuration).apply {
            screenWidthDp = 320; fontScale = 1.3f
        }, activity.resources.displayMetrics)
        val fonts = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
            .invoke(activity.assets, fonts.absolutePath) as Int) != 0)
        val root = FrameLayout(activity)
        activity.setContentView(root)
        try {
            for (purpose in listOf(WalletPasscodePurpose.UNLOCK, WalletPasscodePurpose.OLD_PASSCODE)) {
                val overlay = WalletPasswordOverlay(activity, purpose,
                    { _, _ -> error("No credential attempt") }, { it(Result.success(Unit)) }, {})
                try {
                    overlay.present(root)
                    settle(root, 320, 740)
                    shadowOf(Looper.getMainLooper()).idleFor(java.time.Duration.ofMillis(48))
                    overlay.dispatchApplyWindowInsets(WindowInsets.Builder()
                        .setInsets(WindowInsets.Type.systemBars(), Insets.of(0, 24, 0, 24))
                        .setInsets(WindowInsets.Type.ime(), Insets.of(0, 0, 0, 285))
                        .setVisible(WindowInsets.Type.ime(), true).build())
                    overlay.showFeedback(VaultFailure(VaultFailureCode.PASSCODE_MISMATCH))
                    settle(root, 320, 740)
                    shadowOf(Looper.getMainLooper()).idleFor(java.time.Duration.ofMillis(48))
                    val scroll = descendants(overlay).filterIsInstance<ScrollView>().single()
                    val bounds = android.graphics.Rect(0, 0, scroll.width, scroll.height)
                    overlay.offsetDescendantRectToMyCoords(scroll, bounds)
                    // This rectangle is the viewport, not coordinates inside the scrolled content.
                    bounds.offset(scroll.scrollX, scroll.scrollY)
                    val label = descendants(overlay).filterIsInstance<TextView>()
                        .single { it.text.toString() == "That password didn’t open a vault." }
                    val textBounds = android.graphics.Rect(0, 0, label.width, label.height)
                    overlay.offsetDescendantRectToMyCoords(label, textBounds)
                    assertTrue("$purpose feedback clipped: $textBounds / $bounds focus=${descendants(overlay).filterIsInstance<EditText>().first().hasFocus()} window=${activity.hasWindowFocus()} attached=${overlay.isAttachedToWindow} scroll=${scroll.scrollY}", bounds.contains(textBounds))
                    assertEquals(label.text.length, label.layout.getLineEnd(label.layout.lineCount - 1))
                    assertTrue(label.height >= label.layout.height)
                } finally { overlay.close(); shadowOf(Looper.getMainLooper()).idle() }
            }
        } finally { controller.pause().stop().destroy(); check(fonts.delete()) }
    }

    @Test fun emptyPinFeedbackTakesNoSpaceAndReturnsForMismatchAndWaitAtEveryWidth() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        val fonts = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
            .invoke(activity.assets, fonts.absolutePath) as Int) != 0)
        val root = FrameLayout(activity)
        activity.setContentView(root)
        try {
            for (width in listOf(320, 360, 375)) {
                activity.resources.updateConfiguration(Configuration(activity.resources.configuration).apply {
                    screenWidthDp = width; fontScale = 1.3f
                }, activity.resources.displayMetrics)
                val overlay = WalletPasscodeOverlay(activity, WalletPasscodePurpose.UNLOCK,
                    { _, _ -> error("No credential attempt") }, { it(Result.success(Unit)) }, {})
                try {
                    overlay.present(root)
                    settle(root, width, 740)
                    val message = WalletPasscodeOverlay::class.java.getDeclaredField("message")
                        .apply { isAccessible = true }.get(overlay) as TextView
                    assertEquals("$width idle feedback reserve", View.GONE, message.visibility)
                    overlay.showFeedback(VaultFailure(VaultFailureCode.PASSCODE_MISMATCH))
                    settle(root, width, 740)
                    assertEquals(View.VISIBLE, message.visibility)
                    assertTrue(message.text.isNotEmpty())
                    message.text = ""
                    settle(root, width, 740)
                    assertEquals(View.GONE, message.visibility)
                    overlay.showFeedback(VaultFailure(VaultFailureCode.PASSCODE_DELAYED, waitMs = 60_000))
                    settle(root, width, 740)
                    assertEquals(View.VISIBLE, message.visibility)
                    assertTrue(message.text.isNotEmpty())
                } finally { overlay.close(); shadowOf(Looper.getMainLooper()).idle() }
            }
        } finally { controller.pause().stop().destroy(); check(fonts.delete()) }
    }

    @Config(qualifiers = "w320dp-h740dp")
    @Test fun compactPasswordTitlesStayInTheViewportWithTheKeyboardAcrossPurposes() {
        val controller = Robolectric.buildActivity(EditingActivity::class.java).setup().visible()
        val activity = controller.get()
        activity.resources.updateConfiguration(Configuration(activity.resources.configuration).apply {
            screenWidthDp = 320; fontScale = 1.3f
        }, activity.resources.displayMetrics)
        val fonts = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
            .invoke(activity.assets, fonts.absolutePath) as Int) != 0)
        val root = FrameLayout(activity)
        activity.setContentView(root)
        try {
            for (purpose in WalletPasscodePurpose.entries) {
                val overlay = WalletPasswordOverlay(activity, purpose,
                    { _, _ -> error("No credential attempt") }, { it(Result.success(Unit)) }, {},
                    walletName = "Public Fixture",
                    switchCredential = if (purpose == WalletPasscodePurpose.UNLOCK) ({}) else null)
                try {
                    overlay.present(root)
                    settle(root, 320, 740)
                    shadowOf(Looper.getMainLooper()).idleFor(java.time.Duration.ofMillis(48))
                    overlay.dispatchApplyWindowInsets(WindowInsets.Builder()
                        .setInsets(WindowInsets.Type.systemBars(), Insets.of(0, 24, 0, 24))
                        .setInsets(WindowInsets.Type.ime(), Insets.of(0, 0, 0, 285))
                        .setVisible(WindowInsets.Type.ime(), true).build())
                    settle(root, 320, 740)
                    shadowOf(Looper.getMainLooper()).idleFor(java.time.Duration.ofMillis(48))
                    fun checkVisible() {
                        val scroll = descendants(overlay).filterIsInstance<ScrollView>().single()
                        val bounds = android.graphics.Rect(0, 0, scroll.width, scroll.height)
                        overlay.offsetDescendantRectToMyCoords(scroll, bounds)
                        // This rectangle is the viewport, not coordinates inside the scrolled content.
                        bounds.offset(scroll.scrollX, scroll.scrollY)
                        val title = descendants(overlay).filterIsInstance<NativeVizorText>().single {
                            it.isAccessibilityHeading && it.lineBoxSp == VaultFoundationTokens.title.lineHeightSp
                        }
                        val visible = android.graphics.Rect(0, 0, title.width, title.height)
                        overlay.offsetDescendantRectToMyCoords(title, visible)
                        assertTrue("$purpose title clipped: $visible / $bounds", bounds.contains(visible))
                        assertEquals(title.text.length, title.layout.getLineEnd(title.layout.lineCount - 1))
                        val field = descendants(overlay).filterIsInstance<EditText>().first()
                        val fieldBounds = android.graphics.Rect(0, 0, field.width, field.height)
                        overlay.offsetDescendantRectToMyCoords(field, fieldBounds)
                        assertTrue("$purpose input clipped: $fieldBounds / $bounds focus=${field.hasFocus()} window=${activity.hasWindowFocus()} attached=${overlay.isAttachedToWindow} scroll=${scroll.scrollY}", bounds.contains(fieldBounds))
                    }
                    checkVisible()
                    if (purpose == WalletPasscodePurpose.SET) {
                        descendants(overlay).filterIsInstance<EditText>().single().setText("PublicFixture1!")
                        descendants(overlay).filterIsInstance<Button>().single { it.text.toString() == "Continue" }.performClick()
                        settle(root, 320, 740)
                    shadowOf(Looper.getMainLooper()).idleFor(java.time.Duration.ofMillis(48))
                        checkVisible()
                    }
                } finally { overlay.close(); shadowOf(Looper.getMainLooper()).idle() }
            }
        } finally { controller.pause().stop().destroy(); check(fonts.delete()) }
    }

    @Config(qualifiers = "w320dp-h740dp")
    @Test fun compactPinShowsAllTenKeysAndDeleteWithoutScrollingAtFontScale13() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        activity.resources.updateConfiguration(Configuration(activity.resources.configuration).apply {
            screenWidthDp = 320; fontScale = 1.3f
        }, activity.resources.displayMetrics)
        val fonts = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
            .invoke(activity.assets, fonts.absolutePath) as Int) != 0)
        val root = FrameLayout(activity)
        activity.setContentView(root)
        try {
            for (purpose in listOf(WalletPasscodePurpose.UNLOCK, WalletPasscodePurpose.OLD_PASSCODE)) {
                val overlay = WalletPasscodeOverlay(activity, purpose,
                    { _, _ -> error("No credential attempt") }, { it(Result.success(Unit)) }, {},
                    switchCredential = if (purpose == WalletPasscodePurpose.UNLOCK) ({}) else null)
                try {
                    overlay.present(root)
                    overlay.dispatchApplyWindowInsets(WindowInsets.Builder()
                        .setInsets(WindowInsets.Type.systemBars(), Insets.of(0, 24, 0, 24)).build())
                    settle(root, 320, 740)
                    val scroll = descendants(overlay).filterIsInstance<ScrollView>().single()
                    assertEquals(0, scroll.scrollY)
                    val bounds = android.graphics.Rect(0, 0, scroll.width, scroll.height)
                    overlay.offsetDescendantRectToMyCoords(scroll, bounds)
                    val keys = descendants(overlay).filterIsInstance<Button>().filter { it.text.toString().toIntOrNull() != null }
                    assertEquals(10, keys.size)
                    fun visible(key: View) {
                        val rect = android.graphics.Rect(0, 0, key.width, key.height)
                        overlay.offsetDescendantRectToMyCoords(key, rect)
                        assertTrue("$purpose key clipped: $rect / $bounds", bounds.contains(rect))
                        assertEquals(76, key.height)
                    }
                    keys.forEach(::visible)
                    keys.single { it.text.toString() == "0" }.performClick()
                    settle(root, 320, 740)
                    val erase = descendants(overlay).filterIsInstance<Button>().single { it.contentDescription == "Delete" }
                    assertEquals(View.VISIBLE, erase.visibility)
                    visible(erase)
                } finally { overlay.close(); shadowOf(Looper.getMainLooper()).idle() }
            }
        } finally { controller.pause().stop().destroy(); check(fonts.delete()) }
    }

    @Config(qualifiers = "w320dp-h640dp")
    @Test fun currentPinKeepsItsDetailAndSixDotsAt320WithEnlargedTextAndReachableKeys() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        activity.resources.updateConfiguration(Configuration(activity.resources.configuration).apply {
            screenWidthDp = 320; screenHeightDp = 640; fontScale = 1.3f
        }, activity.resources.displayMetrics)
        val fonts = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
            .invoke(activity.assets, fonts.absolutePath) as Int) != 0)
        val root = FrameLayout(activity)
        activity.setContentView(root)
        val overlay = WalletPasscodeOverlay(activity, WalletPasscodePurpose.OLD_PASSCODE,
            { _, _ -> error("No credential submitted") }, { it(Result.success(Unit)) }, {})
        try {
            overlay.present(root)
            settle(activity.window.decorView, 320, 640)
            val detail = descendants(overlay).filterIsInstance<TextView>().single {
                it.text.toString() == activity.getString(R.string.native_wallet_current_detail)
            }
            assertTrue(detail.height >= detail.layout.height)
            assertEquals(detail.text.length, detail.layout.getLineEnd(detail.layout.lineCount - 1))
            val dots = descendants(overlay).single {
                it.contentDescription == activity.getString(R.string.native_wallet_digits_entered, 0)
            }
            assertTrue(dots.height >= 30)
            val scroll = descendants(overlay).filterIsInstance<ScrollView>().single()
            val rect = android.graphics.Rect()
            assertTrue("Six dots must be visible before scrolling", dots.getGlobalVisibleRect(rect))
            assertEquals(dots.height, rect.height())
            val keys = descendants(overlay).filterIsInstance<Button>().filter { it.text.length == 1 }
            assertEquals(10, keys.size)
            keys.forEach { key ->
                assertEquals(76, key.height)
                key.requestRectangleOnScreen(android.graphics.Rect(0, 0, key.width, key.height), true)
                assertTrue("Key must be reachable by scrolling", key.getGlobalVisibleRect(rect))
                assertEquals("digit=${key.text} scroll=${scroll.scrollY} viewport=${scroll.height} root=${root.height} rect=$rect", key.height, rect.height())
            }
        } finally {
            overlay.close(); shadowOf(Looper.getMainLooper()).idle()
            controller.pause().stop().destroy(); check(fonts.delete())
        }
    }

    @Test fun unavailableOptionalSetupEnrollmentContinuesOnceWithoutAnotherOptIn() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        val fonts = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
            .invoke(activity.assets, fonts.absolutePath) as Int) != 0)
        val coordinator = AndroidVaultCoordinator({ error("No protected storage") }, AndroidRustAdmission(),
            RoundScheduler(), Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                arrayOf(VaultNativeSessions::class.java)) { _, _, _ -> error("No native session") } as VaultNativeSessions,
            { error("No custody owner") }, {})
        var sessions = 0
        val publicNotices = mutableListOf<Pair<SetupBackupPhase, Boolean>>()
        val recovery = AndroidRecoveryOverlay(
            activity,
            {
                sessions++
                AndroidRecoverySession(SyntheticRecoveryNative(), SystemClock::elapsedRealtime,
                    AndroidRecoverySession.Mode.CREATE)
            },
            AndroidVaultProfile.entries.first(), coordinator, null, true, AndroidRecoverySession.Mode.CREATE, publicPhase = { phase, later -> publicNotices.add(phase to later) },
        ) {}
        try {
            org.robolectric.shadow.api.Shadow.extract<org.robolectric.shadows.ShadowBiometricManager>(
                activity.getSystemService(android.hardware.biometrics.BiometricManager::class.java))
                .setCanAuthenticate(false)
            org.robolectric.util.ReflectionHelpers.setField(recovery, "wantsBiometrics", true)
            AndroidRecoveryOverlay::class.java.getDeclaredMethod("presentSetupBiometric")
                .apply { isAccessible = true }.invoke(recovery)
            assertEquals(1, sessions)
            assertFalse(org.robolectric.util.ReflectionHelpers.getField<Boolean>(recovery, "wantsBiometrics"))
            assertNull(org.robolectric.util.ReflectionHelpers.getField<Any?>(recovery, "biometricEnrollment"))
            val labels = descendants(recovery).filterIsInstance<TextView>().map { it.text.toString() }
            assertEquals(listOf(SetupBackupPhase.INTRODUCTION to true), publicNotices)
            assertFalse(labels.any { it == "Not now" || it.startsWith("Use biometrics") })
        } finally {
            recovery.close()
            controller.pause().stop().destroy()
            check(fonts.delete())
        }
    }

    @Test fun creationHasNoInputTimerAndKeepsSecurityWarningsWithOwnedWakeGrant() =
        checkWordScreen(AndroidRecoverySession.Mode.CREATE)

    @Test fun confirmedBackupOffersSaveWalletWithTheExistingRationale() =
        checkWordScreen(AndroidRecoverySession.Mode.CREATE, confirmed = true)

    @Test fun committingKeepsTheInitiatingPageAndBlocksUserInputUntilSettlement() {
        checkBusyRecovery(retry = false)
    }

    @Test fun committingStorageRetryRestoresTheExistingInteractiveRetryPage() {
        checkBusyRecovery(retry = true)
    }

    @Test fun committingCredentialRetryKeepsItsOwnBackCancellation() {
        checkBusyRecovery(retry = true, credentialRetry = true)
    }

    private fun checkBusyRecovery(retry: Boolean, credentialRetry: Boolean = false) {
        for (mode in listOf(AndroidRecoverySession.Mode.RESTORE)) {
            val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
            val activity = controller.get()
            val fonts = repositoryFontAssets()
            check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
                .invoke(activity.assets, fonts.absolutePath) as Int) != 0)
            val native = SyntheticRecoveryNative()
            val session = AndroidRecoverySession(native, SystemClock::elapsedRealtime, mode)
            if (mode == AndroidRecoverySession.Mode.CREATE) {
                session.startQuiz()
                repeat(24) { session.chooseQuiz(session.quizGeneration, 0) }
            } else repeat(24) { session.replacePrefix(native.dictionaryWords[0]); session.select(0) }
            val coordinator = AndroidVaultCoordinator({ error("No protected storage") }, AndroidRustAdmission(),
                RoundScheduler(), Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                    arrayOf(VaultNativeSessions::class.java)) { _, _, _ -> error("No native session") } as VaultNativeSessions,
                { error("No custody owner") }, {})
            val completions = mutableListOf<Result<Unit>>()
            val overlay = AndroidRecoveryOverlay(activity, session, AndroidVaultProfile.STRONGBOX, coordinator, publicPhase = { _, _ -> }) {
                completions.add(it)
            }
            val root = FrameLayout(activity)
            activity.setContentView(root)
            shadowOf(activity.getSystemService(android.view.accessibility.AccessibilityManager::class.java)).setEnabled(true)
            val busyAnnouncements = mutableListOf<String>()
            (root.parent as ViewGroup).accessibilityDelegate = object : View.AccessibilityDelegate() {
                override fun onRequestSendAccessibilityEvent(host: ViewGroup, child: View,
                    event: android.view.accessibility.AccessibilityEvent): Boolean {
                    if (event.eventType == android.view.accessibility.AccessibilityEvent.TYPE_ANNOUNCEMENT &&
                        event.text.joinToString("") == "Protecting your vault") busyAnnouncements.add("busy")
                    return false
                }
            }
            try {
                overlay.present(root)
                settle(root, 375, 812)
                val action = overlay.findViewById<Button>(R.id.vault_native_recovery_primary)
                val title = overlay.findViewById<TextView>(R.id.vault_native_recovery_title)
                val titleText = title.text.toString()
                val actionBounds = android.graphics.Rect(action.left, action.top, action.right, action.bottom)
                if (mode == AndroidRecoverySession.Mode.RESTORE) session.beginConfirmation()
                // UI-state fixture only: preserve the real session's draft for
                // close/interrupt, without authorizing a storage operation.
                org.robolectric.util.ReflectionHelpers.setField(session, "phase", AndroidRecoverySession.Phase.COMMITTING)
                org.robolectric.util.ReflectionHelpers.setField(overlay, "retainCommitSurface", true)
                AndroidRecoveryOverlay::class.java.getDeclaredMethod("render").apply { isAccessible = true }.invoke(overlay)
                settle(root, 375, 812)
                assertSame(action, overlay.findViewById<Button>(R.id.vault_native_recovery_primary))
                assertSame(title, overlay.findViewById<TextView>(R.id.vault_native_recovery_title))
                assertEquals(titleText, title.text.toString())
                assertEquals(actionBounds, android.graphics.Rect(action.left, action.top, action.right, action.bottom))
                assertFalse(action.isEnabled)
                assertEquals("Protecting your vault", action.stateDescription)
                assertTrue(descendants(overlay).filterIsInstance<NativeSecretWordCell>().all { it.isCovered })
                assertEquals(listOf("busy"), busyAnnouncements)
                val spinner = descendants(overlay).filterIsInstance<android.widget.ProgressBar>().single()
                assertTrue(spinner.isIndeterminate)
                assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO, spinner.importantForAccessibility)
                val spinnerBounds = android.graphics.Rect()
                spinner.getHitRect(spinnerBounds)
                assertTrue("Spinner must stay inside its initiating action", actionBounds.contains(spinnerBounds))
                action.performClick()
                overlay.findViewById<View>(R.id.vault_native_recovery_close).performClick()
                assertTrue(overlay.handleBack())
                assertSame(root, overlay.parent)
                assertTrue(completions.isEmpty())
                if (retry) {
                    var retryCount = 0
                    AndroidRecoveryOverlay::class.java.getDeclaredMethod("retrySetup",
                        VaultFailureCode::class.java, kotlin.jvm.functions.Function0::class.java)
                        .apply { isAccessible = true }.invoke(overlay,
                            if (credentialRetry) VaultFailureCode.PASSCODE_UNAVAILABLE else VaultFailureCode.STORAGE,
                            { retryCount++; false })
                    settle(root, 375, 812)
                    if (credentialRetry) {
                        assertTrue(descendants(root).filterIsInstance<WalletPasscodeOverlay>().single().isShown)
                        assertTrue(overlay.handleBack())
                        shadowOf(Looper.getMainLooper()).idle()
                        assertNull("The retry credential's Back must retain its cancellation behaviour", overlay.parent)
                        assertEquals(VaultFailureCode.CANCELLED,
                            (completions.single().exceptionOrNull() as VaultFailure).code)
                        assertEquals(1, native.aborts)
                        continue
                    }
                    assertTrue(overlay.isEnabled)
                    assertTrue(descendants(overlay).none { it is android.widget.ProgressBar })
                    val retryAction = overlay.findViewById<Button>(R.id.vault_native_recovery_primary)
                    assertTrue(retryAction.isEnabled)
                    assertEquals(activity.getString(R.string.native_recovery_retry_action), retryAction.text.toString())
                    retryAction.performClick()
                    assertEquals(1, retryCount)
                }
                overlay.interrupt()
                assertNull(overlay.parent)
                assertEquals(AndroidRecoverySession.Phase.CLOSED, session.phase)
                assertEquals(1, native.aborts)
                assertEquals(VaultFailureCode.INACTIVE, (completions.single().exceptionOrNull() as VaultFailure).code)
            } finally { overlay.close(); controller.pause().stop().destroy(); check(fonts.delete()) }
        }
    }

    @Test fun recoveryDoesNotChangeAnotherKeepAwakeOwner() =
        checkWordScreen(AndroidRecoverySession.Mode.CREATE, keepAwake = true)

    @Test fun mismatchedBackupReturnsToTheSameEditorWithoutSuccess() =
        checkWordScreen(AndroidRecoverySession.Mode.CREATE, confirmed = true, backupFailure = 24)

    @Test fun exhaustedBackupActionShowsSameWordsWithoutClosingTheOverlay() =
        checkWordScreen(AndroidRecoverySession.Mode.CREATE, confirmed = true, backupFailure = 25)

    @Test fun exhaustedBackupCloseKeepsItsDistinctDefinitelyUnsavedResultAfterExactCleanup() {
        checkWordScreen(AndroidRecoverySession.Mode.CREATE, confirmed = true, backupFailure = 25, exhaustedExit = "close")
    }

    @Test fun exhaustedBackupBackDelegateKeepsTheSameDefinitelyUnsavedResult() {
        // Both MainActivity Back handlers delegate to this exact overlay.close().
        checkWordScreen(AndroidRecoverySession.Mode.CREATE, confirmed = true, backupFailure = 25, exhaustedExit = "back")
    }
    private fun checkWordScreen(mode: AndroidRecoverySession.Mode, confirmed: Boolean = false,
                                keepAwake: Boolean = false, backupFailure: Int? = null,
                                exhaustedExit: String? = null) {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = controller.get()
        val fonts = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
            .invoke(activity.assets, fonts.absolutePath) as Int) != 0)
        val native = SyntheticRecoveryNative()
        val session = AndroidRecoverySession(native, SystemClock::elapsedRealtime, mode)
        if (confirmed) session.startQuiz()
        val coordinator = AndroidVaultCoordinator({ error("No protected storage") }, AndroidRustAdmission(),
            RoundScheduler(), Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                arrayOf(VaultNativeSessions::class.java)) { _, _, _ -> error("No native session") } as VaultNativeSessions,
            { error("No custody owner") }, {})
        val completions = mutableListOf<Result<Unit>>()
        val idle = AndroidIdlePreferenceController(
            { activity.window.attributes.flags and WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0 },
            { if (it) activity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                else activity.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON) }, RoundScheduler())
        val parent = activity.findViewById<ViewGroup>(android.R.id.content)
        val publicPhases = mutableListOf<SetupBackupPhase>()
        var publicCover: SetupFrameCover? = null
        lateinit var overlay: AndroidRecoveryOverlay
        overlay = AndroidRecoveryOverlay(activity, session, AndroidVaultProfile.entries.first(), coordinator, idle = idle,
            publicPhase = { phase, _ ->
                publicCover?.close()
                publicCover = SetupFrameCover(parent) { overlay.detachForPublic() }
                publicPhases.add(phase)
            }) { completions.add(it) }
        if (keepAwake) activity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        else activity.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        val manager = parent.context.getSystemService(android.view.accessibility.AccessibilityManager::class.java)
        shadowOf(manager).setEnabled(true)
        assertTrue("The announcing view must use an enabled accessibility manager", manager.isEnabled)
        assertTrue("The announcing parent must be attached to the real activity window", parent.isAttachedToWindow)
        assertNotNull(parent.parent)
        val privacyAnnouncements = mutableListOf<String>()
        (parent.parent as ViewGroup).accessibilityDelegate = object : View.AccessibilityDelegate() {
            override fun onRequestSendAccessibilityEvent(host: ViewGroup, child: View,
                event: android.view.accessibility.AccessibilityEvent): Boolean {
                if (child === parent && event.eventType == android.view.accessibility.AccessibilityEvent.TYPE_ANNOUNCEMENT) {
                    val message = event.text.joinToString("")
                    if (message == activity.getString(R.string.native_phrase_talkback_warning)) {
                        assertNull(overlay.parent)
                        privacyAnnouncements.add(message)
                    }
                }
                return false
            }
        }
        try {
            overlay.present(parent)
            parent.measure(View.MeasureSpec.makeMeasureSpec(375, View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(812, View.MeasureSpec.EXACTLY))
            parent.layout(0, 0, 375, 812)
            assertEquals(listOf("This screen hides your secret passphrase from TalkBack."), privacyAnnouncements)
            assertFalse(descendants(overlay).filterIsInstance<TextView>().any {
                it.text.toString() == activity.getString(R.string.native_phrase_talkback_warning)
            })
            if (mode == AndroidRecoverySession.Mode.CREATE && !confirmed) {
                assertEquals(listOf(SetupBackupPhase.INTRODUCTION), publicPhases)
                assertTrue(overlay.isPubliclyDetached)
                assertEquals(0, native.aborts)
                assertTrue(checkNotNull(publicCover).acknowledge())
                overlay.continuePublicBackup("revealWords")
                settle(parent, 375, 812)
            }
            assertTrue(activity.window.attributes.flags and WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0)
            if (confirmed) {
                val count = when (backupFailure) { 24 -> 1; 25 -> 3; else -> 24 }
                repeat(count) { step ->
                    val option = if (backupFailure != null) 2 else 1
                    val choice = quizButtons(overlay).single { it.tag == "backup-option-$option" }
                    assertTrue(choice.isEnabled)
                    assertFalse(descendants(overlay).filterIsInstance<TextView>().any { it.text.toString() == "Backup confirmed" })
                    choice.performClick()
                    choice.performClick()
                    assertEquals(step + 1, native.quizChoices)
                    assertFalse(choice.isClickable)
                    if (exhaustedExit == "during-feedback") {
                        overlay.close()
                        shadowOf(Looper.getMainLooper()).idleFor(java.time.Duration.ofMillis(600))
                        assertEquals(AndroidRecoverySession.Phase.CLOSED, session.phase)
                        assertNull(overlay.parent)
                        assertEquals(1, native.quizChoices)
                        assertEquals(1, native.aborts)
                        return
                    }
                    shadowOf(Looper.getMainLooper()).idleFor(java.time.Duration.ofMillis(if (backupFailure != null) 521 else 261))
                }
            }
            val labels = descendants(overlay).filterIsInstance<TextView>().map { it.text.toString() }
            if (backupFailure != null) {
                assertFalse("Backup confirmed" in labels)
                assertFalse("Save vault" in labels)
                assertFalse(session.quizVerified)
                assertEquals(0, native.resets)
                assertEquals(0, native.aborts)
                if (backupFailure == 24) {
                    assertEquals(AndroidRecoverySession.Phase.CONFIRMING, session.phase)
                    assertEquals(0, session.quizIndex)
                    assertTrue("2 wrong picks left" in labels)
                    assertEquals(5, quizButtons(overlay).size)
                    assertTrue(descendants(overlay).none { it is EditText || it is NativeSecretWordCell })
                    assertTrue(completions.isEmpty())
                } else {
                    assertEquals(AndroidRecoverySession.Phase.EXHAUSTED, session.phase)
                    assertEquals(SetupBackupPhase.EXHAUSTED, publicPhases.last())
                    assertTrue(overlay.isPubliclyDetached)
                    assertFalse(overlay.handleBack())
                    if (exhaustedExit != null) {
                        // Public Back/exit invokes exact cancellation; no hidden native control is activated.
                        overlay.close()
                        assertEquals(VaultFailureCode.BACKUP_EXHAUSTED,
                            (completions.single().exceptionOrNull() as VaultFailure).code)
                        assertEquals(AndroidRecoverySession.Phase.CLOSED, session.phase)
                        assertNull(overlay.parent)
                        assertNull(session.quizIndex)
                        assertFalse(native.owned)
                        assertEquals(1, native.aborts)
                        return
                    }
                    assertTrue(checkNotNull(publicCover).acknowledge())
                    overlay.continuePublicBackup("showWordsAgain")
                    assertTrue(completions.isEmpty())
                    assertEquals(1, native.creates)
                    assertEquals(AndroidRecoverySession.Phase.REVEALING, session.phase)
                    assertEquals(24, session.selectedCount)
                    assertEquals(0, session.wordIndex(0))
                    assertFalse(session.quizVerified)
                    assertNull(session.quizIndex)
                    settle(parent, 375, 812)
                    assertEquals(24, descendants(overlay).filterIsInstance<NativeSecretWordCell>().size)
                    assertTrue(completions.isEmpty())
                    assertEquals(1, native.creates)
                    assertEquals(0, native.aborts)
                    assertEquals(0, native.resets)
                }
                return
            }
            if (confirmed) {
                assertEquals(SetupBackupPhase.CONFIRMED, publicPhases.last())
                assertTrue(overlay.isPubliclyDetached)
                assertTrue(session.quizVerified)
                assertTrue(descendants(parent).none { it is NativeSecretWordCell || it is EditText })
                assertEquals(0, native.aborts)
                return
            }
            assertNoInputTimer(overlay)
            val sharingWarning = "Never type these words into another phone or app."
            val warning = descendants(overlay).filterIsInstance<TextView>()
                .single { it.text.contains(sharingWarning) }
            val grid = descendants(overlay).filterIsInstance<NativeSecretWordGrid>().single()
            val card = grid.parent as NativeSeedPhraseCard
            assertEquals(28f, (card.background as android.graphics.drawable.GradientDrawable).cornerRadius, 0.01f)
            assertEquals(12, card.paddingLeft)
            assertEquals(12, card.paddingTop)
            assertFalse("of 24" in labels)
            val parent = card.parent as ViewGroup
            val warningBlock = warning.parent as ViewGroup
            assertSame(parent, warningBlock.parent)
            assertTrue(parent.indexOfChild(warningBlock) > parent.indexOfChild(card))
            assertTrue("Write these 24 words on paper, in order." in labels)
            assertTrue(sharingWarning in labels)
            val cells = descendants(card).filterIsInstance<NativeSecretWordCell>()
            assertEquals((1..24).map { "Word $it" },
                cells.map { it.createAccessibilityNodeInfo().contentDescription.toString() })
            assertEquals(3, (grid.getChildAt(0) as LinearLayout).childCount)
            assertEquals(8, grid.childCount)
            assertEquals("I wrote them down", overlay.findViewById<Button>(R.id.vault_native_recovery_primary).text.toString())
            val icon = descendants(warningBlock).filterIsInstance<ImageView>().single()
            assertNotNull(icon.drawable)
            assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO, icon.importantForAccessibility)
            assertEquals(16f, warning.textSize)
            assertEquals(0, labels.count {
                it == activity.getString(R.string.native_phrase_expiry)
            })
            assertEquals(1, labels.count { it == sharingWarning })
        } finally {
            overlay.close()
            publicCover?.close()
            assertEquals(keepAwake, activity.window.attributes.flags and WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0)
            controller.pause().stop().destroy()
            check(fonts.delete())
        }
    }

    private fun assertNoInputTimer(root: View) {
        assertFalse(descendants(root).filterIsInstance<TextView>().any {
            it.text.startsWith("Time remaining ")
        })
    }

    @Test fun quizFeedbackCannotReopenAfterClose() {
        checkWordScreen(AndroidRecoverySession.Mode.CREATE, confirmed = true,
            backupFailure = 24, exhaustedExit = "during-feedback")
    }

    private fun assertRestoreEntry(overlay: AndroidRecoveryOverlay, position: String, enabled: Boolean) {
        val departing = descendants(overlay).filterIsInstance<NativeSecretWordCell>()
        assertTrue(departing.size <= 1)
        assertTrue(departing.all { it.importantForAccessibility == View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS })
        // Cosmetic index-only departure is bounded; the authoritative count below is already advanced.
        shadowOf(Looper.getMainLooper()).idleFor(java.time.Duration.ofMillis(900))
        assertTrue(descendants(overlay).none { it is NativeSecretWordCell })
        val input = overlay.findViewById<EditText>(R.id.vault_native_recovery_word_input)
        assertEquals(VaultFoundationTokens.title2.typeface(), input.typeface)
        assertEquals(1, descendants(overlay).filterIsInstance<EditText>().size)
        val positions = descendants(overlay).filterIsInstance<TextView>()
            .map { it.text.toString() }.filter { it.isNotEmpty() && it.all(Char::isDigit) }
        assertEquals(listOf(position.toInt().toString()), positions)
        val word = position.toInt()
        val detail = "${word - 1} of 24 words entered · Word $word"
        val progress = overlay.findViewById<NativeSetupProgress>(R.id.vault_native_setup_progress)
        assertEquals("Step 3 of 3: Back up", progress.createAccessibilityNodeInfo().contentDescription)
        assertEquals(detail, progress.createAccessibilityNodeInfo().stateDescription)
        assertEquals(0.08f + 0.92f * (word - 1) / 24, progress.fraction, 0.001f)
        assertFalse(descendants(overlay).filterIsInstance<TextView>().any { it.text.toString() == detail })
        val next = overlay.findViewById<Button>(R.id.vault_native_recovery_primary)
        assertEquals("Continue", next.text.toString())
        assertEquals(enabled, next.isEnabled)
    }

    private fun checkPresentation(confirming: Boolean, dark: Boolean,
                                  fontScale: Float = 1f, completeConfirmation: Boolean = false) {
        val activityController = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = activityController.get()
        val fontAssets = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
            .invoke(activity.assets, fontAssets.absolutePath) as Int) != 0)
        activity.resources.updateConfiguration(Configuration(activity.resources.configuration).apply {
            this.fontScale = fontScale
            uiMode = (uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or
                if (dark) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO
        }, activity.resources.displayMetrics)
        val displayedDark = dark
        val native = SyntheticRecoveryNative()
        val session = AndroidRecoverySession(native, SystemClock::elapsedRealtime,
            if (confirming) AndroidRecoverySession.Mode.CREATE else AndroidRecoverySession.Mode.RESTORE)
        if (confirming) session.startQuiz()
        val coordinator = AndroidVaultCoordinator({ error("No protected storage") }, AndroidRustAdmission(),
            RoundScheduler(), Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                arrayOf(VaultNativeSessions::class.java)) { _, _, _ -> error("No native session") } as VaultNativeSessions,
            { error("No custody owner") }, {})
        val root = FrameLayout(activity)
        activity.setContentView(root)
        var publicPhase: SetupBackupPhase? = null
        var publicCover: SetupFrameCover? = null
        lateinit var overlay: AndroidRecoveryOverlay
        overlay = AndroidRecoveryOverlay(activity, session, AndroidVaultProfile.entries.first(), coordinator,
            publicPhase = { phase, _ ->
                publicCover = SetupFrameCover(root) { overlay.detachForPublic() }
                publicPhase = phase
            }) {}
        overlay.present(root)
        fun layout() = settle(root, if (fontScale >= 1.3f) 320 else 375, if (fontScale >= 1.3f) 568 else 812)
        try {
            layout()
            if (fontScale >= 1.3f) {
                overlay.dispatchApplyWindowInsets(WindowInsets.Builder()
                    .setInsets(WindowInsets.Type.systemBars(), Insets.of(0, 24, 0, 24))
                    .setInsets(WindowInsets.Type.ime(), Insets.of(0, 0, 0, 260)).build())
                layout()
                val scroll = descendants(overlay).filterIsInstance<ScrollView>().single()
                assertTrue("The input form must retain a usable viewport", scroll.height >= 48)
                assertTrue(overlay.findViewById<View>(R.id.vault_native_recovery_close).isShown)
                val header = descendants(overlay).filterIsInstance<TextView>().single { label ->
                    label.isAccessibilityHeading && (label.text.startsWith("Select word") ||
                        label.text.toString() == "Enter your secret passphrase")
                }
                assertTrue(header.maxLines > 1)
                for (line in 0 until header.lineCount) assertEquals(0, header.layout.getEllipsisCount(line))
                assertEquals(header.text.length, header.layout.getLineEnd(header.lineCount - 1))
            }
            if (confirming) {
                assertNoInputTimer(overlay)
                assertTrue(descendants(overlay).none { it is EditText || it is NativeSecretWordCell })
                val progress = overlay.findViewById<NativeSetupProgress>(R.id.vault_native_setup_progress)
                assertEquals("Step 3 of 3: Back up", progress.createAccessibilityNodeInfo().contentDescription)
                assertEquals(0.08f, progress.fraction, 0.001f)
                val choices = quizButtons(overlay)
                assertEquals(5, choices.size)
                assertEquals(5, choices.map { it.text.first() }.toSet().size)
                for ((index, choice) in choices.withIndex()) {
                    assertTrue(choice.isShown)
                    assertTrue(choice.height >= 48)
                    assertNull(choice.createAccessibilityNodeInfo().text)
                    assertEquals("Option ${index + 1}", choice.createAccessibilityNodeInfo().contentDescription)
                    assertEquals(if (displayedDark) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO,
                        choice.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK)
                }
                if (completeConfirmation) {
                    for (word in 0..23) {
                        assertEquals(word, session.quizIndex)
                        assertEquals(0.08f + 0.92f * word / 24,
                            overlay.findViewById<NativeSetupProgress>(R.id.vault_native_setup_progress).fraction, 0.001f)
                        assertFalse(session.quizVerified)
                        quizButtons(overlay).first().performClick()
                        shadowOf(Looper.getMainLooper()).idleFor(java.time.Duration.ofMillis(600))
                    }
                    assertTrue(session.quizVerified)
                    assertEquals(SetupBackupPhase.CONFIRMED, publicPhase)
                    assertTrue(overlay.isPubliclyDetached)
                    assertEquals(24, native.quizChoices)
                } else {
                    choices.elementAt(1).performClick()
                    assertEquals(0, session.quizIndex)
                    assertEquals(2, session.quizTriesLeft)
                    assertTrue(session.quizWrong)
                    assertEquals(5, quizButtons(overlay).size)
                    assertTrue(descendants(overlay).none { it is EditText || it is NativeSecretWordCell })
                }
                return
            }
            val input = descendants(overlay).filterIsInstance<EditText>().single()
            assertEquals(VaultFoundationTokens.title2.typeface(), input.typeface)
            assertEquals("lnum", input.fontFeatureSettings)
            if (fontScale >= 1.3f) {
                assertEquals("word 1", input.hint.toString())
                // The source scales the font, not its logical tracking.
                assertEquals(-0.3f, input.letterSpacing * input.textSize / input.resources.displayMetrics.density, 0.0001f)
                val available = input.width - input.compoundPaddingLeft - input.compoundPaddingRight
                assertTrue(android.text.Layout.getDesiredWidth(input.hint, input.paint) <= available + 1f)
            }
            assertEquals(if (dark) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO,
                activity.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK)
            assertEquals(if (displayedDark) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO,
                input.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK)
            assertRestoreEntry(overlay, "01", enabled = false)
            val progress = overlay.findViewById<NativeSetupProgress>(R.id.vault_native_setup_progress)
            assertEquals("Step 3 of 3: Back up", progress.contentDescription)
            assertEquals(0.08f, progress.fraction, 0.001f)
            fun subtitle(copy: String) = descendants(overlay).filterIsInstance<TextView>()
                .single { it.text.toString() == copy }
            // Keyboard dismissal restores scroll; header geometry within the native form stays fixed.
            fun headerPosition(label: View) = listOf(label.left, label.top, label.width)
            val entryTitle = overlay.findViewById<TextView>(R.id.vault_native_recovery_title)
            val entrySubtitle = subtitle("Enter your 24 words in order.")
            val entryTitlePosition = headerPosition(entryTitle)
            val entrySubtitlePosition = headerPosition(entrySubtitle)
            assertNoInputTimer(overlay)
            val ordinal = progress.stateDescription
            input.setText("zzzzzzzz")
            input.onEditorAction(EditorInfo.IME_ACTION_NEXT)
            layout()
            assertEquals(ordinal, progress.stateDescription)
            val message = descendants(overlay).filterIsInstance<TextView>().single { it.text.toString() == errorCopy }
            assertEquals(View.VISIBLE, message.parent.let { it as View }.visibility)
            assertEquals(Color.parseColor(if (displayedDark) "#C06ECE" else "#AB40BF"), message.currentTextColor)
            val row = message.parent as ViewGroup
            val inputContainer = (input.parent as View).parent as View
            val form = inputContainer.parent as ViewGroup
            assertSame(form, row.parent)
            assertEquals(form.indexOfChild(inputContainer) + 1, form.indexOfChild(row))
            assertTrue(row.top >= inputContainer.bottom)
            val icon = descendants(row).filterIsInstance<ImageView>().single()
            assertNotNull(icon.drawable)
            assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO, icon.importantForAccessibility)
            assertEquals(message.currentTextColor, icon.imageTintList!!.defaultColor)
            assertEquals(R.drawable.vault_icon_warning, shadowOf(icon.drawable).createdFromResId)
            assertPrivateInput(input)
            assertEquals(errorCopy, message.createAccessibilityNodeInfo().text.toString())

            input.setText("aa")
            layout()
            assertEquals(View.GONE, row.visibility)
            assertTrue("Matching suggestions must return after an invalid submission",
                overlay.findViewById<Button>(R.id.vault_native_recovery_suggestion_0).isShown)
            assertEquals(ordinal, progress.stateDescription)
            assertPrivateInput(input)
            input.setText(native.dictionaryWords.first())
            input.onEditorAction(EditorInfo.IME_ACTION_NEXT)
            layout()
            assertEquals(View.GONE, row.visibility)
            assertEquals(1, session.selectedCount)
            assertRestoreEntry(overlay, "02", enabled = false)
            assertEquals(0, native.restores)
            assertEquals(AndroidRecoverySession.Phase.ENTERING, session.phase)
            input.setText("unkn")
            assertRestoreEntry(overlay, "02", enabled = false)
            input.setText(session.dictionary[0])
            assertRestoreEntry(overlay, "02", enabled = true)
            overlay.findViewById<Button>(R.id.vault_native_recovery_primary).performClick()
            assertRestoreEntry(overlay, "03", enabled = false)
            repeat(21) {
                input.setText(session.dictionary[0])
                input.onEditorAction(EditorInfo.IME_ACTION_NEXT)
            }
            assertRestoreEntry(overlay, "24", enabled = false)
            input.setText(session.dictionary[0])
            overlay.findViewById<Button>(R.id.vault_native_recovery_primary).performClick()
            layout()
            val completed = overlay.findViewById<NativeSetupProgress>(R.id.vault_native_setup_progress)
            assertEquals("Step 3 of 3: Back up", completed.contentDescription)
            assertEquals(1f, completed.fraction, 0.001f)
            val title = overlay.findViewById<TextView>(R.id.vault_native_recovery_title)
            assertEquals("Enter your secret passphrase", title.text.toString())
            assertTrue(title.isAccessibilityHeading)
            val completeSubtitle = subtitle("Enter your 24 words in order.")
            assertEquals(entryTitlePosition, headerPosition(title))
            assertEquals(entrySubtitlePosition, headerPosition(completeSubtitle))
            assertEquals(Gravity.CENTER, completeSubtitle.gravity)
            assertTrue(descendants(overlay).none { it is EditText })
            assertTrue(descendants(overlay).filterIsInstance<NativeSecretWordCell>().none { it.isClickable })
            assertEquals("All 24 words entered.", subtitle("All 24 words entered.").text.toString())
            assertEquals(0, native.restores)
            val continueButton = overlay.findViewById<Button>(R.id.vault_native_recovery_primary)
            assertEquals("Continue", continueButton.text.toString())
            assertTrue(continueButton.performClick())
            assertEquals(1, native.restores)
        } finally {
            overlay.close()
            publicCover?.close()
            activityController.pause().stop().destroy()
            check(fontAssets.delete())
        }
    }

    private fun quizButtons(overlay: AndroidRecoveryOverlay): List<Button> =
        descendants(overlay).filterIsInstance<Button>().filter { (it.tag as? String)?.startsWith("backup-option-") == true }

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
