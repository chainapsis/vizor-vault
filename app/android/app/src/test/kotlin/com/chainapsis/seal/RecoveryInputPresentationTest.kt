package com.chainapsis.seal

import android.app.Activity
import android.content.res.Configuration
import android.graphics.Color
import android.os.Looper
import android.os.SystemClock
import android.text.InputType
import android.text.method.PasswordTransformationMethod
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import java.io.File
import java.lang.reflect.Proxy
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

/** Real native input views with public synthetic dictionary data; no JNI, auth or device. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [30, 35])
class RecoveryInputPresentationTest {
    private val errorCopy = "Type a full recovery word, or choose a suggestion."

    @Test fun invalidRestoreInputReturnsToOrdinaryGuidanceAfterEditing() = checkPresentation(false, false)
    @Test fun invalidRestoreInputUsesDarkErrorInk() = checkPresentation(false, true)
    @Test fun invalidConfirmationInputReturnsToOrdinaryGuidanceAfterEditing() = checkPresentation(true, false)
    @Test fun invalidConfirmationInputUsesDarkErrorInk() = checkPresentation(true, true)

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
        val coordinator = AndroidVaultCoordinator({ error("No protected storage") }, AndroidRustAdmission(),
            object : VaultAuthenticator {
                override fun authenticate(cipher: Cipher, reason: VaultAuthReason, success: (Cipher?) -> Unit,
                    failure: (VaultFailureCode) -> Unit): AutoCloseable = error("No authentication")
            }, RoundScheduler(), Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                arrayOf(VaultNativeSessions::class.java)) { _, _, _ -> error("No native session") } as VaultNativeSessions,
            { error("No custody owner") }, {})
        val overlay = AndroidPassphraseOverlay(activity, "presentation", coordinator, { true }) {}
        try {
            val fields = descendants(overlay).filterIsInstance<EditText>()
            assertEquals(listOf("Enter passphrase", "Enter it again"), fields.map { it.hint.toString() })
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
            val submit = buttons.single { it.text.toString() == "Open wallet" }
            val cancel = buttons.single { it.text.toString() == "Cancel" }
            assertSame(submit.parent, cancel.parent)
            val parent = submit.parent as ViewGroup
            assertTrue(parent.indexOfChild(submit) < parent.indexOfChild(cancel))
            assertEquals(android.view.Gravity.CENTER, cancel.gravity)
        } finally {
            activityController.pause().stop().destroy()
            check(fontAssets.delete())
        }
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
            assertEquals(
                "3 of at least 99 rolls",
                localized.nativeFormat(R.string.native_recovery_dice_count, 3, 99),
            )
        } finally {
            controller.pause().stop().destroy()
        }
    }

    @Test fun vaultAuthenticationResourcesPreserveOriginalCopy() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        try {
            val activity = controller.get()
            assertEquals("Unlock Vizor Vault", activity.getString(VaultAuthPrompt.titleResource))
            val expected = mapOf(
                VaultAuthReason.CREATE to
                    "Use your screen lock to protect this wallet on this phone.",
                VaultAuthReason.VIEWING_INSTALL to "Unlock Vizor Vault.",
                VaultAuthReason.NETWORK_ENTRY to "Unlock your wallet.",
                VaultAuthReason.SIGN_TRANSACTION to "Sign the reviewed transaction.",
                VaultAuthReason.SIGN_TRANSACTIONS to "Sign the reviewed transactions.",
                VaultAuthReason.SIGN_LINKED_TEX to
                    "Sign the reviewed linked TEX request.",
                VaultAuthReason.PHRASE_REVEAL to
                    "View your recovery phrase on this device.",
                VaultAuthReason.PASSPHRASE_OPEN to "Open this passphrase wallet.",
            )
            assertEquals(VaultAuthReason.entries.toSet(), expected.keys)
            expected.forEach { (reason, copy) ->
                assertEquals(copy, activity.getString(reason.resourceId))
            }
        } finally {
            controller.pause().stop().destroy()
        }
    }

    @Test fun creationTimerImmediatelyPrecedesWordsWithoutResettingTheDeadline() =
        checkWordScreen(AndroidRecoverySession.Mode.CREATE)

    @Test fun diceBaseUsesPlainHeadingAndTimerImmediatelyBeforeWords() =
        checkWordScreen(AndroidRecoverySession.Mode.CREATE_DICE)

    @Test fun confirmedBackupOffersSaveWalletWithTheExistingRationale() =
        checkWordScreen(AndroidRecoverySession.Mode.CREATE, confirmed = true)

    private fun checkWordScreen(mode: AndroidRecoverySession.Mode, confirmed: Boolean = false) {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = controller.get()
        val fonts = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
            .invoke(activity.assets, fonts.absolutePath) as Int) != 0)
        val session = AndroidRecoverySession(SyntheticRecoveryNative(), SystemClock::elapsedRealtime, mode)
        if (confirmed) {
            session.beginConfirmation()
            repeat(3) {
                session.replacePrefix(session.dictionary[0])
                session.select(0)
            }
        }
        val deadline = session.deadline
        val coordinator = AndroidVaultCoordinator({ error("No protected storage") }, AndroidRustAdmission(),
            object : VaultAuthenticator {
                override fun authenticate(cipher: Cipher, reason: VaultAuthReason, success: (Cipher?) -> Unit,
                    failure: (VaultFailureCode) -> Unit): AutoCloseable = error("No authentication")
            }, RoundScheduler(), Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                arrayOf(VaultNativeSessions::class.java)) { _, _, _ -> error("No native session") } as VaultNativeSessions,
            { error("No custody owner") }, {})
        val overlay = AndroidRecoveryOverlay(activity, session, AndroidVaultProfile.entries.first(), coordinator) {}
        try {
            assertEquals(deadline, session.deadline)
            val labels = descendants(overlay).filterIsInstance<TextView>().map { it.text.toString() }
            if (confirmed) {
                assertTrue("Backup confirmed" in labels)
                assertTrue("Save wallet" in labels)
                assertFalse("Confirm backup" in labels)
                assertTrue("Protect your vault on this device to finish setup. Keep your written backup somewhere safe." in labels)
                return
            }
            assertTimerPrecedesGrid(overlay)
            val sharingWarning = "Do not photograph or share this screen."
            val warning = descendants(overlay).filterIsInstance<TextView>()
                .single { it.text.contains(sharingWarning) }
            val grid = descendants(overlay).filterIsInstance<NativeSecretWordGrid>().single()
            val parent = grid.parent as ViewGroup
            assertSame(parent, warning.parent)
            assertTrue(parent.indexOfChild(warning) < parent.indexOfChild(grid))
            assertEquals(1, labels.count {
                it == activity.getString(R.string.native_phrase_expiry)
            })
            if (mode == AndroidRecoverySession.Mode.CREATE_DICE) {
                assertTrue("Words before mixing" in labels)
                assertTrue(labels.any { it.contains("They are not your wallet backup.") })
                assertTrue(labels.any { it.contains("independently checked the final recovery words") })
            } else {
                assertEquals(1, labels.count { it.contains("Anyone with them can spend your funds.") })
            }
        } finally {
            overlay.close()
            controller.pause().stop().destroy()
            check(fonts.delete())
        }
    }

    private fun assertTimerPrecedesGrid(root: View) {
        val timer = descendants(root).filterIsInstance<TextView>().single { it.text.startsWith("Time remaining ") }
        val grid = descendants(root).filterIsInstance<NativeSecretWordGrid>().single()
        val parent = timer.parent as ViewGroup
        val anchor = if (grid.parent === parent) grid else grid.parent as View
        assertSame(parent, anchor.parent)
        assertEquals(parent.indexOfChild(timer) + 1, parent.indexOfChild(anchor))
    }

    private fun checkPresentation(confirming: Boolean, dark: Boolean, selectedTheme: AppAppearance.Theme? = null) {
        val activityController = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = activityController.get()
        val fontAssets = repositoryFontAssets()
        check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
            .invoke(activity.assets, fontAssets.absolutePath) as Int) != 0)
        activity.resources.updateConfiguration(Configuration(activity.resources.configuration).apply {
            uiMode = (uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or
                if (dark) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO
        }, activity.resources.displayMetrics)
        selectedTheme?.let { AppAppearance.write(activity, it) }
        val displayedDark = selectedTheme?.let { it == AppAppearance.Theme.DARK } ?: dark
        val native = SyntheticRecoveryNative()
        val session = AndroidRecoverySession(native, SystemClock::elapsedRealtime,
            if (confirming) AndroidRecoverySession.Mode.CREATE else AndroidRecoverySession.Mode.RESTORE)
        if (confirming) session.beginConfirmation()
        val coordinator = AndroidVaultCoordinator({ error("No protected storage") }, AndroidRustAdmission(),
            object : VaultAuthenticator {
                override fun authenticate(cipher: Cipher, reason: VaultAuthReason, success: (Cipher?) -> Unit,
                    failure: (VaultFailureCode) -> Unit): AutoCloseable = error("No authentication")
            }, RoundScheduler(), Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                arrayOf(VaultNativeSessions::class.java)) { _, _, _ -> error("No native session") } as VaultNativeSessions,
            { error("No custody owner") }, {})
        val root = FrameLayout(activity)
        activity.setContentView(root)
        val overlay = AndroidRecoveryOverlay(activity, session, AndroidVaultProfile.entries.first(), coordinator) {}
        overlay.present(root)
        try {
            val input = descendants(overlay).filterIsInstance<EditText>().single()
            assertEquals(if (dark) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO,
                activity.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK)
            assertEquals(if (displayedDark) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO,
                input.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK)
            val initialTitle = descendants(overlay).filterIsInstance<TextView>().single {
                if (confirming) it.text.startsWith("Enter word ") else it.text.startsWith("0 of 24")
            }
            assertSame(input.parent, initialTitle.parent)
            assertTrue((input.parent as ViewGroup).indexOfChild(initialTitle) <
                (input.parent as ViewGroup).indexOfChild(input))
            val timeRemaining = descendants(overlay).filterIsInstance<TextView>()
                .single { it.text.startsWith("Time remaining ") }
            if (!confirming) assertTimerPrecedesGrid(overlay)
            assertEquals((12f * activity.resources.displayMetrics.density).roundToInt(),
                (timeRemaining.layoutParams as LinearLayout.LayoutParams).topMargin)
            if (confirming) {
                val protect = descendants(overlay).filterIsInstance<Button>()
                    .single { it.text.toString() == "Confirm backup" }
                assertFalse(protect.isEnabled)
                assertEquals(1f, protect.alpha)
                assertEquals(Color.parseColor(if (displayedDark) "#98A5A5" else "#5E6C6F"),
                    protect.currentTextColor)
            }
            val ordinal = initialTitle.text.toString()
            input.setText("zzzzzzzz")
            input.onEditorAction(EditorInfo.IME_ACTION_NEXT)
            settle(root)
            assertEquals(ordinal, initialTitle.text.toString())
            val message = descendants(overlay).filterIsInstance<TextView>().single { it.text == errorCopy }
            assertEquals(View.VISIBLE, message.parent.let { it as View }.visibility)
            assertEquals(Color.parseColor(if (displayedDark) "#ED9FA7" else "#963E49"), message.currentTextColor)
            val row = message.parent as ViewGroup
            assertSame(input.parent, row.parent)
            assertEquals((input.parent as ViewGroup).indexOfChild(input) + 1,
                (input.parent as ViewGroup).indexOfChild(row))
            assertTrue(row.top >= input.bottom)
            val icon = descendants(row).filterIsInstance<ImageView>().single()
            assertNotNull(icon.drawable)
            assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO, icon.importantForAccessibility)
            assertEquals(message.currentTextColor, icon.imageTintList!!.defaultColor)
            assertPrivateInput(input)
            assertEquals(errorCopy, message.createAccessibilityNodeInfo().text.toString())

            input.setText("aa")
            settle(root)
            assertEquals(View.GONE, row.visibility)
            assertEquals(ordinal, initialTitle.text.toString())
            assertPrivateInput(input)
            input.setText(native.dictionaryWords.first())
            input.onEditorAction(EditorInfo.IME_ACTION_NEXT)
            settle(root)
            assertEquals(View.GONE, row.visibility)
            assertEquals(1, if (confirming) session.answerCount else session.selectedCount)
            assertEquals(0, native.restores)
            assertEquals(if (confirming) AndroidRecoverySession.Phase.CONFIRMING else AndroidRecoverySession.Phase.ENTERING,
                session.phase)
        } finally {
            overlay.close()
            activityController.pause().stop().destroy()
            check(fontAssets.delete())
        }
    }

    private fun assertPrivateInput(input: EditText) {
        val node = input.createAccessibilityNodeInfo()
        assertNull(node.text)
        assertNull(node.hintText)
        assertNull(node.error)
        assertEquals("Recovery word input", node.contentDescription)
        assertFalse(input.isSaveEnabled)
        assertFalse(input.onTextContextMenuItem(android.R.id.copy))
    }

    private fun settle(root: View) {
        repeat(3) {
            shadowOf(Looper.getMainLooper()).idle()
            root.measure(View.MeasureSpec.makeMeasureSpec(375, View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(812, View.MeasureSpec.EXACTLY))
            root.layout(0, 0, 375, 812)
        }
    }

    private fun descendants(view: View): List<View> = listOf(view) +
        if (view is ViewGroup) (0 until view.childCount).flatMap { descendants(view.getChildAt(it)) } else emptyList()

    private fun repositoryFontAssets(): File = File.createTempFile("vault-recovery-test-fonts-", ".apk").apply {
        ZipOutputStream(outputStream()).use { zip ->
            for (name in listOf("Geist-Regular.ttf", "Geist-Medium.ttf", "Geist-SemiBold.ttf")) {
                zip.putNextEntry(ZipEntry("assets/flutter_assets/assets/fonts/$name"))
                File("../../assets/fonts/$name").inputStream().use { it.copyTo(zip) }
                zip.closeEntry()
            }
        }
    }
}
