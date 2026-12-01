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

    @org.robolectric.annotation.GraphicsMode(org.robolectric.annotation.GraphicsMode.Mode.NATIVE)
    @Test fun walletStartMonthLightButtonsShareThePickerPlate() {
        assertMonthDialogButtonsSharePlate(AppAppearance.Theme.LIGHT)
    }

    @org.robolectric.annotation.GraphicsMode(org.robolectric.annotation.GraphicsMode.Mode.NATIVE)
    @Test fun walletStartMonthDarkButtonsShareThePickerPlate() {
        assertMonthDialogButtonsSharePlate(AppAppearance.Theme.DARK)
    }

    private fun assertMonthDialogButtonsSharePlate(theme: AppAppearance.Theme) {
        val activityController = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = activityController.get()
        AppAppearance.write(activity, theme)
        val fontAssets = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
            .invoke(activity.assets, fontAssets.absolutePath) as Int) != 0)
        val native = SyntheticRecoveryNative()
        val session = AndroidRecoverySession(native, SystemClock::elapsedRealtime,
            AndroidRecoverySession.Mode.RESTORE) { YearMonth.of(2026, 11) }
        repeat(24) { index ->
            native.dictionaryWords[index].forEach(session::type)
            session.select(index)
        }
        session.beginConfirmation()
        val coordinator = AndroidVaultCoordinator({ error("No protected storage") }, AndroidRustAdmission(),
            RoundScheduler(), Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                arrayOf(VaultNativeSessions::class.java)) { _, _, _ -> error("No native session") } as VaultNativeSessions,
            { error("No custody owner") }, {})
        val parent = FrameLayout(activity)
        activity.setContentView(parent)
        val overlay = AndroidRecoveryOverlay(activity, session, AndroidVaultProfile.entries.first(), coordinator) {}
        try {
            overlay.present(parent)
            overlay.findViewById<View>(R.id.vault_native_wallet_start_month).performClick()
            overlay.findViewById<View>(R.id.vault_native_wallet_start_month_picker).performClick()
            val dialog = ShadowDialog.getLatestDialog() as android.app.AlertDialog
            val decor = requireNotNull(dialog.window).decorView
            shadowOf(Looper.getMainLooper()).idle()
            val style = NativeVizorStyle(overlay.context)
            val density = activity.resources.displayMetrics.density
            fun dp(value: Int) = (value * density).toInt()
            decor.measure(View.MeasureSpec.makeMeasureSpec(dp(328), View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(dp(600), View.MeasureSpec.AT_MOST))
            decor.layout(0, 0, decor.measuredWidth, decor.measuredHeight)
            val bitmap = android.graphics.Bitmap.createBitmap(decor.width, decor.height,
                android.graphics.Bitmap.Config.ARGB_8888)
            try {
                decor.draw(android.graphics.Canvas(bitmap))
                val failures = mutableListOf<String>()
                for ((which, label) in listOf(
                    android.app.AlertDialog.BUTTON_POSITIVE to android.R.string.ok,
                    android.app.AlertDialog.BUTTON_NEGATIVE to android.R.string.cancel,
                )) {
                    val button = dialog.getButton(which)
                    val rect = android.graphics.Rect(0, 0, button.width, button.height)
                    (decor as ViewGroup).offsetDescendantRectToMyCoords(button, rect)
                    if (rect.width() < dp(48) || rect.height() < dp(48)) {
                        failures += "$which target is $rect, smaller than 48 dp"
                    }
                    if (button.text.toString() != activity.getString(label)) failures += "$which system label changed"
                    if (button.currentTextColor != style.heading) {
                        failures += "$which ink ${Integer.toHexString(button.currentTextColor)} != ${Integer.toHexString(style.heading)}"
                    }
                    val pixel = bitmap.getPixel(rect.centerX(), rect.top + dp(2))
                    if (pixel != style.base) failures += "$which row pixel ${Integer.toHexString(pixel)} != plate ${Integer.toHexString(style.base)}"
                }
                val background = decor.background as? android.graphics.drawable.GradientDrawable
                if (background?.color?.defaultColor != style.base ||
                    background.cornerRadius != dp(NativeUiRadii.SURFACE).toFloat()) {
                    failures += "dialog must have one rounded Vault surface behind picker and buttons"
                }
                val foregroundLuminance = Color.luminance(style.heading)
                val backgroundLuminance = Color.luminance(style.base)
                val contrast = (maxOf(foregroundLuminance, backgroundLuminance) + .05f) /
                    (minOf(foregroundLuminance, backgroundLuminance) + .05f)
                if (contrast < 4.5f) failures += "button contrast $contrast is below 4.5:1"
                assertTrue("$theme: ${failures.joinToString("; ")}", failures.isEmpty())
                dialog.getButton(android.app.AlertDialog.BUTTON_NEGATIVE).performClick()
                shadowOf(Looper.getMainLooper()).idle()
                assertFalse(dialog.isShowing)
                assertEquals(WalletStartChoice.None, session.walletStartChoice)
            } finally { bitmap.recycle() }
        } finally {
            overlay.close()
            activityController.pause().stop().destroy()
            check(fontAssets.delete())
        }
    }

    @Test fun explicitAppearanceMonthDialogKeepsActivityOwnerAndThemeColors() {
        for (theme in listOf(AppAppearance.Theme.LIGHT, AppAppearance.Theme.DARK)) {
            val activityController = Robolectric.buildActivity(Activity::class.java).setup().visible()
            val activity = activityController.get()
            AppAppearance.write(activity, theme)
            val fontAssets = repositoryFontAssets()
            check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
                .invoke(activity.assets, fontAssets.absolutePath) as Int) != 0)
            val native = SyntheticRecoveryNative()
            val session = AndroidRecoverySession(native, SystemClock::elapsedRealtime,
                AndroidRecoverySession.Mode.RESTORE) { YearMonth.of(2026, 11) }
            repeat(24) { index ->
                native.dictionaryWords[index].forEach(session::type)
                session.select(index)
            }
            session.beginConfirmation()
            val coordinator = AndroidVaultCoordinator({ error("No protected storage") }, AndroidRustAdmission(),
                RoundScheduler(), Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                    arrayOf(VaultNativeSessions::class.java)) { _, _, _ -> error("No native session") } as VaultNativeSessions,
                { error("No custody owner") }, {})
            val parent = FrameLayout(activity)
            activity.setContentView(parent)
            val overlay = AndroidRecoveryOverlay(activity, session, AndroidVaultProfile.entries.first(), coordinator) {}
            try {
                overlay.present(parent)
                overlay.findViewById<View>(R.id.vault_native_wallet_start_month).performClick()
                overlay.findViewById<View>(R.id.vault_native_wallet_start_month_picker).performClick()
                val dialog = ShadowDialog.getLatestDialog() as android.app.AlertDialog
                var owner: android.content.Context? = dialog.context
                while (owner is android.content.ContextWrapper && owner !== activity) {
                    val next = owner.baseContext
                    if (next === owner) break
                    owner = next
                }
                assertSame("$theme dialog must retain the real Activity owner", activity, owner)
                val attributes = dialog.context.obtainStyledAttributes(
                    intArrayOf(android.R.attr.textColorPrimary))
                val primary = try { attributes.getColor(0, Color.TRANSPARENT) } finally { attributes.recycle() }
                assertEquals(theme == AppAppearance.Theme.DARK, Color.luminance(primary) > 0.5f)
                assertTrue(dialog.isShowing)
            } finally {
                overlay.close()
                activityController.pause().stop().destroy()
                check(fontAssets.delete())
            }
        }
    }

    @Test fun walletStartMonthCommitsAKeyboardEditedYearBeforeOk() {
        val activityController = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = activityController.get()
        val fontAssets = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
            .invoke(activity.assets, fontAssets.absolutePath) as Int) != 0)
        val native = SyntheticRecoveryNative()
        val session = AndroidRecoverySession(native, SystemClock::elapsedRealtime,
            AndroidRecoverySession.Mode.RESTORE) { YearMonth.of(2026, 11) }
        repeat(24) { index ->
            native.dictionaryWords[index].forEach(session::type)
            session.select(index)
        }
        session.beginConfirmation()
        val coordinator = AndroidVaultCoordinator({ error("No protected storage") }, AndroidRustAdmission(),
            RoundScheduler(), Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                arrayOf(VaultNativeSessions::class.java)) { _, _, _ -> error("No native session") } as VaultNativeSessions,
            { error("No custody owner") }, {})
        val parent = FrameLayout(activity)
        activity.setContentView(parent)
        var keepAwake = false
        val idle = AndroidIdlePreferenceController({ keepAwake }, { keepAwake = it }, RoundScheduler())
        val overlay = AndroidRecoveryOverlay(
            activity, session, AndroidVaultProfile.entries.first(), coordinator, idle = idle) {}
        try {
            overlay.present(parent)
            assertTrue("Wallet start must keep the recovery wake lease", keepAwake)
            overlay.findViewById<View>(R.id.vault_native_wallet_start_month).performClick()
            overlay.findViewById<View>(R.id.vault_native_wallet_start_month_picker).performClick()
            val dialog = ShadowDialog.getLatestDialog() as android.app.AlertDialog
            val year = descendants(requireNotNull(dialog.window).decorView)
                .filterIsInstance<NumberPicker>()
                .single { it.contentDescription == "Month and year" }
            val yearInput = descendants(year).filterIsInstance<EditText>().single()
            assertTrue(yearInput.requestFocus())
            yearInput.setText("2019")

            dialog.getButton(android.app.AlertDialog.BUTTON_POSITIVE).performClick()

            assertEquals(WalletStartChoice.Month(201911), session.walletStartChoice)
        } finally {
            overlay.close()
            assertFalse("Closing recovery must release the wake lease", keepAwake)
            activityController.pause().stop().destroy()
            check(fontAssets.delete())
        }
    }

    @Test fun restoredWalletStartMatchesApprovedCopyBoundsAndBackOwnership() {
        val activityController = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = activityController.get()
        val fontAssets = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
            .invoke(activity.assets, fontAssets.absolutePath) as Int) != 0)
        val native = SyntheticRecoveryNative()
        var currentMonth = YearMonth.of(2026, 11)
        val session = AndroidRecoverySession(native, SystemClock::elapsedRealtime,
            AndroidRecoverySession.Mode.RESTORE) { currentMonth }
        repeat(24) { index ->
            native.dictionaryWords[index].forEach(session::type)
            session.select(index)
        }
        session.beginConfirmation()
        val coordinator = AndroidVaultCoordinator({ error("No protected storage") }, AndroidRustAdmission(),
            RoundScheduler(), Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                arrayOf(VaultNativeSessions::class.java)) { _, _, _ -> error("No native session") } as VaultNativeSessions,
            { error("No custody owner") }, {})
        val parent = FrameLayout(activity)
        activity.setContentView(parent)
        val overlay = AndroidRecoveryOverlay(activity, session, AndroidVaultProfile.entries.first(), coordinator) {}
        try {
            overlay.present(parent)
            val labels = descendants(overlay).filterIsInstance<TextView>().map { it.text.toString() }
            assertTrue("Restore vault" in labels)
            val title = descendants(overlay).filterIsInstance<TextView>()
                .single { it.text.toString() == "When was this vault first used?" }
            assertEquals(Gravity.CENTER, title.gravity)
            assertEquals(VaultFoundationTokens.title.typeface(), title.typeface)
            assertEquals(TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP,
                VaultFoundationTokens.title.sizeSp, title.resources.displayMetrics), title.textSize, .5f)
            assertTrue("Your wallet app looks for funds from this point on. Earlier is safe and only slower. Later can miss funds." in labels)
            assertTrue("I don’t know" in labels)
            assertTrue("Month and year" in labels)
            assertTrue("Block height" in labels)
            assertTrue("Continue" in descendants(overlay).filterIsInstance<Button>().map { it.text.toString() })

            fun choiceNode(id: Int): AccessibilityNodeInfo =
                overlay.findViewById<View>(id).createAccessibilityNodeInfo()
            val unknown = choiceNode(R.id.vault_native_wallet_start_none)
            assertTrue("Selected wallet start must be announced as checked", unknown.isCheckable && unknown.isChecked)
            assertEquals("android.widget.RadioButton", unknown.className.toString())
            assertEquals("I don’t know", unknown.text.toString())
            assertFalse(choiceNode(R.id.vault_native_wallet_start_month).isChecked)
            assertFalse(choiceNode(R.id.vault_native_wallet_start_height).isChecked)
            assertTrue(overlay.findViewById<View>(R.id.vault_native_wallet_start_month)
                .performAccessibilityAction(AccessibilityNodeInfo.ACTION_CLICK, null))
            assertTrue(choiceNode(R.id.vault_native_wallet_start_month).isChecked)
            assertFalse(choiceNode(R.id.vault_native_wallet_start_none).isChecked)
            assertEquals(WalletStartChoice.None, session.walletStartChoice)
            assertFalse(overlay.findViewById<Button>(R.id.vault_native_recovery_primary).isEnabled)
            overlay.findViewById<View>(R.id.vault_native_wallet_start_month_picker).performClick()
            val monthDialog = ShadowDialog.getLatestDialog()
            val dialogWindow = requireNotNull(monthDialog.window)
            assertTrue(dialogWindow.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE != 0)
            assertEquals(View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS,
                dialogWindow.decorView.importantForAutofill)
            assertEquals(View.IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS,
                dialogWindow.decorView.importantForContentCapture)
            assertTrue(dialogWindow.decorView.filterTouchesWhenObscured)
            val year = descendants(dialogWindow.decorView)
                .filterIsInstance<NumberPicker>()
                .single { it.contentDescription == "Month and year" }
            val month = descendants(dialogWindow.decorView)
                .filterIsInstance<NumberPicker>()
                .single { it.contentDescription == "Month" }
            year.value = 2025
            shadowOf(year).onValueChangeListener.onValueChange(year, 2026, 2025)
            month.value = 11
            shadowOf(month).onValueChangeListener.onValueChange(month, 10, 11)
            assertEquals(WalletStartChoice.None, session.walletStartChoice)
            assertTrue(monthDialog.isShowing)
            currentMonth = YearMonth.of(2025, 10)
            (monthDialog as android.app.AlertDialog)
                .getButton(android.app.AlertDialog.BUTTON_POSITIVE).performClick()
            assertEquals(WalletStartChoice.None, session.walletStartChoice)
            assertEquals(AndroidRecoverySession.Phase.WALLET_START, session.phase)
            assertEquals(parent, overlay.parent)
            assertFalse(overlay.findViewById<Button>(R.id.vault_native_recovery_primary).isEnabled)

            currentMonth = YearMonth.of(2026, 11)
            overlay.findViewById<View>(R.id.vault_native_wallet_start_month_picker).performClick()
            val confirmedDialog = ShadowDialog.getLatestDialog() as android.app.AlertDialog
            val confirmedYear = descendants(requireNotNull(confirmedDialog.window).decorView)
                .filterIsInstance<NumberPicker>().single { it.contentDescription == "Month and year" }
            val confirmedMonth = descendants(requireNotNull(confirmedDialog.window).decorView)
                .filterIsInstance<NumberPicker>().single { it.contentDescription == "Month" }
            confirmedYear.value = 2025
            shadowOf(confirmedYear).onValueChangeListener.onValueChange(confirmedYear, 2026, 2025)
            confirmedMonth.value = 11
            shadowOf(confirmedMonth).onValueChangeListener.onValueChange(confirmedMonth, 10, 11)
            confirmedDialog.getButton(android.app.AlertDialog.BUTTON_POSITIVE).performClick()
            assertEquals(WalletStartChoice.Month(202511), session.walletStartChoice)
            assertFalse(confirmedDialog.isShowing)

            currentMonth = YearMonth.of(2025, 10)
            overlay.findViewById<Button>(R.id.vault_native_recovery_primary).performClick()
            assertEquals(AndroidRecoverySession.Phase.WALLET_START, session.phase)
            assertEquals(parent, overlay.parent)
            assertFalse(overlay.findViewById<Button>(R.id.vault_native_recovery_primary).isEnabled)
            assertTrue(overlay.handleBack())
            assertEquals(AndroidRecoverySession.Phase.RESTORE_REVIEW, session.phase)
            assertEquals(24, session.selectedCount)
            assertTrue(overlay.handleBack())
            overlay.findViewById<View>(R.id.vault_native_wallet_start_height).performClick()
            overlay.findViewById<View>(R.id.vault_native_wallet_start_none).performClick()
            overlay.findViewById<View>(R.id.vault_native_wallet_start_month).performClick()
            assertEquals(AndroidRecoverySession.Phase.WALLET_START, session.phase)
            assertEquals(WalletStartChoice.None, session.walletStartChoice)
            assertEquals(parent, overlay.parent)
            assertFalse(overlay.findViewById<Button>(R.id.vault_native_recovery_primary).isEnabled)
            currentMonth = YearMonth.of(2026, 11)
            overlay.findViewById<View>(R.id.vault_native_wallet_start_month).performClick()
            assertEquals(WalletStartChoice.Month(202511), session.walletStartChoice)
            overlay.findViewById<View>(R.id.vault_native_wallet_start_height).performClick()
            assertTrue(choiceNode(R.id.vault_native_wallet_start_height).isChecked)
            assertFalse(choiceNode(R.id.vault_native_wallet_start_month).isChecked)
            assertNotNull(overlay.findViewById<EditText>(R.id.vault_native_wallet_start_height_input))
            assertEquals(WalletStartChoice.Month(202511), session.walletStartChoice)
            overlay.findViewById<View>(R.id.vault_native_wallet_start_none).performClick()
            assertEquals(WalletStartChoice.None, session.walletStartChoice)

            overlay.findViewById<View>(R.id.vault_native_wallet_start_height).performClick()
            val height = overlay.findViewById<EditText>(R.id.vault_native_wallet_start_height_input)
            assertNotNull(height)
            assertEquals(10, height.filters.filterIsInstance<android.text.InputFilter.LengthFilter>().single().max)
            assertTrue(height.imeOptions and EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING != 0)
            assertTrue(height.inputType and InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS != 0)
            assertEquals(SECRET_INPUT_PRIVATE_IME_OPTIONS, height.privateImeOptions)
            height.setText("419199")
            assertFalse(overlay.findViewById<Button>(R.id.vault_native_recovery_primary).isEnabled)
            height.setText("3493200")
            height.text.replace(0, height.length(), "3493200 (2026-11)")
            assertEquals("3493200", height.text.toString())
            assertEquals(WalletStartChoice.Height(3_493_200L), session.walletStartChoice)
            overlay.findViewById<View>(R.id.vault_native_wallet_start_month).performClick()
            assertEquals(WalletStartChoice.Month(202511), session.walletStartChoice)
            overlay.findViewById<View>(R.id.vault_native_wallet_start_height).performClick()
            val restoredHeight = overlay.findViewById<EditText>(R.id.vault_native_wallet_start_height_input)
            assertEquals("3493200", restoredHeight.text.toString())
            assertEquals(WalletStartChoice.Height(3_493_200L), session.walletStartChoice)
            assertTrue(overlay.findViewById<Button>(R.id.vault_native_recovery_primary).isEnabled)
            restoredHeight.setText("4294967295")
            assertTrue(overlay.findViewById<Button>(R.id.vault_native_recovery_primary).isEnabled)
            assertEquals(WalletStartChoice.Height(4_294_967_295L), session.walletStartChoice)
            restoredHeight.setText("4294967296")
            assertFalse(overlay.findViewById<Button>(R.id.vault_native_recovery_primary).isEnabled)
            overlay.findViewById<View>(R.id.vault_native_wallet_start_height).performClick()
            assertEquals("4294967296", overlay.findViewById<EditText>(
                R.id.vault_native_wallet_start_height_input).text.toString())
            assertFalse(overlay.findViewById<Button>(R.id.vault_native_recovery_primary).isEnabled)
            overlay.findViewById<View>(R.id.vault_native_wallet_start_month).performClick()
            overlay.findViewById<View>(R.id.vault_native_wallet_start_height).performClick()
            val restoredInvalid = overlay.findViewById<EditText>(R.id.vault_native_wallet_start_height_input)
            assertEquals("4294967296", restoredInvalid.text.toString())
            assertFalse(overlay.findViewById<Button>(R.id.vault_native_recovery_primary).isEnabled)
            shadowOf(Looper.getMainLooper()).idle()
            assertTrue(restoredInvalid.requestFocus())
            val inputMethod = activity.getSystemService(InputMethodManager::class.java)
            inputMethod.showSoftInput(restoredInvalid, InputMethodManager.SHOW_IMPLICIT)
            assertTrue(restoredInvalid.hasFocus())
            assertTrue(shadowOf(inputMethod).isSoftInputVisible)

            restoredInvalid.setText("4294967295")

            overlay.findViewById<Button>(R.id.vault_native_recovery_primary).performClick()
            assertFalse(restoredInvalid.hasFocus())
            assertFalse(restoredInvalid.isAttachedToWindow)
            assertFalse(shadowOf(inputMethod).isSoftInputVisible)
            assertEquals(AndroidRecoverySession.Phase.READY_TO_PROTECT, session.phase)
            val passcode = descendants(parent).filterIsInstance<WalletPasscodeOverlay>().single()
            passcode.close()
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals(AndroidRecoverySession.Phase.WALLET_START, session.phase)
            assertEquals(WalletStartChoice.Height(4_294_967_295L), session.walletStartChoice)

            assertTrue(overlay.handleBack())
            assertEquals(AndroidRecoverySession.Phase.RESTORE_REVIEW, session.phase)
            assertEquals(0, native.aborts)
            assertTrue(descendants(overlay).filterIsInstance<TextView>().any { it.text == "Check your 24 words" })
            settle(parent, 375, 812)
            descendants(overlay).filterIsInstance<NativeSecretWordCell>().first().performClick()
            assertEquals(AndroidRecoverySession.Phase.ENTERING, session.phase)
            assertEquals(1, native.aborts)
            assertEquals(0, native.resets)
            val replacement = overlay.findViewById<EditText>(R.id.vault_native_recovery_word_input)
            replacement.setText(session.dictionary[0])
            replacement.onEditorAction(EditorInfo.IME_ACTION_NEXT)
            overlay.findViewById<Button>(R.id.vault_native_recovery_primary).performClick()
            assertEquals(AndroidRecoverySession.Phase.WALLET_START, session.phase)
            overlay.findViewById<View>(R.id.vault_native_wallet_start_month).performClick()
            assertEquals(WalletStartChoice.None, session.walletStartChoice)
            assertFalse(overlay.findViewById<Button>(R.id.vault_native_recovery_primary).isEnabled)
            overlay.findViewById<View>(R.id.vault_native_wallet_start_height).performClick()
            assertEquals("", overlay.findViewById<EditText>(
                R.id.vault_native_wallet_start_height_input).text.toString())
        } finally {
            overlay.close()
            activityController.pause().stop().destroy()
            check(fontAssets.delete())
        }
    }

    @Test fun walletStartMonthDialogIsDismissedWhenRecoveryIsInterrupted() {
        val activityController = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = activityController.get()
        val fontAssets = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
            .invoke(activity.assets, fontAssets.absolutePath) as Int) != 0)
        val native = SyntheticRecoveryNative()
        val session = AndroidRecoverySession(native, SystemClock::elapsedRealtime,
            AndroidRecoverySession.Mode.RESTORE) { YearMonth.of(2026, 11) }
        repeat(24) { index ->
            native.dictionaryWords[index].forEach(session::type)
            session.select(index)
        }
        session.beginConfirmation()
        val coordinator = AndroidVaultCoordinator({ error("No protected storage") }, AndroidRustAdmission(),
            RoundScheduler(), Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                arrayOf(VaultNativeSessions::class.java)) { _, _, _ -> error("No native session") } as VaultNativeSessions,
            { error("No custody owner") }, {})
        val parent = FrameLayout(activity)
        activity.setContentView(parent)
        val overlay = AndroidRecoveryOverlay(activity, session, AndroidVaultProfile.entries.first(), coordinator) {}
        try {
            overlay.present(parent)
            overlay.findViewById<View>(R.id.vault_native_wallet_start_month).performClick()
            overlay.findViewById<View>(R.id.vault_native_wallet_start_month_picker).performClick()
            val dialog = ShadowDialog.getLatestDialog()
            assertTrue(dialog.isShowing)

            overlay.interrupt()

            assertFalse(dialog.isShowing)
        } finally {
            overlay.close()
            activityController.pause().stop().destroy()
            check(fontAssets.delete())
        }
    }

    @Test fun walletStartMonthIsDisabledWhenTheNativeMonthPrecedesSapling() {
        val activityController = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = activityController.get()
        val fontAssets = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
            .invoke(activity.assets, fontAssets.absolutePath) as Int) != 0)
        val native = SyntheticRecoveryNative()
        val session = AndroidRecoverySession(native, SystemClock::elapsedRealtime,
            AndroidRecoverySession.Mode.RESTORE) { YearMonth.of(2018, 9) }
        repeat(24) { index ->
            native.dictionaryWords[index].forEach(session::type)
            session.select(index)
        }
        session.beginConfirmation()
        val coordinator = AndroidVaultCoordinator({ error("No protected storage") }, AndroidRustAdmission(),
            RoundScheduler(), Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                arrayOf(VaultNativeSessions::class.java)) { _, _, _ -> error("No native session") } as VaultNativeSessions,
            { error("No custody owner") }, {})
        val parent = FrameLayout(activity)
        activity.setContentView(parent)
        val overlay = AndroidRecoveryOverlay(activity, session, AndroidVaultProfile.entries.first(), coordinator) {}
        try {
            overlay.present(parent)
            val month = overlay.findViewById<View>(R.id.vault_native_wallet_start_month)
            assertFalse(month.isEnabled)
            assertFalse(month.performClick())
            assertEquals(AndroidRecoverySession.Phase.WALLET_START, session.phase)
            assertEquals(WalletStartChoice.None, session.walletStartChoice)
            assertNull(overlay.findViewById<View>(R.id.vault_native_wallet_start_month_picker))
            overlay.findViewById<View>(R.id.vault_native_wallet_start_height).performClick()
            assertNotNull(overlay.findViewById<EditText>(R.id.vault_native_wallet_start_height_input))
        } finally {
            overlay.close()
            activityController.pause().stop().destroy()
            check(fontAssets.delete())
        }
    }

    @Test fun nativeWindowStyleRestoresFlutterChromeWithoutChangingWindowFlags() {
        for (theme in listOf(AppAppearance.Theme.LIGHT, AppAppearance.Theme.DARK)) {
            val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
            val activity = controller.get()
            AppAppearance.write(activity, theme)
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
                assertEquals(if (theme == AppAppearance.Theme.LIGHT) light else 0, insets.systemBarsAppearance and light)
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

    @org.robolectric.annotation.GraphicsMode(org.robolectric.annotation.GraphicsMode.Mode.NATIVE)
    @Test fun nativeCheckboxKeepsWholeCardCheckableSemanticsWithApprovedThemeGeometry() {
        for (theme in listOf(AppAppearance.Theme.LIGHT, AppAppearance.Theme.DARK)) {
            val controller = Robolectric.buildActivity(Activity::class.java).setup()
            val activity = controller.get()
            AppAppearance.write(activity, theme)
            val context = AppAppearance.themedContext(activity)
            val density = context.resources.displayMetrics.density
            fun dp(value: Int) = (value * density).toInt()
            var checks = 0
            val checkbox = NativeVizorCheckbox(context).apply {
                text = "I have kept my written backup."
                textSize = 15f
                setPadding(dp(16), dp(16), dp(16), dp(16))
                setOnCheckedChangeListener { _, checked -> if (checked) checks++ }
            }
            try {
                assertEquals(dp(16 + 22 + 12), checkbox.compoundPaddingLeft)
                assertNull(checkbox.buttonDrawable)
                val initial = checkbox.createAccessibilityNodeInfo()
                assertTrue(initial.isCheckable); assertFalse(initial.isChecked)
                checkbox.performClick()
                assertTrue(checkbox.isChecked); assertEquals(1, checks)
                assertTrue(checkbox.createAccessibilityNodeInfo().isChecked)
                checkbox.measure(View.MeasureSpec.makeMeasureSpec(dp(300), View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED))
                checkbox.layout(0, 0, checkbox.measuredWidth, checkbox.measuredHeight)
                val bitmap = android.graphics.Bitmap.createBitmap(checkbox.width, checkbox.height, android.graphics.Bitmap.Config.ARGB_8888)
                checkbox.draw(android.graphics.Canvas(bitmap))
                val fill = Color.parseColor(if (theme == AppAppearance.Theme.DARK) "#C48AD4" else "#772E89")
                assertEquals(fill, bitmap.getPixel(dp(18), checkbox.height / 2))
                bitmap.recycle()
                checkbox.performClick()
                assertFalse(checkbox.isChecked); assertEquals(1, checks)
                checkbox.isEnabled = false
                assertFalse(checkbox.createAccessibilityNodeInfo().isEnabled)
            } finally { controller.pause().stop().destroy() }
        }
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
            val introduction = NativeSeedPhraseIntroduction(activity)
            measureAndLayout(introduction, 288, 240)
            val title = descendants(introduction).filterIsInstance<NativeVizorText>()
                .single { it.text.toString() == "Your Secret Passphrase" }
            assertEquals("Your Secret Passphrase", title.text.toString())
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
            for ((size, copy) in listOf(24f to "Check your 24 words", 28f to "Write down your recovery words")) {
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

    @Test fun selectedLightInputPaletteOverridesDarkSystemWithoutLosingPrivacy() =
        checkPresentation(false, true, AppAppearance.Theme.LIGHT)

    @Test fun selectedDarkInputPaletteOverridesLightSystemWithoutLosingPrivacy() =
        checkPresentation(false, false, AppAppearance.Theme.DARK)

    @Test fun passphraseOverlayUsesAlignedCopySurfaceAndPrivateFields() {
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
            assertTrue(descendants(overlay).filterIsInstance<TextView>().any {
                it.text.toString() == "Any extra word opens a vault. A typo opens an empty one."
            })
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
            assertEquals(listOf("Extra word", "Enter it again"), fields.map { it.hint.toString() })
            fields.forEach { field ->
                assertTrue(field.inputType and InputType.TYPE_TEXT_VARIATION_PASSWORD != 0)
                assertTrue(field.transformationMethod is PasswordTransformationMethod)
                assertEquals(1, field.maxLines)
                assertFalse(field.isSaveEnabled)
                assertEquals(View.IMPORTANT_FOR_AUTOFILL_NO, field.importantForAutofill)
                assertEquals(View.IMPORTANT_FOR_CONTENT_CAPTURE_NO, field.importantForContentCapture)
                assertNotNull(field.background)
            }
            val buttons = descendants(overlay).filterIsInstance<Button>()
            val submit = buttons.single { it.text.toString() == "Open" }
            val cancel = overlay.findViewById<ImageButton>(R.id.vault_native_passphrase_cancel)
            assertEquals("Cancel", cancel.contentDescription)
            val dock = submit.parent as LinearLayout
            val header = cancel.parent as NativeVizorHeader
            val scroll = descendants(overlay).filterIsInstance<ScrollView>().single()
            val scrollParams = scroll.layoutParams as LinearLayout.LayoutParams
            assertSame(scroll.parent, header.parent)
            assertTrue(header.bottom <= scroll.top)
            assertTrue(cancel.right <= header.width / 2)
            assertEquals(48, cancel.height)
            assertSame(scroll.parent, dock.parent)
            assertFalse(descendants(scroll).contains(submit))
            assertFalse(descendants(scroll).contains(cancel))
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
            assertNull(status.background)
            assertNotNull(status.compoundDrawablesRelative[0])
            assertEquals(Color.parseColor("#963E49"), status.currentTextColor)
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
            assertTrue(submit.isEnabled) // Existing native mismatch policy decides equality.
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
            AndroidPassphraseOverlay::class.java.getDeclaredMethod("updateSubmitEnabled")
                .apply { isAccessible = true }.invoke(overlay)
            assertFalse(submit.isEnabled)
            directSubmit.invoke(overlay)

            overlay.close()
            assertFalse(submit.isEnabled)
            assertNull(submit.parent)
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
            assertTrue("Each PIN opens its own vault (up to 5)." in unlockCopy)
            unlock.close()
            shadowOf(Looper.getMainLooper()).idle()

            val deletion = overlay(WalletPasscodePurpose.DELETE)
            val back = descendants(deletion).filterIsInstance<ImageButton>().single()
            assertEquals(activity.getString(R.string.native_wallet_back), back.contentDescription)
            assertTrue(descendants(deletion).filterIsInstance<TextView>().any {
                it.text == activity.getString(R.string.native_wallet_remove_body, "this vault")
            })
            assertTrue(descendants(deletion).filterIsInstance<TextView>().any {
                it.text == activity.getString(R.string.native_retirement_title)
            })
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

    @Test fun everyPINPurposeKeepsWholeWordsAndPinnedKeysAtBothSizes() {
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
                    val keyDp = if (width < 360 && scale >= 1.5f) 48 else 76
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
            for ((theme, color) in listOf(AppAppearance.Theme.LIGHT to "#F7F7F7",
                AppAppearance.Theme.DARK to "#1B1F1F")) {
                AppAppearance.write(activity, theme)
                assertEquals(Color.parseColor(if (theme == AppAppearance.Theme.DARK) "#F7F7F7" else "#2E3232"),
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

    @Test fun creationHasNoInputTimerAndKeepsSecurityWarningsWithOwnedWakeGrant() =
        checkWordScreen(AndroidRecoverySession.Mode.CREATE)

    @Test fun confirmedBackupOffersSaveWalletWithTheExistingRationale() =
        checkWordScreen(AndroidRecoverySession.Mode.CREATE, confirmed = true)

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
        val overlay = AndroidRecoveryOverlay(activity, session, AndroidVaultProfile.entries.first(), coordinator, idle = idle) {
            completions.add(it)
        }
        if (keepAwake) activity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        else activity.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        val parent = activity.findViewById<ViewGroup>(android.R.id.content)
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
            assertTrue(activity.window.attributes.flags and WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0)
            if (mode == AndroidRecoverySession.Mode.CREATE && !confirmed) {
                assertTrue(descendants(overlay).none { it is NativeSecretWordCell })
                assertNull(overlay.findViewById<Button>(R.id.vault_native_recovery_primary))
                val progress = overlay.findViewById<NativeSetupProgress>(R.id.vault_native_setup_progress)
                assertEquals("Step 3 of 5: Back up", progress.createAccessibilityNodeInfo().contentDescription)
                assertEquals(0.08f, progress.fraction, 0.001f)
                val note = overlay.findViewById<NativeDashedNotice>(R.id.vault_native_setup_phrase_notice)
                val shield = descendants(note).filterIsInstance<ImageView>().single()
                val label = descendants(note).filterIsInstance<TextView>().single()
                assertNull(note.background)
                assertEquals("Never type these words into another phone or app.", label.text.toString())
                assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS,
                    (shield.parent as View).importantForAccessibility)
                assertTrue(kotlin.math.abs(note.width / 2 - ((shield.parent as View).left + (shield.parent as View).width / 2)) <= 1)
                overlay.findViewById<Button>(R.id.vault_native_recovery_show_words).performClick()
                parent.measure(View.MeasureSpec.makeMeasureSpec(375, View.MeasureSpec.EXACTLY),
                    View.MeasureSpec.makeMeasureSpec(812, View.MeasureSpec.EXACTLY))
                parent.layout(0, 0, 375, 812)
            }
            if (confirmed) {
                val count = when (backupFailure) { 24 -> 1; 25 -> 3; else -> 24 }
                repeat(count) { step ->
                    val option = if (backupFailure != null) 2 else 1
                    val choice = quizButtons(overlay).single { it.tag == "backup-option-$option" }
                    assertTrue(choice.isEnabled)
                    assertFalse(descendants(overlay).filterIsInstance<TextView>().any { it.text == "Backup confirmed" })
                    choice.performClick()
                    choice.performClick()
                    assertEquals(step + 1, native.quizChoices)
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
                    assertTrue("Check your paper" in labels)
                    val progress = overlay.findViewById<NativeSetupProgress>(R.id.vault_native_setup_progress)
                    assertEquals("Step 3 of 5: Back up", progress.contentDescription.toString())
                    assertTrue(activity.getString(R.string.native_recovery_quiz_check_paper_body) in labels)
                    val primary = overlay.findViewById<Button>(R.id.vault_native_recovery_primary)
                    assertEquals("Show my words", primary.text.toString())
                    assertTrue(primary.isEnabled)
                    if (exhaustedExit != null) {
                        if (exhaustedExit == "close") overlay.findViewById<View>(R.id.vault_native_recovery_close).performClick()
                        else overlay.close()
                        assertEquals(VaultFailureCode.BACKUP_EXHAUSTED,
                            (completions.single().exceptionOrNull() as VaultFailure).code)
                        assertEquals(AndroidRecoverySession.Phase.CLOSED, session.phase)
                        assertNull(overlay.parent)
                        assertNull(session.quizIndex)
                        assertFalse(native.owned)
                        assertEquals(1, native.aborts)
                        primary.performClick()
                        assertEquals(1, completions.size)
                        return
                    }
                    primary.performClick()
                    assertTrue(completions.isEmpty())
                    assertEquals(1, native.creates)
                    assertEquals(AndroidRecoverySession.Phase.REVEALING, session.phase)
                    assertEquals(24, session.selectedCount)
                    assertEquals(0, session.wordIndex(0))
                    assertFalse(session.quizVerified)
                    assertNull(session.quizIndex)
                    settle(parent, 375, 812)
                    assertEquals(24, descendants(overlay).filterIsInstance<NativeSecretWordCell>().size)
                    // A queued tap on the retired control cannot restart or close this draft.
                    primary.performClick()
                    assertTrue(completions.isEmpty())
                    assertEquals(1, native.creates)
                    assertEquals(0, native.aborts)
                    assertEquals(0, native.resets)
                }
                return
            }
            if (confirmed) {
                assertTrue("Backup confirmed" in labels)
                assertTrue("Save vault" in labels)
                assertFalse("Confirm backup" in labels)
                assertTrue("Protect your vault on this device to finish setup. Keep your written backup somewhere safe." in labels)
                settle(overlay)
                val mark = descendants(overlay).filterIsInstance<ImageView>().single { it !is ImageButton }
                assertEquals(72, mark.width)
                assertEquals(72, mark.height)
                assertNotNull(mark.background)
                assertEquals(18, mark.paddingLeft)
                assertEquals(Color.parseColor("#007F49"), mark.imageTintList!!.defaultColor)
                return
            }
            assertNoInputTimer(overlay)
            val sharingWarning = "Never type these words into another phone or app."
            val warning = descendants(overlay).filterIsInstance<TextView>()
                .single { it.text.contains(sharingWarning) }
            val grid = descendants(overlay).filterIsInstance<NativeSecretWordGrid>().single()
            val card = grid.parent as NativeSeedPhraseCard
            assertEquals(VaultFoundationTokens.raisedRadius, (card.background as android.graphics.drawable.GradientDrawable).cornerRadius, 0.01f)
            assertEquals(20, card.paddingLeft)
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

    private fun assertRestoreEntry(overlay: AndroidRecoveryOverlay, position: String, enabled: Boolean) {
        assertTrue(descendants(overlay).none { it is NativeSecretWordCell })
        val input = overlay.findViewById<EditText>(R.id.vault_native_recovery_word_input)
        assertEquals(VaultFoundationTokens.title2.typeface(), input.typeface)
        assertEquals(1, descendants(overlay).filterIsInstance<EditText>().size)
        val positions = descendants(overlay).filterIsInstance<TextView>()
            .map { it.text.toString() }.filter { it.length == 2 && it.all(Char::isDigit) }
        assertEquals(listOf(position), positions)
        val word = position.toInt()
        val detail = "${word - 1} of 24 words entered · Word $word"
        val progress = overlay.findViewById<NativeSetupProgress>(R.id.vault_native_setup_progress)
        assertEquals("Step 3 of 5: Back up", progress.createAccessibilityNodeInfo().contentDescription)
        assertEquals(detail, progress.createAccessibilityNodeInfo().stateDescription)
        assertEquals(0.08f + 0.92f * (word - 1) / 24, progress.fraction, 0.001f)
        assertFalse(descendants(overlay).filterIsInstance<TextView>().any { it.text.toString() == detail })
        val next = overlay.findViewById<Button>(R.id.vault_native_recovery_primary)
        assertEquals("Continue", next.text.toString())
        assertEquals(enabled, next.isEnabled)
    }

    private fun checkPresentation(confirming: Boolean, dark: Boolean, selectedTheme: AppAppearance.Theme? = null,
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
        selectedTheme?.let { AppAppearance.write(activity, it) }
        val displayedDark = selectedTheme?.let { it == AppAppearance.Theme.DARK } ?: dark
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
        val overlay = AndroidRecoveryOverlay(activity, session, AndroidVaultProfile.entries.first(), coordinator) {}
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
                assertEquals("Step 3 of 5: Back up", progress.createAccessibilityNodeInfo().contentDescription)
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
                    }
                    assertTrue(session.quizVerified)
                    assertTrue(descendants(overlay).filterIsInstance<TextView>().any { it.text == "Backup confirmed" })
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
                val hint = input.hint as? android.text.Spanned
                assertNotNull("The placeholder must use the reading role independently of the word font", hint)
                val span = hint!!.getSpans(0, hint.length, android.text.style.AbsoluteSizeSpan::class.java).single()
                val readingPx = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, 16f, input.resources.displayMetrics)
                assertEquals(readingPx.roundToInt(), span.size)
                assertEquals("Type a word", hint.toString())
                val available = input.width - input.compoundPaddingLeft - input.compoundPaddingRight
                assertTrue(android.text.Layout.getDesiredWidth(hint, input.paint) <= available + 1f)
            }
            assertEquals(if (dark) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO,
                activity.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK)
            assertEquals(if (displayedDark) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO,
                input.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK)
            assertRestoreEntry(overlay, "01", enabled = false)
            val progress = overlay.findViewById<NativeSetupProgress>(R.id.vault_native_setup_progress)
            assertNoInputTimer(overlay)
            val ordinal = progress.stateDescription
            input.setText("zzzzzzzz")
            input.onEditorAction(EditorInfo.IME_ACTION_NEXT)
            layout()
            assertEquals(ordinal, progress.stateDescription)
            val message = descendants(overlay).filterIsInstance<TextView>().single { it.text.toString() == errorCopy }
            assertEquals(View.VISIBLE, message.parent.let { it as View }.visibility)
            assertEquals(Color.parseColor(if (displayedDark) "#ED9FA7" else "#963E49"), message.currentTextColor)
            val row = message.parent as ViewGroup
            val inputContainer = input.parent as View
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
            val before = (0 until 24).map(session::wordIndex)
            assertEquals(24, descendants(overlay).filterIsInstance<NativeSecretWordCell>().size)
            descendants(overlay).filterIsInstance<NativeSecretWordCell>().first().performClick()
            val edit = descendants(overlay).filterIsInstance<EditText>().single()
            edit.setText(session.dictionary[1])
            layout()
            assertTrue(descendants(overlay).none { it is NativeSecretWordCell })
            assertEquals(listOf("01"), descendants(overlay).filterIsInstance<TextView>()
                .map { it.text.toString() }.filter { it.length == 2 && it.all(Char::isDigit) })
            val keep = overlay.findViewById<Button>(R.id.vault_native_recovery_keep_word)
            val suggestion = overlay.findViewById<Button>(R.id.vault_native_recovery_suggestion_0)
            assertTrue(keep.isShown)
            assertNotSame(keep.parent, suggestion.parent)
            val surface = ((keep.background as android.graphics.drawable.RippleDrawable).getDrawable(0)
                as android.graphics.drawable.StateListDrawable).current as android.graphics.drawable.GradientDrawable
            assertEquals(Color.parseColor(if (displayedDark) "#232828" else "#FFFFFF"), surface.color!!.defaultColor)
            keep.performClick()
            assertEquals(before, (0 until 24).map(session::wordIndex))
            assertNull(session.editingPosition)
        } finally {
            overlay.close()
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
                "GeistMono-Regular.ttf", "YoungSerif-Medium.ttf")) {
                zip.putNextEntry(ZipEntry("assets/flutter_assets/assets/fonts/$name"))
                File("../../assets/fonts/$name").inputStream().use { it.copyTo(zip) }
                zip.closeEntry()
            }
        }
    }
}
