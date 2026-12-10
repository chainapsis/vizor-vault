package com.keplr.vizor.vault

import android.content.Context

internal fun nativeSecretWordClose(context: Context, label: String, ground: Int, ink: Int,
                                   icon: Int = R.drawable.vault_icon_close, close: () -> Unit): android.widget.ImageButton {
    val density = context.resources.displayMetrics.density
    fun dp(value: Int) = (value * density).toInt()
    return android.widget.ImageButton(context).apply {
        id = R.id.vault_native_phrase_close
        contentDescription = label
        isSaveEnabled = false
        filterTouchesWhenObscured = true
        setPadding(dp(11), dp(11), dp(11), dp(11))
        backgroundTintList = null; imageTintList = null
        background = nativeRecoveryControl(android.graphics.Color.TRANSPARENT, ink, dp(NativeUiRadii.PILL).toFloat(), dp(2))
        setImageDrawable(object : android.graphics.drawable.InsetDrawable(
            requireNotNull(context.getDrawable(icon)).mutate(), 0) {
            override fun getIntrinsicWidth() = dp(22)
            override fun getIntrinsicHeight() = dp(22)
        })
        imageTintList = android.content.res.ColorStateList.valueOf(ink)
        setOnClickListener { close() }
    }
}
