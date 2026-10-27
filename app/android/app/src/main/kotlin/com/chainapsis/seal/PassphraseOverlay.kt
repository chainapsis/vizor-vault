package com.chainapsis.seal

import android.app.Activity
import android.content.res.Configuration
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.StateListDrawable
import android.os.Looper
import android.text.InputType
import android.text.method.PasswordTransformationMethod
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityNodeInfo
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView

internal class AndroidPassphraseOverlay(
    private val activity: Activity,
    val id: String,
    private val coordinator: AndroidVaultCoordinator,
    private val foreground: () -> Boolean,
    private var completion: ((Result<Unit>) -> Unit)?,
) : FrameLayout(AppAppearance.themedContext(activity)), AutoCloseable {
    private val dark = resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK ==
        Configuration.UI_MODE_NIGHT_YES
    private val ground = android.graphics.Color.parseColor(if (dark) "#151B1D" else "#F8F7F3")
    private val headingInk = android.graphics.Color.parseColor(if (dark) "#F2F1EA" else "#1F2B2D")
    private val bodyInk = android.graphics.Color.parseColor(if (dark) "#C5CDCD" else "#425457")
    private val fieldFill = android.graphics.Color.parseColor(if (dark) "#1D2527" else "#F0F1ED")
    private val buttonFill = android.graphics.Color.parseColor(if (dark) "#E7ECE8" else "#283334")
    private val buttonInk = android.graphics.Color.parseColor(if (dark) "#151B1D" else "#F8F7F3")
    private val regular = Typeface.createFromAsset(activity.assets, "flutter_assets/assets/fonts/Geist-Regular.ttf")
    private val medium = Typeface.createFromAsset(activity.assets, "flutter_assets/assets/fonts/Geist-Medium.ttf")
    private val content = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
    private val column = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
    private val scroll = ScrollView(context)
    private val actionDock = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
    private val first = SecretEditText(
        resources.getString(R.string.native_passphrase_field),
        resources.getString(R.string.native_passphrase_hint),
    ).apply { id = R.id.vault_native_passphrase_input }
    private val confirmation = SecretEditText(
        resources.getString(R.string.native_passphrase_confirmation_field),
        resources.getString(R.string.native_passphrase_confirmation_hint),
    ).apply { id = R.id.vault_native_passphrase_confirmation }
    private val status = TextView(context).apply {
        id = R.id.vault_native_passphrase_status
        textSize = 14f
        typeface = regular
        setTextColor(bodyInk)
        isSaveEnabled = false
        accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
    }
    private val submit = button(resources.getString(R.string.native_passphrase_open)) { submit() }.apply {
        id = R.id.vault_native_passphrase_open
    }
    private val cancel = button(resources.getString(R.string.native_cancel), primary = false) { close() }.apply {
        id = R.id.vault_native_passphrase_cancel
        gravity = Gravity.CENTER
    }
    private val hiddenSiblings = mutableListOf<Pair<View, Int>>()
    private var closing = false
    private var accepted = false
    private var authenticationRetryReady = false
    private var finished: Result<Unit>? = null
    private val closeWaiters = mutableListOf<(Result<Unit>) -> Unit>()

    init {
        setId(R.id.vault_native_passphrase_overlay)
        isSaveEnabled = false
        isSaveFromParentEnabled = false
        importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        importantForContentCapture = IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
        filterTouchesWhenObscured = true
        isClickable = true
        isFocusableInTouchMode = true
        accessibilityPaneTitle = resources.getString(R.string.native_passphrase_title)
        setBackgroundColor(ground)
        setOnApplyWindowInsetsListener { _, insets ->
            val bars = insets.getInsets(android.view.WindowInsets.Type.systemBars())
            val ime = insets.getInsets(android.view.WindowInsets.Type.ime())
            setPadding(bars.left, bars.top, bars.right, maxOf(bars.bottom, ime.bottom))
            insets
        }
        column.setPadding(dp(24), dp(16), dp(24), dp(16))
        scroll.isSaveEnabled = false
        scroll.isFillViewport = true
        scroll.addView(column, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        content.addView(
            scroll,
            LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, 0, 1f),
        )
        actionDock.setPadding(dp(24), dp(12), dp(24), dp(16))
        content.addView(
            actionDock,
            LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT),
        )
        addView(content, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        column.addView(label(resources.getString(R.string.native_passphrase_title), 28f, true))
        column.addView(label(resources.getString(R.string.native_passphrase_body), 16f, false))
        column.addView(fieldLabel(resources.getString(R.string.native_passphrase_field), first), rowParams(24))
        column.addView(first, rowParams(8))
        column.addView(fieldLabel(
            resources.getString(R.string.native_passphrase_confirmation_field),
            confirmation,
        ), rowParams(16))
        column.addView(confirmation, rowParams(8))
        column.addView(status, rowParams(12))
        actionDock.addView(submit, rowParams(0))
        actionDock.addView(cancel, rowParams(12))
        updateSubmitEnabled()
    }

    private fun hasRequiredInput(): Boolean =
        first.editableText.isNotEmpty() && confirmation.editableText.isNotEmpty()

    private fun updateSubmitEnabled() {
        // A credential-only retry uses retained native input, never the erased visible fields.
        submit.isEnabled = !closing && (authenticationRetryReady || !accepted)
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
        coordinator.beginPassphrase(id, ::authenticationRetry) { result ->
            if (closing) return@beginPassphrase
            if (result.isSuccess) finish(Result.success(Unit), opened = true)
            else finish(Result.failure(result.exceptionOrNull() ?: VaultFailure(VaultFailureCode.NATIVE)))
        }
        first.requestFocus()
    }

    private fun submit() {
        if (closing || accepted) return
        if (!foreground()) {
            finish(Result.failure(VaultFailure(VaultFailureCode.INACTIVE)))
            return
        }
        if (!hasRequiredInput()) {
            status.setText(R.string.native_passphrase_required)
            first.requestFocus()
            first.post {
                if (!closing && !accepted && foreground() && first.isAttachedToWindow && first.isEnabled && first.isShown) {
                    activity.getSystemService(InputMethodManager::class.java)?.showSoftInput(first, InputMethodManager.SHOW_IMPLICIT)
                }
            }
            return
        }
        if (first.hasComposition() || confirmation.hasComposition()) {
            status.setText(R.string.native_passphrase_finish_typing)
            return
        }
        var firstInput: DirectPassphraseInput? = null
        var confirmationInput: DirectPassphraseInput? = null
        try {
            firstInput = DirectPassphraseInput.encode(first.editableText)
            confirmationInput = DirectPassphraseInput.encode(confirmation.editableText)
            coordinator.submitPassphrase(
                id,
                firstInput.buffer,
                firstInput.length,
                confirmationInput.buffer,
                confirmationInput.length,
            ) { result ->
                when (result.getOrNull()) {
                    AndroidPassphraseSubmitResult.ACCEPTED -> {
                        accepted = true
                        updateSubmitEnabled()
                        setFieldsVisible(false)
                        status.setText(R.string.native_passphrase_unlock)
                    }
                    AndroidPassphraseSubmitResult.MISMATCH ->
                        status.setText(R.string.native_passphrase_mismatch)
                    AndroidPassphraseSubmitResult.RESOURCE_LIMIT ->
                        status.setText(R.string.native_passphrase_too_long)
                    AndroidPassphraseSubmitResult.INVALID_INPUT ->
                        status.setText(R.string.native_passphrase_invalid)
                    null -> if (result.isFailure && !closing) {
                        finish(Result.failure(result.exceptionOrNull() ?: VaultFailure(VaultFailureCode.NATIVE)))
                    }
                }
            }
        } catch (failure: AndroidPassphraseInputException) {
            status.text = when (failure.reason) {
                AndroidPassphraseInputFailure.INVALID_INPUT ->
                    resources.getString(R.string.native_passphrase_invalid)
                AndroidPassphraseInputFailure.RESOURCE_LIMIT ->
                    resources.getString(R.string.native_passphrase_too_long)
            }
        } finally {
            firstInput?.close()
            confirmationInput?.close()
            first.editableText.clear()
            confirmation.editableText.clear()
        }
    }

    private fun authenticationRetry(code: VaultFailureCode) {
        if (closing) return
        accepted = true
        authenticationRetryReady = true
        updateSubmitEnabled()
        setFieldsVisible(false)
        status.text = if (code == VaultFailureCode.DENIED) {
            resources.getString(R.string.native_passphrase_unlock_denied)
        } else {
            resources.getString(R.string.native_passphrase_unlock_cancelled)
        }
        submit.visibility = View.VISIBLE
        submit.setText(R.string.native_passphrase_unlock_retry)
        submit.setOnClickListener {
            if (!closing && coordinator.retryPassphraseAuthentication(id)) {
                authenticationRetryReady = false
                updateSubmitEnabled()
                submit.visibility = View.INVISIBLE
                status.setText(R.string.native_passphrase_unlock)
            }
        }
    }

    private fun setFieldsVisible(visible: Boolean) {
        first.visibility = if (visible) View.VISIBLE else View.INVISIBLE
        confirmation.visibility = if (visible) View.VISIBLE else View.INVISIBLE
        submit.visibility = if (visible) View.VISIBLE else View.INVISIBLE
    }

    override fun close() = close(null)

    fun close(afterCleanup: ((Result<Unit>) -> Unit)?) {
        check(Looper.myLooper() == Looper.getMainLooper())
        finished?.let { afterCleanup?.invoke(it); return }
        afterCleanup?.let(closeWaiters::add)
        finish(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
    }

    override fun onDetachedFromWindow() {
        if (!closing) close()
        super.onDetachedFromWindow()
    }

    private fun finish(result: Result<Unit>, opened: Boolean = false) {
        if (closing) return
        closing = true
        updateSubmitEnabled()
        first.editableText.clear()
        confirmation.editableText.clear()
        column.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        actionDock.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        column.removeAllViews()
        actionDock.removeAllViews()
        fun delivered(cleanup: Result<Unit>) {
            val outcome = if (cleanup.isFailure) Result.failure(VaultFailure(VaultFailureCode.STORAGE)) else result
            finished = cleanup
            (parent as? ViewGroup)?.removeView(this)
            hiddenSiblings.forEach { (view, previous) -> view.importantForAccessibility = previous }
            hiddenSiblings.clear()
            val callback = completion
            completion = null
            val waiters = closeWaiters.toList()
            closeWaiters.clear()
            runCatching { callback?.invoke(outcome) }
            waiters.forEach { waiter -> runCatching { waiter(cleanup) } }
        }
        if (opened) delivered(Result.success(Unit))
        else coordinator.cancelPassphrase(id) { delivered(it) }
    }

    private inner class SecretEditText(private val purpose: String, placeholder: String) : EditText(this@AndroidPassphraseOverlay.context) {
        init {
            hint = placeholder
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD or
                InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            imeOptions = EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
            privateImeOptions = SECRET_INPUT_PRIVATE_IME_OPTIONS
            isSingleLine = true
            transformationMethod = PasswordTransformationMethod.getInstance()
            isSaveEnabled = false
            importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO
            importantForContentCapture = IMPORTANT_FOR_CONTENT_CAPTURE_NO
            setTextIsSelectable(false)
            filterTouchesWhenObscured = true
            contentDescription = purpose
            SensitiveAccessibility.protect(this) { purpose }
            textSize = 16f
            typeface = regular
            setTextColor(headingInk)
            setHintTextColor(bodyInk)
            backgroundTintList = null
            background = inputSurface()
            minHeight = dp(52)
            minimumWidth = 0
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(12), dp(12), dp(12), dp(12))
            setOnEditorActionListener { _, actionId, _ ->
                if (actionId != EditorInfo.IME_ACTION_DONE || hasRequiredInput()) false
                else { submit(); true }
            }
        }

        fun hasComposition(): Boolean = editableText.getSpans(
            0,
            editableText.length,
            Any::class.java,
        ).any { editableText.getSpanFlags(it) and android.text.Spanned.SPAN_COMPOSING != 0 }

        override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
            super.onInitializeAccessibilityNodeInfo(info)
            info.text = null
            info.hintText = purpose
            info.contentDescription = purpose
            info.isPassword = true
        }
    }

    private fun label(value: String, size: Float, heading: Boolean) = TextView(context).apply {
        text = value
        textSize = size
        typeface = if (heading) medium else regular
        setTextColor(if (heading) headingInk else bodyInk)
        isAccessibilityHeading = heading
        isSaveEnabled = false
    }

    private fun fieldLabel(value: String, field: EditText) = label(value, 14f, false).apply {
        labelFor = field.id
        typeface = medium
    }

    private fun button(label: String, primary: Boolean = true, action: () -> Unit) = Button(context).apply {
        text = label
        textSize = 16f
        typeface = medium
        isAllCaps = false
        setTextColor(if (primary) buttonInk else headingInk)
        backgroundTintList = null
        background = nativeRecoveryControl(
            if (primary) buttonFill else ground,
            if (primary) buttonInk else headingInk,
            dp(NativeUiRadii.PILL).toFloat(),
            dp(2),
        )
        minHeight = dp(56)
        minimumWidth = 0
        gravity = if (primary) Gravity.CENTER else Gravity.START
        setPadding(dp(12), dp(12), dp(12), dp(12))
        isSaveEnabled = false
        filterTouchesWhenObscured = true
        setOnClickListener { if (!closing) action() }
    }

    private fun rowParams(top: Int) = LinearLayout.LayoutParams(
        LayoutParams.MATCH_PARENT,
        LayoutParams.WRAP_CONTENT,
    ).apply { topMargin = dp(top) }

    private fun inputSurface() = StateListDrawable().apply {
        fun surface(stroke: Int, width: Int) = GradientDrawable().apply {
            setColor(fieldFill)
            cornerRadius = dp(NativeUiRadii.SURFACE).toFloat()
            setStroke(dp(width), stroke)
        }
        addState(intArrayOf(android.R.attr.state_enabled, android.R.attr.state_focused), surface(headingInk, 2))
        addState(intArrayOf(), surface(bodyInk, 1))
    }

    private fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()
}
