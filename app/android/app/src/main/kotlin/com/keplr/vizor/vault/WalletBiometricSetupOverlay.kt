package com.keplr.vizor.vault

import android.app.Activity
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout

internal class WalletBiometricSetupOverlay(
    activity: Activity,
    method: WalletCredentialMethod,
    private val completed: (Boolean) -> Unit,
) : FrameLayout(AppAppearance.themedContext(activity)), AutoCloseable {
    private val style = NativeVizorStyle(context)
    private val dark = AppAppearance.isDark(context)
    private val canvas = if (dark) VaultFoundationTokens.Dark.canvas else VaultFoundationTokens.Light.canvas
    private val accent = if (dark) VaultFoundationTokens.Dark.accent else VaultFoundationTokens.Light.accent
    private val accentSoft = if (dark) VaultFoundationTokens.Dark.accentSoft else VaultFoundationTokens.Light.accentSoft
    private val hiddenSiblings = mutableListOf<Pair<View, Int>>()
    private var active = true
    private val contentWidth = dp(minOf(420, resources.configuration.screenWidthDp - 40))

    init {
        setBackgroundColor(canvas)
        nativeVizorWindowStyle(this, activity)
        val column = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(dp(20), 0, dp(20), dp(24))
        }
        val progress = NativeSetupProgress(context, NativeSetupProgress.Step.LOCK).apply {
            update(SetupProgressModel.biometrics)
        }
        val back = nativeSecretWordClose(context, "Back", canvas, style.heading) { finish(false) }.apply {
            setImageResource(R.drawable.vault_icon_back)
        }
        column.addView(NativeVizorHeader(context, null, back, leading = true).apply {
            minimumHeight = dp(52)
            addView(progress, LayoutParams(dp(148), dp(44), Gravity.CENTER))
        }, LinearLayout.LayoutParams(-1, -2))
        val body = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
        }
        body.addView(NativeVizorText(context, 48f, 56f).apply {
            text = "\ue90d"
            typeface = android.graphics.Typeface.createFromAsset(
                context.assets, "flutter_assets/assets/fonts/material-symbols/MaterialSymbolsRounded.ttf")
            gravity = Gravity.CENTER
            setTextColor(accent)
            background = GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(accentSoft) }
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        }, LinearLayout.LayoutParams(dp(96), dp(96)).apply { topMargin = dp(48) })
        val name = AndroidVaultBiometrics.displayName(activity)
        val secret = if (method == WalletCredentialMethod.PIN) "PIN" else "password"
        body.addView(NativeVizorText(context, VaultFoundationTokens.title).apply {
            text = "Use $name\nafter your $secret?"
            gravity = Gravity.CENTER
            setTextColor(style.heading)
            isAccessibilityHeading = true
        }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(28) })
        body.addView(NativeVizorText(context, VaultFoundationTokens.body).apply {
            text = "App check only.\nYou can turn it off in Settings."
            gravity = Gravity.CENTER
            setTextColor(style.secondary)
        }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(12) })
        column.addView(NativeEdgeFadeScrollView(context).apply {
            isFillViewport = true
            isSaveEnabled = false
            addView(body, LayoutParams(-1, -2))
        }, LinearLayout.LayoutParams(-1, 0, 1f))
        column.addView(action("Use $name", true, true),
            LinearLayout.LayoutParams(contentWidth, dp(54)).apply { topMargin = dp(12) })
        column.addView(action("Not now", false, false),
            LinearLayout.LayoutParams(contentWidth, dp(48)).apply { topMargin = dp(10) })
        addView(column, LayoutParams(-1, -1, Gravity.CENTER_HORIZONTAL))
        setOnApplyWindowInsetsListener { _, insets ->
            val bars = insets.getInsets(android.view.WindowInsets.Type.systemBars())
            setPadding(bars.left, bars.top, bars.right, bars.bottom)
            insets
        }
    }

    private fun action(label: String, primary: Boolean, result: Boolean) = Button(context).apply {
        text = label
        isAllCaps = false
        if (primary) {
            setTextColor(nativeVizorPrimaryText(context)); background = nativeVizorPrimaryBackground(context)
        } else {
            setTextColor(style.heading); background = Color.TRANSPARENT.toDrawable()
        }
        setOnClickListener { finish(result) }
    }

    fun present(parent: ViewGroup) {
        repeat(parent.childCount) {
            parent.getChildAt(it).let { child ->
                hiddenSiblings += child to child.importantForAccessibility
                child.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            }
        }
        parent.addView(this, ViewGroup.LayoutParams(-1, -1))
        NativeEntryMotion.showContent(this)
    }

    override fun close() = finish(false)

    private fun finish(enabled: Boolean) {
        if (!active) return
        active = false
        (parent as? ViewGroup)?.removeView(this)
        hiddenSiblings.forEach { (view, importance) -> view.importantForAccessibility = importance }
        hiddenSiblings.clear()
        completed(enabled)
    }

    private fun Int.toDrawable() = android.graphics.drawable.ColorDrawable(this)
    private fun dp(value: Int) = (value * resources.displayMetrics.density + .5f).toInt()
}

internal class WalletBiometricConfirmationOverlay(
    activity: Activity,
    enabling: Boolean,
    private val completed: (Boolean) -> Unit,
) : FrameLayout(AppAppearance.themedContext(activity)), AutoCloseable {
    private val style = NativeVizorStyle(context)
    private val canvas = if (AppAppearance.isDark(context)) VaultFoundationTokens.Dark.canvas
        else VaultFoundationTokens.Light.canvas
    private val hiddenSiblings = mutableListOf<Pair<View, Int>>()
    private var active = true
    private val contentWidth = dp(minOf(420, resources.configuration.screenWidthDp - 40))

    init {
        setBackgroundColor(canvas)
        nativeVizorWindowStyle(this, activity)
        val body = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(dp(20), dp(52), dp(20), dp(24))
        }
        body.addView(NativeVizorText(context, VaultFoundationTokens.title).apply {
            text = if (enabling) "Turn on biometrics?" else "Turn off biometrics?"
            gravity = Gravity.CENTER
            setTextColor(style.heading)
            isAccessibilityHeading = true
        }, LinearLayout.LayoutParams(-1, -2))
        body.addView(NativeVizorText(context, VaultFoundationTokens.body).apply {
            text = if (enabling)
                "Your fingerprint or face will be required after your PIN or password."
            else "Your PIN or password will remain required."
            gravity = Gravity.CENTER
            maxWidth = dp(380)
            setTextColor(style.secondary)
        }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(12) })
        fun action(label: String, primary: Boolean, confirmed: Boolean) = Button(context).apply {
            text = label
            isAllCaps = false
            if (primary) {
                setTextColor(nativeVizorPrimaryText(context)); background = nativeVizorPrimaryBackground(context)
            } else {
                setTextColor(style.heading)
                background = nativeRecoveryControl(Color.TRANSPARENT, style.secondary, dp(22).toFloat(), dp(1))
            }
            setOnClickListener { finish(confirmed) }
        }
        body.addView(action(if (enabling) "Turn on" else "Turn off", true, true),
            LinearLayout.LayoutParams(contentWidth, -2).apply { topMargin = dp(36) })
        body.addView(action("Cancel", false, false),
            LinearLayout.LayoutParams(contentWidth, -2).apply { topMargin = dp(12) })
        addView(NativeEdgeFadeScrollView(context).apply {
            isFillViewport = true
            isSaveEnabled = false
            addView(body, LayoutParams(-1, -2))
        }, LayoutParams(-1, -1))
        setOnApplyWindowInsetsListener { _, insets ->
            val bars = insets.getInsets(android.view.WindowInsets.Type.systemBars())
            setPadding(bars.left, bars.top, bars.right, bars.bottom)
            insets
        }
    }

    fun present(parent: ViewGroup) {
        repeat(parent.childCount) {
            parent.getChildAt(it).let { child ->
                hiddenSiblings += child to child.importantForAccessibility
                child.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            }
        }
        parent.addView(this, ViewGroup.LayoutParams(-1, -1))
        NativeEntryMotion.showContent(this)
    }

    override fun close() = finish(false)
    private fun finish(confirmed: Boolean) {
        if (!active) return
        active = false
        (parent as? ViewGroup)?.removeView(this)
        hiddenSiblings.forEach { (view, importance) -> view.importantForAccessibility = importance }
        hiddenSiblings.clear()
        completed(confirmed)
    }
    private fun dp(value: Int) = (value * resources.displayMetrics.density + .5f).toInt()
}
