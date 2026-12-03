package com.keplr.vizor.vault

import android.app.Activity
import android.content.Context
import android.animation.ArgbEvaluator
import android.animation.ValueAnimator
import android.graphics.Canvas
import android.graphics.ColorFilter
import android.graphics.Outline
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.drawable.Drawable
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Looper
import android.text.InputType
import android.text.Editable
import android.text.TextWatcher
import android.text.Layout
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
    private val style = NativeVizorStyle(context)
    private val ground = style.ground
    private val headingInk = style.heading
    private val bodyInk = style.secondary
    private val errorInk = android.graphics.Color.parseColor(if (AppAppearance.isDark(context)) "#ED9FA7" else "#963E49")
    private val buttonFill = style.control
    private val buttonInk = style.onControl
    private val regular = Typeface.createFromAsset(activity.assets, "flutter_assets/assets/fonts/Geist-Regular.ttf")
    private val medium = Typeface.createFromAsset(activity.assets, "flutter_assets/assets/fonts/Geist-Medium.ttf")
    private val content = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
    private val column = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
    private val scroll = NativeEdgeFadeScrollView(context)
    private val actionDock = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
    private val first = SecretEditText(
        resources.getString(R.string.native_passphrase_field),
        resources.getString(R.string.native_passphrase_hint),
    ).apply { id = R.id.vault_native_passphrase_input }
    private val confirmation = SecretEditText(
        resources.getString(R.string.native_passphrase_confirmation_field),
        resources.getString(R.string.native_passphrase_confirmation_hint),
    ).apply { id = R.id.vault_native_passphrase_confirmation }
    private val status = NativeVizorText(context, VaultFoundationTokens.callout.copy(weight = 500)).apply {
        id = R.id.vault_native_passphrase_status
        textSize = 16f
        setTextColor(bodyInk)
        isSaveEnabled = false
        accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        visibility = View.GONE
    }
    private val statusSlot = FrameLayout(context).apply {
        minimumHeight = 0
        isSaveEnabled = false
        addView(status, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply { marginStart = dp(4) })
    }
    private val spaceWarning = LinearLayout(context).apply {
        tag = R.string.native_passphrase_space_warning
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.TOP
        setPadding(dp(4), 0, dp(4), 0)
        visibility = View.GONE
        isSaveEnabled = false
        val ink = style.warning
        addView(nativeVizorGlyph(context, NativeVizorGlyph.WARNING, ink).apply {
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        },
            LinearLayout.LayoutParams(dp(18), dp(18)).apply { topMargin = dp(1); marginEnd = dp(10) })
        addView(NativeVizorText(context, 16f, 22f).apply {
            text = resources.getString(R.string.native_passphrase_space_warning)
            textSize = 16f
            typeface = medium
            setTextColor(headingInk)
            includeFontPadding = false
            isSaveEnabled = false
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_NONE
        }, LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
    }
    private val submit = button(resources.getString(R.string.native_passphrase_open)) { submit() }.apply {
        id = R.id.vault_native_passphrase_open
    }
    private val cancel = nativeSecretWordClose(context,
        resources.getString(R.string.native_cancel), ground, headingInk,
        icon = R.drawable.vault_icon_back) { close() }.apply {
        id = R.id.vault_native_passphrase_cancel
        background = HiddenBackDrawable(context)
        setImageDrawable(null)
        elevation = if (AppAppearance.isDark(context)) 0f else dp(2).toFloat()
        stateListAnimator = null
    }
    private val header = FrameLayout(context).apply {
        setPadding(dp(10), 0, dp(10), 0)
        minimumHeight = dp(52)
        isSaveEnabled = false
        addView(NativeVizorText(context, VaultFoundationTokens.headline).apply {
            text = resources.getString(R.string.native_passphrase_title)
            setTextColor(headingInk)
            gravity = Gravity.CENTER
            isAccessibilityHeading = true
            isSaveEnabled = false
            maxLines = Int.MAX_VALUE; ellipsize = null
            breakStrategy = Layout.BREAK_STRATEGY_SIMPLE
            hyphenationFrequency = Layout.HYPHENATION_FREQUENCY_NONE
        }, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT, Gravity.CENTER).apply {
            marginStart = dp(48); marginEnd = dp(48); topMargin = dp(8); bottomMargin = dp(8)
        })
        addView(cancel, LayoutParams(dp(48), dp(48), Gravity.START or Gravity.CENTER_VERTICAL))
    }
    private val hiddenSiblings = mutableListOf<Pair<View, Int>>()
    private var closing = false
    private var accepted = false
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
        nativeVizorWindowStyle(this, activity)
        setOnApplyWindowInsetsListener { _, insets ->
            val bars = insets.getInsets(android.view.WindowInsets.Type.systemBars())
            val ime = insets.getInsets(android.view.WindowInsets.Type.ime())
            setPadding(bars.left, bars.top, bars.right, maxOf(bars.bottom, ime.bottom))
            actionDock.setPadding(dp(24), dp(4), dp(24),
                if (ime.bottom > bars.bottom) dp(16) else maxOf(dp(16) - bars.bottom, 0))
            insets
        }
        column.setPadding(dp(24), dp(16), dp(24), dp(16))
        scroll.isSaveEnabled = false
        scroll.isFillViewport = true
        scroll.addView(column, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        content.addView(header, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        content.addView(
            scroll,
            LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, 0, 1f),
        )
        actionDock.setPadding(dp(24), dp(4), dp(24), dp(16))
        content.addView(
            actionDock,
            LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT),
        )
        addView(content, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        column.addView(
            NativeVizorText(context, VaultFoundationTokens.body).apply {
                text = resources.getString(R.string.native_passphrase_body)
                gravity = Gravity.CENTER
                setTextColor(bodyInk)
                isSaveEnabled = false
                balancePublicCopy()
            },
            rowParams(0),
        )
        column.addView(inputCard(resources.getString(R.string.native_passphrase_field), first), rowParams(12))
        column.addView(inputCard(resources.getString(R.string.native_passphrase_confirmation_field), confirmation), rowParams(10))
        column.addView(statusSlot, rowParams(0))
        column.addView(spaceWarning, rowParams(18))
        column.addView(warningNotice(), rowParams(8))
        val fieldWatcher = object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) = Unit
            override fun afterTextChanged(s: Editable?) {
                updateSpaceWarning()
                updateSubmitEnabled()
            }
        }
        first.addTextChangedListener(fieldWatcher)
        confirmation.addTextChangedListener(fieldWatcher)
        actionDock.addView(submit, rowParams(0))
        updateSubmitEnabled()
    }

    private fun hasRequiredInput(): Boolean =
        first.editableText.isNotEmpty() && confirmation.editableText.isNotEmpty()

    private fun updateSpaceWarning() {
        val visible = !closing && !accepted && hasPassphraseSpaceWarning(first.editableText)
        val wasVisible = spaceWarning.visibility == View.VISIBLE
        spaceWarning.visibility = if (visible) View.VISIBLE else View.GONE
        if (visible && !wasVisible) {
            spaceWarning.announceForAccessibility(resources.getString(R.string.native_passphrase_space_warning))
        }
    }

    private fun updateSubmitEnabled() {
        submit.isEnabled = !closing && !accepted && hasRequiredInput()
    }

    fun present(parent: ViewGroup) {
        check(Looper.myLooper() == Looper.getMainLooper())
        repeat(parent.childCount) { index ->
            val child = parent.getChildAt(index)
            hiddenSiblings.add(child to child.importantForAccessibility)
            child.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        }
        parent.addView(this, ViewGroup.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        NativeEntryMotion.showContent(this)
        requestApplyInsets()
        requestFocus()
        coordinator.beginPassphrase(id) { result ->
            if (closing) return@beginPassphrase
            if (result.isSuccess) finish(Result.success(Unit), opened = true)
            else finish(Result.failure(result.exceptionOrNull() ?: VaultFailure(VaultFailureCode.NATIVE)))
        }
    }

    private fun submit() {
        if (closing || accepted) return
        if (!foreground()) {
            finish(Result.failure(VaultFailure(VaultFailureCode.INACTIVE)))
            return
        }
        if (!hasRequiredInput()) {
            showStatus(resources.getString(R.string.native_passphrase_required), error = true)
            first.requestFocus()
            first.post {
                if (!closing && !accepted && foreground() && first.isAttachedToWindow && first.isEnabled && first.isShown) {
                    activity.getSystemService(InputMethodManager::class.java)?.showSoftInput(first, InputMethodManager.SHOW_IMPLICIT)
                }
            }
            return
        }
        if (first.hasComposition() || confirmation.hasComposition()) {
            showStatus(resources.getString(R.string.native_passphrase_finish_typing), error = true)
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
                        showStatus(resources.getString(R.string.native_wallet_finishing_message))
                    }
                    AndroidPassphraseSubmitResult.MISMATCH ->
                        showStatus(resources.getString(R.string.native_passphrase_mismatch), error = true, prototypeMismatch = true)
                    AndroidPassphraseSubmitResult.RESOURCE_LIMIT ->
                        showStatus(resources.getString(R.string.native_passphrase_too_long), error = true)
                    AndroidPassphraseSubmitResult.INVALID_INPUT ->
                        showStatus(resources.getString(R.string.native_passphrase_invalid), error = true)
                    null -> if (result.isFailure && !closing) {
                        finish(Result.failure(result.exceptionOrNull() ?: VaultFailure(VaultFailureCode.NATIVE)))
                    }
                }
            }
        } catch (failure: AndroidPassphraseInputException) {
            showStatus(when (failure.reason) {
                AndroidPassphraseInputFailure.INVALID_INPUT ->
                    resources.getString(R.string.native_passphrase_invalid)
                AndroidPassphraseInputFailure.RESOURCE_LIMIT ->
                    resources.getString(R.string.native_passphrase_too_long)
            }, error = true)
        } finally {
            firstInput?.close()
            confirmationInput?.close()
            first.editableText.clear()
            confirmation.editableText.clear()
        }
    }

    private fun setFieldsVisible(visible: Boolean) {
        first.visibility = if (visible) View.VISIBLE else View.INVISIBLE
        confirmation.visibility = if (visible) View.VISIBLE else View.INVISIBLE
        submit.visibility = if (visible) View.VISIBLE else View.INVISIBLE
        if (!visible) spaceWarning.visibility = View.GONE
    }

    private fun showStatus(message: String, error: Boolean = false, prototypeMismatch: Boolean = false) {
        status.typeface = if (prototypeMismatch) medium else regular
        status.setLogicalTracking(if (prototypeMismatch) VaultFoundationTokens.callout.trackingSp else 0f)
        statusSlot.minimumHeight = if (prototypeMismatch) dp(34) else 0
        (status.layoutParams as LayoutParams).marginStart = if (prototypeMismatch) dp(4) else 0
        (statusSlot.layoutParams as LinearLayout.LayoutParams).topMargin = if (prototypeMismatch) 0 else dp(12)
        statusSlot.requestLayout()
        status.visibility = View.VISIBLE
        status.text = message
        status.setTextColor(if (error) errorInk else bodyInk)
        status.setPadding(0, 0, 0, 0)
        status.background = null
        status.lineBoxSp = if (prototypeMismatch) 22f else if (error) 20f else 21f
        status.compoundDrawablePadding = dp(8)
        status.setCompoundDrawablesRelative(if (error)
            nativeVizorGlyph(context, NativeVizorGlyph.WARNING, errorInk).drawable.apply { setBounds(0, 0, dp(18), dp(18)) }
            else null, null, null, null)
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
        NativeEntryMotion.cancel(this)
        updateSubmitEnabled()
        first.editableText.clear()
        confirmation.editableText.clear()
        column.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        actionDock.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        column.removeAllViews()
        actionDock.removeAllViews()
        header.removeAllViews()
        fun delivered(cleanup: Result<Unit>) {
            val outcome = if (cleanup.isFailure) Result.failure(VaultFailure(VaultFailureCode.STORAGE)) else result
            finished = cleanup
            val returnCover = NativeEntryMotion.installFlutterReturnCover(this)
            (parent as? ViewGroup)?.removeView(this)
            hiddenSiblings.forEach { (view, previous) -> view.importantForAccessibility = previous }
            hiddenSiblings.clear()
            NativeEntryMotion.revealFlutter(returnCover)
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
            textSize = 17f
            typeface = VaultFoundationTokens.body.typeface()
            letterSpacing = nativeLogicalTracking(context, -0.41f, textSize)
            setTextColor(headingInk)
            setHintTextColor(if (AppAppearance.isDark(context)) VaultFoundationTokens.Dark.inkTertiary
                else VaultFoundationTokens.Light.inkTertiary)
            backgroundTintList = null
            background = android.graphics.drawable.ColorDrawable(android.graphics.Color.TRANSPARENT)
            includeFontPadding = false
            val lineHeight = android.util.TypedValue.applyDimension(android.util.TypedValue.COMPLEX_UNIT_SP,
                24f, resources.displayMetrics)
            setLineSpacing((lineHeight - paint.fontSpacing).coerceAtLeast(0f), 1f)
            minHeight = kotlin.math.ceil(lineHeight).toInt() + dp(8)
            minimumHeight = 0
            minimumWidth = 0
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(4), 0, dp(4))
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

    private fun fieldLabel(value: String, field: EditText) = NativeVizorText(context, VaultFoundationTokens.footnote).apply {
        text = value
        setTextColor(bodyInk)
        isSaveEnabled = false
        labelFor = field.id
    }

    private fun inputCard(label: String, field: EditText) = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        minimumHeight = dp(72)
        setPadding(dp(16), dp(10), dp(8), dp(8))
        background = inputSurface()
        setAddStatesFromChildren(true)
        elevation = if (AppAppearance.isDark(context)) 0f else dp(2).toFloat()
        isSaveEnabled = false
        field.hint = null
        addView(fieldLabel(label, field), rowParams(0))
        addView(field, rowParams(0))
        addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(view: View) = Unit
            override fun onViewDetachedFromWindow(view: View) { view.background.jumpToCurrentState() }
        })
    }

    private fun warningNotice() = FrameLayout(context).apply {
        isSaveEnabled = false
        val dark = AppAppearance.isDark(context)
        val density = resources.displayMetrics.density
        val warn = if (dark) VaultFoundationTokens.Dark.warn else VaultFoundationTokens.Light.warn
        val onWarn = if (dark) VaultFoundationTokens.Dark.onWarn else VaultFoundationTokens.Light.onWarn
        addView(NativeDashedNotice(context, R.string.native_passphrase_typo_note,
            NativeVizorGlyph.WARNING_CIRCLE, android.graphics.Color.TRANSPARENT, View.NO_ID),
            LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        val backingSize = kotlin.math.round(24 * 0.62f * density).toInt()
        addView(View(context).apply {
            background = GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(onWarn) }
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
            translationY = 14 * density - backingSize / 2f
            isSaveEnabled = false
        }, LayoutParams(backingSize, backingSize, Gravity.TOP or Gravity.CENTER_HORIZONTAL))
        val glyphSize = kotlin.math.round(24 * 1.2f * density).toInt()
        addView(nativeVizorGlyph(context, NativeVizorGlyph.WARNING_CIRCLE, warn).apply {
            translationY = 14 * density - glyphSize / 2f
        }, LayoutParams(glyphSize, glyphSize, Gravity.TOP or Gravity.CENTER_HORIZONTAL))
    }

    private fun button(label: String, primary: Boolean = true, action: () -> Unit) = Button(context).apply {
        text = label
        textSize = 17f
        typeface = VaultFoundationTokens.headline.typeface()
        letterSpacing = nativeLogicalTracking(context, -0.41f, textSize)
        isAllCaps = false
        if (primary) setTextColor(nativeVizorPrimaryText(context)) else setTextColor(headingInk)
        backgroundTintList = null
        background = if (primary) nativeVizorPrimaryBackground(context) else nativeRecoveryControl(ground, headingInk, dp(NativeUiRadii.PILL).toFloat(), dp(2))
        stateListAnimator = null; elevation = 0f; translationZ = 0f
        minHeight = dp(54)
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

    private fun inputSurface() = HiddenInputSurfaceDrawable(context)

    private fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()
}

internal fun hasPassphraseSpaceWarning(value: CharSequence): Boolean {
    var offset = 0
    var previousSpace = false
    while (offset < value.length) {
        val codePoint = Character.codePointAt(value, offset)
        val space = Character.getType(codePoint) == Character.SPACE_SEPARATOR.toInt()
        if (space && (offset == 0 || previousSpace)) return true
        previousSpace = space
        offset += Character.charCount(codePoint)
    }
    return previousSpace
}

/** A public focus border observes the card's existing drawable state, never the secret editor. */
private class HiddenInputSurfaceDrawable(context: Context) : Drawable() {
    private val density = context.resources.displayMetrics.density
    private val style = NativeVizorStyle(context)
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private var focused = false
    private var borderColor = android.graphics.Color.TRANSPARENT
    private var drawableAlpha = 255
    private var animator: ValueAnimator? = null

    override fun isStateful() = true

    override fun onStateChange(state: IntArray): Boolean {
        val next = android.R.attr.state_enabled in state && android.R.attr.state_focused in state
        if (focused == next) return false
        focused = next
        animator?.cancel()
        val target = if (focused) style.heading else android.graphics.Color.TRANSPARENT
        if (!isVisible || !ValueAnimator.areAnimatorsEnabled()) {
            borderColor = target; invalidateSelf(); return true
        }
        animator = ValueAnimator.ofArgb(borderColor, target).apply {
            duration = VaultFoundationTokens.quickMillis
            interpolator = android.view.animation.PathInterpolator(0.23f, 1f, 0.32f, 1f)
            addUpdateListener {
                borderColor = it.animatedValue as Int
                invalidateSelf()
            }
            start()
        }
        return true
    }

    override fun draw(canvas: Canvas) {
        val rect = android.graphics.RectF(bounds)
        paint.style = Paint.Style.FILL
        paint.color = style.base; paint.alpha = drawableAlpha
        canvas.drawRoundRect(rect, 16 * density, 16 * density, paint)
        val stroke = 3 * density
        rect.inset(stroke / 2, stroke / 2)
        paint.style = Paint.Style.STROKE
        paint.strokeWidth = stroke
        paint.color = borderColor
        paint.alpha = android.graphics.Color.alpha(borderColor) * drawableAlpha / 255
        canvas.drawRoundRect(rect, 16 * density - stroke / 2, 16 * density - stroke / 2, paint)
    }

    override fun getOutline(outline: Outline) { outline.setRoundRect(bounds, 16 * density) }

    override fun jumpToCurrentState() {
        animator?.cancel(); animator = null
        borderColor = if (focused) style.heading else android.graphics.Color.TRANSPARENT
        invalidateSelf()
    }

    override fun setVisible(visible: Boolean, restart: Boolean): Boolean {
        if (!visible) jumpToCurrentState()
        return super.setVisible(visible, restart)
    }

    override fun setAlpha(alpha: Int) { drawableAlpha = alpha; invalidateSelf() }
    override fun setColorFilter(colorFilter: ColorFilter?) { paint.colorFilter = colorFilter; invalidateSelf() }
    override fun getOpacity() = PixelFormat.TRANSLUCENT
}

// Public Back artwork follows native drawable state; no touch dispatch is replaced.
private class HiddenBackDrawable(context: Context) : Drawable() {
    private val density = context.resources.displayMetrics.density
    private val style = NativeVizorStyle(context)
    private val sunken = if (AppAppearance.isDark(context)) VaultFoundationTokens.Dark.surfaceSunken
        else VaultFoundationTokens.Light.surfaceSunken
    private val icon = requireNotNull(context.getDrawable(R.drawable.vault_icon_back)).mutate().apply {
        setTint(style.heading)
    }
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val evaluator = ArgbEvaluator()
    private var phase = 0f
    private var pressed = false
    private var drawableAlpha = 255
    private var animator: ValueAnimator? = null

    override fun isStateful() = true

    override fun onStateChange(state: IntArray): Boolean {
        val next = android.R.attr.state_pressed in state && android.R.attr.state_enabled in state
        if (pressed == next) { invalidateSelf(); return true }
        pressed = next
        animator?.cancel()
        val target = if (pressed) 1f else 0f
        if (!isVisible || !ValueAnimator.areAnimatorsEnabled()) {
            phase = target; invalidateSelf(); (callback as? View)?.invalidateOutline(); return true
        }
        animator = ValueAnimator.ofFloat(phase, target).apply {
            duration = VaultFoundationTokens.pressMillis
            interpolator = android.view.animation.PathInterpolator(0.23f, 1f, 0.32f, 1f)
            addUpdateListener {
                phase = it.animatedValue as Float
                invalidateSelf()
                (callback as? View)?.invalidateOutline()
            }
            start()
        }
        return true
    }

    override fun draw(canvas: Canvas) {
        val cx = bounds.exactCenterX(); val cy = bounds.exactCenterY()
        val scale = if (ValueAnimator.areAnimatorsEnabled()) 1f - 0.08f * phase else 1f
        paint.style = Paint.Style.FILL
        paint.color = evaluator.evaluate(phase, style.base, sunken) as Int
        paint.alpha = drawableAlpha
        canvas.drawCircle(cx, cy, 20f * density * scale, paint)
        if (android.R.attr.state_focused in state) {
            paint.style = Paint.Style.STROKE; paint.strokeWidth = 2f * density
            paint.color = style.heading
            paint.alpha = drawableAlpha
            canvas.drawCircle(cx, cy, 19f * density * scale, paint)
        }
        val halfIcon = 10f * density * scale
        icon.setBounds((cx - halfIcon).toInt(), (cy - halfIcon).toInt(),
            (cx + halfIcon).toInt(), (cy + halfIcon).toInt())
        icon.draw(canvas)
    }

    override fun getOutline(outline: Outline) {
        val radius = 20f * density * (if (ValueAnimator.areAnimatorsEnabled()) 1f - 0.08f * phase else 1f)
        outline.setOval((bounds.exactCenterX() - radius).toInt(), (bounds.exactCenterY() - radius).toInt(),
            (bounds.exactCenterX() + radius).toInt(), (bounds.exactCenterY() + radius).toInt())
    }

    override fun jumpToCurrentState() {
        animator?.cancel(); animator = null
        phase = if (pressed) 1f else 0f
        invalidateSelf()
    }

    override fun setVisible(visible: Boolean, restart: Boolean): Boolean {
        if (!visible) jumpToCurrentState()
        return super.setVisible(visible, restart)
    }
    override fun setAlpha(alpha: Int) { drawableAlpha = alpha; icon.alpha = alpha; invalidateSelf() }
    override fun setColorFilter(colorFilter: ColorFilter?) {
        paint.colorFilter = colorFilter; icon.colorFilter = colorFilter; invalidateSelf()
    }
    override fun getOpacity() = PixelFormat.TRANSLUCENT
}
