package com.chainapsis.seal

import android.app.Activity
import android.content.res.Configuration
import android.content.res.ColorStateList
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.graphics.drawable.StateListDrawable
import android.graphics.drawable.ShapeDrawable
import android.graphics.drawable.shapes.PathShape
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.Button
import android.widget.FrameLayout
import android.widget.ImageButton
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
    private val ground = color(if (dark) "#151B1D" else "#F8F7F3")
    private val base = color(if (dark) "#1D2527" else "#F0F1ED")
    private val heading = color(if (dark) "#F2F1EA" else "#1F2B2D")
    private val body = color(if (dark) "#C5CDCD" else "#425457")
    private val secondary = color(if (dark) "#98A5A5" else "#5E6C6F")
    private val buttonFill = color(if (dark) "#E7ECE8" else "#283334")
    private val buttonInk = color(if (dark) "#151B1D" else "#F8F7F3")
    private val regular = Typeface.createFromAsset(activity.assets, "flutter_assets/assets/fonts/Geist-Regular.ttf")
    private val medium = Typeface.createFromAsset(activity.assets, "flutter_assets/assets/fonts/Geist-Medium.ttf")
    private val semibold = Typeface.createFromAsset(activity.assets, "flutter_assets/assets/fonts/Geist-SemiBold.ttf")
    private val scroll = ScrollView(activity)
    private val content = FrameLayout(activity)
    private val column = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
    private var closeControl: View? = null
    private var page = 0
    private var closed = false
    private val submission = AndroidRecoverySubmission(session, profile, coordinator)
    private var inputTitle: TextView? = null
    private var prefixView: View? = null
    private var matches: LinearLayout? = null
    private var selectedWords: LinearLayout? = null
    private var primary: Button? = null
    private var restoreError: String? = null
    private var diceMessage: String? = null
    private var diceCountView: TextView? = null
    private var diceMessageView: TextView? = null
    private val diceFaceControls = mutableListOf<Button>()
    private var diceUndoControl: Button? = null
    private var diceFinishControl: Button? = null
    private var revealHeading: TextView? = null
    private var revealRange: TextView? = null
    private var reviewHeading: TextView? = null
    private val reviewWords = mutableMapOf<Int, View>()
    private val hiddenSiblings = mutableListOf<Pair<View, Int>>()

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
        accessibilityPaneTitle = "Wallet setup"
        setBackgroundColor(ground)
        setOnApplyWindowInsetsListener { _, insets ->
            val bars = insets.getInsets(android.view.WindowInsets.Type.systemBars())
            setPadding(bars.left, bars.top, bars.right, bars.bottom)
            insets
        }
        column.setPadding(dp(24), dp(16), dp(24), dp(32))
        column.id = View.generateViewId()
        scroll.isSaveEnabled = false
        scroll.isFillViewport = true
        content.addView(column, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        scroll.addView(content, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        addView(scroll, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        render()
        handler.post(expiry)
    }

    fun present(parent: ViewGroup) {
        check(Looper.myLooper() == Looper.getMainLooper())
        repeat(parent.childCount) { index ->
            val child = parent.getChildAt(index)
            hiddenSiblings.add(child to child.importantForAccessibility)
            child.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        }
        parent.addView(this, ViewGroup.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        requestApplyInsets()
        requestFocus()
        if (session.phase == AndroidRecoverySession.Phase.REVEALING ||
            session.phase == AndroidRecoverySession.Phase.DICE_BASE) {
            requestAccessibilityFocus(revealHeading, session.phase)
        }
    }

    override fun close() = finish(failure(VaultFailureCode.CANCELLED))

    override fun onDetachedFromWindow() {
        if (!closed) close()
        super.onDetachedFromWindow()
    }

    private fun render() {
        clearColumn()
        addCloseControl()
        when (session.phase) {
            AndroidRecoverySession.Phase.DICE_BASE -> renderDiceBase()
            AndroidRecoverySession.Phase.DICE_ENTRY -> renderDiceEntry()
            AndroidRecoverySession.Phase.REVEALING -> renderReveal()
            AndroidRecoverySession.Phase.ENTERING, AndroidRecoverySession.Phase.CONFIRMING -> renderInput()
            AndroidRecoverySession.Phase.COMMITTING -> {
                column.addView(heading("Protecting vault"))
                column.addView(text("Complete the system key-access prompt on this device.", 16f, regular, body, 12))
            }
            AndroidRecoverySession.Phase.CLOSED -> Unit
        }
    }

    private fun renderDiceBase() {
        revealHeading = heading("Write down the recomputation base").also(column::addView)
        column.addView(text(
            "These 24 words are input for independently recomputing the dice mix. They are not your wallet backup.",
            16f, regular, body, 12,
        ))
        revealRange = text("Base words ${page * 6 + 1}–${page * 6 + 6} of 24", 14f, medium, secondary, 24).apply {
            isFocusable = true
        }.also(column::addView)
        val words = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = surface(base)
        }
        repeat(6) { offset -> words.addView(WordView(page * 6 + offset)) }
        column.addView(words, rowParams(12))
        if (page > 0) column.addView(button("Previous base words", false) {
            mutate {
                page--
                render()
                scroll.scrollTo(0, 0)
                requestAccessibilityFocus(revealRange, AndroidRecoverySession.Phase.DICE_BASE)
            }
        }, rowParams(16))
        val label = if (page < 3) "Next base words" else "I've written all 24 base words"
        column.addView(button(label, true) {
            mutate {
                if (page < 3) page++ else session.finishDiceBasePreview()
                render()
                scroll.scrollTo(0, 0)
                val target = if (session.phase == AndroidRecoverySession.Phase.DICE_BASE) revealRange else revealHeading
                requestAccessibilityFocus(target, session.phase)
            }
        }, rowParams(16))
        column.addView(text(
            "Keep the base and the ordered physical rolls on paper until you have independently checked the final wallet words.",
            14f, regular, secondary, 16,
        ))
    }

    private fun renderDiceEntry() {
        revealHeading = heading("Enter physical dice rolls").also(column::addView)
        column.addView(text(
            "Roll a physical six-sided die and tap the matching face for every roll. Record the same ordered digits on paper for recomputation.",
            16f, regular, body, 12,
        ))
        revealRange = text("${session.diceCount} of at least ${AndroidRecoverySession.MIN_DICE_ROLLS} rolls", 18f,
            semibold, heading, 24).apply {
            isFocusable = true
            accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_POLITE
        }.also {
            diceCountView = it
            column.addView(it)
        }
        diceMessageView = text("", 15f, medium, heading, 12).apply {
            accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_ASSERTIVE
            visibility = View.GONE
        }.also(column::addView)
        listOf(listOf(1, 2, 3), listOf(4, 5, 6)).forEach { faces ->
            val row = LinearLayout(activity).apply { orientation = LinearLayout.HORIZONTAL }
            faces.forEach { face ->
                val key = button(face.toString(), false) {
                    mutate {
                        diceMessage = null
                        session.appendDice(face)
                        updateDiceEntryState()
                    }
                }.apply {
                    contentDescription = "Dice face $face"
                }.also(diceFaceControls::add)
                row.addView(key, LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f).apply {
                    marginStart = dp(4); marginEnd = dp(4)
                })
            }
            column.addView(row, rowParams(8))
        }
        diceUndoControl = button("Undo last roll", false) {
            mutate {
                diceMessage = null
                session.undoDice()
                updateDiceEntryState()
            }
        }.also { column.addView(it, rowParams(12)) }
        diceFinishControl = button("Mix and show wallet backup", true) {
            mutate {
                diceMessage = when (session.finishDice()) {
                    AndroidRecoverySession.DiceFinish.READY -> null
                    AndroidRecoverySession.DiceFinish.TOO_FEW ->
                        "Enter at least ${AndroidRecoverySession.MIN_DICE_ROLLS} physical rolls."
                    AndroidRecoverySession.DiceFinish.BIASED -> if (session.diceCount < AndroidRecoverySession.MAX_DICE_ROLLS) {
                        "One face appears too often. Add more physical rolls, then check again."
                    } else {
                        "The 256-roll sequence is still too uneven. Cancel and restart with new rolls."
                    }
                }
                page = 0
                if (session.phase == AndroidRecoverySession.Phase.DICE_ENTRY) {
                    updateDiceEntryState()
                } else {
                    render()
                    scroll.scrollTo(0, 0)
                    requestAccessibilityFocus(revealHeading, session.phase)
                }
            }
        }.also { column.addView(it, rowParams(20)) }
        column.addView(text(
            "This check rejects only an obvious imbalance. It does not certify that the rolls are random.",
            14f, regular, secondary, 16,
        ))
        updateDiceEntryState()
    }

    private fun updateDiceEntryState() {
        if (closed || session.phase != AndroidRecoverySession.Phase.DICE_ENTRY) return
        diceCountView?.text = "${session.diceCount} of at least ${AndroidRecoverySession.MIN_DICE_ROLLS} rolls"
        diceMessageView?.apply {
            text = diceMessage.orEmpty()
            visibility = if (diceMessage == null) View.GONE else View.VISIBLE
        }
        val restartRequired = session.diceRestartRequired
        diceFaceControls.forEach { control ->
            control.isEnabled = !restartRequired && session.diceCount < AndroidRecoverySession.MAX_DICE_ROLLS
            control.alpha = if (control.isEnabled) 1f else 0.45f
        }
        diceUndoControl?.apply {
            isEnabled = !restartRequired && session.diceCount > 0
            alpha = if (isEnabled) 1f else 0.45f
        }
        diceFinishControl?.apply {
            isEnabled = !restartRequired && session.diceCount >= AndroidRecoverySession.MIN_DICE_ROLLS
            alpha = if (isEnabled) 1f else 0.45f
        }
    }

    private fun renderReveal() {
        revealHeading = heading("Write down your recovery words").also(column::addView)
        column.addView(text("Keep all 24 words in order on paper. Anyone with them can spend your funds.", 16f, regular, body, 12))
        revealRange = text("Words ${page * 6 + 1}–${page * 6 + 6} of 24", 14f, medium, secondary, 24).apply {
            isFocusable = true
        }.also(column::addView)
        val words = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = surface(base)
        }
        repeat(6) { offset -> words.addView(WordView(page * 6 + offset)) }
        column.addView(words, rowParams(12))
        if (page > 0) column.addView(button("Previous words", false) {
            mutate {
                page--
                render()
                scroll.scrollTo(0, 0)
                requestAccessibilityFocus(revealRange, AndroidRecoverySession.Phase.REVEALING)
            }
        }, rowParams(16))
        val label = if (page < 3) "Next words" else "I've written all 24 words"
        column.addView(button(label, true) {
            mutate {
                if (page < 3) page++ else session.beginConfirmation()
                render()
                scroll.scrollTo(0, 0)
                if (session.phase == AndroidRecoverySession.Phase.REVEALING) {
                    requestAccessibilityFocus(revealRange, AndroidRecoverySession.Phase.REVEALING)
                }
            }
        }, rowParams(16))
        column.addView(text("Do not photograph or share this screen.", 14f, regular, secondary, 16))
    }

    private fun renderInput() {
        val restoring = session.phase == AndroidRecoverySession.Phase.ENTERING
        if (restoring && session.selectedCount == 24 && session.editingPosition == null) {
            renderRestoreReview()
            return
        }
        if (!restoring && session.answerCount == 3) {
            column.addView(heading("Backup confirmed"))
            column.addView(text("Protect your vault on this device to finish setup. Keep your written backup somewhere safe.",
                16f, regular, body, 12))
            column.addView(button("Protect vault", true) { mutate { protectVault() } }, rowParams(20))
            addShowWordsAgain()
            return
        }
        val editing = restoring && session.editingPosition != null
        column.addView(heading(if (editing) "Edit recovery word" else if (restoring) "Restore your vault" else "Confirm your backup"))
        column.addView(text(if (editing) "Choose a replacement. The current word is kept until you select a new one."
            else if (restoring) "Enter your 24 English recovery words in their original order."
            else "Use your written backup to confirm the three requested words.", 16f, regular, body, 12))
        selectedWords = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        if (restoring) column.addView(selectedWords, rowParams(16))
        inputTitle = text("", 16f, semibold, heading, 24).apply {
            accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_POLITE
        }.also { column.addView(it) }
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
        if (editing) {
            column.addView(button("Keep current word", false) {
                mutate {
                    val position = session.editingPosition ?: throw VaultFailure(VaultFailureCode.CANCELLED)
                    session.cancelEdit()
                    render()
                    scroll.scrollTo(0, 0)
                    focusReview(position, "Word ${position + 1} kept")
                }
            }, rowParams(16))
        } else if (!restoring) {
            primary = button("Protect vault", true) { mutate { protectVault() } }
                .also { column.addView(it, rowParams(20)) }
        }
        if (!restoring) addShowWordsAgain()
        refreshInput()
    }

    private fun renderRestoreReview() {
        reviewHeading = heading("Review your recovery words").also {
            it.isFocusable = true
            column.addView(it)
        }
        column.addView(text("Check all 24 words and their order. Select any word to replace it before continuing.",
            16f, regular, body, 12))
        restoreError?.let { message ->
            column.addView(text(message, 16f, semibold, heading, 16).apply {
                accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_ASSERTIVE
            })
        }
        val words = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = surface(base)
        }
        repeat(24) { position ->
            val word = WordView(position, editable = true)
            reviewWords[position] = word
            words.addView(word)
        }
        column.addView(words, rowParams(16))
        column.addView(button("Confirm recovery words", true) {
            mutate {
                try {
                    restoreError = null
                    session.beginConfirmation()
                    render()
                    scroll.scrollTo(0, 0)
                } catch (error: VaultFailure) {
                    if (error.code == VaultFailureCode.CORRUPT &&
                        session.phase == AndroidRecoverySession.Phase.ENTERING) {
                        restoreError = "These words are not a valid recovery phrase. Check all 24 words and their order."
                        render()
                        scroll.scrollTo(0, 0)
                        requestAccessibilityFocus(reviewHeading, AndroidRecoverySession.Phase.ENTERING)
                    } else throw error
                }
            }
        }, rowParams(20))
    }

    private fun addShowWordsAgain() {
        column.addView(button("Show words again", false) {
            mutate { session.showWordsAgain(); page = 0; render(); scroll.scrollTo(0, 0) }
        }, rowParams(12))
    }

    private fun refreshInput() {
        if (closed) return
        val restoring = session.phase == AndroidRecoverySession.Phase.ENTERING
        if (restoring && session.selectedCount == 24 && session.editingPosition == null) {
            render()
            scroll.scrollTo(0, 0)
            requestAccessibilityFocus(reviewHeading, AndroidRecoverySession.Phase.ENTERING)
            return
        }
        if (!restoring && session.answerCount == 3) {
            render()
            scroll.scrollTo(0, 0)
            return
        }
        val nextTitle = if (restoring) {
            session.inputPosition()?.let { position ->
                if (session.editingPosition != null) "Replace word ${position + 1} of 24"
                else "Enter word ${position + 1} of 24"
            } ?: "All 24 words entered"
        } else session.confirmationPosition()?.let { "Enter word ${it + 1}" } ?: "Three words entered"
        if (inputTitle?.text?.toString() != nextTitle) inputTitle?.text = nextTitle
        prefixView?.requestLayout()
        prefixView?.invalidate()
        matches?.removeAllViews()
        session.candidates().forEach { index ->
            matches?.addView(button(session.dictionary[index], false) {
                mutate {
                    val replaced = session.editingPosition
                    session.select(index)
                    if (replaced == null) refreshInput()
                    else {
                        render()
                        scroll.scrollTo(0, 0)
                        focusReview(replaced, "Word ${replaced + 1} replaced")
                    }
                }
            })
        }
        selectedWords?.removeAllViews()
        if (restoring) {
            val editingPosition = session.editingPosition
            if (editingPosition != null) selectedWords?.addView(WordView(editingPosition))
            else {
                val first = maxOf(0, session.selectedCount - 3)
                for (position in first until session.selectedCount) selectedWords?.addView(WordView(position))
            }
        }
        prefixView?.sendAccessibilityEvent(AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED)
        primary?.isEnabled = if (restoring) {
            session.selectedCount == 24 && session.editingPosition == null
        } else session.answerCount == 3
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
        clearColumn()
        submission.cancel { cleanup ->
            (parent as? ViewGroup)?.removeView(this)
            hiddenSiblings.forEach { (view, previous) -> view.importantForAccessibility = previous }
            hiddenSiblings.clear()
            callback?.invoke(if (cleanup.isSuccess) result else failure(VaultFailureCode.STORAGE))
        }
    }

    private fun mutate(body: () -> Unit) {
        if (closed) return
        try { session.requireLive(); body() }
        catch (error: VaultFailure) { finish(Result.failure(error)) }
        catch (_: Exception) { finish(failure(VaultFailureCode.NATIVE)) }
    }

    private fun clearColumn() {
        closeControl?.let(content::removeView)
        closeControl = null
        column.removeAllViews()
        inputTitle = null
        prefixView = null
        matches = null
        selectedWords = null
        primary = null
        revealHeading = null
        revealRange = null
        diceCountView = null
        diceMessageView = null
        diceFaceControls.clear()
        diceUndoControl = null
        diceFinishControl = null
        reviewHeading = null
        reviewWords.clear()
    }

    private fun addCloseControl() {
        column.addView(View(activity), LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, dp(48)))
        val cross = Path().apply {
            moveTo(6f, 6f); lineTo(18f, 18f)
            moveTo(18f, 6f); lineTo(6f, 18f)
        }
        val close = ImageButton(activity).apply {
            contentDescription = "Cancel"
            accessibilityTraversalBefore = column.id
            isSaveEnabled = false
            filterTouchesWhenObscured = true
            setPadding(dp(12), dp(12), dp(12), dp(12))
            backgroundTintList = null
            imageTintList = null
            background = nativeRecoveryControl(ground, heading, dp(24).toFloat(), dp(2))
            setImageDrawable(ShapeDrawable(PathShape(cross, 24f, 24f)).apply {
                intrinsicWidth = dp(24); intrinsicHeight = dp(24)
                paint.color = heading
                paint.style = Paint.Style.STROKE
                paint.strokeWidth = 2f
                paint.strokeCap = Paint.Cap.ROUND
            })
            setOnClickListener { if (!closed) close() }
        }
        // The full-width parent keeps the 48-dp target inside its hit bounds.
        content.addView(close, LayoutParams(dp(48), dp(48), Gravity.TOP or Gravity.END).apply {
            topMargin = dp(16)
        })
        closeControl = close
    }

    private inner class WordView(private val position: Int, editable: Boolean = false) : View(activity) {
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { typeface = medium; textSize = sp(18f) }
        init {
            isSaveEnabled = false
            importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO
            isFocusable = true
            if (editable) {
                isClickable = true
                background = nativeRecoveryControl(base, heading, 0f, dp(2))
                setOnClickListener {
                    mutate {
                        restoreError = null
                        session.beginEdit(position)
                        render()
                        scroll.scrollTo(0, 0)
                        requestAccessibilityFocus(prefixView, AndroidRecoverySession.Phase.ENTERING)
                    }
                }
            }
        }
        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val width = MeasureSpec.getSize(widthMeasureSpec)
            val index = runCatching { session.wordIndex(position) }.getOrNull()
            val x = NativeRecoveryWordLayout.wordOrigin(paint, dp(16).toFloat(), dp(48).toFloat())
            val lines = if (index == null) 1 else NativeRecoveryWordLayout.lineCount(
                paint, session.dictionary[index], width - x - dp(16))
            setMeasuredDimension(width, kotlin.math.ceil(paint.fontSpacing * lines + dp(32)).toInt())
        }
        override fun onDraw(canvas: Canvas) {
            val index = runCatching { session.wordIndex(position) }.getOrNull() ?: return
            val y = dp(16) - paint.fontMetrics.ascent
            paint.color = secondary
            canvas.drawText((position + 1).toString().padStart(2, '0'), dp(16).toFloat(), y, paint)
            paint.color = heading
            val x = NativeRecoveryWordLayout.wordOrigin(paint, dp(16).toFloat(), dp(48).toFloat())
            NativeRecoveryWordLayout.draw(canvas, paint, session.dictionary[index], x, y, width - x - dp(16))
        }
        override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
            super.onInitializeAccessibilityNodeInfo(info)
            val index = runCatching { session.wordIndex(position) }.getOrNull() ?: return
            val word = session.dictionary[index]
            info.contentDescription = if (session.phase == AndroidRecoverySession.Phase.DICE_BASE) {
                "Recomputation base word ${position + 1}, $word"
            } else if (isClickable) {
                "Recovery word ${position + 1}, $word. Double tap to edit"
            } else "Recovery word ${position + 1}, $word"
            info.text = word
            if (isClickable) {
                info.className = Button::class.java.name
                info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_CLICK)
            }
            // Accessibility is part of the trusted OS surface, not a promise
            // that screen readers/services cannot observe a recovery word.
        }
    }

    private inner class PrefixView : View(activity) {
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { typeface = medium; textSize = sp(20f); color = heading }
        init {
            background = surface(base)
            isSaveEnabled = false
            importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_YES
            isFocusable = true
        }
        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val width = MeasureSpec.getSize(widthMeasureSpec)
            var lines = 1
            runCatching { session.drawPrefix { chars, count ->
                lines = NativeRecoveryWordLayout.prefixLines(paint, chars, count, width - dp(32).toFloat())
            } }
            setMeasuredDimension(width, kotlin.math.ceil(paint.fontSpacing * lines + dp(32)).toInt())
        }
        override fun onDraw(canvas: Canvas) {
            runCatching { session.drawPrefix { chars, count ->
                var start = 0
                var y = dp(16) - paint.fontMetrics.ascent
                while (start < count) {
                    val length = paint.breakText(chars, start, count - start,
                        maxOf(1f, width - dp(32).toFloat()), null).coerceAtLeast(1)
                    canvas.drawText(chars, start, length, dp(16).toFloat(), y, paint)
                    start += length; y += paint.fontSpacing
                }
            } }
        }
        override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
            super.onInitializeAccessibilityNodeInfo(info)
            val position = runCatching { session.inputPosition() }.getOrNull() ?: return
            info.contentDescription = "Recovery word ${position + 1} of 24 input"
            runCatching { session.drawPrefix { chars, count ->
                val state = if (count == 0) "No letters entered" else "Prefix ${String(chars, 0, count)}"
                info.text = state
                info.stateDescription = state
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

    private fun heading(value: String) = text(value, 28f, semibold, heading, 28).apply {
        isAccessibilityHeading = true
    }

    private fun button(label: String, filled: Boolean, action: () -> Unit) = Button(activity).apply {
        text = label
        textSize = 16f
        typeface = medium
        isAllCaps = false
        setTextColor(if (filled) buttonInk else heading)
        backgroundTintList = null
        background = nativeRecoveryControl(if (filled) buttonFill else ground,
            if (filled) buttonInk else heading, dp(14).toFloat(), dp(2))
        minHeight = dp(if (filled) 56 else 48)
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
    private fun focusReview(position: Int, announcement: String) {
        requestAccessibilityFocus(
            reviewWords[position] ?: reviewHeading,
            AndroidRecoverySession.Phase.ENTERING,
            announcement,
        )
    }
    private fun requestAccessibilityFocus(
        target: View?,
        expectedPhase: AndroidRecoverySession.Phase,
        announcement: String? = null,
    ) {
        target ?: return
        target.post {
            if (!NativeRecoveryAccessibility.canMoveFocus(closed, session.phase, expectedPhase,
                    SystemClock.elapsedRealtime(), session.deadline, isAttachedToWindow,
                    windowVisibility == View.VISIBLE, hasWindowFocus(),
                    target.isAttachedToWindow, target.isShown)) return@post
            target.performAccessibilityAction(AccessibilityNodeInfo.ACTION_ACCESSIBILITY_FOCUS, null)
            announcement?.let(target::announceForAccessibility)
        }
    }
    private fun surface(ink: Int) = GradientDrawable().apply { setColor(ink); cornerRadius = dp(14).toFloat() }
    private fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()
    private fun sp(value: Float) = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, value, resources.displayMetrics)
    private fun color(value: String) = android.graphics.Color.parseColor(value)
    private fun failure(code: VaultFailureCode): Result<Unit> = Result.failure(VaultFailure(code))
}

internal object NativeRecoveryAccessibility {
    fun canMoveFocus(closed: Boolean, phase: AndroidRecoverySession.Phase,
                     expectedPhase: AndroidRecoverySession.Phase, now: Long, deadline: Long,
                     overlayAttached: Boolean,
                     windowVisible: Boolean, hasWindowFocus: Boolean, targetAttached: Boolean,
                     targetShown: Boolean): Boolean =
        !closed && phase == expectedPhase && now < deadline && overlayAttached &&
            windowVisible && hasWindowFocus && targetAttached && targetShown
}

// Draw bounded dictionary glyph ranges without retaining a word layout or
// creating a text-input/selection/state-restoration surface.
internal object NativeRecoveryWordLayout {
    fun prefixLines(paint: Paint, chars: CharArray, count: Int, width: Float): Int {
        var start = 0
        var lines = 0
        while (start < count) {
            start += paint.breakText(chars, start, count - start, maxOf(1f, width), null).coerceAtLeast(1)
            lines++
        }
        return maxOf(1, lines)
    }

    fun wordOrigin(paint: Paint, inset: Float, minimumColumn: Float): Float =
        inset + maxOf(minimumColumn, paint.measureText("24") + inset)

    fun lineCount(paint: Paint, word: String, width: Float): Int {
        var start = 0
        var lines = 0
        while (start < word.length) {
            start += paint.breakText(word, start, word.length, true, maxOf(1f, width), null).coerceAtLeast(1)
            lines++
        }
        return maxOf(1, lines)
    }

    fun draw(canvas: Canvas, paint: Paint, word: String, x: Float, baseline: Float, width: Float) {
        var start = 0
        var y = baseline
        while (start < word.length) {
            val end = start + paint.breakText(word, start, word.length, true, maxOf(1f, width), null).coerceAtLeast(1)
            canvas.drawText(word, start, end, x, y, paint)
            start = end
            y += paint.fontSpacing
        }
    }
}

internal fun nativeRecoveryControl(fill: Int, ink: Int, radius: Float, focusWidth: Int,
                                   outline: Int? = null): RippleDrawable {
    fun surface(focused: Boolean) = GradientDrawable().apply {
        setColor(fill); cornerRadius = radius
        if (focused || outline != null) setStroke(if (focused) focusWidth else maxOf(1, focusWidth / 2), outline ?: ink)
    }
    val states = StateListDrawable().apply {
        addState(intArrayOf(android.R.attr.state_enabled, android.R.attr.state_focused), surface(true))
        addState(intArrayOf(), surface(false))
    }
    val mask = GradientDrawable().apply { setColor(android.graphics.Color.WHITE); cornerRadius = radius }
    return RippleDrawable(ColorStateList.valueOf((ink and 0x00ffffff) or 0x33000000), states, mask)
}
