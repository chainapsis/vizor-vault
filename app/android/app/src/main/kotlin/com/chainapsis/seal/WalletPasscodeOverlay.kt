package com.chainapsis.seal

import android.app.Activity
import android.graphics.Canvas
import android.graphics.Paint
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.Button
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
    private val setupCompleted: ((Result<Unit>) -> Unit)? = null,
    private val oldPasscodeAccepted: (() -> Unit)? = null,
) : FrameLayout(AppAppearance.themedContext(activity)), AutoCloseable {
    private val style = NativeVizorStyle(context)
    private val input = WalletPasscode()
    private var first: ByteArray? = null
    private var active = true
    private var running = false
    private val finished = AtomicBoolean(false)
    private val hiddenSiblings = mutableListOf<Pair<View, Int>>()
    private val handler = Handler(Looper.getMainLooper())
    private val keys = mutableListOf<Button>()
    private var waitUntil = 0L
    private var returnCover: View? = null
    private val title = NativeVizorTitle(context, 28f, NativeVizorTitleRole.STATUS).apply {
        gravity = Gravity.CENTER
        typeface =
            style.title
        setTextColor(style.heading)
        fontFeatureSettings =
            "lnum"
        isAccessibilityHeading = true
    }
    private var description: TextView? = null
    private val message = NativeVizorText(context, 14f, 20f).apply {
        gravity = Gravity.CENTER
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
                paint.color = if (i < input.count) style.heading else style.secondary
                paint.style =
                    if (i < input.count) Paint.Style.FILL else Paint.Style.STROKE
                paint.strokeWidth =
                    dp(1.5f).toFloat()
                canvas.drawCircle(
                    start + i * step,
                    height / 2f,
                    dp(7).toFloat(),
                    paint
                )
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
            setPadding(dp(16), 0, dp(16), dp(16))
        }
        val close = nativeSecretWordClose(
            context,
            resources.getString(R.string.native_cancel),
            style.ground,
            style.heading
        ) { close() }
        val header = NativeVizorText(context, 15f, 21f).apply {
            setText(
                when (purpose) {
                    WalletPasscodePurpose.SET -> R.string.native_wallet_new
                    WalletPasscodePurpose.DELETE -> R.string.native_retirement_title
                    else -> R.string.native_wallet_brand
                }
            )
            gravity = Gravity.CENTER
            setTextColor(style.secondary)
            typeface =
                android.graphics.Typeface.createFromAsset(
                    activity.assets,
                    "flutter_assets/assets/fonts/Geist-Medium.ttf"
                )
        }
        val headerRow = NativeVizorHeader(context, header, close)
        if (purpose == WalletPasscodePurpose.SET || purpose == WalletPasscodePurpose.DELETE) {
            close.setImageResource(R.drawable.vault_icon_back)
            close.contentDescription = resources.getString(R.string.native_wallet_back)
            close.setOnClickListener {
                if (purpose == WalletPasscodePurpose.SET && first != null && !running) {
                    input.close()
                    first?.fill(0)
                    first = null
                    refreshIndicators()
                    updateTitle()
                } else close()
            }
            headerRow.removeView(close)
            headerRow.addView(
                close,
                LayoutParams(dp(44), dp(44), Gravity.START or Gravity.CENTER_VERTICAL)
            )
        } else if (purpose == WalletPasscodePurpose.UNLOCK) {
            headerRow.removeView(close)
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
            setPadding(dp(8), dp(56), dp(8), dp(16))
        }
        body.addView(title, LinearLayout.LayoutParams(-1, -2))
        if (purpose == WalletPasscodePurpose.SET || purpose == WalletPasscodePurpose.OLD_PASSCODE) body.addView(
            NativeVizorText(
                context,
                16f,
                24f
            ).apply {
                text = resources.getString(R.string.native_wallet_set_body)
                gravity =
                    Gravity.CENTER
                setTextColor(style.secondary)
                description = this
                visibility = if (purpose == WalletPasscodePurpose.SET) View.VISIBLE else View.GONE
            }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(16) })
        if (purpose == WalletPasscodePurpose.DELETE) body.addView(
            NativeVizorText(
                context,
                16f,
                24f
            ).apply {
                text = resources.getString(
                    R.string.native_wallet_remove_body,
                    walletName?.takeIf { it.isNotEmpty() } ?: "Account 0"
                )
                gravity = Gravity.CENTER
                setTextColor(style.secondary)
            }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(16) })
        body.addView(dots, LinearLayout.LayoutParams(-1, dp(56)).apply { topMargin = dp(28) })
        dots.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_YES
        dots.contentDescription =
            resources.getString(R.string.native_wallet_digits_entered, 0)
        body.addView(message, LinearLayout.LayoutParams(-1, dp(48)))
        val keypad = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(
                dp(12),
                0,
                dp(12),
                0
            )
        }
        repeat(4) { row ->
            val line = LinearLayout(context).apply { orientation = LinearLayout.HORIZONTAL }
            repeat(3) { col ->
                val digit = if (row < 3) row * 3 + col + 1 else if (col == 1) 0 else -1
                if (row == 3 && col == 0) line.addView(
                    View(context),
                    LinearLayout.LayoutParams(0, dp(72), 1f)
                )
                else {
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
                        typeface = android.graphics.Typeface.createFromAsset(
                            activity.assets,
                            "flutter_assets/assets/fonts/Geist-Regular.ttf",
                        )
                        setTextColor(style.heading)
                        textSize = 30f
                        background = nativeRecoveryControl(
                            android.graphics.Color.TRANSPARENT,
                            style.heading,
                            dp(16).toFloat(),
                            0,
                        )
                        backgroundTintList = null
                        stateListAnimator = null
                        elevation = 0f
                        filterTouchesWhenObscured = true
                        setOnClickListener {
                            if (active && !running && SystemClock.elapsedRealtime() >= waitUntil) {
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
                        // TalkBack retains distinct static key labels. Activation
                        // events carry only a generic action so they do not form a
                        // PIN transcript. Before API 34 Android cannot restrict
                        // nodes to declared accessibility tools, so a service that
                        // actively queries or invokes keys can still observe them.
                        eventDescription = {
                            resources.getString(
                                if (digit >= 0) R.string.native_wallet_enter else
                                    R.string.native_wallet_erase,
                            )
                        },
                    )
                    keys += key
                    line.addView(
                        key,
                        LinearLayout.LayoutParams(0, dp(72), 1f).apply {
                            setMargins(dp(4), dp(4), dp(4), dp(4))
                        },
                    )
                }
            }
            keypad.addView(line, LinearLayout.LayoutParams(-1, -2))
        }
        scroll.addView(body)
        column.addView(
            scroll,
            LinearLayout.LayoutParams(-1, 0, 1f)
        )
        column.addView(keypad, LinearLayout.LayoutParams(-1, -2))
        val setup = setupCompleted
        if (purpose == WalletPasscodePurpose.UNLOCK && setup != null) {
            column.addView(
                Button(context).apply {
                    setText(R.string.native_wallet_create_or_restore)
                    isAllCaps = false
                    includeFontPadding = false
                    setPadding(dp(12), dp(6), dp(12), dp(6))
                    minimumHeight = dp(44)
                    minHeight = dp(44)
                    maxLines = 2
                    gravity = Gravity.CENTER
                    typeface = android.graphics.Typeface.createFromAsset(
                        activity.assets,
                        "flutter_assets/assets/fonts/Geist-Medium.ttf",
                    )
                    setTextColor(style.heading)
                    textSize = 15f
                    background = nativeRecoveryControl(
                        android.graphics.Color.TRANSPARENT,
                        style.heading,
                        dp(NativeUiRadii.PILL).toFloat(),
                        dp(2),
                    )
                    backgroundTintList = null
                    stateListAnimator = null
                    elevation = 0f
                    filterTouchesWhenObscured = true
                    setOnClickListener { requestSetup(setup) }
                },
                LinearLayout.LayoutParams(-1, -2),
            )
        } else {
            column.addView(View(context), LinearLayout.LayoutParams(-1, dp(44)))
        }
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
    private fun refreshIndicators() {
        dots.contentDescription = resources.getString(
            R.string.native_wallet_digits_entered,
            input.count
        )
        dots.invalidate()
    }

    private fun enableKeys(enabled: Boolean) {
        keys.forEach { it.isEnabled = enabled }
    }

    private fun updateTitle() {
        description?.visibility = if (purpose == WalletPasscodePurpose.SET) View.VISIBLE else View.GONE
        description?.setText(if (first != null) R.string.native_wallet_confirm_body else R.string.native_wallet_set_body)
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
            dots.contentDescription =
                resources.getString(
                    R.string.native_wallet_digits_entered,
                    0
                )
            refreshIndicators()
            NativeEntryMotion.changeBody(this, listOfNotNull(title, description, message, dots)) { updateTitle() }
            return
        }
        if (purpose == WalletPasscodePurpose.SET && !input.matches(checkNotNull(first))) {
            first?.fill(0)
            first = null
            input.close()
            dots.contentDescription = resources.getString(
                R.string.native_wallet_digits_entered,
                0
            )
            refreshIndicators()
            NativeEntryMotion.changeBody(this, listOfNotNull(title, description, message, dots)) { updateTitle() }
            return
        }
        val digits = input.copyComplete()
        input.close()
        first?.fill(0)
        first =
            null
        refreshIndicators()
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
        if (returnCover == null) returnCover = NativeEntryMotion.installFlutterReturnCover(this)
        visibility = INVISIBLE
        input.close()
        first?.fill(0)
        first = null
        importantForAccessibility =
            IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
    }

    override fun close() {
        if (!active) return
        active =
            false
        conceal()
        handler.removeCallbacks(tick)
        cancelAccepted { cleanup ->
            handler.post {
                finish(
                    if (cleanup.isSuccess) Result.failure(VaultFailure(VaultFailureCode.CANCELLED)) else Result.failure(
                        VaultFailure(VaultFailureCode.STORAGE)
                    )
                )
            }
        }
    }

    private fun requestSetup(deliver: (Result<Unit>) -> Unit) {
        if (!active) return
        active = false
        conceal()
        handler.removeCallbacks(tick)
        cancelAccepted { cleanup ->
            handler.post { finish(cleanup.map { null }, deliver) }
        }
    }

    private fun finish(
        result: Result<ByteArray?>,
        setupDelivery: ((Result<Unit>) -> Unit)? = null,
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
        if (setupDelivery == null) completed(result)
        else setupDelivery(result.map { Unit })
        NativeEntryMotion.revealFlutter(cover)
    }
}
