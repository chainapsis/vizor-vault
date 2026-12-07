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
import android.widget.ProgressBar
import android.content.res.ColorStateList

internal class AndroidPassphraseOverlay(
    private val activity: Activity,
    val id: String,
    private val coordinator: AndroidVaultCoordinator,
    private val foreground: () -> Boolean,
    private var completion: ((Result<Unit>) -> Unit)?,
) : FrameLayout(AppAppearance.themedContext(activity)), AutoCloseable, NativeAppearanceSurface {
    private val style = NativeVizorStyle(context)
    private val ground get() = style.ground
    private val headingInk get() = style.heading
    private val bodyInk get() = style.secondary
    private val errorInk get() = style.error
    private val regular = VaultFoundationTokens.body.typeface()
    private val medium = VaultFoundationTokens.callout.copy(weight = 500).typeface()
    private val content = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
    private val column = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
    private val scroll = NativeEdgeFadeScrollView(context)
    private val actionDock = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
    private val headingLabels = mutableListOf<TextView>()
    private val bodyLabels = mutableListOf<TextView>()
    private val inputCards = mutableListOf<View>()
    private var statusIsError = false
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
    private val spaceWarningGlyph = nativeVizorGlyph(context, NativeVizorGlyph.WARNING, style.warning).apply {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }
    private val spaceWarning = LinearLayout(context).apply {
        tag = R.string.native_passphrase_space_warning
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.TOP
        setPadding(dp(4), 0, dp(4), 0)
        visibility = View.GONE
        isSaveEnabled = false
        addView(spaceWarningGlyph,
            LinearLayout.LayoutParams(dp(18), dp(18)).apply { topMargin = dp(1); marginEnd = dp(10) })
        addView(NativeVizorText(context, 16f, 22f).apply {
            text = resources.getString(R.string.native_passphrase_space_warning)
            textSize = 16f
            typeface = medium
            setTextColor(headingInk)
            includeFontPadding = false
            isSaveEnabled = false
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_NONE
        }.also { headingLabels += it }, LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
    }
    private val submit = button(resources.getString(R.string.native_passphrase_open)) { submit() }.apply {
        id = R.id.vault_native_passphrase_open
    }
    private val submitSpinner = ProgressBar(context, null, android.R.attr.progressBarStyleSmall).apply {
        isIndeterminate = true
        indeterminateTintList = ColorStateList.valueOf(submit.currentTextColor)
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        isSaveEnabled = false
        visibility = View.GONE
    }
    private val submitSlot = FrameLayout(context).apply {
        addView(submit, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        addView(submitSpinner, LayoutParams(dp(20), dp(20), Gravity.CENTER))
        submit.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ ->
            submitSpinner.translationX = -submit.paint.measureText(submit.text.toString()) / 2f - dp(14)
        }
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
        }.also { headingLabels += it }, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT, Gravity.CENTER).apply {
            marginStart = dp(48); marginEnd = dp(48); topMargin = dp(8); bottomMargin = dp(8)
        })
        addView(cancel, LayoutParams(dp(48), dp(48), Gravity.START or Gravity.CENTER_VERTICAL))
    }
    private val hiddenSiblings = mutableListOf<Pair<View, Int>>()
    private var closing = false
    private var detaching = false
    private var privateSurfaceReady = false
    internal val privacyReady get() = privateSurfaceReady && !closing && parent != null
    private var accepted = false
    private var finished: Result<Unit>? = null
    private val closeWaiters = mutableListOf<(Result<Unit>) -> Unit>()
    private var focusRevealPosted = false
    private val focusRevealTask = Runnable {
        focusRevealPosted = false
        revealFocusedCard()
    }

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
            requestFocusedCardReveal()
            insets
        }
        setWindowInsetsAnimationCallback(object : android.view.WindowInsetsAnimation.Callback(android.view.WindowInsetsAnimation.Callback.DISPATCH_MODE_CONTINUE_ON_SUBTREE) {
            override fun onProgress(insets: android.view.WindowInsets,
                runningAnimations: MutableList<android.view.WindowInsetsAnimation>): android.view.WindowInsets {
                requestFocusedCardReveal()
                return insets
            }
            override fun onEnd(animation: android.view.WindowInsetsAnimation) = requestFocusedCardReveal()
        })
        listOf(this, scroll, column, actionDock, header, first, confirmation, status, spaceWarning).forEach { view ->
            view.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> requestFocusedCardReveal() }
        }
        listOf(first, confirmation).forEach { field ->
            field.onFocusChangeListener = View.OnFocusChangeListener { _, focused ->
                if (focused) requestFocusedCardReveal()
            }
        }
        column.setPadding(dp(24), dp(16), dp(24), dp(40))
        scroll.isSaveEnabled = false
        scroll.isFillViewport = true
        scroll.overScrollMode = View.OVER_SCROLL_IF_CONTENT_SCROLLS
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
            }.also { bodyLabels += it },
            rowParams(0),
        )
        column.addView(inputCard(resources.getString(R.string.native_passphrase_label), first), rowParams(28))
        column.addView(inputCard(resources.getString(R.string.native_passphrase_confirmation_label), confirmation), rowParams(12))
        column.addView(statusSlot, rowParams(0))
        column.addView(spaceWarning, rowParams(18))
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
        actionDock.addView(submitSlot, rowParams(0))
        updateSubmitEnabled()
    }

    private fun requestFocusedCardReveal() {
        if (closing || accepted || focusRevealPosted || !isAttachedToWindow) return
        focusRevealPosted = true
        postOnAnimation(focusRevealTask)
    }

    private fun revealFocusedCard() {
        if (closing || accepted || !isAttachedToWindow || !isShown || !foreground() || !activity.hasWindowFocus()) return
        val owner = parent as? ViewGroup ?: return
        if (owner.getChildAt(owner.childCount - 1) !== this) return
        val field = listOf(first, confirmation).firstOrNull { it.hasFocus() && it.isEnabled } ?: return
        fun windowBounds(view: View): android.graphics.Rect {
            val location = IntArray(2)
            view.getLocationInWindow(location)
            return android.graphics.Rect(location[0], location[1], location[0] + view.width, location[1] + view.height)
        }
        if (!scroll.isLaidOut || scroll.height <= 0 || !actionDock.isLaidOut || !field.isLaidOut) return
        val viewport = windowBounds(scroll)
        val fade = if (scroll.isVerticalFadingEdgeEnabled) scroll.verticalFadingEdgeLength else 0
        viewport.top += scroll.paddingTop + fade
        viewport.bottom -= scroll.paddingBottom + fade
        val card = windowBounds(field.parent as View)
        val line = windowBounds(field).apply {
            val baseline = top + field.baseline
            top = baseline + field.paint.fontMetricsInt.ascent
            bottom = baseline + field.paint.fontMetricsInt.descent
        }
        var guidance: android.graphics.Rect? = null
        listOf(status, spaceWarning).filter { it.isShown && it.width > 0 && it.height > 0 }.forEach { view ->
            val bounds = windowBounds(view)
            if (guidance == null) guidance = bounds else guidance?.union(bounds)
        }
        // Reported docked IME insets already resize this viewport. A floating IME
        // with no inset has no reliable occlusion rectangle here; never invent one.
        val result = passphraseFocusReveal(card, line, viewport, windowBounds(actionDock).top,
            kotlin.math.ceil(12f * resources.displayMetrics.density).toInt(), guidance)
        // Immediate minimal scrolling also respects Reduce Motion. Native focus,
        // selection/composition and accessibility focus remain with the editor.
        if (result.scrollDelta != 0) scroll.scrollBy(0, result.scrollDelta)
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
        submit.isEnabled = !closing && !accepted && hasRequiredInput() &&
            matchingExtraWordInputs(first.editableText, confirmation.editableText)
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
        privateSurfaceReady = true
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
        if (!matchingExtraWordInputs(first.editableText, confirmation.editableText)) {
            showStatus(resources.getString(R.string.native_passphrase_mismatch), error = true, prototypeMismatch = true)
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
                        showFinishing()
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

    private fun showFinishing() {
        val fill = submit.background.current.mutate()
        val ink = submit.currentTextColor
        updateSubmitEnabled()
        first.isEnabled = false
        confirmation.isEnabled = false
        spaceWarning.visibility = View.GONE
        status.visibility = View.GONE
        submit.background = fill
        submit.setTextColor(ink)
        submit.setPadding(dp(40), submit.paddingTop, dp(12), submit.paddingBottom)
        submit.stateDescription = resources.getString(R.string.native_wallet_finishing_message)
        submitSpinner.visibility = View.VISIBLE
        activity.getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(first.windowToken, 0)
        submit.announceForAccessibility(submit.stateDescription)
    }

    private fun showStatus(message: String, error: Boolean = false, prototypeMismatch: Boolean = false) {
        statusIsError = error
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
        status.lineBoxSp = if (error) 22f else 21f
        status.compoundDrawablePadding = dp(8)
        status.setCompoundDrawablesRelative(if (error)
            nativeVizorGlyph(context, NativeVizorGlyph.WARNING, errorInk).drawable.apply { setBounds(0, 0, dp(18), dp(18)) }
            else null, null, null, null)
        requestFocusedCardReveal()
    }

    override fun close() = close(null)

    fun close(afterCleanup: ((Result<Unit>) -> Unit)?) {
        check(Looper.myLooper() == Looper.getMainLooper())
        finished?.let { afterCleanup?.invoke(it); return }
        afterCleanup?.let(closeWaiters::add)
        finish(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
    }

    override fun onWindowFocusChanged(hasWindowFocus: Boolean) {
        super.onWindowFocusChanged(hasWindowFocus)
        if (hasWindowFocus) requestFocusedCardReveal()
    }

    override fun onDetachedFromWindow() {
        detaching = true
        try { if (!closing) close() }
        finally { detaching = false; super.onDetachedFromWindow() }
    }

    private fun finish(result: Result<Unit>, opened: Boolean = false) {
        if (closing) return
        closing = true
        privateSurfaceReady = false
        removeCallbacks(focusRevealTask)
        focusRevealPosted = false
        submitSpinner.visibility = View.GONE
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
            if (detaching) {
                android.os.Handler(Looper.getMainLooper()).post { delivered(cleanup) }
                return
            }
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
    }.also { bodyLabels += it }

    private fun inputCard(label: String, field: EditText) = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        minimumHeight = dp(72)
        setPadding(dp(16), dp(10), dp(8), dp(8))
        background = inputSurface()
        setAddStatesFromChildren(true)
        elevation = if (AppAppearance.isDark(context)) 0f else dp(2).toFloat()
        isSaveEnabled = false
        addView(fieldLabel(label, field), rowParams(0))
        addView(field, rowParams(0))
        addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(view: View) = Unit
            override fun onViewDetachedFromWindow(view: View) { view.background.jumpToCurrentState() }
        })
    }.also { inputCards += it }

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

    override fun refreshNativeAppearance() {
        setBackgroundColor(ground)
        refreshNativeVizorWindowStyle(this, activity)
        headingLabels.forEach { it.setTextColor(headingInk) }
        bodyLabels.forEach { it.setTextColor(bodyInk) }
        spaceWarningGlyph.imageTintList = ColorStateList.valueOf(style.warning)
        status.setTextColor(if (statusIsError) errorInk else bodyInk)
        status.compoundDrawablesRelative.firstOrNull { it != null }?.setTint(
            if (statusIsError) errorInk else bodyInk,
        )
        for (field in listOf(first, confirmation)) {
            field.setTextColor(headingInk)
            field.setHintTextColor(if (AppAppearance.isDark(context)) VaultFoundationTokens.Dark.inkTertiary
                else VaultFoundationTokens.Light.inkTertiary)
        }
        inputCards.forEach {
            it.background = inputSurface()
            it.elevation = if (AppAppearance.isDark(context)) 0f else dp(2).toFloat()
        }
        submit.setTextColor(nativeVizorPrimaryText(context))
        submit.background = nativeVizorPrimaryBackground(context)
        submitSpinner.indeterminateTintList = ColorStateList.valueOf(submit.currentTextColor)
        cancel.background?.invalidateSelf()
        cancel.elevation = if (AppAppearance.isDark(context)) 0f else dp(2).toFloat()
        invalidate()
    }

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
private class HiddenBackDrawable(private val context: Context) : Drawable() {
    private val density = context.resources.displayMetrics.density
    private val style = NativeVizorStyle(context)
    private val sunken get() = if (AppAppearance.isDark(context)) VaultFoundationTokens.Dark.surfaceSunken
        else VaultFoundationTokens.Light.surfaceSunken
    private val icon = requireNotNull(context.getDrawable(R.drawable.vault_icon_back)).mutate()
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
        icon.setTint(style.heading)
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

/** Public geometry only; a short viewport never becomes a claimed full-card pass. */
internal data class PassphraseFocusReveal(val scrollDelta: Int, val fullCardFits: Boolean, val inputLineFits: Boolean)

internal fun passphraseFocusReveal(
    card: android.graphics.Rect,
    inputLine: android.graphics.Rect,
    viewport: android.graphics.Rect,
    dockTop: Int,
    clearance: Int,
    guidance: android.graphics.Rect? = null,
): PassphraseFocusReveal {
    val fullBottom = minOf(viewport.bottom, dockTop - clearance)
    val inputBottom = minOf(viewport.bottom, dockTop)
    val cardFits = fullBottom > viewport.top && card.height() <= fullBottom - viewport.top
    val lineFits = inputBottom > viewport.top && inputLine.height() <= inputBottom - viewport.top
    val target = android.graphics.Rect(if (cardFits) card else inputLine)
    if (cardFits && guidance != null) {
        val combined = android.graphics.Rect(card).apply { union(guidance) }
        if (combined.height() <= fullBottom - viewport.top) target.set(combined)
    }
    val bottom = if (cardFits) fullBottom else inputBottom
    val delta = when {
        bottom <= viewport.top -> 0
        target.height() > bottom - viewport.top -> target.bottom - bottom
        target.top < viewport.top -> target.top - viewport.top
        target.bottom > bottom -> target.bottom - bottom
        else -> 0
    }
    return PassphraseFocusReveal(delta, cardFits, lineFits)
}

/** Keep the native BIP39 NFKD equivalence contract; no secret String or Dart copy. */
internal fun matchingExtraWordInputs(first: CharSequence, confirmation: CharSequence): Boolean {
    if (first.isEmpty() || confirmation.isEmpty() ||
        first.length > DirectPassphraseInput.MAX_PLATFORM_UTF16_UNITS ||
        confirmation.length > DirectPassphraseInput.MAX_PLATFORM_UTF16_UNITS) return false
    if (first.length == confirmation.length) {
        var difference = 0
        for (index in first.indices) difference = difference or (first[index].code xor confirmation[index].code)
        if (difference == 0) return true
    }
    val left = ExtraWordComparisonBuffer()
    val right = ExtraWordComparisonBuffer()
    return try {
        val normalizer = android.icu.text.Normalizer2.getNFKDInstance()
        normalizer.normalize(first, left as Appendable)
        normalizer.normalize(confirmation, right as Appendable)
        left.matches(right)
    } catch (_: ExtraWordComparisonLimit) {
        false
    } finally {
        left.close(); right.close()
    }
}

private class ExtraWordComparisonLimit : RuntimeException()

/** A valid native normalized value is at most 1024 UTF8 bytes, hence at most 1024 UTF16 units. */
private class ExtraWordComparisonBuffer : Appendable, AutoCloseable {
    private val chars = CharArray(1024)
    private var length = 0
    override fun append(value: Char): Appendable {
        if (length == chars.size) throw ExtraWordComparisonLimit()
        chars[length++] = value
        return this
    }
    override fun append(value: CharSequence?): Appendable {
        val source = value ?: "null"
        return append(source, 0, source.length)
    }
    override fun append(value: CharSequence?, start: Int, end: Int): Appendable {
        val source = value ?: "null"
        for (index in start until end) append(source[index])
        return this
    }
    fun matches(other: ExtraWordComparisonBuffer): Boolean {
        if (length == 0 || length != other.length) return false
        var difference = 0
        for (index in 0 until length) difference = difference or (chars[index].code xor other.chars[index].code)
        return difference == 0
    }
    override fun close() { chars.fill('\u0000'); length = 0 }
}
