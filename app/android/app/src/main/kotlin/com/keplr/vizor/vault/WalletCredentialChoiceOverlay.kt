package com.keplr.vizor.vault

import android.app.Activity
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.FrameLayout
import android.widget.ImageButton
import android.widget.LinearLayout
import android.widget.Switch

internal class WalletCredentialChoiceOverlay(
    private val activity: Activity,
    private val setup: Boolean,
    private val selected: (WalletCredentialMethod, Boolean) -> Unit,
    private val cancelled: () -> Unit,
) : FrameLayout(AppAppearance.themedContext(activity)), AutoCloseable {
    private val style = NativeVizorStyle(context)
    private val dark = AppAppearance.isDark(context)
    private val surface = if (dark) VaultFoundationTokens.Dark.surface else VaultFoundationTokens.Light.surface
    private val sunken = if (dark) VaultFoundationTokens.Dark.surfaceSunken else VaultFoundationTokens.Light.surfaceSunken
    private val tertiary = if (dark) VaultFoundationTokens.Dark.inkTertiary else VaultFoundationTokens.Light.inkTertiary
    private val canvasColor = if (dark) VaultFoundationTokens.Dark.canvas else VaultFoundationTokens.Light.canvas
    private val hiddenSiblings = mutableListOf<Pair<View, Int>>()
    private var active = true
    private var method = WalletCredentialMethod.PIN
    private var useBiometrics = false
    private val biometricAvailability = if (setup) AndroidVaultBiometrics.setupAvailability(activity)
        else AndroidVaultBiometrics.Availability.UNAVAILABLE
    private val biometricAvailable = biometricAvailability == AndroidVaultBiometrics.Availability.AVAILABLE
    private val contentWidth = dp(minOf(420, resources.configuration.screenWidthDp - 48))
    private lateinit var close: ImageButton
    private lateinit var pinChoice: ChoiceCard
    private lateinit var passwordChoice: ChoiceCard

    init {
        isSaveEnabled = false
        filterTouchesWhenObscured = true
        setBackgroundColor(canvasColor)
        nativeVizorWindowStyle(this, activity)
        val column = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(0, 0, 0, dp(16))
        }
        close = nativeSecretWordClose(
            context, resources.getString(R.string.native_cancel), canvasColor, style.heading,
            icon = R.drawable.vault_icon_back,
        ) { close() }.also(::nativeCredentialBack)
        val headerTitle = if (setup) null else NativeVizorText(context, VaultFoundationTokens.headline).apply {
            text = "Unlock method"; gravity = Gravity.CENTER; setTextColor(style.heading)
        }
        val header = NativeVizorHeader(context, headerTitle, close, leading = true).apply {
            minimumHeight = dp(52)
            setPadding(dp(10), 0, dp(10), 0)
            if (setup) addView(
                NativeSetupProgress(context, NativeSetupProgress.Step.LOCK).apply {
                    update(SetupProgressModel.unlockMethod)
                }, LayoutParams(dp(148), dp(44), Gravity.CENTER),
            )
        }
        column.addView(header, LinearLayout.LayoutParams(-1, -2))

        val body = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(dp(24), 0, dp(24), 0)
        }
        body.addView(NativeVizorText(context, VaultFoundationTokens.title).apply {
            text = if (setup) "How do you want to unlock Vizor Vault?" else "Choose how to unlock"
            gravity = Gravity.CENTER
            setTextColor(style.heading)
            isAccessibilityHeading = true
        }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(16) })

        pinChoice = ChoiceCard("6-digit PIN", "Fast to enter · 1 PIN per vault", "\ue0bc") {
            chooseCard(WalletCredentialMethod.PIN)
        }
        passwordChoice = ChoiceCard("Password", "Letters, numbers and symbols.", "\uf042") {
            chooseCard(WalletCredentialMethod.PASSWORD)
        }
        body.addView(pinChoice, LinearLayout.LayoutParams(contentWidth, -2).apply { topMargin = dp(28) })
        body.addView(passwordChoice, LinearLayout.LayoutParams(contentWidth, -2).apply { topMargin = dp(10) })

        if (setup && biometricAvailability != AndroidVaultBiometrics.Availability.NO_HARDWARE) {
            body.addView(NativeVizorText(context, VaultFoundationTokens.callout).apply {
                text = "Extra security"
                setTextColor(style.secondary)
                gravity = Gravity.START
            }, LinearLayout.LayoutParams(contentWidth, -2).apply { topMargin = dp(28); bottomMargin = dp(8) })
            val biometricRow = LinearLayout(context).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(dp(18), dp(14), dp(12), dp(14))
                background = GradientDrawable().apply {
                    cornerRadius = dp(24).toFloat()
                    setColor(surface)
                }
            }
            val copy = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
            copy.addView(NativeVizorText(context, VaultFoundationTokens.headline).apply {
                text = AndroidVaultBiometrics.displayName(activity)
                setTextColor(if (biometricAvailable) style.heading else tertiary)
            })
            copy.addView(NativeVizorText(context, VaultFoundationTokens.callout).apply {
                text = if (biometricAvailable)
                    "An extra check after your PIN or password. Your PIN or password still opens the vault."
                else resources.getString(when (biometricAvailability) {
                    AndroidVaultBiometrics.Availability.NOT_ENROLLED -> R.string.native_biometric_not_enrolled
                    else -> R.string.native_biometric_unavailable
                })
                setTextColor(style.secondary)
            }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(2) })
            biometricRow.addView(copy, LinearLayout.LayoutParams(0, -2, 1f))
            biometricRow.addView(Switch(context).apply {
                isEnabled = biometricAvailable
                isChecked = false
                contentDescription = "Use ${AndroidVaultBiometrics.displayName(activity)}"
                setOnCheckedChangeListener { _, checked -> useBiometrics = checked }
            }, LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(8) })
            biometricRow.elevation = if (dark) 0f else dp(2).toFloat()
            body.addView(biometricRow, LinearLayout.LayoutParams(contentWidth, -2))
            if (biometricAvailability == AndroidVaultBiometrics.Availability.NOT_ENROLLED) {
                body.addView(Button(context).apply {
                    text = resources.getString(R.string.native_biometric_set_up)
                    isAllCaps = false
                    setTextColor(style.heading)
                    background = nativeRecoveryControl(sunken, style.heading, dp(22).toFloat(), dp(2))
                    setOnClickListener {
                        val intent = android.content.Intent(android.provider.Settings.ACTION_BIOMETRIC_ENROLL)
                            .putExtra(android.provider.Settings.EXTRA_BIOMETRIC_AUTHENTICATORS_ALLOWED,
                                android.hardware.biometrics.BiometricManager.Authenticators.BIOMETRIC_STRONG)
                        try { activity.startActivity(intent) }
                        catch (_: android.content.ActivityNotFoundException) { isEnabled = false }
                    }
                }, LinearLayout.LayoutParams(contentWidth, dp(48)).apply { topMargin = dp(8) })
            }
        }

        val next = Button(context).apply {
            id = R.id.vault_native_recovery_primary
            text = resources.getString(R.string.native_recovery_continue)
            textSize = VaultFoundationTokens.headline.sizeSp
            typeface = VaultFoundationTokens.headline.typeface()
            isAllCaps = false
            setTextColor(nativeVizorPrimaryText(context))
            background = nativeVizorPrimaryBackground(context)
            setOnClickListener { finishSelection() }
        }
        updateChoices()
        column.addView(NativeEdgeFadeScrollView(context).apply {
            isFillViewport = true
            isSaveEnabled = false
            addView(body, LayoutParams(-1, -2))
        }, LinearLayout.LayoutParams(-1, 0, 1f))
        column.addView(next, LinearLayout.LayoutParams(contentWidth, dp(54)).apply { topMargin = dp(12) })
        addView(column, LayoutParams(-1, -1, Gravity.CENTER_HORIZONTAL))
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

    private fun chooseCard(next: WalletCredentialMethod) {
        if (!active) return
        method = next
        updateChoices()
    }

    private fun updateChoices() {
        pinChoice.chosen = method == WalletCredentialMethod.PIN
        passwordChoice.chosen = method == WalletCredentialMethod.PASSWORD
    }

    private fun finishSelection() {
        if (!active) return
        val choice = method
        val biometrics = setup && biometricAvailable && useBiometrics
        dismiss()
        selected(choice, biometrics)
    }

    override fun close() {
        if (!active) return
        dismiss()
        cancelled()
    }

    private fun dismiss() {
        active = false
        visibility = INVISIBLE
        (parent as? ViewGroup)?.removeView(this)
        hiddenSiblings.forEach { (view, importance) -> view.importantForAccessibility = importance }
        hiddenSiblings.clear()
    }

    private inner class ChoiceCard(
        title: String,
        detail: String,
        symbol: String,
        selectedAction: () -> Unit,
    ) : LinearLayout(context) {
        private val radio = RadioDot(context)
        var chosen: Boolean = false
            set(value) {
                field = value
                background = nativeRecoveryControl(
                    surface, if (value) style.heading else Color.TRANSPARENT,
                    dp(24).toFloat(), dp(3),
                    outline = style.heading.takeIf { value }, outlineWidth = dp(3),
                )
                radio.checked = value
                isSelected = value
            }

        init {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(100)
            setPadding(dp(16), dp(14), dp(16), dp(14))
            elevation = if (dark) 0f else dp(2).toFloat()
            isClickable = true
            isFocusable = true
            contentDescription = "$title. $detail"
            setOnClickListener { selectedAction() }
            addView(NativeVizorText(context, VaultFoundationTokens.headline).apply {
                text = symbol
                typeface = android.graphics.Typeface.createFromAsset(
                    context.assets, "flutter_assets/assets/fonts/material-symbols/MaterialSymbolsRounded.ttf")
                gravity = Gravity.CENTER
                setTextColor(style.heading)
                background = GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(sunken) }
            }, LayoutParams(dp(42), dp(42)))
            addView(LinearLayout(context).apply {
                orientation = VERTICAL
                addView(NativeVizorText(context, VaultFoundationTokens.headline).apply {
                    text = title; setTextColor(style.heading)
                })
                addView(NativeVizorText(context, VaultFoundationTokens.callout).apply {
                    text = detail; setTextColor(style.secondary)
                }, LayoutParams(-1, -2).apply { topMargin = dp(2) })
            }, LayoutParams(0, -2, 1f).apply { marginStart = dp(14); marginEnd = dp(12) })
            addView(radio, LayoutParams(dp(24), dp(24)))
        }
    }

    private class RadioDot(context: android.content.Context) : View(context) {
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val style = NativeVizorStyle(context)
        var checked = false
            set(value) { field = value; invalidate() }
        override fun onDraw(canvas: Canvas) {
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = dp(if (checked) 7 else 2).toFloat()
            paint.color = if (checked) style.heading else style.secondary
            canvas.drawCircle(width / 2f, height / 2f,
                (minOf(width, height) - paint.strokeWidth) / 2f, paint)
        }
        private fun dp(value: Int) = (value * resources.displayMetrics.density + .5f).toInt()
    }

    private fun dp(value: Int) = (value * resources.displayMetrics.density + .5f).toInt()
}
