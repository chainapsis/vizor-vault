package com.keplr.vizor.vault

import android.app.Activity
import android.animation.ObjectAnimator
import android.animation.ValueAnimator
import android.content.res.ColorStateList
import android.graphics.Canvas
import android.graphics.Color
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
import android.widget.ImageView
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
    private val switchCredential: (() -> Unit)? = null,
    showsSetupProgress: Boolean = false,
    private val authorizationDetail: String? = null,
    private val retainEntryWaiting: ((WalletEntryWaitingPlate) -> Boolean)? = null,
) : FrameLayout(AppAppearance.themedContext(activity)), WalletCredentialOverlay, NativeAppearanceSurface {
    private val style = NativeVizorStyle(context)
    private val padCanvas get() = if (AppAppearance.isDark(context)) VaultFoundationTokens.Dark.canvas
        else VaultFoundationTokens.Light.canvas
    private val danger get() = if (AppAppearance.isDark(context)) VaultFoundationTokens.Dark.danger
        else VaultFoundationTokens.Light.danger
    private val compact = resources.configuration.screenWidthDp < 360
    private val input = WalletPasscode()
    private var first: ByteArray? = null
    private var active = true
    private var running = false
    private var cancelledByUser = false
    override val blocksUserBack: Boolean get() = running
    private var presentedCount = 0
    private var showsDuplicatePIN = false
    private var phaseInputPending = false
    private var pendingPhase: (() -> Unit)? = null
    private var phaseScheduled = false
    private var phaseGeneration = 0L
    private var feedbackShake: ObjectAnimator? = null
    private val finished = AtomicBoolean(false)
    private val hiddenSiblings = mutableListOf<Pair<View, Int>>()
    private val handler = Handler(Looper.getMainLooper())
    private val keys = mutableListOf<Button>()
    private var eraseButton: Button? = null
    private var keysEnabled = true
    private var waitUntil = 0L
    private var returnCover: View? = null
    private var entryWaitingTransferred = false
    private var entryWaitingRetained = false
    private var entryMark: ImageView? = null
    private var biometricPrivacyCover: View? = null
    private var biometricContentAccessibility = IMPORTANT_FOR_ACCESSIBILITY_AUTO
    private var switchButton: Button? = null
    private var purposeDetailUsesDanger = false
    private var messageUsesDanger = purpose != WalletPasscodePurpose.UNLOCK
    private val bodyRole = VaultFoundationTokens.body
    private val messageRole = VaultFoundationTokens.callout
    private fun promptLabel() = NativeVizorText(context, VaultFoundationTokens.title, wholeWordFloorSp = 16f).apply {
        gravity = Gravity.CENTER
        setTextColor(style.heading)
        hyphenationFrequency = android.text.Layout.HYPHENATION_FREQUENCY_NONE
        breakStrategy = android.text.Layout.BREAK_STRATEGY_BALANCED
        isAccessibilityHeading = true
    }
    private val title = promptLabel()
    private var alternatePrompt: TextView? = null
    private var description: FrameLayout? = null
    private val setupProgress = if (showsSetupProgress) NativeSetupProgress(context, NativeSetupProgress.Step.LOCK)
        else null
    private lateinit var closeControl: ImageButton
    private var setDescription: TextView? = null
    private var confirmDescription: TextView? = null
    private val purposeDetail = NativeVizorText(context, bodyRole).apply {
        gravity = Gravity.CENTER
        maxWidth = dp(330)
        setTextColor(style.secondary)
    }
    private val message = NativeVizorText(context, messageRole).apply {
        gravity = Gravity.CENTER
        minLines = 1
        if (compact || purpose == WalletPasscodePurpose.UNLOCK) visibility = GONE
        addTextChangedListener(object : android.text.TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {
                visibility = if ((compact || purpose == WalletPasscodePurpose.UNLOCK) && s.isNullOrEmpty()) GONE else VISIBLE
            }
            override fun afterTextChanged(s: android.text.Editable?) = Unit
        })
        minimumHeight = kotlin.math.ceil(TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_SP, messageRole.lineHeightSp, resources.displayMetrics,
        ).toDouble()).toInt()
        setTextColor(danger)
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
                paint.color = if (showsDuplicatePIN) danger
                    else if (i < presentedCount) style.heading
                    else if (AppAppearance.isDark(context)) VaultFoundationTokens.Dark.surfacePressed
                    else VaultFoundationTokens.Light.surfacePressed
                paint.style = Paint.Style.FILL
                canvas.drawCircle(centerX, centerY, half, paint)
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
                val countdown = resources.getString(R.string.native_wallet_wait, seconds / 60, seconds % 60)
                if (purpose == WalletPasscodePurpose.UNLOCK) {
                    purposeDetail.text = countdown
                    purposeDetailUsesDanger = true
                    purposeDetail.setTextColor(danger)
                    message.setText(R.string.native_wallet_pin_wait_note)
                    messageUsesDanger = false
                    message.setTextColor(style.secondary)
                } else {
                    message.text = countdown
                    messageUsesDanger = true
                    message.setTextColor(danger)
                }
                enableKeys(false)
                handler.postDelayed(this, 1000)
            } else {
                updateTitle()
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
        setBackgroundColor(padCanvas)
        nativeVizorWindowStyle(this, activity)
        val column = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            gravity =
                Gravity.CENTER_HORIZONTAL
            setPadding(0, 0, 0, dp(16))
        }
        closeControl = nativeSecretWordClose(
            context,
            resources.getString(R.string.native_cancel),
            padCanvas,
            style.heading
        ) { navigateBack() }
        if (setupProgress != null) closeControl.setImageResource(R.drawable.vault_icon_back)
        val headerRow = NativeVizorHeader(context, null, closeControl, leading = setupProgress != null).apply {
            minimumHeight = dp(if (setupProgress != null || purpose == WalletPasscodePurpose.UNLOCK) 52 else if (compact) 48 else 44)
            setPadding(dp(10), 0, dp(10), 0)
            setupProgress?.let { addView(it, LayoutParams(dp(148), dp(44), Gravity.CENTER)) }
        }
        if (purpose == WalletPasscodePurpose.UNLOCK) {
            headerRow.removeView(closeControl)
        }
        column.addView(headerRow, LinearLayout.LayoutParams(-1, -2))
        val scroll = NativeEdgeFadeScrollView(context).apply {
            isFillViewport = true
            isSaveEnabled = false
        }
        val body = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            gravity =
                Gravity.CENTER_HORIZONTAL
            setPadding(dp(24), dp(if (compact) 4 else if (purpose == WalletPasscodePurpose.UNLOCK) 0 else 16), dp(24), 0)
        }
        val mark = walletCredentialMark(context, purpose).apply {
            scaleType = ImageView.ScaleType.FIT_CENTER
            isSaveEnabled = false
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        entryMark = mark
        if (!compact || purpose == WalletPasscodePurpose.UNLOCK) body.addView(mark, LinearLayout.LayoutParams(dp(56), dp(56)).apply {
            if (purpose == WalletPasscodePurpose.UNLOCK) topMargin = dp(16)
            bottomMargin = dp(28)
        }) else if (setupProgress == null) headerRow.addView(mark, LayoutParams(dp(32), dp(32), Gravity.CENTER))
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
                val label = NativeVizorText(context, bodyRole).apply {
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
        body.addView(purposeDetail, LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT, -2).apply {
            topMargin = dp(if (compact) 8 else 12)
        })
        val status = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            val edge = if (compact) 0 else 8
            val vertical = if (compact) 6 else 12
            setPadding(dp(edge), dp(vertical), dp(edge), dp(vertical))
            addView(dots, LinearLayout.LayoutParams(-1, dp(30)))
            addView(message, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(6) })
        }
        body.addView(status, LinearLayout.LayoutParams(-1, -2).apply {
            topMargin = dp(if (compact) 12 else 24); bottomMargin = dp(if (compact) 12 else 24)
        })
        dots.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_YES
        dots.accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_POLITE
        dots.contentDescription = resources.getString(R.string.native_wallet_digits_entered, 0)
        val keypad = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL; clipChildren = false; clipToPadding = false
        }
        val keySurface = if (AppAppearance.isDark(context)) VaultFoundationTokens.Dark.surface
            else VaultFoundationTokens.Light.surface
        val keySize = 76
        val keyGap = if (compact) 12 else 24
        val rowGap = if (compact) 12 else 16
        repeat(4) { row ->
            val line = LinearLayout(context).apply {
                orientation = LinearLayout.HORIZONTAL
                // The image-only erase key has a different baseline from a digit.
                isBaselineAligned = false
                clipChildren = false; clipToPadding = false
            }
            repeat(3) { col ->
                val digit = if (row < 3) row * 3 + col + 1 else if (col == 1) 0 else -1
                val keyParams = LinearLayout.LayoutParams(dp(keySize), dp(keySize)).apply {
                    if (col > 0) marginStart = dp(keyGap)
                }
                if (row == 3 && col == 0) line.addView(
                    View(context),
                    keyParams,
                ) else {
                    val key = Button(context).apply {
                        text = if (digit >= 0) digit.toString() else ""
                        contentDescription =
                            if (digit >= 0) text else resources.getString(R.string.native_wallet_erase)
                        isSaveEnabled = false
                        isAllCaps = false
                        includeFontPadding = false
                        setPadding(0, 0, 0, 0)
                        minimumHeight = 0
                        minHeight = 0
                        if (digit >= 0) {
                            val keypad = VaultFoundationTokens.keypad
                            typeface = keypad.typeface()
                            fontFeatureSettings = "'tnum'"
                            textSize = keypad.sizeSp
                            // The fixed keys must still contain the raised glyph
                            // when Android scales the font at accessibility sizes.
                            val metrics = paint.fontMetrics
                            val lineHeight = metrics.descent - metrics.ascent
                            val available = dp(keySize - 8)
                            if (lineHeight > available) {
                                setTextSize(TypedValue.COMPLEX_UNIT_PX, this.textSize * available / lineHeight)
                            }
                        } else {
                            val icon = checkNotNull(context.getDrawable(R.drawable.native_pin_erase)).mutate()
                            icon.setTint(style.heading)
                            setCompoundDrawablesWithIntrinsicBounds(null, icon, null, null)
                            setPadding(0, dp((keySize - 28) / 2), 0, 0)
                        }
                        val ink = style.heading
                        val disabledInk = style.secondary
                        setTextColor(ColorStateList(
                            arrayOf(intArrayOf(-android.R.attr.state_enabled), intArrayOf()),
                            intArrayOf(disabledInk, ink),
                        ))
                        background = nativeRecoveryControl(
                            if (digit >= 0) keySurface else Color.TRANSPARENT,
                            ink,
                            dp(keySize / 2).toFloat(),
                            dp(2),
                        )
                        backgroundTintList = null
                        stateListAnimator = null
                        elevation = if (digit >= 0 && !AppAppearance.isDark(context)) dp(2).toFloat() else 0f
                        filterTouchesWhenObscured = true
                        setOnClickListener {
                            if (active && !running && !phaseInputPending && SystemClock.elapsedRealtime() >= waitUntil) {
                                if (digit >= 0) {
                                    input.append(digit)
                                    if (showsDuplicatePIN) {
                                        showsDuplicatePIN = false
                                        updateTitle()
                                    }
                                } else input.erase()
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
                    if (digit >= 0) keys += key else eraseButton = key
                    line.addView(key, keyParams)
                }
            }
            keypad.addView(line, LinearLayout.LayoutParams(-1, -2).apply {
                if (row > 0) topMargin = dp(rowGap)
            })
        }
        body.addView(keypad, LinearLayout.LayoutParams(dp(3 * keySize + 2 * keyGap), -2))
        switchCredential?.let { switch ->
            body.addView(WalletMethodSwitch(context, "Use a password", "\uF042").apply {
                setOnClickListener {
                    if (active && !running) {
                        input.close()
                        first?.fill(0)
                        first = null
                        switch()
                    }
                }
            }.also { switchButton = it }, LinearLayout.LayoutParams(-2, -2).apply {
                gravity = Gravity.CENTER_HORIZONTAL
                topMargin = dp(12)
            })
        }
        scroll.addView(body)
        column.addView(scroll, LinearLayout.LayoutParams(-1, 0, 1f))
        addView(column, LayoutParams(-1, -1))
        setOnApplyWindowInsetsListener { _, insets ->
            val bars = insets.getInsets(android.view.WindowInsets.Type.systemBars())
            setPadding(
                bars.left,
                bars.top,
                bars.right,
                maxOf(bars.bottom, dp(16))
            )
            insets
        }
        updateTitle()
        refreshIndicators()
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
        updateEraseButton()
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
        resetMismatchSignal()
    }

    private fun resetMismatchSignal() {
        feedbackShake?.cancel()
        feedbackShake = null
        dots.translationX = 0f
    }

    private fun signalMismatch() {
        resetMismatchSignal()
        performHapticFeedback(HapticFeedbackConstants.REJECT)
        if (!ValueAnimator.areAnimatorsEnabled()) return
        feedbackShake = ObjectAnimator.ofFloat(dots, View.TRANSLATION_X,
            0f, -dp(8).toFloat(), dp(8).toFloat(), -dp(6).toFloat(), dp(6).toFloat(), 0f).apply {
            duration = 320
            start()
        }
    }

    private fun enableKeys(enabled: Boolean) {
        keysEnabled = enabled
        keys.forEach {
            it.isEnabled = enabled
            it.alpha = if (enabled) 1f else .45f
        }
        updateEraseButton()
        switchButton?.isEnabled = enabled && !running
        val navigationEnabled = !running
        closeControl.isEnabled = navigationEnabled
    }

    private fun updateEraseButton() {
        eraseButton?.apply {
            visibility = if (presentedCount > 0) View.VISIBLE else View.INVISIBLE
            isEnabled = presentedCount > 0 && keysEnabled
            alpha = if (keysEnabled) 1f else .45f
        }
    }

    private fun updateTitle() {
        setupProgress?.update(if (first == null) SetupProgressModel.setPin else SetupProgressModel.confirmPin)
        val detail = when (purpose) {
            WalletPasscodePurpose.UNLOCK -> resources.getString(R.string.native_wallet_unlock_detail)
            WalletPasscodePurpose.DELETE -> resources.getString(
                R.string.native_wallet_remove_body,
                walletName?.takeIf { it.isNotEmpty() } ?: resources.getString(R.string.native_wallet_default_name),
            )
            WalletPasscodePurpose.OLD_PASSCODE -> resources.getString(R.string.native_wallet_current_detail)
            else -> authorizationDetail
        }
        purposeDetail.visibility = if (detail == null) View.GONE else View.VISIBLE
        detail?.let(purposeDetail::setText)
        purposeDetailUsesDanger = false
        purposeDetail.setTextColor(style.secondary)
        message.text = ""
        messageUsesDanger = purpose != WalletPasscodePurpose.UNLOCK
        message.setTextColor(if (messageUsesDanger) danger else style.secondary)
        val back = purpose == WalletPasscodePurpose.SET || purpose == WalletPasscodePurpose.DELETE
        val leading = back || purpose == WalletPasscodePurpose.REAUTHORIZE
        closeControl.setImageResource(if (leading) R.drawable.vault_icon_back else R.drawable.vault_icon_close)
        if (leading) nativeCredentialBack(closeControl)
        closeControl.contentDescription = resources.getString(
            if (back) R.string.native_wallet_back else R.string.native_cancel)
        (closeControl.layoutParams as? LayoutParams)?.let { params ->
            params.gravity = (if (leading) Gravity.START else Gravity.END) or Gravity.CENTER_VERTICAL
            params.width = dp(if (leading) 48 else 44)
            params.height = dp(if (leading) 48 else 44)
            closeControl.layoutParams = params
        }
        description?.visibility = if (purpose == WalletPasscodePurpose.SET) View.VISIBLE else View.GONE
        // INVISIBLE children still measure, so both phases share the larger
        // real text height without shrinking the description at large text.
        alternatePrompt?.apply {
            setText(if (first == null) R.string.native_wallet_confirm else R.string.native_wallet_set)
            visibility = if (purpose == WalletPasscodePurpose.SET && !(compact && showsDuplicatePIN))
                View.INVISIBLE else View.GONE
        }
        setDescription?.visibility = if (first == null) View.VISIBLE else View.INVISIBLE
        confirmDescription?.visibility = if (first != null) View.VISIBLE else View.INVISIBLE
        title.setText(
            when {
                purpose == WalletPasscodePurpose.SET && first != null -> R.string.native_wallet_confirm
                purpose == WalletPasscodePurpose.SET -> R.string.native_wallet_set
                purpose == WalletPasscodePurpose.DELETE -> R.string.native_wallet_remove
                purpose == WalletPasscodePurpose.REAUTHORIZE -> R.string.native_wallet_reauthorize
                purpose == WalletPasscodePurpose.OLD_PASSCODE -> R.string.native_wallet_current_pin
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
                signalMismatch()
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
                    if (biometricPrivacyCover != null && failure?.code in setOf(
                            VaultFailureCode.CANCELLED, VaultFailureCode.UNAVAILABLE)) {
                        restoreCredentialAfterBiometrics()
                    } else if (failure != null && failure.code in setOf(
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
        resetMismatchSignal()
        input.close()
        first?.fill(0)
        first = null
        showsDuplicatePIN = failure.code == VaultFailureCode.PASSCODE_UNAVAILABLE
        refreshIndicators()
        updateTitle()
        when (failure.code) {
            VaultFailureCode.PASSCODE_MISMATCH -> {
                if (failure.waitMs > 0) {
                    waitUntil = SystemClock.elapsedRealtime() + failure.waitMs
                    tick.run()
                } else {
                    message.setText(R.string.native_wallet_no_match)
                    messageUsesDanger = true
                    message.setTextColor(danger)
                    enableKeys(true)
                    signalMismatch()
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

    override fun refreshNativeAppearance() {
        setBackgroundColor(padCanvas)
        refreshNativeVizorWindowStyle(this, activity)
        title.setTextColor(style.heading)
        alternatePrompt?.setTextColor(style.heading)
        setDescription?.setTextColor(style.secondary)
        confirmDescription?.setTextColor(style.secondary)
        purposeDetail.setTextColor(if (purposeDetailUsesDanger) danger else style.secondary)
        message.setTextColor(if (messageUsesDanger) danger else style.secondary)
        val keySurface = if (AppAppearance.isDark(context)) VaultFoundationTokens.Dark.surface
            else VaultFoundationTokens.Light.surface
        val keyInk = ColorStateList(
            arrayOf(intArrayOf(-android.R.attr.state_enabled), intArrayOf()),
            intArrayOf(style.secondary, style.heading),
        )
        keys.forEach { key ->
            key.setTextColor(keyInk)
            key.background = nativeRecoveryControl(keySurface, style.heading, dp(38).toFloat(), dp(2))
            key.elevation = if (AppAppearance.isDark(context)) 0f else dp(2).toFloat()
        }
        eraseButton?.let { erase ->
            erase.compoundDrawables.firstOrNull { it != null }?.setTint(style.heading)
            erase.background = nativeRecoveryControl(Color.TRANSPARENT, style.heading, dp(38).toFloat(), dp(2))
            erase.elevation = 0f
        }
        val leading = purpose == WalletPasscodePurpose.SET || purpose == WalletPasscodePurpose.DELETE ||
            purpose == WalletPasscodePurpose.REAUTHORIZE
        closeControl.imageTintList = ColorStateList.valueOf(style.heading)
        if (leading) nativeCredentialBack(closeControl) else {
            closeControl.background = nativeRecoveryControl(
                Color.TRANSPARENT,
                style.heading,
                dp(NativeUiRadii.PILL).toFloat(),
                dp(2),
            )
            closeControl.elevation = 0f
        }
        switchButton?.let {
            if (it is WalletMethodSwitch) it.refreshNativeAppearance()
            else {
                it.setTextColor(style.heading)
                it.background = nativeRecoveryControl(Color.TRANSPARENT, style.secondary, dp(22).toFloat(), dp(1))
            }
        }
        dots.invalidate()
        invalidate()
    }

    override fun showUnlockBiometrics() {
        if (purpose != WalletPasscodePurpose.UNLOCK || !active || !running || biometricPrivacyCover != null) return
        val host = parent as? ViewGroup ?: return
        biometricContentAccessibility = getChildAt(0).importantForAccessibility
        getChildAt(0).importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        getChildAt(0).visibility = INVISIBLE
        biometricPrivacyCover = walletUnlockPrivacyCover(context).also { host.addView(it, ViewGroup.LayoutParams(-1, -1)) }
    }

    private fun restoreCredentialAfterBiometrics() {
        biometricPrivacyCover?.let { (it.parent as? ViewGroup)?.removeView(it) }
        biometricPrivacyCover = null
        getChildAt(0).visibility = VISIBLE
        getChildAt(0).importantForAccessibility = biometricContentAccessibility
        input.close()
        refreshIndicators()
        message.text = ""
        updateTitle()
        enableKeys(true)
    }

    /** Conceal before terminal cleanup and erase the entered digits immediately. */
    fun conceal() {
        cancelPendingPhase()
        input.close()
        first?.fill(0)
        first = null
        // Capture public geometry before cancelling entry motion changes an
        // ancestor's translation; the new plate has no animated/private parent.
        val waiting = if (!entryWaitingTransferred && purpose == WalletPasscodePurpose.UNLOCK && retainEntryWaiting != null) {
            entryWaitingTransferred = true
            WalletEntryWaitingPlate.take(this, title, entryMark, padCanvas,
                biometricPrivacyCover ?: heldWalletUnlockChrome(getChildAt(0), dots, presentedCount))
        } else null
        if (returnCover == null && !entryWaitingRetained) returnCover = NativeEntryMotion.installFlutterReturnCover(this)
        visibility = INVISIBLE
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        waiting?.let { plate ->
            plate.adoptAccessibility(hiddenSiblings)
            if (retainEntryWaiting?.invoke(plate) == true) {
                entryWaitingRetained = true
                hiddenSiblings.clear()
                if (NativeEntryMotion.retireEntryReturnCover(returnCover, plate)) returnCover = null
            } else plate.restoreAccessibility()
        }
    }

    override fun close() = interrupt(VaultFailure(
        VaultFailureCode.CANCELLED, cancelledByUser = cancelledByUser,
    ))

    override fun handleBack(): Boolean {
        if (!active || finished.get() || running) return running
        navigateBack()
        return true
    }

    override fun interrupt(failure: VaultFailure) {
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
        if (!entryWaitingRetained) {
            biometricPrivacyCover?.let { (it.parent as? ViewGroup)?.removeView(it) }
            biometricPrivacyCover = null
        }
        val cover = returnCover
        returnCover = null
        completed(result)
        NativeEntryMotion.revealFlutter(cover)
    }
}
