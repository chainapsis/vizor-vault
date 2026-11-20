package com.keplr.vizor.vault

import android.app.Activity
import android.animation.ObjectAnimator
import android.animation.ValueAnimator
import android.content.res.ColorStateList
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.Paint
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.TypedValue
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.Button
import android.widget.ImageButton
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import java.util.concurrent.atomic.AtomicBoolean

/** Native-only fixed-size digits. No EditText, IME, state serialization or secret String. */
internal class WalletPasscode : AutoCloseable {
    private val digits = ByteArray(6)
    var count = 0
        private set

    fun append(digit: Int): Boolean {
        if (digit !in 0..9 || count == 6) return false
        digits[count++] =
            (48 + digit).toByte()
        return true
    }

    fun erase() {
        if (count > 0) digits[--count] = 0
    }

    fun copyComplete(): ByteArray {
        if (count != 6) throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        return digits.copyOf()
    }

    fun matches(other: ByteArray): Boolean {
        var difference = other.size xor 6
        for (i in digits.indices) difference =
            difference or (digits[i].toInt() xor (other.getOrNull(i)?.toInt()
                ?: 0))
        return count == 6 && difference == 0
    }

    override fun close() {
        digits.fill(0)
        count = 0
    }
}

internal enum class WalletPasscodePurpose { UNLOCK, SET, DELETE, OLD_PASSCODE, REAUTHORIZE }

/**
 * The owner conceals synchronously before cancelling accepted work. Only the callback
 * receives six native bytes; neither digit values nor entered dots are accessibility text.
 */
internal class WalletPasscodeOverlay(
    private val activity: Activity,
    private var purpose: WalletPasscodePurpose,
    private val attempt: (ByteArray, (Result<ByteArray?>) -> Unit) -> Unit,
    private val cancelAccepted: ((Result<Unit>) -> Unit) -> Unit,
    private val completed: (Result<ByteArray?>) -> Unit,
    private val walletName: String? = null,
    private val oldPasscodeAccepted: (() -> Unit)? = null,
) : FrameLayout(AppAppearance.themedContext(activity)), AutoCloseable {
    private val style = NativeVizorStyle(context)
    private val input = WalletPasscode()
    private var first: ByteArray? = null
    private var active = true
    private var running = false
    private var cancelledByUser = false
    val blocksUserBack: Boolean get() = running
    private var presentedCount = 0
    private var phaseInputPending = false
    private var pendingPhase: (() -> Unit)? = null
    private var phaseScheduled = false
    private var phaseGeneration = 0L
    private var confirmationShake: ObjectAnimator? = null
    private val finished = AtomicBoolean(false)
    private val hiddenSiblings = mutableListOf<Pair<View, Int>>()
    private val handler = Handler(Looper.getMainLooper())
    private val keys = mutableListOf<Button>()
    private var waitUntil = 0L
    private var returnCover: View? = null
    private val medium = Typeface.createFromAsset(
        activity.assets, "flutter_assets/assets/fonts/Geist-Medium.ttf",
    )
    private fun promptLabel() = NativeVizorText(context, 40f, 40f, wholeWordFloorSp = 16f).apply {
        gravity = Gravity.CENTER
        typeface = style.title
        setTextColor(style.heading)
        fontFeatureSettings = "'lnum'"
        letterSpacing = -1.35f / 40f
        hyphenationFrequency = android.text.Layout.HYPHENATION_FREQUENCY_NONE
        breakStrategy = android.text.Layout.BREAK_STRATEGY_BALANCED
        isAccessibilityHeading = true
    }
    private val title = promptLabel()
    private var alternatePrompt: TextView? = null
    private var description: FrameLayout? = null
    private lateinit var headerTitle: NativeVizorText
    private lateinit var closeControl: ImageButton
    private var setDescription: TextView? = null
    private var confirmDescription: TextView? = null
    private val message = NativeVizorText(context, 16f, 20f).apply {
        gravity = Gravity.CENTER
        typeface = medium
        minLines = 1
        minimumHeight = kotlin.math.ceil(TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_SP, 20f, resources.displayMetrics,
        ).toDouble()).toInt()
        setTextColor(style.warning)
        accessibilityLiveRegion =
            ACCESSIBILITY_LIVE_REGION_POLITE
    }
    private val dots = object : View(context) {
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)

            val step = dp(32).toFloat()

            val start = (width - step * 5) / 2f
            repeat(6) { i ->
                val centerX = start + i * step
                val centerY = height / 2f
                val half = dp(7).toFloat()
                val radius = dp(3).toFloat()
                paint.color = if (i < presentedCount) style.crimson else style.controlOutline
                paint.style = if (i < presentedCount) Paint.Style.FILL else Paint.Style.STROKE
                paint.strokeWidth = 1.5f * resources.displayMetrics.density
                canvas.save()
                canvas.rotate(45f, centerX, centerY)
                canvas.drawRoundRect(centerX - half, centerY - half, centerX + half, centerY + half,
                    radius, radius, paint)
                canvas.restore()
            }
            if (pendingPhase != null && !phaseScheduled) {
                phaseScheduled = true
                val generation = phaseGeneration
                postOnAnimation {
                    if (generation != phaseGeneration || !active || finished.get()) return@postOnAnimation
                    val update = pendingPhase
                    pendingPhase = null
                    phaseScheduled = false
                    phaseInputPending = false
                    update?.invoke()
                }
            }
        }
    }
    private val tick = object : Runnable {
        override fun run() {
            if (!active || finished.get()) return

            val left = (waitUntil - SystemClock.elapsedRealtime()).coerceAtLeast(0)
            if (left > 0) {
                val seconds = (left + 999) / 1000
                message.text = resources.getString(
                    R.string.native_wallet_wait,
                    seconds / 60,
                    seconds % 60
                )
                enableKeys(false)
                handler.postDelayed(this, 1000)
            } else {
                message.text = ""
                enableKeys(!running)
            }
        }
    }

    init {
        isSaveEnabled = false
        isSaveFromParentEnabled = false
        filterTouchesWhenObscured = true
        importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        importantForContentCapture = IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_YES
        isClickable =
            true
        isFocusableInTouchMode = true
        setBackgroundColor(style.ground)
        nativeVizorWindowStyle(this, activity)
        val column = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            gravity =
                Gravity.CENTER_HORIZONTAL
            setPadding(dp(16), 0, dp(16), dp(24))
        }
        closeControl = nativeSecretWordClose(
            context,
            resources.getString(R.string.native_cancel),
            style.ground,
            style.heading
        ) { navigateBack() }
        headerTitle = NativeVizorText(context, 15f, 20f).apply {
            setText(
                when (purpose) {
                    WalletPasscodePurpose.SET -> R.string.native_wallet_new
                    WalletPasscodePurpose.DELETE -> R.string.native_retirement_title
                    else -> R.string.native_wallet_brand
                }
            )
            gravity = Gravity.CENTER
            setTextColor(style.secondary)
            typeface = medium
            maxLines = 2
            isAccessibilityHeading = true
        }
        val headerRow = NativeVizorHeader(context, headerTitle, closeControl).apply {
            minimumHeight = dp(44)
        }
        if (purpose == WalletPasscodePurpose.UNLOCK) {
            headerRow.removeView(closeControl)
        }
        column.addView(headerRow, LinearLayout.LayoutParams(-1, -2))
        val scroll = NativeEdgeFadeScrollView(context, style.ground).apply {
            isFillViewport = true
            isSaveEnabled = false
        }
        val body = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            gravity =
                Gravity.CENTER_HORIZONTAL
            setPadding(0, dp(16), 0, 0)
        }
        val titleSlot = FrameLayout(context).apply {
            addView(title, LayoutParams(-1, -2))
        }
        body.addView(titleSlot, LinearLayout.LayoutParams(-1, -2))
        if (purpose == WalletPasscodePurpose.SET || purpose == WalletPasscodePurpose.OLD_PASSCODE) {
            alternatePrompt = promptLabel().apply {
                visibility = View.INVISIBLE
                importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
            }.also { titleSlot.addView(it, LayoutParams(-1, -2)) }
            val slot = FrameLayout(context)
            for (copy in listOf(R.string.native_wallet_set_body, R.string.native_wallet_confirm_body)) {
                val label = NativeVizorText(context, 16f, 25f).apply {
                    typeface = medium
                    maxWidth = dp(330)
                    setText(copy)
                    gravity = Gravity.CENTER
                    setTextColor(style.secondary)
                }
                slot.addView(label, LayoutParams(LayoutParams.WRAP_CONTENT, -2, Gravity.CENTER_HORIZONTAL))
                if (copy == R.string.native_wallet_set_body) setDescription = label
                else confirmDescription = label
            }
            description = slot
            body.addView(slot, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(12) })
        }
        if (purpose == WalletPasscodePurpose.DELETE) body.addView(
            NativeVizorText(
                context,
                16f,
                25f
            ).apply {
                typeface = medium
                maxWidth = dp(330)
                text = resources.getString(
                    R.string.native_wallet_remove_body,
                    walletName?.takeIf { it.isNotEmpty() } ?: "Account 0"
                )
                gravity = Gravity.CENTER
                setTextColor(style.secondary)
            }, LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT, -2).apply { topMargin = dp(12) })
        val status = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setPadding(dp(8), dp(12), dp(8), dp(12))
            addView(dots, LinearLayout.LayoutParams(-1, dp(30)))
            addView(message, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(6) })
        }
        body.addView(status, LinearLayout.LayoutParams(-1, -2, 1f))
        dots.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_YES
        dots.accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_POLITE
        dots.contentDescription = resources.getString(R.string.native_wallet_digits_entered, 0)
        val keypad = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        repeat(4) { row ->
            val line = LinearLayout(context).apply { orientation = LinearLayout.HORIZONTAL }
            repeat(3) { col ->
                val digit = if (row < 3) row * 3 + col + 1 else if (col == 1) 0 else -1
                val keyParams = LinearLayout.LayoutParams(dp(80), dp(80)).apply {
                    if (col > 0) marginStart = dp(16)
                }
                if (row == 3 && col == 0) line.addView(
                    View(context),
                    keyParams,
                ) else {
                    val key = Button(context).apply {
                        text = if (digit >= 0) digit.toString() else "⌫"
                        contentDescription =
                            if (digit >= 0) text else resources.getString(R.string.native_wallet_erase)
                        isSaveEnabled = false
                        isAllCaps = false
                        includeFontPadding = false
                        setPadding(0, 0, 0, 0)
                        minimumHeight = 0
                        minHeight = 0
                        if (digit >= 0) {
                            typeface = style.title
                            fontFeatureSettings = "'lnum'"
                            textSize = 40f
                            // The fixed keys must still contain the raised glyph
                            // when Android scales the font at accessibility sizes.
                            val metrics = paint.fontMetrics
                            val lineHeight = metrics.descent - metrics.ascent
                            val available = dp(72)
                            if (lineHeight > available) {
                                setTextSize(TypedValue.COMPLEX_UNIT_PX, this.textSize * available / lineHeight)
                            }
                        } else {
                            setTextSize(TypedValue.COMPLEX_UNIT_DIP, 28f)
                        }
                        val ink = if (digit >= 0) style.heading else style.controlOutline
                        setTextColor(ColorStateList(
                            arrayOf(intArrayOf(-android.R.attr.state_enabled), intArrayOf()),
                            intArrayOf((ink and 0x00ffffff) or (82 shl 24), ink),
                        ))
                        background = nativeRecoveryControl(
                            if (digit >= 0) style.raised else Color.TRANSPARENT,
                            ink,
                            dp(40).toFloat(),
                            dp(2),
                        )
                        backgroundTintList = null
                        stateListAnimator = null
                        elevation = 0f
                        filterTouchesWhenObscured = true
                        setOnClickListener {
                            if (active && !running && !phaseInputPending && SystemClock.elapsedRealtime() >= waitUntil) {
                                if (digit >= 0) input.append(digit) else input.erase()
                                dots.contentDescription = resources.getString(
                                    R.string.native_wallet_digits_entered,
                                    input.count,
                                )
                                refreshIndicators()
                                if (input.count == 6) submit()
                            }
                        }
                    }
                    val nodeLabel = if (digit >= 0) key.text.toString() else
                        resources.getString(R.string.native_wallet_erase)
                    SensitiveAccessibility.protect(
                        key,
                        nodeDescription = { nodeLabel },
                        // Static labels remain for TalkBack exploration. Drop
                        // activation/input-focus/selection events altogether;
                        // their source would identify the pressed digit even
                        // after payload redaction. Exploration is a residual risk.
                        suppressActivationEvents = true,
                        eventDescription = {
                            resources.getString(
                                if (digit >= 0) R.string.native_wallet_enter else
                                    R.string.native_wallet_erase,
                            )
                        },
                    )
                    keys += key
                    line.addView(key, keyParams)
                }
            }
            keypad.addView(line, LinearLayout.LayoutParams(-1, -2).apply {
                if (row > 0) topMargin = dp(16)
            })
        }
        scroll.addView(body)
        column.addView(scroll, LinearLayout.LayoutParams(-1, 0, 1f))
        column.addView(keypad, LinearLayout.LayoutParams(dp(272), -2))
        addView(column, LayoutParams(-1, -1))
        setOnApplyWindowInsetsListener { _, insets ->
            val bars = insets.getInsets(android.view.WindowInsets.Type.systemBars())
            setPadding(
                bars.left,
                bars.top,
                bars.right,
                bars.bottom
            )
            insets
        }
        updateTitle()
    }

    private fun dp(value: Int) = dp(value.toFloat())
    private fun dp(value: Float) = (value * resources.displayMetrics.density + .5f).toInt()
    private fun refreshIndicators(count: Int = input.count) {
        presentedCount = count
        dots.contentDescription = resources.getString(
            R.string.native_wallet_digits_entered,
            presentedCount
        )
        dots.invalidate()
    }

    private fun afterSubmittedDotPaint(update: () -> Unit) {
        phaseInputPending = true
        enableKeys(false)
        phaseGeneration++
        pendingPhase = update
        phaseScheduled = false
        dots.invalidate()
    }

    private fun cancelPendingPhase() {
        phaseGeneration++
        pendingPhase = null
        phaseScheduled = false
        phaseInputPending = false
        confirmationShake?.cancel()
        confirmationShake = null
        dots.translationX = 0f
    }

    private fun signalConfirmationMismatch() {
        performHapticFeedback(HapticFeedbackConstants.REJECT)
        if (!ValueAnimator.areAnimatorsEnabled()) return
        confirmationShake?.cancel()
        confirmationShake = ObjectAnimator.ofFloat(dots, View.TRANSLATION_X,
            0f, -dp(8).toFloat(), dp(8).toFloat(), -dp(6).toFloat(), dp(6).toFloat(), 0f).apply {
            duration = 320
            start()
        }
    }

    private fun enableKeys(enabled: Boolean) {
        keys.forEach { it.isEnabled = enabled }
        val navigationEnabled = !running
        closeControl.isEnabled = navigationEnabled
    }

    private fun updateTitle() {
        headerTitle.setText(when (purpose) {
            WalletPasscodePurpose.SET -> R.string.native_wallet_new
            WalletPasscodePurpose.DELETE -> R.string.native_retirement_title
            else -> R.string.native_wallet_brand
        })
        val back = purpose == WalletPasscodePurpose.SET || purpose == WalletPasscodePurpose.DELETE
        closeControl.setImageResource(if (back) R.drawable.vault_icon_back else R.drawable.vault_icon_close)
        closeControl.contentDescription = resources.getString(
            if (back) R.string.native_wallet_back else R.string.native_cancel)
        (closeControl.layoutParams as? LayoutParams)?.let { params ->
            params.gravity = (if (back) Gravity.START else Gravity.END) or Gravity.CENTER_VERTICAL
            closeControl.layoutParams = params
        }
        description?.visibility = if (purpose == WalletPasscodePurpose.SET) View.VISIBLE else View.GONE
        // INVISIBLE children still measure, so both phases share the larger
        // real text height without shrinking the description at large text.
        alternatePrompt?.apply {
            setText(if (first == null) R.string.native_wallet_confirm else R.string.native_wallet_set)
            visibility = if (purpose == WalletPasscodePurpose.SET) View.INVISIBLE else View.GONE
        }
        setDescription?.visibility = if (first == null) View.VISIBLE else View.INVISIBLE
        confirmDescription?.visibility = if (first != null) View.VISIBLE else View.INVISIBLE
        title.setText(
            when {
                purpose == WalletPasscodePurpose.SET && first != null -> R.string.native_wallet_confirm
                purpose == WalletPasscodePurpose.SET -> R.string.native_wallet_set
                purpose == WalletPasscodePurpose.DELETE -> R.string.native_wallet_remove
                purpose == WalletPasscodePurpose.REAUTHORIZE -> R.string.native_wallet_reauthorize
                else -> R.string.native_wallet_enter
            }
        )
    }

    private fun submit() {
        if (purpose == WalletPasscodePurpose.SET && first == null) {
            first = input.copyComplete()
            input.close()
            afterSubmittedDotPaint {
                refreshIndicators()
                NativeEntryMotion.changeBody(this, listOfNotNull(title, description, message, dots)) { updateTitle() }
                enableKeys(true)
            }
            return
        }
        if (purpose == WalletPasscodePurpose.SET && !input.matches(checkNotNull(first))) {
            first?.fill(0)
            first = null
            input.close()
            afterSubmittedDotPaint {
                refreshIndicators()
                NativeEntryMotion.changeBody(this, listOfNotNull(title, description, message, dots)) { updateTitle() }
                signalConfirmationMismatch()
                enableKeys(true)
            }
            return
        }
        val digits = input.copyComplete()
        input.close()
        first?.fill(0)
        first =
            null
        // Move the secret to the worker immediately; retain only a public count
        // while the actual attempt runs. Cleanup never waits for a draw.
        refreshIndicators(6)
        running = true
        enableKeys(false)
        message.text = ""
        try {
            attempt(digits) { result ->
                handler.post {
                    digits.fill(0)
                    running = false
                    if (finished.get() || !active) {
                        result.getOrNull()?.fill(0)
                        return@post
                    }
                    val failure = result.exceptionOrNull() as? VaultFailure
                    if (failure != null && failure.code in setOf(
                            VaultFailureCode.PASSCODE_MISMATCH,
                            VaultFailureCode.PASSCODE_UNAVAILABLE,
                            VaultFailureCode.PASSCODE_DELAYED,
                        )
                    ) {
                        showFeedback(failure)
                    } else if (result.isSuccess && purpose == WalletPasscodePurpose.OLD_PASSCODE && oldPasscodeAccepted != null) {
                        // The same native owner advances to set/confirm. No
                        // modal, cleanup callback or authorization is recreated.
                        result.getOrNull()?.fill(0)
                        oldPasscodeAccepted.invoke()
                        purpose = WalletPasscodePurpose.SET
                        NativeEntryMotion.changeBody(this, listOfNotNull(title, description, message, dots)) {
                            message.text = ""
                            updateTitle()
                            refreshIndicators()
                            enableKeys(true)
                        }
                    } else finish(result)
                }
            }
        } catch (error: Exception) {
            digits.fill(0)
            finish(Result.failure(error))
        }
    }

    private fun navigateBack() {
        if (!active || finished.get() || running) return
        if (purpose == WalletPasscodePurpose.SET && first != null && !running) {
            cancelPendingPhase()
            input.close()
            first?.fill(0)
            first = null
            refreshIndicators()
            updateTitle()
            enableKeys(true)
        } else {
            cancelledByUser = true
            close()
        }
    }

    fun showFeedback(failure: VaultFailure) {
        if (!active || finished.get() || running) return
        NativeEntryMotion.changeBody(this, listOfNotNull(title, description, message, dots)) {
            renderFeedback(failure)
        }
    }

    private fun renderFeedback(failure: VaultFailure) {
        input.close()
        first?.fill(0)
        first = null
        refreshIndicators()
        updateTitle()
        when (failure.code) {
            VaultFailureCode.PASSCODE_MISMATCH -> {
                if (failure.waitMs > 0) {
                    waitUntil = SystemClock.elapsedRealtime() + failure.waitMs
                    tick.run()
                } else {
                    message.setText(R.string.native_wallet_no_match)
                    enableKeys(true)
                }
            }

            VaultFailureCode.PASSCODE_UNAVAILABLE -> {
                message.setText(R.string.native_wallet_different)
                enableKeys(true)
            }

            VaultFailureCode.PASSCODE_DELAYED -> {
                waitUntil = SystemClock.elapsedRealtime() + failure.waitMs
                tick.run()
            }

            else -> throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        }
    }

    fun present(parent: ViewGroup) {
        check(Looper.myLooper() == Looper.getMainLooper())
        activity.window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        repeat(parent.childCount) {
            val child =
                parent.getChildAt(it)
            hiddenSiblings += child to child.importantForAccessibility
            child.importantForAccessibility =
                IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        }
        parent.addView(
            this,
            ViewGroup.LayoutParams(-1, -1)
        )
        requestApplyInsets()
        NativeEntryMotion.showContent(this)
    }

    override fun onDetachedFromWindow() {
        NativeEntryMotion.cancel(this)
        super.onDetachedFromWindow()
    }

    /** Conceal before terminal cleanup and erase the entered digits immediately. */
    fun conceal() {
        cancelPendingPhase()
        if (returnCover == null) returnCover = NativeEntryMotion.installFlutterReturnCover(this)
        visibility = INVISIBLE
        input.close()
        first?.fill(0)
        first = null
        importantForAccessibility =
            IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
    }

    override fun close() = interrupt(VaultFailure(
        VaultFailureCode.CANCELLED, cancelledByUser = cancelledByUser,
    ))

    fun handleBack(): Boolean {
        if (!active || finished.get() || running) return running
        navigateBack()
        return true
    }

    fun interrupt(failure: VaultFailure) {
        if (!active) return
        active = false
        conceal()
        handler.removeCallbacks(tick)
        cancelAccepted { cleanup ->
            handler.post {
                finish(
                    if (cleanup.isSuccess) Result.failure(failure) else Result.failure(
                        VaultFailure(VaultFailureCode.STORAGE)
                    )
                )
            }
        }
    }

    private fun finish(
        result: Result<ByteArray?>,
    ) {
        if (!finished.compareAndSet(false, true)) {
            result.getOrNull()?.fill(0)
            return
        }
        active = false
        input.close()
        first?.fill(0)
        first =
            null
        handler.removeCallbacks(tick)
        conceal()
        (parent as? ViewGroup)?.removeView(this)
        hiddenSiblings.forEach { (view, importance) ->
            view.importantForAccessibility = importance
        }
        hiddenSiblings.clear()
        val cover = returnCover
        returnCover = null
        completed(result)
        NativeEntryMotion.revealFlutter(cover)
    }
}
