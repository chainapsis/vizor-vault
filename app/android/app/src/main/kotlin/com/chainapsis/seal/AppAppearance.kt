package com.chainapsis.seal

import android.app.Activity
import android.content.Context
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.view.ContextThemeWrapper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** Non-secret app presentation only; never opens storage custody or a native owner. */
internal object AppAppearance {
    const val PREFERENCES = "vault_ui"
    const val THEME_KEY = "vault_ui_theme"
    const val HOME_IMAGE_KEY = "vault_ui_home_art"

    enum class HomeImage(val wire: String) {
        LETTER("letter"), RONIN("ronin"), DRAGON("dragon"), WARDEN("warden"), SEER("seer"), CAMP("camp"), STAMP("stamp");

        companion object {
            fun parse(value: Any?): HomeImage? = entries.firstOrNull { it.wire == value }
        }
    }

    fun readHomeImage(context: Context): HomeImage {
        val values = context.applicationContext.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE).all
        if (!values.containsKey(HOME_IMAGE_KEY)) return HomeImage.LETTER
        return checkNotNull(HomeImage.parse(values[HOME_IMAGE_KEY])) { "Invalid home image preference" }
    }

    fun writeHomeImage(context: Context, homeImage: HomeImage): HomeImage {
        val saved = context.applicationContext.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
            .edit().putString(HOME_IMAGE_KEY, homeImage.wire).commit()
        check(saved) { "Home image preference could not be saved" }
        return readHomeImage(context).also {
            check(it == homeImage) { "Home image preference did not match" }
        }
    }

    private fun handleHomeImage(context: Context, call: MethodCall, result: MethodChannel.Result): Boolean {
        val writing = call.method == "vaultHomeImageWrite"
        val arguments = call.arguments as? Map<*, *>
        val keys = if (writing) setOf("version", "homeImage") else setOf("version")
        val requested = HomeImage.parse(arguments?.get("homeImage"))
        if (arguments?.keys != keys || arguments["version"] !is Int || arguments["version"] != 1 ||
            (writing && requested == null)) {
            result.error("invalid_argument", "Invalid home image request.", null)
            return true
        }
        try {
            val homeImage = if (writing) writeHomeImage(context, checkNotNull(requested)) else readHomeImage(context)
            result.success(mapOf("version" to 1, "homeImage" to homeImage.wire))
        } catch (_: Exception) {
            result.error("home_image_unavailable", "Home image could not be saved or checked.", null)
        }
        return true
    }

    enum class Theme(val wire: String) {
        SYSTEM("system"), LIGHT("light"), DARK("dark");

        companion object {
            fun parse(value: Any?): Theme? = entries.firstOrNull { it.wire == value }
        }
    }

    fun read(context: Context): Theme {
        val preferences = context.applicationContext.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
        return Theme.parse(preferences.all[THEME_KEY]) ?: Theme.SYSTEM
    }

    fun write(context: Context, theme: Theme) {
        val saved = context.applicationContext.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
            .edit().putString(THEME_KEY, theme.wire).commit()
        check(saved) { "Appearance preference could not be saved" }
    }

    fun isDark(context: Context, theme: Theme = read(context)): Boolean = when (theme) {
        Theme.SYSTEM -> context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
        Theme.LIGHT -> false
        Theme.DARK -> true
    }

    /** A view-scoped configuration: no Activity/global resource mutation or recreation. */
    fun themedContext(base: Context): Context {
        val theme = read(base)
        if (theme == Theme.SYSTEM) return base
        val dark = isDark(base, theme)
        val configuration = Configuration(base.resources.configuration).apply {
            uiMode = (uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or
                if (dark) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO
        }
        return ContextThemeWrapper(base.createConfigurationContext(configuration),
            if (dark) android.R.style.Theme_Material_NoActionBar else android.R.style.Theme_Material_Light_NoActionBar)
    }

    fun applyWindowBackground(activity: Activity) {
        activity.window.setBackgroundDrawable(ColorDrawable(Color.parseColor(
            if (isDark(activity)) "#1B1F1F" else "#F7F7F7")))
    }

    fun handle(activity: Activity, call: MethodCall, result: MethodChannel.Result): Boolean {
        // Home artwork never changes window appearance or opens a vault owner.
        if (call.method in setOf("vaultHomeImageRead", "vaultHomeImageWrite")) {
            return handleHomeImage(activity, call, result)
        }
        if (call.method !in setOf("appAppearanceRead", "appAppearanceWrite")) return false
        val arguments = call.arguments as? Map<*, *>
        val keys = if (call.method == "appAppearanceWrite") setOf("version", "theme") else setOf("version")
        val requested = Theme.parse(arguments?.get("theme"))
        if (arguments?.keys != keys || arguments["version"] !is Int || arguments["version"] != 1 ||
            (call.method == "appAppearanceWrite" && requested == null)) {
            result.error("invalid_argument", "Invalid appearance request.", null)
            return true
        }
        try {
            if (requested != null) write(activity, requested)
            applyWindowBackground(activity)
            result.success(mapOf("version" to 1, "theme" to read(activity).wire))
        } catch (_: Exception) {
            result.error("app_appearance_unavailable", "Appearance could not be saved or checked.", null)
        }
        return true
    }
}
