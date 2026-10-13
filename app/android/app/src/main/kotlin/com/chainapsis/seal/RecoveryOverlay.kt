package com.chainapsis.seal

import android.app.Activity
import android.content.res.Configuration
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView

/// A native modal mounted in the existing Activity. It creates no separate
/// Activity, saved state, EditText, IME, clipboard or Flutter secret payload.
internal class AndroidRecoveryOverlay(
    private val activity: Activity,
    private val session: AndroidRecoverySession,
    private val profile: AndroidVaultProfile,
    private val coordinator: AndroidVaultCoordinator,
    private var completion: ((Result<Unit>) -> Unit)?,
) : FrameLayout(activity), AutoCloseable {
    private val handler = Handler(Looper.getMainLooper())
    private val dark = resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
    private val ground = color(if (dark) "#1B1F1F" else "#F7F7F7")
    private val base = color(if (dark) "#232828" else "#FFFFFF")
    private val heading = color(if (dark) "#FFFFFF" else "#141818")
    private val body = color(if (dark) "#C2C3C3" else "#4D5252")
    private val secondary = color(if (dark) "#A3A4A4" else "#626767")
    private val buttonFill = color(if (dark) "#F7F7F7" else "#2E3232")
    private val buttonInk = color(if (dark) "#1B1F1F" else "#EBEBEB")
    private val regular = Typeface.createFromAsset(activity.assets, "flutter_assets/assets/fonts/Geist-Regular.ttf")
    private val medium = Typeface.createFromAsset(activity.assets, "flutter_assets/assets/fonts/Geist-Medium.ttf")
    private val semibold = Typeface.createFromAsset(activity.assets, "flutter_assets/assets/fonts/Geist-SemiBold.ttf")
    private val scroll = ScrollView(activity)
    private val column = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
    private var page = 0
    private var closed = false
    private val submission = AndroidRecoverySubmission(session, profile, coordinator)
    private var inputTitle: TextView? = null
    private var prefixView: View? = null
    private var matches: LinearLayout? = null
    private var selectedWords: LinearLayout? = null
    private var primary: Button? = null

    private val expiry = object : Runnable {
        override fun run() {
            if (closed) return
            if (SystemClock.elapsedRealtime() >= session.deadline) finish(failure(VaultFailureCode.EXPIRED))
            else handler.postDelayed(this, 250)
        }
    }

    init {
        isSaveEnabled = false
        isSaveFromParentEnabled = false
        importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        importantForContentCapture = IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
        filterTouchesWhenObscured = true
        isClickable = true
        isFocusableInTouchMode = true
        setBackgroundColor(ground)
        setOnApplyWindowInsetsListener { _, insets ->
            val bars = insets.getInsets(android.view.WindowInsets.Type.systemBars())
            setPadding(bars.left, bars.top, bars.right, bars.bottom)
            insets
        }
        column.setPadding(dp(24), dp(16), dp(24), dp(32))
        scroll.isSaveEnabled = false
        scroll.isFillViewport = true
        scroll.addView(column, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        addView(scroll, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        render()
        handler.post(expiry)
    }

    fun present(parent: ViewGroup) {
        check(Looper.myLooper() == Looper.getMainLooper())
        parent.addView(this, ViewGroup.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        requestApplyInsets()
        requestFocus()
    }

    override fun close() = finish(failure(VaultFailureCode.CANCELLED))

    override fun onDetachedFromWindow() {
        if (!closed) close()
        super.onDetachedFromWindow()
    }

    private fun render() {
        column.removeAllViews()
        column.addView(button("Cancel", false) { close() })
        when (session.phase) {
            AndroidRecoverySession.Phase.REVEALING -> renderReveal()
            AndroidRecoverySession.Phase.ENTERING, AndroidRecoverySession.Phase.CONFIRMING -> renderInput()
            AndroidRecoverySession.Phase.COMMITTING -> {
                column.addView(text("Protecting vault", 28f, semibold, heading, 28))
                column.addView(text("Complete the system key-access prompt on this device.", 16f, regular, body, 12))
            }
            AndroidRecoverySession.Phase.CLOSED -> Unit
        }
    }

    private fun renderReveal() {
        column.addView(text("Write down your recovery words", 28f, semibold, heading, 28))
        column.addView(text("Keep all 24 words in order on paper. Anyone with them can spend your funds.", 16f, regular, body, 12))
        column.addView(text("Words ${page * 6 + 1}–${page * 6 + 6} of 24", 14f, medium, secondary, 24))
        val words = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = surface(base)
        }
        repeat(6) { offset -> words.addView(WordView(page * 6 + offset)) }
        column.addView(words, rowParams(12))
        if (page > 0) column.addView(button("Previous words", false) { page--; render() }, rowParams(16))
        val label = if (page < 3) "Next words" else "I've written all 24 words"
        column.addView(button(label, true) {
            mutate {
                if (page < 3) page++ else session.beginConfirmation()
                render()
                scroll.scrollTo(0, 0)
            }
        }, rowParams(16))
        column.addView(text("Do not photograph or share this screen.", 14f, regular, secondary, 16))
    }

    private fun renderInput() {
        val restoring = session.phase == AndroidRecoverySession.Phase.ENTERING
        column.addView(text(if (restoring) "Restore your vault" else "Confirm your backup", 28f, semibold, heading, 28))
        column.addView(text(if (restoring) "Enter your 24 English recovery words in their original order."
            else "Use your written backup to confirm the three requested words.", 16f, regular, body, 12))
        selectedWords = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        if (restoring) column.addView(selectedWords, rowParams(16))
        inputTitle = text("", 16f, semibold, heading, 24).also { column.addView(it) }
        prefixView = PrefixView().also { column.addView(it, rowParams(12)) }
        matches = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }.also {
            column.addView(it, rowParams(8))
        }
        // Six large targets per row stay usable at narrow widths. These buttons
        // never create an input connection or invoke a system keyboard service.
        listOf("abcdef", "ghijkl", "mnopqr", "stuvwx", "yz").forEach { letters ->
            val row = LinearLayout(activity).apply { orientation = LinearLayout.HORIZONTAL }
            letters.forEach { letter ->
                val key = button(letter.toString(), false) {
                    mutate { session.type(letter); refreshInput() }
                }
                key.setPadding(0, dp(12), 0, dp(12))
                row.addView(key, LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
            }
            column.addView(row, rowParams(4))
        }
        column.addView(button("Delete", false) {
            mutate { session.eraseLast(); refreshInput() }
        }, rowParams(8))
        primary = button(if (restoring) "Confirm recovery words" else "Protect vault", true) {
            mutate {
                if (restoring) {
                    try { session.beginConfirmation(); render(); scroll.scrollTo(0, 0) }
                    catch (error: VaultFailure) {
                        if (error.code == VaultFailureCode.CORRUPT && session.phase == AndroidRecoverySession.Phase.ENTERING) {
                            inputTitle?.text = "Check your 24 words and their order."
                        } else throw error
                    }
                } else protectVault()
            }
        }.also { column.addView(it, rowParams(20)) }
        if (!restoring) column.addView(button("Show words again", false) {
            mutate { session.showWordsAgain(); page = 0; render(); scroll.scrollTo(0, 0) }
        }, rowParams(12))
        refreshInput()
    }

    private fun refreshInput() {
        if (closed) return
        val restoring = session.phase == AndroidRecoverySession.Phase.ENTERING
        inputTitle?.text = if (restoring) {
            if (session.selectedCount == 24) "All 24 words entered" else "Enter word ${session.selectedCount + 1} of 24"
        } else session.confirmationPosition()?.let { "Enter word ${it + 1}" } ?: "Three words entered"
        prefixView?.invalidate()
        matches?.removeAllViews()
        session.candidates().forEach { index ->
            matches?.addView(button(session.dictionary[index], false) {
                mutate { session.select(index); refreshInput() }
            })
        }
        selectedWords?.removeAllViews()
        if (restoring) {
            val first = maxOf(0, session.selectedCount - 3)
            for (position in first until session.selectedCount) selectedWords?.addView(WordView(position))
        }
        primary?.isEnabled = if (restoring) session.selectedCount == 24 else session.answerCount == 3
        primary?.alpha = if (primary?.isEnabled == true) 1f else 0.45f
    }

    private fun protectVault() {
        submission.submit { finish(it) }
        if (!closed) render()
    }

    private fun finish(result: Result<Unit>) {
        if (closed) return
        closed = true
        val callback = completion
        completion = null
        handler.removeCallbacks(expiry)
        // Hide secret views immediately, but retain the modal and its owner
        // until native abort and prepared-key cleanup have both completed.
        column.removeAllViews()
        submission.cancel { cleanup ->
            (parent as? ViewGroup)?.removeView(this)
            callback?.invoke(if (cleanup.isSuccess) result else failure(VaultFailureCode.STORAGE))
        }
    }

    private fun mutate(body: () -> Unit) {
        if (closed) return
        try { session.requireLive(); body() }
        catch (error: VaultFailure) { finish(Result.failure(error)) }
        catch (_: Exception) { finish(failure(VaultFailureCode.NATIVE)) }
    }

    private inner class WordView(private val position: Int) : View(activity) {
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { typeface = medium; textSize = sp(18f) }
        init { isSaveEnabled = false; importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO; isFocusable = true }
        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            setMeasuredDimension(MeasureSpec.getSize(widthMeasureSpec), (paint.fontSpacing + dp(32)).toInt())
        }
        override fun onDraw(canvas: Canvas) {
            val index = runCatching { session.wordIndex(position) }.getOrNull() ?: return
            val y = dp(16) - paint.fontMetrics.ascent
            paint.color = secondary
            canvas.drawText((position + 1).toString().padStart(2, '0'), dp(16).toFloat(), y, paint)
            paint.color = heading
            canvas.drawText(session.dictionary[index], dp(64).toFloat(), y, paint)
        }
        override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
            super.onInitializeAccessibilityNodeInfo(info)
            val index = runCatching { session.wordIndex(position) }.getOrNull() ?: return
            info.contentDescription = "Recovery word ${position + 1}"
            info.text = session.dictionary[index]
            // Accessibility is part of the trusted OS surface, not a promise
            // that screen readers/services cannot observe a recovery word.
        }
    }

    private inner class PrefixView : View(activity) {
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { typeface = medium; textSize = sp(20f); color = heading }
        init { background = surface(base); isSaveEnabled = false; importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO }
        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            setMeasuredDimension(MeasureSpec.getSize(widthMeasureSpec), (paint.fontSpacing + dp(32)).toInt())
        }
        override fun onDraw(canvas: Canvas) {
            runCatching { session.drawPrefix { chars, count ->
                canvas.drawText(chars, 0, count, dp(16).toFloat(), dp(16) - paint.fontMetrics.ascent, paint)
            } }
        }
    }

    private fun text(value: String, size: Float, face: Typeface, ink: Int, top: Int) = TextView(activity).apply {
        text = value
        textSize = size
        typeface = face
        setTextColor(ink)
        setPadding(0, dp(top), 0, 0)
        setLineSpacing(0f, 1.2f)
        isSaveEnabled = false
        setTextIsSelectable(false)
    }

    private fun button(label: String, filled: Boolean, action: () -> Unit) = Button(activity).apply {
        text = label
        textSize = 16f
        typeface = if (filled) semibold else medium
        isAllCaps = false
        setTextColor(if (filled) buttonInk else heading)
        background = surface(if (filled) buttonFill else ground)
        minHeight = dp(48)
        minimumWidth = 0
        gravity = Gravity.CENTER
        setPadding(dp(12), dp(12), dp(12), dp(12))
        isSaveEnabled = false
        filterTouchesWhenObscured = true
        setOnClickListener { if (!closed) action() }
    }

    private fun rowParams(top: Int) = LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply {
        topMargin = dp(top)
    }
    private fun surface(ink: Int) = GradientDrawable().apply { setColor(ink); cornerRadius = dp(12).toFloat() }
    private fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()
    private fun sp(value: Float) = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, value, resources.displayMetrics)
    private fun color(value: String) = android.graphics.Color.parseColor(value)
    private fun failure(code: VaultFailureCode): Result<Unit> = Result.failure(VaultFailure(code))
}
