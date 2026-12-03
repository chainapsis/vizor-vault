package com.keplr.vizor.vault

import android.app.Activity
import android.app.Application
import android.app.Instrumentation
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Bundle
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.widget.Button
import android.widget.EditText
import android.widget.ScrollView
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/** Excluded component fixture. Public abandon/art bindings; no vault commit or protected read. */
internal class NativeSetupDesignFixture(private val actor: Instrumentation) {
    private lateinit var activity: E2EMainActivity
    private var overlay: AndroidRecoveryOverlay? = null
    private var editor: AndroidRecoverySession? = null
    private lateinit var directory: File
    private val frames = JSONArray()
    private var componentCover: SetupFrameCover? = null
    private var stage = "startup"
    private val lifecycle = object : Application.ActivityLifecycleCallbacks {
        override fun onActivityStopped(value: Activity) { if (value === activity) overlay?.interrupt() }
        override fun onActivityDestroyed(value: Activity) { if (value === activity) overlay?.interrupt() }
        override fun onActivityCreated(value: Activity, state: Bundle?) {}
        override fun onActivityStarted(value: Activity) {}
        override fun onActivityResumed(value: Activity) {}
        override fun onActivityPaused(value: Activity) {}
        override fun onActivitySaveInstanceState(value: Activity, state: Bundle) {}
    }

    fun run(arguments: Bundle) {
        val result = Bundle()
        try {
            check(actor.targetContext.packageName == "com.keplr.vizor.vault.e2e")
            val profile = checkNotNull(arguments.getString("profile"))
            check(profile in setOf("393-light", "393-dark", "320-large-light", "320-large-dark"))
            val theme = if (profile.endsWith("dark")) AppAppearance.Theme.DARK else AppAppearance.Theme.LIGHT
            AppAppearance.write(actor.targetContext, theme)
            val restoreOnly = arguments.getString("states") == "restore-only"
            directory = File(actor.targetContext.filesDir, "native-setup-design/${if (restoreOnly) "restore-final-" else ""}$profile").apply { mkdirs() }
            activity = actor.startActivitySync(Intent(actor.targetContext, E2EMainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra("vaultPublicRecoveryFixture", true)
                .putExtra("vaultE2ERootNamespace", "native-setup-design-$profile")) as E2EMainActivity
            activity.application.registerActivityLifecycleCallbacks(lifecycle)
            actor.waitForIdleSync()
            main { check(activity.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE != 0) }
            if (!restoreOnly) {
            create(AndroidRecoverySession.Mode.CREATE)
            SystemClock.sleep(65)
            capture("create-revealing", settle = false)
            SystemClock.sleep(400)
            capture("create-revealed")
            scrollBody(true); capture("create-revealed-bottom"); scrollBody(false)
            click(R.id.vault_native_recovery_primary)
            capture("quiz")
            scrollBody(true); capture("quiz-bottom"); scrollBody(false)
            answer(2)
            capture("quiz-wrong", settle = false)
            SystemClock.sleep(550)
            capture("quiz-retry")
            repeat(2) { answer(2); SystemClock.sleep(550) }
            check(editor?.phase == AndroidRecoverySession.Phase.EXHAUSTED)
            check(mainResult { checkNotNull(overlay).isPubliclyDetached })
            close()
            }
            create(AndroidRecoverySession.Mode.RESTORE)
            capture("restore-keyboard")
            main {
                val input = input()
                input.setText("aban")
            }
            capture("restore-suggestion")
            enter()
            capture("restore-advance-0", settle = false)
            SystemClock.sleep(80); capture("restore-advance-80", settle = false)
            main {
                val before = publicSpringState()
                input().apply { setText("abandon"); onEditorAction(EditorInfo.IME_ACTION_NEXT) }
                val after = publicSpringState()
                check(kotlin.math.abs(before.first - after.first) < 0.0001)
                check(kotlin.math.abs(before.second - after.second) < 0.0001)
                File(directory, "continuous-spring-public-metrics.json").writeText(JSONObject()
                    .put("publicPresentationNumbersOnly", true).put("positionBefore", before.first).put("positionAfter", after.first)
                    .put("velocityBefore", before.second).put("velocityAfter", after.second).toString(2))
            }
            capture("restore-retarget", settle = false)
            SystemClock.sleep(160); capture("restore-advance-240", settle = false)
            enter()
            SystemClock.sleep(900)
            capture("restore-previous")
            val previousAccessibility = mainResult { descendants(checkNotNull(overlay)).first {
                it.contentDescription == activity.getString(R.string.native_recovery_previous_word)
            }.importantForAccessibility }
            clickText(R.string.native_recovery_view_entered)
            main { check(descendants(checkNotNull(overlay)).first {
                it.contentDescription == activity.getString(R.string.native_recovery_previous_word)
            }.importantForAccessibility == View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS) }
            capture("restore-entered")
            scrollBody(true, entered = true); capture("restore-entered-bottom")
            main {
                checkNotNull(overlay).handleBack()
                check(descendants(checkNotNull(overlay)).first {
                    it.contentDescription == activity.getString(R.string.native_recovery_previous_word)
                }.importantForAccessibility == previousAccessibility)
            }
            repeat(21) { enter() }
            check(editor?.selectedCount == 24)
            capture("restore-all-entered")
            click(R.id.vault_native_recovery_primary)
            capture("restore-checksum-error")
            check(mainResult { descendants(checkNotNull(overlay)).filterIsInstance<Button>()
                .any { it.text.toString() == activity.getString(R.string.native_recovery_start_over) } })
            click(R.id.vault_native_recovery_primary)
            check(editor?.selectedCount == 0)
            capture("restore-start-over")
            close()
            File(directory, "receipt.json").writeText(JSONObject()
                .put("schema", "vault.native-setup-view-render.v1")
                .put("publicFixtureOnly", true).put("profile", profile).put("secretComponentOnly", true)
                .put("captureMethod", "actual Android View.draw(Canvas(bitmap))")
                .put("secureWindowRetained", true)
                .put("systemKeyboardPixelsIncluded", false)
                .put("protectedReadOrCommitInvoked", false)
                .put("frames", frames).toString(2))
            result.putString("nativeSetupDirectory", directory.absolutePath)
            result.putBoolean("publicFixtureOnly", true)
            actor.finish(Activity.RESULT_OK, result)
        } catch (error: Throwable) {
            main { overlay?.interrupt() }
            result.putString("nativeSetupFailureType", error.javaClass.simpleName)
            result.putString("nativeSetupFailureStage", stage)
            result.putString("nativeSetupFailureLocation", error.stackTrace.firstOrNull()?.let {
                "${it.className}.${it.methodName}:${it.lineNumber}"
            })
            if (error is VaultFailure) result.putString("nativeSetupFailureCode", error.code.name)
            actor.finish(Activity.RESULT_CANCELED, result)
        } finally {
            if (this::activity.isInitialized) activity.application.unregisterActivityLifecycleCallbacks(lifecycle)
        }
    }

    private fun create(mode: AndroidRecoverySession.Mode) {
        stage = "create-${mode.name}"
        main {
            // Reuse the already excluded public restored-draft/quiz binding.
            val native = activity.createRecoveryNative { false }
            val session = AndroidRecoverySession(native, SystemClock::elapsedRealtime, mode)
            editor = session
            overlay = AndroidRecoveryOverlay(activity, session, AndroidVaultProfile.STRONGBOX, activity.nativeVault,
                publicPhase = { _, _ ->
                    componentCover?.close()
                    componentCover = SetupFrameCover(activity.findViewById(android.R.id.content)) { overlay!!.detachForPublic() }
                }) {}
            overlay!!.present(activity.findViewById(android.R.id.content))
            if (mode == AndroidRecoverySession.Mode.CREATE) {
                // Direct secret-component catalog; public pages belong to the Flutter actor.
                check(checkNotNull(componentCover).acknowledge())
                overlay!!.continuePublicBackup("revealWords")
            }
        }
        SystemClock.sleep(500)
        actor.waitForIdleSync()
        if (mode == AndroidRecoverySession.Mode.RESTORE) {
            main {
                input().requestFocus()
                activity.getSystemService(android.view.inputmethod.InputMethodManager::class.java)
                    .showSoftInput(input(), android.view.inputmethod.InputMethodManager.SHOW_IMPLICIT)
            }
            SystemClock.sleep(700)
            actor.waitForIdleSync()
            check(mainResult { input().hasFocus() })
        }
    }

    private fun close() {
        main { overlay?.close(); componentCover?.close(); componentCover = null }
        actor.waitForIdleSync()
        check(editor?.phase == AndroidRecoverySession.Phase.CLOSED)
        overlay = null; editor = null
    }
    private fun enter() {
        main { input().apply { setText("abandon"); onEditorAction(EditorInfo.IME_ACTION_NEXT) } }
        actor.waitForIdleSync()
    }
    private fun answer(number: Int) {
        main { check(descendants(checkNotNull(overlay)).filterIsInstance<Button>()
            .single { it.tag == "backup-option-$number" }.performClick()) }
    }
    private fun scrollBody(bottom: Boolean, entered: Boolean = false) {
        main {
            val scrolls = descendants(checkNotNull(overlay)).filterIsInstance<ScrollView>()
            val scroll = if (entered) scrolls.last() else scrolls.first()
            scroll.scrollTo(0, if (bottom) maxOf(0, scroll.getChildAt(0).height - scroll.height) else 0)
        }
    }
    private fun publicSpringState(): Pair<Double, Double> {
        val owner = checkNotNull(overlay)
        fun number(name: String): Double = owner.javaClass.getDeclaredField(name).apply { isAccessible = true }.getDouble(owner)
        return number("stackPosition") to number("stackVelocity")
    }
    private fun input() = checkNotNull(overlay).findViewById<EditText>(R.id.vault_native_recovery_word_input)
    private fun click(id: Int) { main { check(checkNotNull(overlay).findViewById<View>(id).performClick()) }; actor.waitForIdleSync() }
    private fun clickText(id: Int) { main { check(descendants(checkNotNull(overlay)).filterIsInstance<Button>()
        .single { it.text.toString() == activity.getString(id) }.performClick()) }; actor.waitForIdleSync() }

    private fun capture(name: String, settle: Boolean = true) {
        stage = name
        if (settle) { SystemClock.sleep(200); actor.waitForIdleSync() }
        main {
            val view = checkNotNull(overlay)
            check(view.isAttachedToWindow && view.isShown && view.width > 0 && view.height > 0)
            check(activity.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE != 0)
            if (editor?.phase == AndroidRecoverySession.Phase.REVEALING) {
                repeat(24) { check(editor!!.wordIndex(it) == if (it == 23) 102 else 0) }
            }
            val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
            view.draw(Canvas(bitmap))
            File(directory, "$name.png").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
            bitmap.recycle()
            val publicTitle = descendants(view).filterIsInstance<NativeSeedPhraseIntroduction>().firstOrNull()?.title
            if (publicTitle != null) {
                check(publicTitle.text.toString() == activity.getString(R.string.native_recovery_setup_phrase_title))
                val label = publicTitle.text.toString()
                val longest = label.split(Regex("\\s+")).maxByOrNull { it.length }.orEmpty()
                val layout = publicTitle.layout
                val lines = JSONArray()
                if (layout != null) repeat(layout.lineCount - 1) { line ->
                    val end = layout.getLineEnd(line)
                    check(end <= 0 || end >= label.length || label[end - 1].isWhitespace() || label[end].isWhitespace())
                }
                check(publicTitle.paint.measureText(longest) <= publicTitle.measuredWidth - publicTitle.compoundPaddingLeft - publicTitle.compoundPaddingRight)
                if (layout != null) repeat(layout.lineCount) { line -> lines.put(JSONObject()
                    .put("text", label.substring(layout.getLineStart(line), layout.getLineEnd(line)))
                    .put("width", layout.getLineWidth(line)).put("visibleWidth", layout.getLineMax(line))) }
                if (layout != null) repeat(layout.lineCount) { line -> check(layout.getLineMax(line) <= layout.width + 1f) }
                val nominal = android.graphics.Paint(publicTitle.paint).apply {
                    textSize = android.util.TypedValue.applyDimension(android.util.TypedValue.COMPLEX_UNIT_SP, 30f, view.resources.displayMetrics)
                    letterSpacing = publicTitle.letterSpacing * publicTitle.textSize / textSize
                }
                File(directory, "$name-public-title.json").writeText(JSONObject()
                    .put("publicTitleOnly", true).put("title", label)
                    .put("measuredWidth", publicTitle.measuredWidth)
                    .put("compoundPaddingLeft", publicTitle.compoundPaddingLeft).put("compoundPaddingRight", publicTitle.compoundPaddingRight)
                    .put("textSizePx", publicTitle.textSize).put("paintTextSizePx", publicTitle.paint.textSize)
                    .put("letterSpacing", publicTitle.letterSpacing).put("textScaleX", publicTitle.textScaleX)
                    .put("trackingLogicalPt", publicTitle.letterSpacing * publicTitle.textSize / view.resources.displayMetrics.density)
                    .put("longestWord", longest).put("longestWordPaintWidth", publicTitle.paint.measureText(longest))
                    .put("longestWordNominalWidth", nominal.measureText(longest)).put("nominalTextSizePx", nominal.textSize)
                    .put("layoutWidth", layout?.width ?: -1).put("breakStrategy", publicTitle.breakStrategy)
                    .put("fontScale", view.resources.configuration.fontScale).put("lines", lines).toString(2))
            }
            val retryBody = descendants(view).filterIsInstance<NativeVizorText>().firstOrNull {
                it.text.toString() == activity.getString(R.string.native_recovery_quiz_check_paper_body)
            }
            val retryTitle = descendants(view).filterIsInstance<NativeVizorText>().firstOrNull {
                it.id == R.id.vault_native_recovery_title &&
                    it.text.toString() == activity.getString(R.string.native_recovery_quiz_check_paper)
            }
            if (retryTitle != null) {
                val lines = retryTitle.balancedPublicLines()
                check(lines.joinToString(" ") == retryTitle.text.toString())
                File(directory, "$name-title-public-copy.json").writeText(JSONObject()
                    .put("publicCopyOnly", true).put("lines", JSONArray(lines)).toString(2))
            }
            if (retryBody != null) {
                val lines = retryBody.balancedPublicLines()
                if (view.resources.configuration.fontScale == 1f) check(lines.first() == "Three choices were wrong.")
                File(directory, "$name-public-copy.json").writeText(JSONObject().put("publicCopyOnly", true)
                    .put("lineCount", lines.size).put("lines", JSONArray(lines)).toString(2))
            }
            val insets = view.rootWindowInsets
            val field = descendants(view).filterIsInstance<EditText>().firstOrNull()
            if (field != null && view.resources.configuration.fontScale == 1f) {
                check((field.parent as View).height == (68 * view.resources.displayMetrics.density).toInt())
            }
            val action = descendants(view).filterIsInstance<Button>().firstOrNull { it.id == R.id.vault_native_recovery_primary }
            frames.put(JSONObject().put("name", name).put("width", view.width).put("height", view.height)
                .put("density", view.resources.displayMetrics.density).put("fontScale", view.resources.configuration.fontScale)
                .put("imeVisible", insets?.isVisible(WindowInsets.Type.ime()) ?: false)
                .put("imeBottom", insets?.getInsets(WindowInsets.Type.ime())?.bottom ?: 0)
                .put("inputFocused", field?.hasFocus() ?: false).put("inputBottom", field?.let { boundsBottom(it, view) } ?: -1)
                .put("inputTrackingLogicalPt", field?.let { it.letterSpacing * it.textSize / view.resources.displayMetrics.density })
                .put("primaryBottom", action?.let { boundsBottom(it, view) } ?: -1)
                .put("phase", editor?.phase?.name).put("publicFixtureOnly", true)
                .put("scrolls", JSONArray().apply {
                    descendants(view).filterIsInstance<ScrollView>().forEach { scroll -> put(JSONObject()
                        .put("viewportHeight", scroll.height).put("contentHeight", scroll.getChildAt(0)?.height ?: 0)
                        .put("scrollY", scroll.scrollY)) }
                }))
        }
    }
    private fun boundsBottom(child: View, root: ViewGroup): Int {
        val rectangle = android.graphics.Rect(0, 0, child.width, child.height)
        root.offsetDescendantRectToMyCoords(child, rectangle)
        return rectangle.bottom
    }
    private fun descendants(view: View): List<View> = listOf(view) +
        if (view is ViewGroup) (0 until view.childCount).flatMap { descendants(view.getChildAt(it)) } else emptyList()
    private fun main(body: () -> Unit) {
        var failure: Throwable? = null
        actor.runOnMainSync { try { body() } catch (error: Throwable) { failure = error } }
        failure?.let { throw it }
    }
    private fun <T> mainResult(body: () -> T): T { var value: T? = null; main { value = body() }; return checkNotNull(value) }
}
