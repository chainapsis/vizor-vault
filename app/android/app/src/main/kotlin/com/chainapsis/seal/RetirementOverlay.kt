package com.chainapsis.seal

import android.app.Activity
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.CheckBox
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView

/// Native final intent. Flutter cannot check this box or invoke its final button.
internal class AndroidRetirementOverlay(
    private val activity: Activity,
    private var confirm: (() -> Unit)?,
    private var cancel: (() -> Unit)?,
) : FrameLayout(AppAppearance.themedContext(activity)) {
    private val dark = resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
    private val ground = Color.parseColor(if (dark) "#151B1D" else "#F8F7F3")
    private val ink = Color.parseColor(if (dark) "#F2F1EA" else "#1F2B2D")
    private val body = Color.parseColor(if (dark) "#C5CDCD" else "#425457")
    private val danger = Color.parseColor(if (dark) "#ED9FA7" else "#963E49")
    private val regular = Typeface.createFromAsset(activity.assets, "flutter_assets/assets/fonts/Geist-Regular.ttf")
    private val medium = Typeface.createFromAsset(activity.assets, "flutter_assets/assets/fonts/Geist-Medium.ttf")
    private val semibold = Typeface.createFromAsset(activity.assets, "flutter_assets/assets/fonts/Geist-SemiBold.ttf")
    private val column = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(24), dp(24), dp(24), dp(32)) }
    private val acknowledgment = CheckBox(context)
    private val primary = Button(context)
    private val cancelButton = Button(context)
    private val status = TextView(context)
    private val title = text(resources.getString(R.string.native_retirement_title), 28f, semibold, ink).apply {
        id = R.id.vault_native_retirement_title
        isAccessibilityHeading = true
    }
    private val hiddenSiblings = mutableListOf<Pair<View, Int>>()
    private var disabled = false
    private var authenticating = false
    private var detached = false

    init {
        id = R.id.vault_native_retirement_overlay
        isSaveEnabled = false; isSaveFromParentEnabled = false
        importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        importantForContentCapture = IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
        filterTouchesWhenObscured = true
        isClickable = true; isFocusableInTouchMode = true
        accessibilityPaneTitle = resources.getString(R.string.native_retirement_pane)
        setBackgroundColor(ground)
        setOnApplyWindowInsetsListener { _, insets ->
            val bars = insets.getInsets(android.view.WindowInsets.Type.systemBars())
            setPadding(bars.left, bars.top, bars.right, bars.bottom); insets
        }
        val scroll = ScrollView(context).apply { isFillViewport = true; isSaveEnabled = false
            addView(column, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)) }
        addView(scroll, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        column.addView(title)
        column.addView(text(resources.getString(R.string.native_retirement_body), 16f, regular, body), row(20))
        column.addView(text(resources.getString(R.string.native_retirement_exposure_warning), 16f, regular, body), row(16))
        column.addView(text(resources.getString(R.string.native_retirement_scope), 14f, regular, body), row(16))
        acknowledgment.apply {
            id = R.id.vault_native_retirement_acknowledge
            setText(R.string.native_retirement_acknowledgment)
            setTextColor(ink); typeface = regular; setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f)
            minHeight = dp(56); isSaveEnabled = false; filterTouchesWhenObscured = true
            buttonTintList = android.content.res.ColorStateList.valueOf(ink)
            setOnCheckedChangeListener { _, checked -> enablePrimary(checked && !disabled && !authenticating) }
        }
        column.addView(acknowledgment, row(28))
        primary.apply {
            id = R.id.vault_native_retirement_confirm
            setText(R.string.native_retirement_remove); isAllCaps = false; typeface = medium
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f); setTextColor(danger)
            minHeight = dp(56); isEnabled = false; alpha = 0.5f; filterTouchesWhenObscured = true
            backgroundTintList = null
            background = nativeRecoveryControl(ground, danger, dp(NativeUiRadii.PILL).toFloat(), dp(2), outline = danger)
            setOnClickListener { if (!disabled && !authenticating && acknowledgment.isChecked && isAttachedToWindow) confirm?.invoke() }
        }
        column.addView(primary, row(20))
        cancelButton.apply {
            id = R.id.vault_native_retirement_keep
            isAllCaps = false; typeface = medium
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f)
            minHeight = dp(56); filterTouchesWhenObscured = true
            backgroundTintList = null
            setOnClickListener { if (!disabled && !authenticating) cancel?.invoke() }
        }
        updateDismissPresentation(false)
        column.addView(cancelButton, row(12))
        status.apply {
            id = R.id.vault_native_retirement_status
            typeface = regular; setTextColor(body); setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
            setPadding(dp(12), dp(12), dp(12), dp(12))
            background = GradientDrawable().apply {
                setColor(Color.parseColor(if (dark) "#1D2527" else "#F0F1ED"))
                cornerRadius = dp(NativeUiRadii.SURFACE).toFloat()
            }
            visibility = View.GONE
        }
        column.addView(status, row(16))
    }

    fun present(parent: ViewGroup) {
        check(!detached && this.parent == null)
        repeat(parent.childCount) { index ->
            val child = parent.getChildAt(index)
            hiddenSiblings.add(child to child.importantForAccessibility)
            child.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        }
        parent.addView(this, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        requestApplyInsets(); requestFocus()
    }

    fun setAuthenticating(pending: Boolean) {
        if (disabled || detached) return
        authenticating = pending
        acknowledgment.isEnabled = !pending
        cancelButton.isEnabled = !pending
        updateDismissPresentation(pending)
        enablePrimary(!pending && acknowledgment.isChecked)
        status.visibility = View.VISIBLE
        status.setText(if (pending) R.string.native_retirement_unlock
            else R.string.native_retirement_not_completed)
    }

    fun disable() {
        disabled = true
        acknowledgment.isEnabled = false; primary.isEnabled = false; cancelButton.isEnabled = false
        enablePrimary(false)
        primary.setOnClickListener(null); cancelButton.setOnClickListener(null)
        updateDismissPresentation(true)
        title.setText(R.string.native_wallet_finishing_title)
        status.visibility = View.VISIBLE
        status.setText(R.string.native_wallet_finishing_message)
    }

    fun detach(): Result<Unit> = runCatching {
        disable()
        confirm = null; cancel = null
        (parent as? ViewGroup)?.removeView(this)
        check(parent == null)
        hiddenSiblings.forEach { (view, previous) -> view.importantForAccessibility = previous }
        hiddenSiblings.clear()
        detached = true
    }

    override fun onDetachedFromWindow() {
        if (!detached) cancel?.invoke()
        super.onDetachedFromWindow()
    }

    private fun updateDismissPresentation(busy: Boolean) {
        cancelButton.setText(if (busy) R.string.native_close else R.string.native_retirement_keep)
        val fill = if (busy) ground else Color.parseColor(if (dark) "#E7ECE8" else "#283334")
        val ink = if (busy) body else Color.parseColor(if (dark) "#151B1D" else "#F8F7F3")
        cancelButton.setTextColor(ink)
        cancelButton.background = nativeRecoveryControl(fill, ink, dp(NativeUiRadii.PILL).toFloat(), dp(2))
    }

    private fun text(value: String, size: Float, font: Typeface, color: Int) = TextView(context).apply {
        text = value; setTextSize(TypedValue.COMPLEX_UNIT_SP, size); typeface = font; setTextColor(color)
        gravity = Gravity.START; isSaveEnabled = false
    }
    private fun row(top: Int) = LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply { topMargin = dp(top) }
    private fun enablePrimary(enabled: Boolean) {
        primary.isEnabled = enabled
        primary.alpha = if (enabled) 1f else 0.5f
    }
    private fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()
}
