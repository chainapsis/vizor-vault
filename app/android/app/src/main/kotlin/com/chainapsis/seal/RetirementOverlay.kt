package com.chainapsis.seal

import android.app.Activity
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.ProgressBar

/// Native final intent. Flutter cannot check this box or invoke its final button.
internal class AndroidRetirementOverlay(
    private val activity: Activity,
    private var confirm: (() -> Unit)?,
    private var cancel: (() -> Unit)?,
) : FrameLayout(AppAppearance.themedContext(activity)) {
    private val style = NativeVizorStyle(context)
    private val ground = style.ground
    private val ink = style.heading
    private val body = style.secondary
    private val regular = Typeface.createFromAsset(activity.assets, "flutter_assets/assets/fonts/Geist-Regular.ttf")
    private val medium = Typeface.createFromAsset(activity.assets, "flutter_assets/assets/fonts/Geist-Medium.ttf")
    private val content = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
    private val column = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(16), dp(8), dp(16), dp(16)) }
    private val dock = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(16), dp(16), dp(16), dp(16)) }
    private val acknowledgment = NativeVizorCheckbox(context)
    private val primary = Button(context)
    private val cancelButton = nativeSecretWordClose(context,
        resources.getString(R.string.native_retirement_keep), ground, ink) {
        if (!disabled && !authenticating) cancel?.invoke()
    }.apply { id = R.id.vault_native_retirement_keep }
    private val spinner = ProgressBar(context, null, android.R.attr.progressBarStyleSmall).apply {
        isIndeterminate = true; visibility = View.GONE
        indeterminateTintList = android.content.res.ColorStateList.valueOf(Color.WHITE)
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    }
    private val status = NativeVizorText(context, 14f, 21f)
    private val title = NativeVizorTitle(context, 28f, NativeVizorTitleRole.STATUS).apply {
        text = resources.getString(R.string.native_retirement_title); typeface = style.title; setTextColor(ink)
        isSaveEnabled = false; setLineSpacing(0f, 1.2f)
        id = R.id.vault_native_retirement_title
        isAccessibilityHeading = true
        gravity = Gravity.CENTER; fontFeatureSettings = "lnum"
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
        nativeVizorWindowStyle(this, activity)
        setOnApplyWindowInsetsListener { _, insets ->
            val bars = insets.getInsets(android.view.WindowInsets.Type.systemBars())
            setPadding(bars.left, bars.top, bars.right, bars.bottom); insets
        }
        val scroll = NativeEdgeFadeScrollView(context, style.ground).apply { isFillViewport = true; isSaveEnabled = false
            addView(column, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)) }
        content.addView(NativeVizorHeader(context, null, cancelButton).apply { setPadding(dp(16), 0, dp(16), 0) },
            LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        content.addView(scroll, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, 0, 1f))
        content.addView(dock, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        addView(content, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        val hero = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER_HORIZONTAL
            setPadding(dp(8), 0, dp(8), 0) }
        hero.addView(nativeVizorGlyph(context, NativeVizorGlyph.TRASH, style.plum, circled = true),
            LinearLayout.LayoutParams(dp(64), dp(64)).apply { bottomMargin = dp(16) })
        hero.addView(title)
        hero.addView(text(resources.getString(R.string.native_retirement_body), 16f, regular, body).apply {
            gravity = Gravity.CENTER
        }, row(16))
        column.addView(hero)
        val notice = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL; background = surface()
            setPadding(dp(16), 0, dp(16), 0) }
        notice.addView(noticeRow(R.string.native_retirement_exposure_warning, NativeVizorGlyph.WARNING, style.warning, ink, medium))
        notice.addView(View(context).apply { setBackgroundColor(style.raised) },
            LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, dp(1)))
        notice.addView(noticeRow(R.string.native_retirement_scope, NativeVizorGlyph.INFO, body, body, regular))
        column.addView(notice, row(20))
        acknowledgment.apply {
            id = R.id.vault_native_retirement_acknowledge
            setText(R.string.native_retirement_acknowledgment)
            setTextColor(ink); typeface = regular; setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            minHeight = dp(56); isSaveEnabled = false; filterTouchesWhenObscured = true
            gravity = Gravity.CENTER_VERTICAL or Gravity.START
            background = surface(); setPadding(dp(16), dp(16), dp(16), dp(16))
            setOnCheckedChangeListener { _, checked -> enablePrimary(checked && !disabled && !authenticating) }
        }
        column.addView(acknowledgment, row(20))
        primary.apply {
            id = R.id.vault_native_retirement_confirm
            setText(R.string.native_retirement_remove); isAllCaps = false; typeface = medium
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f); setTextColor(style.onPlum)
            minHeight = dp(56); minimumWidth = 0; isEnabled = false; alpha = 0.4f; filterTouchesWhenObscured = true
            setPadding(dp(12), dp(12), dp(12), dp(12))
            backgroundTintList = null
            background = nativeRecoveryControl(style.plum, style.onPlum, dp(NativeUiRadii.PILL).toFloat(), dp(2))
            stateListAnimator = null; elevation = 0f; translationZ = 0f
            setOnClickListener { if (!disabled && !authenticating && acknowledgment.isChecked && isAttachedToWindow) confirm?.invoke() }
        }
        val primaryContainer = FrameLayout(context)
        primaryContainer.addView(primary, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        primaryContainer.addView(spinner, LayoutParams(dp(18), dp(18), Gravity.START or Gravity.CENTER_VERTICAL).apply {
            marginStart = dp(24)
        })
        dock.addView(primaryContainer)
        updateDismissPresentation(false)
        status.apply {
            id = R.id.vault_native_retirement_status
            typeface = regular; setTextColor(body); setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
            gravity = Gravity.CENTER
            visibility = View.GONE
        }
        dock.addView(status, row(8))
    }

    fun present(parent: ViewGroup) {
        check(!detached && this.parent == null)
        repeat(parent.childCount) { index ->
            val child = parent.getChildAt(index)
            hiddenSiblings.add(child to child.importantForAccessibility)
            child.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        }
        parent.addView(this, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        NativeEntryMotion.showContent(this)
        requestApplyInsets(); requestFocus()
    }

    fun setAuthenticating(pending: Boolean) {
        if (disabled || detached) return
        authenticating = pending
        acknowledgment.isEnabled = !pending
        acknowledgment.alpha = if (pending) 0.55f else 1f
        cancelButton.isEnabled = !pending
        updateDismissPresentation(pending)
        enablePrimary(!pending && acknowledgment.isChecked)
        status.visibility = View.VISIBLE
        status.setText(if (pending) R.string.native_retirement_unlock
            else R.string.native_retirement_not_completed)
    }

    fun disable() {
        disabled = true
        acknowledgment.isEnabled = false; acknowledgment.alpha = 0.55f; primary.isEnabled = false; cancelButton.isEnabled = false
        enablePrimary(false)
        primary.setOnClickListener(null); cancelButton.setOnClickListener(null)
        updateDismissPresentation(true)
        title.setText(R.string.native_wallet_finishing_title)
        status.visibility = View.VISIBLE
        status.setText(R.string.native_wallet_finishing_message)
    }

    fun detach(): Result<Unit> = runCatching {
        NativeEntryMotion.cancel(this)
        disable()
        confirm = null; cancel = null
        val returnCover = NativeEntryMotion.installFlutterReturnCover(this)
        (parent as? ViewGroup)?.removeView(this)
        check(parent == null)
        hiddenSiblings.forEach { (view, previous) -> view.importantForAccessibility = previous }
        hiddenSiblings.clear()
        detached = true
        NativeEntryMotion.revealFlutter(returnCover)
    }

    override fun onDetachedFromWindow() {
        if (!detached) cancel?.invoke()
        super.onDetachedFromWindow()
    }

    private fun updateDismissPresentation(busy: Boolean) {
        cancelButton.contentDescription = resources.getString(if (busy) R.string.native_close else R.string.native_retirement_keep)
        cancelButton.imageAlpha = if (busy) 128 else 255
        spinner.visibility = if (busy) View.VISIBLE else View.GONE
        primary.setPadding(dp(if (busy) 48 else 12), dp(12), dp(12), dp(12))
    }

    private fun text(value: String, size: Float, font: Typeface, color: Int) = NativeVizorText(context, if (size == 16f) 15f else size, if (size == 14f) 21f else 22f).apply {
        text = value; typeface = font; setTextColor(color)
        gravity = Gravity.START; isSaveEnabled = false
    }
    private fun row(top: Int) = LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply { topMargin = dp(top) }
    private fun enablePrimary(enabled: Boolean) {
        primary.isEnabled = enabled
        val fill = if (acknowledgment.isChecked) Color.parseColor("#772E89") else style.plum
        val ink = if (acknowledgment.isChecked) Color.WHITE else style.onPlum
        primary.background = nativeRecoveryControl(fill, ink, dp(NativeUiRadii.PILL).toFloat(), dp(2))
        primary.setTextColor(ink)
        primary.alpha = if (authenticating || disabled) 0.85f else if (enabled) 1f else 0.4f
    }
    private fun surface() = GradientDrawable().apply { setColor(style.base); cornerRadius = dp(16).toFloat() }
    private fun noticeRow(message: Int, glyph: NativeVizorGlyph, glyphInk: Int, textInk: Int, font: Typeface) =
        LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL; setPadding(0, dp(14), 0, dp(14))
            addView(nativeVizorGlyph(context, glyph, glyphInk), LinearLayout.LayoutParams(dp(18), dp(18)).apply { marginEnd = dp(10) })
            addView(text(resources.getString(message), 14f, font, textInk).apply { lineBoxSp = 20f }, LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
        }
    private fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()
}
