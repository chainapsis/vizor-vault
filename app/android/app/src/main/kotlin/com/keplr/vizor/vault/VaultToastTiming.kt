package com.keplr.vizor.vault

import android.view.accessibility.AccessibilityManager

internal object VaultToastTiming {
    private const val BASE_MILLISECONDS = 4_000

    fun reply(
        arguments: Any?,
        recommendedTimeout: (Int, Int) -> Int,
    ): Map<String, Int>? {
        if (!PresentationRequest.read(arguments)) return null
        val milliseconds = recommendedTimeout(
            BASE_MILLISECONDS,
            AccessibilityManager.FLAG_CONTENT_TEXT or AccessibilityManager.FLAG_CONTENT_ICONS,
        )
        return mapOf("version" to 1, "milliseconds" to maxOf(BASE_MILLISECONDS, milliseconds))
    }
}
