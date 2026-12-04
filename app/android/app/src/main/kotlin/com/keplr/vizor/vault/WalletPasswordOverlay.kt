package com.keplr.vizor.vault

import android.app.Activity
import android.content.Context
import android.graphics.Color
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.text.method.PasswordTransformationMethod
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import java.util.concurrent.atomic.AtomicBoolean

internal fun passwordTextMatches(left: CharSequence, right: CharSequence): Boolean {
    if (left.length != right.length) return false
    var difference = 0
    for (index in left.indices) difference = difference or (left[index].code xor right[index].code)
    return difference == 0
}

internal class WalletPasswordOverlay(
    private val activity: Activity,
    private var purpose: WalletPasscodePurpose,
    private val attempt: (ByteArray, (Result<ByteArray?>) -> Unit) -> Unit,
    private val cancelAccepted: ((Result<Unit>) -> Unit) -> Unit,
    private val completed: (Result<ByteArray?>) -> Unit,
    private val walletName: String? = null,
    private val oldPasswordAccepted: (() -> Unit)? = null,
    private val switchCredential: (() -> Unit)? = null,
    private val showsSetupProgress: Boolean = false,
    private val authorizationDetail: String? = null,
    private val retainEntryWaiting: ((WalletEntryWaitingPlate) -> Boolean)? = null,
) : FrameLayout(AppAppearance.themedContext(activity)), WalletCredentialOverlay, NativeAppearanceSurface {
    private val setupProgress = if (showsSetupProgress) NativeSetupProgress(context, NativeSetupProgress.Step.LOCK)
        else null
    private val style = NativeVizorStyle(context)
    private val canvas get() = if (AppAppearance.isDark(context)) VaultFoundationTokens.Dark.canvas
        else VaultFoundationTokens.Light.canvas
    private val danger get() = if (AppAppearance.isDark(context)) VaultFoundationTokens.Dark.danger
        else VaultFoundationTokens.Light.danger
    private val hairline get() = if (AppAppearance.isDark(context)) VaultFoundationTokens.Dark.hairline
        else VaultFoundationTokens.Light.hairline
    private val handler = Handler(Looper.getMainLooper())
    private val finished = AtomicBoolean(false)
    private val hiddenSiblings = mutableListOf<Pair<View, Int>>()
    private var first: ByteArray? = null
    private var active = true
    private var running = false
    private var cancelledByUser = false
    private var waitUntil = 0L
    private var returnCover: View? = null
    private var entryWaitingTransferred = false
    private var entryWaitingRetained = false
    private var entryMark: ImageView? = null
    private var biometricPrivacyCover: View? = null
    private var biometricContentAccessibility = IMPORTANT_FOR_ACCESSIBILITY_AUTO
    private var unlockScroll: android.widget.ScrollView? = null
    private var unlockActions: View? = null
    private val revealUnlockField = Runnable {
        if (!active || running || purpose != WalletPasscodePurpose.UNLOCK || biometricPrivacyCover != null ||
            !isAttachedToWindow || !activity.hasWindowFocus() || !input.hasFocus()) return@Runnable
        val owner = parent as? ViewGroup ?: return@Runnable
        if (owner.getChildAt(owner.childCount - 1) !== this) return@Runnable
        val scroll = unlockScroll ?: return@Runnable
        val actions = unlockActions ?: return@Runnable
        if (!input.isLaidOut || scroll.height <= 0) return@Runnable
        fun bounds(view: View): android.graphics.Rect {
            val p = IntArray(2).also(view::getLocationInWindow)
            return android.graphics.Rect(p[0], p[1], p[0] + view.width, p[1] + view.height)
        }
        val viewport = bounds(scroll)
        val fade = if (scroll.isVerticalFadingEdgeEnabled) scroll.verticalFadingEdgeLength else 0
        viewport.top += scroll.paddingTop + fade
        viewport.bottom -= scroll.paddingBottom + fade
        val line = bounds(input).apply {
            val base = top + input.baseline
            top = base + input.paint.fontMetricsInt.ascent
            bottom = base + input.paint.fontMetricsInt.descent
        }
        val result = passphraseFocusReveal(bounds(input.parent as View), line, viewport, bounds(actions).top,
            kotlin.math.ceil(12f * resources.displayMetrics.density).toInt())
        if (result.scrollDelta != 0) scroll.scrollBy(0, result.scrollDelta)
    }
    private fun requestUnlockFieldReveal() {
        removeCallbacks(revealUnlockField)
        if (active && !running && isAttachedToWindow) postOnAnimation(revealUnlockField)
    }
    private val unlockSpinner = android.widget.ProgressBar(context, null, android.R.attr.progressBarStyleSmall).apply {
        isIndeterminate = true
        indeterminateTintList = nativeVizorPrimaryText(context)
        visibility = GONE
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        isSaveEnabled = false
    }
    private val compact = resources.configuration.screenWidthDp < 360
    private val contentWidth = dp(minOf(420, resources.configuration.screenWidthDp - 48))
    override val blocksUserBack get() = running

    private val title = NativeVizorText(context, VaultFoundationTokens.title).apply {
        gravity = Gravity.CENTER
        setTextColor(style.heading)
        isAccessibilityHeading = true
    }
    private val detail = NativeVizorText(context, VaultFoundationTokens.body).apply {
        gravity = Gravity.CENTER
        maxWidth = dp(380)
        setTextColor(style.secondary)
    }
    private val message = NativeVizorText(context, VaultFoundationTokens.callout).apply {
        gravity = Gravity.CENTER
        minLines = 1
        if (compact) visibility = GONE
        addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {
                visibility = if (compact && s.isNullOrEmpty()) GONE else VISIBLE
                revealFeedback()
            }
            override fun afterTextChanged(s: Editable?) = Unit
        })
        setTextColor(danger)
        accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_POLITE
        addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> revealFeedback() }
    }
    private val input = SecurePasswordEditText(context).apply {
        isSingleLine = true
        inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD or
            InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
        typeface = VaultFoundationTokens.body.typeface()
        imeOptions = EditorInfo.IME_ACTION_DONE or EditorInfo.IME_FLAG_NO_EXTRACT_UI or
            EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
        importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        importantForContentCapture = IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
        setAutofillHints(null)
        setTextColor(style.heading)
        setHintTextColor(style.secondary)
        textSize = VaultFoundationTokens.body.sizeSp
        background = passwordFieldBackground()
        setPadding(dp(16), dp(12), dp(48), dp(12))
        filters = arrayOf(android.text.InputFilter.LengthFilter(64))
    }
    private val confirmation = SecurePasswordEditText(context).apply {
        isSingleLine = true
        hint = "Enter it again"
        inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD or
            InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
        typeface = VaultFoundationTokens.body.typeface()
        imeOptions = EditorInfo.IME_ACTION_DONE or EditorInfo.IME_FLAG_NO_EXTRACT_UI or
            EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
        importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        importantForContentCapture = IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
        setAutofillHints(null)
        setTextColor(style.heading)
        setHintTextColor(style.secondary)
        textSize = VaultFoundationTokens.body.sizeSp
        background = passwordFieldBackground()
        setPadding(dp(16), dp(12), dp(48), dp(12))
        filters = arrayOf(android.text.InputFilter.LengthFilter(64))
    }
    private val setupMode get() = showsSetupProgress && purpose == WalletPasscodePurpose.SET
    private val ruleLength = NativeVizorText(context, VaultFoundationTokens.callout)
    private val ruleMixed = NativeVizorText(context, VaultFoundationTokens.callout)
    private val lengthRuleIcon = ImageView(context)
    private val mixedRuleIcon = ImageView(context)
    private lateinit var closeControl: ImageButton
    private lateinit var submit: Button
    private val fieldLabels = mutableListOf<TextView>()
    private val visibilityButtons = mutableListOf<ImageButton>()
    private var switchButton: Button? = null
    private var ruleLengthSatisfied = false
    private var ruleMixedSatisfied = false
    private var confirmationMismatch = false

    private val tick = object : Runnable {
        override fun run() {
            if (!active || finished.get()) return
            val left = (waitUntil - SystemClock.elapsedRealtime()).coerceAtLeast(0)
            if (left > 0) {
                val seconds = (left + 999) / 1000
                message.text = resources.getString(R.string.native_wallet_wait, seconds / 60, seconds % 60)
                setControlsEnabled(false)
                handler.postDelayed(this, 1000)
            } else {
                updateCopy()
                setControlsEnabled(!running)
            }
        }
    }

    init {
        isSaveEnabled = false
        isSaveFromParentEnabled = false
        filterTouchesWhenObscured = true
        importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        importantForContentCapture = IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
        setBackgroundColor(canvas)
        nativeVizorWindowStyle(this, activity)

        val column = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(0, 0, 0, dp(16))
        }
        closeControl = nativeSecretWordClose(context, resources.getString(R.string.native_cancel), canvas,
            style.heading) { navigateBack() }
        if (showsSetupProgress || purpose == WalletPasscodePurpose.SET ||
            purpose == WalletPasscodePurpose.DELETE || purpose == WalletPasscodePurpose.REAUTHORIZE) {
            closeControl.setImageResource(R.drawable.vault_icon_back)
            nativeCredentialBack(closeControl)
        }
        val header = NativeVizorHeader(context, null, closeControl, leading = showsSetupProgress || purpose == WalletPasscodePurpose.SET ||
            purpose == WalletPasscodePurpose.DELETE || purpose == WalletPasscodePurpose.REAUTHORIZE).apply {
            minimumHeight = dp(52)
            setPadding(dp(10), 0, dp(10), 0)
            setupProgress?.let { addView(it, LayoutParams(dp(148), dp(44), Gravity.CENTER)) }
        }
        if (purpose == WalletPasscodePurpose.UNLOCK) header.removeView(closeControl)
        if (compact && !setupMode && purpose != WalletPasscodePurpose.UNLOCK) header.addView(walletCredentialMark(context, purpose).apply {
            entryMark = this
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        }, LayoutParams(dp(32), dp(32), Gravity.CENTER))
        column.addView(header, LinearLayout.LayoutParams(-1, -2))
        val body = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            if (compact) setPadding(0, dp(4), 0, 0)
        }
        if (!setupMode && (!compact || purpose == WalletPasscodePurpose.UNLOCK)) body.addView(walletCredentialMark(context, purpose).apply {
            entryMark = this
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        }, LinearLayout.LayoutParams(dp(56), dp(56)).apply { topMargin = dp(16); bottomMargin = dp(28) })
        body.addView(title, LinearLayout.LayoutParams(-1, -2).apply {
            if (setupMode) topMargin = dp(if (compact) 4 else 16)
        })
        body.addView(detail, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(if (compact) 4 else 12) })
        fun fieldRow(field: EditText, labelText: String): FrameLayout = FrameLayout(context).apply {
            val fieldHeight = LayoutParams.WRAP_CONTENT
            minimumHeight = dp(72)
            field.id = View.generateViewId()
            field.contentDescription = labelText
            field.gravity = Gravity.CENTER_VERTICAL
            addView(field, LayoutParams(-1, fieldHeight))
            val fieldLabel = NativeVizorText(context, VaultFoundationTokens.footnote).apply {
                text = labelText
                setTextColor(style.secondary)
                importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
                labelFor = field.id
            }
            fieldLabels += fieldLabel
            fieldLabel.let { label ->
                addView(label, LayoutParams(-2, -2, Gravity.START or Gravity.TOP).apply {
                    marginStart = dp(16)
                    topMargin = dp(8)
                })
                field.hint = null
                field.minimumHeight = dp(72)
                val labelHeight = kotlin.math.ceil(android.util.TypedValue.applyDimension(
                    android.util.TypedValue.COMPLEX_UNIT_SP, VaultFoundationTokens.footnote.lineHeightSp,
                    resources.displayMetrics).toDouble()).toInt()
                field.setPadding(dp(16), labelHeight + dp(14), dp(48), dp(8))
                field.typeface = VaultFoundationTokens.body.typeface()
            }
            addView(ImageButton(context).apply {
                setImageResource(R.drawable.vault_icon_eye)
                setColorFilter(style.secondary)
                background = null
                contentDescription = "Show password"
                setOnClickListener {
                    val hidden = field.transformationMethod is PasswordTransformationMethod
                    field.transformationMethod = if (hidden) null else PasswordTransformationMethod.getInstance()
                    field.typeface = VaultFoundationTokens.body.typeface()
                    contentDescription = if (hidden) "Hide password" else "Show password"
                    field.setSelection(field.text.length)
                }
            }.also(visibilityButtons::add), LayoutParams(dp(44), dp(44), Gravity.END or Gravity.CENTER_VERTICAL))
        }
        body.addView(fieldRow(input, "Password"), LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(if (compact) 4 else 28) })
        if (setupMode) {
            input.imeOptions = EditorInfo.IME_ACTION_NEXT or EditorInfo.IME_FLAG_NO_EXTRACT_UI or
                EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
            body.addView(fieldRow(confirmation, "Enter it again"),
                LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(10) })
            listOf(ruleLength to lengthRuleIcon, ruleMixed to mixedRuleIcon).forEachIndexed { index, (rule, icon) ->
                val row = LinearLayout(context).apply {
                    orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
                    icon.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
                    addView(icon, LinearLayout.LayoutParams(dp(20), dp(20)).apply { marginEnd = dp(10) })
                    addView(rule.apply { setTextColor(style.secondary) }, LinearLayout.LayoutParams(0, -2, 1f))
                }
                body.addView(row, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(if (index == 0) 16 else 10) })
            }
        }
        body.addView(message, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(12) })
        submit = Button(context).apply {
            text = resources.getString(R.string.native_recovery_continue)
            textSize = VaultFoundationTokens.headline.sizeSp
            typeface = VaultFoundationTokens.headline.typeface()
            isAllCaps = false
            setTextColor(nativeVizorPrimaryText(context))
            background = nativeVizorPrimaryBackground(context)
            setOnClickListener { submitPassword() }
        }
        switchCredential?.let { switch ->
            switchButton = WalletMethodSwitch(context, "Use a 6-digit PIN", "\uE0BC").apply {
                setOnClickListener { if (!running) { eraseInput(); switch() } }
            }
        }
        val scroll = NativeEdgeFadeScrollView(context).apply {
            isFillViewport = true
            isSaveEnabled = false
            addView(body, LayoutParams(-1, -2))
        }
        unlockScroll = scroll
        column.addView(scroll, LinearLayout.LayoutParams(contentWidth, 0, 1f))
        val actions = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            addView(FrameLayout(context).apply {
                addView(submit, LayoutParams(-1, -1))
                addView(unlockSpinner, LayoutParams(dp(20), dp(20), Gravity.CENTER))
            }, LinearLayout.LayoutParams(-1, dp(54)))
            switchButton?.let { addView(it, LinearLayout.LayoutParams(-2, -2).apply {
                gravity = Gravity.CENTER_HORIZONTAL
                topMargin = dp(12)
            }) }
        }
        unlockActions = actions
        column.addView(actions, LinearLayout.LayoutParams(contentWidth, -2).apply { topMargin = dp(12) })
        if (purpose == WalletPasscodePurpose.UNLOCK) {
            listOf(scroll, actions, input, body).forEach { view ->
                view.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> requestUnlockFieldReveal() }
            }
            input.onFocusChangeListener = View.OnFocusChangeListener { _, focused -> if (focused) requestUnlockFieldReveal() }
        }
        addView(column, LayoutParams(-1, -1, Gravity.CENTER_HORIZONTAL))
        setOnApplyWindowInsetsListener { _, insets ->
            val bars = insets.getInsets(android.view.WindowInsets.Type.systemBars() or
                android.view.WindowInsets.Type.ime())
            setPadding(bars.left, bars.top, bars.right, maxOf(bars.bottom, dp(16)))
            revealFeedback()
            requestUnlockFieldReveal()
            insets
        }
        input.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {
                message.text = ""
                refreshSubmit()
            }
            override fun afterTextChanged(s: Editable?) = Unit
        })
        confirmation.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {
                message.text = ""
                refreshSubmit()
            }
            override fun afterTextChanged(s: Editable?) = Unit
        })
        input.setOnEditorActionListener { _, action, _ ->
            if (setupMode && action == EditorInfo.IME_ACTION_NEXT) {
                confirmation.requestFocus(); true
            } else if (action == EditorInfo.IME_ACTION_DONE && submit.isEnabled) {
                submitPassword(); true
            } else false
        }
        confirmation.setOnEditorActionListener { _, action, _ ->
            if (action == EditorInfo.IME_ACTION_DONE && submit.isEnabled) { submitPassword(); true } else false
        }
        updateCopy()
    }

    private fun updateCopy() {
        val leading = showsSetupProgress || purpose == WalletPasscodePurpose.SET ||
            purpose == WalletPasscodePurpose.DELETE || purpose == WalletPasscodePurpose.REAUTHORIZE
        closeControl.setImageResource(if (leading) R.drawable.vault_icon_back else R.drawable.vault_icon_close)
        closeControl.contentDescription = resources.getString(if (leading) R.string.native_wallet_back else R.string.native_cancel)
        (closeControl.layoutParams as? LayoutParams)?.let { params ->
            params.gravity = (if (leading) Gravity.START else Gravity.END) or Gravity.CENTER_VERTICAL
            params.width = dp(if (leading) 48 else 44); params.height = dp(if (leading) 48 else 44)
            closeControl.layoutParams = params
        }
        if (leading) nativeCredentialBack(closeControl)
        setupProgress?.update(SetupProgressModel.setPassword)
        title.text = when {
            setupMode -> "Set a password"
            purpose == WalletPasscodePurpose.SET && first != null -> "Confirm password"
            purpose == WalletPasscodePurpose.SET -> "Set a password"
            purpose == WalletPasscodePurpose.OLD_PASSCODE -> resources.getString(R.string.native_wallet_current_password)
            purpose == WalletPasscodePurpose.REAUTHORIZE -> "Enter your password"
            purpose == WalletPasscodePurpose.DELETE -> "Enter this vault’s password"
            else -> "Enter your password"
        }
        detail.text = when {
            setupMode -> ""
            purpose == WalletPasscodePurpose.SET && first != null -> "Enter the same password again."
            purpose == WalletPasscodePurpose.SET -> "Use 8–64 characters with a letter, number and symbol."
            purpose == WalletPasscodePurpose.UNLOCK -> "Passwords are case-sensitive."
            purpose == WalletPasscodePurpose.OLD_PASSCODE -> resources.getString(R.string.native_wallet_current_detail)
            authorizationDetail != null -> authorizationDetail
            purpose == WalletPasscodePurpose.DELETE -> resources.getString(
                R.string.native_wallet_remove_body,
                walletName?.takeIf(String::isNotEmpty) ?: resources.getString(R.string.native_wallet_default_name))
            else -> ""
        }
        detail.visibility = if (setupMode) GONE else VISIBLE
        input.hint = null
        input.typeface = VaultFoundationTokens.body.typeface()
        refreshSubmit()
    }

    private fun submitPassword() {
        if (!active || running || SystemClock.elapsedRealtime() < waitUntil) return
        val bytes = copyPassword(input.text) ?: run {
            message.text = "Use 8–64 visible characters."
            return
        }
        if (setupMode) {
            val second = copyPassword(confirmation.text)
            if (!validNewPassword(bytes) || second == null || !constantTimeEquals(bytes, second)) {
                second?.fill(0); bytes.fill(0)
                message.text = if (second != null) "Passwords didn’t match." else "Complete both password fields."
                refreshSubmit()
                return
            }
            second.fill(0)
            eraseInput()
            confirmation.text?.clear()
            running = true
            setControlsEnabled(false)
            try {
                attempt(bytes) { result -> handler.post {
                    bytes.fill(0); running = false
                    if (!active || finished.get()) { result.getOrNull()?.fill(0); return@post }
                    val failure = result.exceptionOrNull() as? VaultFailure
                    if (failure?.code in setOf(VaultFailureCode.PASSCODE_MISMATCH,
                            VaultFailureCode.PASSCODE_UNAVAILABLE, VaultFailureCode.PASSCODE_DELAYED)) {
                        renderFeedback(checkNotNull(failure))
                    } else finish(result)
                } }
            } catch (error: Exception) { bytes.fill(0); finish(Result.failure(error)) }
            return
        }
        if (purpose != WalletPasscodePurpose.SET && !validNewPassword(bytes)) {
            bytes.fill(0)
            message.text = "Include a letter, number and symbol."
            refreshSubmit()
            return
        }
        eraseInput()
        if (purpose == WalletPasscodePurpose.SET && first == null) {
            if (!validNewPassword(bytes)) {
                bytes.fill(0); message.text = "Include a letter, number and symbol."; return
            }
            first = bytes
            updateCopy()
            input.requestFocus()
            return
        }
        if (purpose == WalletPasscodePurpose.SET && !constantTimeEquals(first, bytes)) {
            bytes.fill(0); first?.fill(0); first = null
            message.text = "Passwords didn’t match. Try again."
            updateCopy(); input.requestFocus(); return
        }
        first?.fill(0); first = null
        running = true
        setControlsEnabled(false)
        try {
            attempt(bytes) { result -> handler.post {
                bytes.fill(0)
                running = false
                if (!active || finished.get()) { result.getOrNull()?.fill(0); return@post }
                val failure = result.exceptionOrNull() as? VaultFailure
                if (biometricPrivacyCover != null && failure?.code in setOf(
                        VaultFailureCode.CANCELLED, VaultFailureCode.UNAVAILABLE)) {
                    restoreCredentialAfterBiometrics()
                } else if (failure?.code in setOf(VaultFailureCode.PASSCODE_MISMATCH,
                        VaultFailureCode.PASSCODE_UNAVAILABLE, VaultFailureCode.PASSCODE_DELAYED)) {
                    renderFeedback(checkNotNull(failure))
                } else if (result.isSuccess && purpose == WalletPasscodePurpose.OLD_PASSCODE &&
                    oldPasswordAccepted != null) {
                    result.getOrNull()?.fill(0); oldPasswordAccepted.invoke()
                    purpose = WalletPasscodePurpose.SET; updateCopy(); setControlsEnabled(true); input.requestFocus()
                } else finish(result)
            } }
        } catch (error: Exception) { bytes.fill(0); finish(Result.failure(error)) }
    }

    private fun renderFeedback(failure: VaultFailure) {
        first?.fill(0); first = null
        when (failure.code) {
            VaultFailureCode.PASSCODE_MISMATCH -> {
                if (failure.waitMs > 0) {
                    waitUntil = SystemClock.elapsedRealtime() + failure.waitMs
                    tick.run()
                    return
                }
                message.text = "That password didn’t open a vault."
            }
            VaultFailureCode.PASSCODE_UNAVAILABLE -> message.text = "Another vault uses this password. Choose a different password."
            VaultFailureCode.PASSCODE_DELAYED -> {
                waitUntil = SystemClock.elapsedRealtime() + failure.waitMs; tick.run(); return
            }
            else -> throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        }
        setControlsEnabled(true); updateCopy(); input.requestFocus()
    }

    fun showFeedback(failure: VaultFailure) {
        if (!active || running || finished.get()) return
        renderFeedback(failure)
    }

    private fun revealFeedback() {
        message.post {
            if (active && !running && !finished.get() && message.isShown && message.text.isNotEmpty())
                message.requestRectangleOnScreen(android.graphics.Rect(0, 0, message.width, message.height), true)
        }
    }

    private fun navigateBack() {
        if (running) return
        if (purpose == WalletPasscodePurpose.SET && first != null) {
            first?.fill(0); first = null; eraseInput(); updateCopy()
        } else { cancelledByUser = true; close() }
    }

    fun present(parent: ViewGroup) {
        activity.window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        repeat(parent.childCount) {
            parent.getChildAt(it).let { child ->
                hiddenSiblings += child to child.importantForAccessibility
                child.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            }
        }
        parent.addView(this, ViewGroup.LayoutParams(-1, -1))
        input.requestFocus()
        handler.post { (context.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager)
            .showSoftInput(input, InputMethodManager.SHOW_IMPLICIT) }
        NativeEntryMotion.showContent(this)
    }

    override fun close() = interrupt(VaultFailure(VaultFailureCode.CANCELLED,
        cancelledByUser = cancelledByUser))

    override fun handleBack(): Boolean { navigateBack(); return true }

    override fun interrupt(failure: VaultFailure) {
        if (!active) return
        active = false
        conceal()
        cancelAccepted { cleanup -> handler.post {
            finish(if (cleanup.isSuccess) Result.failure(failure)
                else Result.failure(VaultFailure(VaultFailureCode.STORAGE)))
        } }
    }

    override fun showUnlockBiometrics() {
        if (purpose != WalletPasscodePurpose.UNLOCK || !active || !running || biometricPrivacyCover != null) return
        val host = parent as? ViewGroup ?: return
        biometricContentAccessibility = getChildAt(0).importantForAccessibility
        getChildAt(0).importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        getChildAt(0).visibility = INVISIBLE
        (context.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager)
            .hideSoftInputFromWindow(input.windowToken, 0)
        biometricPrivacyCover = walletUnlockPrivacyCover(context).also { host.addView(it, ViewGroup.LayoutParams(-1, -1)) }
    }

    private fun restoreCredentialAfterBiometrics() {
        biometricPrivacyCover?.let { (it.parent as? ViewGroup)?.removeView(it) }
        biometricPrivacyCover = null
        getChildAt(0).visibility = VISIBLE
        getChildAt(0).importantForAccessibility = biometricContentAccessibility
        eraseInput()
        message.text = ""
        updateCopy()
        setControlsEnabled(true)
        input.requestFocus()
        handler.post {
            if (active && !running && biometricPrivacyCover == null && isAttachedToWindow &&
                (parent as? ViewGroup)?.let { it.getChildAt(it.childCount - 1) === this } == true) {
                (context.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager)
                    .showSoftInput(input, InputMethodManager.SHOW_IMPLICIT)
                requestUnlockFieldReveal()
            }
        }
    }

    private fun conceal() {
        removeCallbacks(revealUnlockField)
        eraseInput(); first?.fill(0); first = null
        val waiting = if (!entryWaitingTransferred && purpose == WalletPasscodePurpose.UNLOCK && retainEntryWaiting != null) {
            entryWaitingTransferred = true
            WalletEntryWaitingPlate.take(this, title, entryMark, canvas,
                biometricPrivacyCover ?: heldWalletUnlockChrome(getChildAt(0)))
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

    private fun finish(result: Result<ByteArray?>) {
        if (!finished.compareAndSet(false, true)) { result.getOrNull()?.fill(0); return }
        active = false; handler.removeCallbacks(tick); conceal()
        (parent as? ViewGroup)?.removeView(this)
        hiddenSiblings.forEach { (view, importance) -> view.importantForAccessibility = importance }
        hiddenSiblings.clear()
        if (!entryWaitingRetained) {
            biometricPrivacyCover?.let { (it.parent as? ViewGroup)?.removeView(it) }
            biometricPrivacyCover = null
        }
        val cover = returnCover; returnCover = null
        completed(result)
        NativeEntryMotion.revealFlutter(cover)
    }

    private fun setControlsEnabled(value: Boolean) {
        input.isEnabled = value
        confirmation.isEnabled = value
        visibilityButtons.forEach { it.isEnabled = value; it.alpha = if (value) 1f else .32f }
        switchButton?.isEnabled = value
        val busy = running && purpose == WalletPasscodePurpose.UNLOCK
        unlockSpinner.visibility = if (busy) VISIBLE else GONE
        submit.text = if (busy) "" else resources.getString(R.string.native_recovery_continue)
        submit.contentDescription = if (busy) resources.getString(R.string.native_recovery_continue) else null
        submit.stateDescription = if (busy) resources.getString(R.string.native_wallet_finishing_message) else null
        closeControl.isEnabled = value
        refreshSubmit(value)
    }

    private fun refreshSubmit(controlsEnabled: Boolean = input.isEnabled) {
        if (setupMode) {
            val longEnough = validLength(input.text)
            val firstBytes = copyPassword(input.text)
            val mixed = firstBytes?.let(::validNewPassword) == true
            firstBytes?.fill(0)
            val matches = confirmation.text.isNotEmpty() && passwordTextMatches(input.text, confirmation.text)
            val mismatch = confirmation.text.length >= input.text.length && confirmation.text.isNotEmpty() && !matches
            ruleLengthSatisfied = longEnough
            ruleMixedSatisfied = mixed
            confirmationMismatch = mismatch
            ruleLength.text = "At least 8 characters"
            updateRuleIcon(lengthRuleIcon, longEnough)
            ruleMixed.text = "English letters, numbers and symbols"
            updateRuleIcon(mixedRuleIcon, mixed)
            ruleLength.setTextColor(if (longEnough) style.heading else style.secondary)
            ruleMixed.setTextColor(if (mixed) style.heading else style.secondary)
            confirmation.background = passwordFieldBackground(mismatch)
            submit.isEnabled = controlsEnabled && longEnough && mixed && matches
        } else {
            val bytes = copyPassword(input.text)
            val valid = bytes?.let(::validNewPassword) == true
            bytes?.fill(0)
            submit.isEnabled = controlsEnabled && valid
        }
    }

    private fun updateRuleIcon(icon: ImageView, satisfied: Boolean) {
        val dark = AppAppearance.isDark(context)
        val ok = if (dark) VaultFoundationTokens.Dark.ok else VaultFoundationTokens.Light.ok
        icon.background = android.graphics.drawable.GradientDrawable().apply {
            shape = android.graphics.drawable.GradientDrawable.OVAL
            if (satisfied) setColor(ok) else {
                setColor(Color.TRANSPARENT); setStroke(dp(1), style.secondary)
            }
        }
        icon.setImageResource(if (satisfied) R.drawable.vault_icon_check else 0)
        icon.setColorFilter(if (dark) VaultFoundationTokens.Dark.canvas else Color.WHITE)
        icon.setPadding(dp(4), dp(4), dp(4), dp(4))
    }

    private fun eraseInput() { input.text?.clear(); confirmation.text?.clear() }
    private fun validLength(value: CharSequence) = value.length in 8..64
    private fun validNewPassword(bytes: ByteArray): Boolean =
        bytes.any { it.toInt().toChar().isLetter() } && bytes.any { it.toInt().toChar().isDigit() } &&
            bytes.any { !it.toInt().toChar().isLetterOrDigit() }
    private fun copyPassword(value: CharSequence): ByteArray? {
        if (!validLength(value)) return null
        val bytes = ByteArray(value.length)
        for (index in value.indices) {
            val code = value[index].code
            if (code !in 0x21..0x7e) { bytes.fill(0); return null }
            bytes[index] = code.toByte()
        }
        return bytes
    }
    private fun constantTimeEquals(left: ByteArray?, right: ByteArray): Boolean {
        var difference = (left?.size ?: 0) xor right.size
        val maximum = maxOf(left?.size ?: 0, right.size)
        for (index in 0 until maximum) difference = difference or
            ((left?.getOrNull(index)?.toInt() ?: 0) xor (right.getOrNull(index)?.toInt() ?: 0))
        return difference == 0
    }
    private fun passwordFieldBackground(error: Boolean = false) = run {
        nativeRecoveryControl(
            fill = style.base,
            ink = if (error) danger else style.heading,
            radius = dp(VaultFoundationTokens.rowRadius.toInt()).toFloat(),
            focusWidth = dp(VaultFoundationTokens.outlineWidth.toInt()),
            outline = if (error) danger else hairline,
            outlineWidth = dp(1),
            rippleAlpha = 0,
        )
    }

    override fun refreshNativeAppearance() {
        setBackgroundColor(canvas)
        refreshNativeVizorWindowStyle(this, activity)
        title.setTextColor(style.heading)
        detail.setTextColor(style.secondary)
        message.setTextColor(danger)
        for (field in listOf(input, confirmation)) {
            field.setTextColor(style.heading)
            field.setHintTextColor(style.secondary)
        }
        input.background = passwordFieldBackground()
        confirmation.background = passwordFieldBackground(confirmationMismatch)
        fieldLabels.forEach { it.setTextColor(style.secondary) }
        visibilityButtons.forEach { it.setColorFilter(style.secondary) }
        ruleLength.setTextColor(if (ruleLengthSatisfied) style.heading else style.secondary)
        ruleMixed.setTextColor(if (ruleMixedSatisfied) style.heading else style.secondary)
        updateRuleIcon(lengthRuleIcon, ruleLengthSatisfied)
        updateRuleIcon(mixedRuleIcon, ruleMixedSatisfied)
        val leading = showsSetupProgress || purpose == WalletPasscodePurpose.SET ||
            purpose == WalletPasscodePurpose.DELETE || purpose == WalletPasscodePurpose.REAUTHORIZE
        closeControl.imageTintList = android.content.res.ColorStateList.valueOf(style.heading)
        if (leading) nativeCredentialBack(closeControl) else {
            closeControl.background = nativeRecoveryControl(
                Color.TRANSPARENT,
                style.heading,
                dp(NativeUiRadii.PILL).toFloat(),
                dp(2),
            )
        }
        submit.setTextColor(nativeVizorPrimaryText(context))
        submit.background = nativeVizorPrimaryBackground(context)
        switchButton?.let {
            if (it is WalletMethodSwitch) it.refreshNativeAppearance()
            else {
                it.setTextColor(style.heading)
                it.background = nativeRecoveryControl(Color.TRANSPARENT, style.secondary, dp(22).toFloat(), dp(1))
            }
        }
        invalidate()
    }
    private fun dp(value: Int) = (value * resources.displayMetrics.density + .5f).toInt()
}

/** Visible-password mode never exports the secret through selection or accessibility. */
internal class SecurePasswordEditText(context: Context) : EditText(context) {
    init {
        isLongClickable = false
        setTextIsSelectable(false)
        customSelectionActionModeCallback = object : android.view.ActionMode.Callback {
            override fun onCreateActionMode(mode: android.view.ActionMode?, menu: android.view.Menu?) = false
            override fun onPrepareActionMode(mode: android.view.ActionMode?, menu: android.view.Menu?) = false
            override fun onActionItemClicked(mode: android.view.ActionMode?, item: android.view.MenuItem?) = false
            override fun onDestroyActionMode(mode: android.view.ActionMode?) = Unit
        }
    }

    override fun onTextContextMenuItem(id: Int) = false

    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
        super.onInitializeAccessibilityNodeInfo(info)
        info.isPassword = true
        info.text = "•".repeat(text?.length ?: 0)
    }

    override fun onInitializeAccessibilityEvent(event: AccessibilityEvent) {
        super.onInitializeAccessibilityEvent(event)
        event.isPassword = true
    }

    override fun onPopulateAccessibilityEvent(event: AccessibilityEvent) {
        super.onPopulateAccessibilityEvent(event)
        event.isPassword = true
        event.text.clear()
        event.text.add("•".repeat(text?.length ?: 0))
        event.beforeText = null
    }

    override fun sendAccessibilityEventUnchecked(event: AccessibilityEvent) {
        event.isPassword = true
        if (event.eventType == AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED ||
            event.eventType == AccessibilityEvent.TYPE_VIEW_TEXT_SELECTION_CHANGED) {
            event.text.clear()
            event.text.add("•".repeat(text?.length ?: 0))
            event.beforeText = null
        }
        super.sendAccessibilityEventUnchecked(event)
    }
}
