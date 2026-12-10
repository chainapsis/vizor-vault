package com.keplr.vizor.vault

import android.content.res.ColorStateList
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.graphics.drawable.StateListDrawable

internal const val SECRET_INPUT_PRIVATE_IME_OPTIONS =
    "com.android.inputmethod.latin.noMicrophoneKey,com.google.android.inputmethod.latin.noMicrophoneKey"

internal fun nativeRecoveryControl(fill: Int, ink: Int, radius: Float, focusWidth: Int,
                                   outline: Int? = null, outlineWidth: Int = maxOf(1, focusWidth / 2),
                                   rippleAlpha: Int = 0x33): RippleDrawable {
    fun surface(focused: Boolean) = GradientDrawable().apply {
        setColor(fill); cornerRadius = radius
        if (focused || outline != null) setStroke(if (focused) focusWidth else outlineWidth, if (focused) ink else outline ?: ink)
    }
    val states = StateListDrawable().apply {
        addState(intArrayOf(android.R.attr.state_enabled, android.R.attr.state_focused), surface(true))
        addState(intArrayOf(), surface(false))
    }
    val mask = GradientDrawable().apply { setColor(android.graphics.Color.WHITE); cornerRadius = radius }
    return RippleDrawable(ColorStateList.valueOf((ink and 0x00ffffff) or (rippleAlpha shl 24)), states, mask)
}
