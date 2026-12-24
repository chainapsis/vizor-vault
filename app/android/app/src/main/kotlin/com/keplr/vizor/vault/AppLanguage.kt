package com.keplr.vizor.vault

import android.content.Context
import android.content.res.Configuration
import android.os.LocaleList
import java.util.Locale

/** The person's stored choice. Its wire values match Dart's AppLanguageChoice. */
internal enum class AppLanguageChoice(val wire: String, val language: AppLanguage?) {
    SYSTEM("system", null),
    ENGLISH("en", AppLanguage.ENGLISH),
    KOREAN("ko", AppLanguage.KOREAN),
    SIMPLIFIED_CHINESE("zh-Hans", AppLanguage.SIMPLIFIED_CHINESE);

    companion object {
        fun parse(value: Any?): AppLanguageChoice? = entries.firstOrNull { it.wire == value }
    }
}

/** Resolves the same way as Dart's AppLanguage.resolve; both run the same cases. */
internal enum class AppLanguage(tag: String) {
    ENGLISH("en"), KOREAN("ko"), SIMPLIFIED_CHINESE("zh-Hans");

    val locale: Locale = Locale.forLanguageTag(tag)

    companion object {
        private val traditionalRegions = setOf("TW", "HK", "MO")

        /** Traditional Chinese is passed over, never shown Simplified text. */
        fun resolve(preferred: LocaleList): AppLanguage {
            for (index in 0 until preferred.size()) {
                val locale = preferred[index]
                when (locale.language) {
                    "en" -> return ENGLISH
                    "ko" -> return KOREAN
                    "zh" -> {
                        val simplified = if (locale.script.isEmpty()) locale.country !in traditionalRegions
                            else locale.script == "Hans"
                        if (simplified) return SIMPLIFIED_CHINESE
                    }
                }
            }
            return ENGLISH
        }
    }
}

/** Public installation preference, independent of vault custody and selection. */
internal object AppLanguagePreferences {
    private const val KEY = "language"
    // The last value read or written. The biometric prompt opens on the main
    // thread and must not wait for storage there.
    @Volatile private var snapshot: AppLanguageChoice? = null

    private fun preferences(context: Context) =
        context.getSharedPreferences("vizor_app_appearance", Context.MODE_PRIVATE)

    fun read(context: Context): AppLanguageChoice {
        val stored = preferences(context).all[KEY]
        val choice = if (stored == null) AppLanguageChoice.SYSTEM
            else AppLanguageChoice.parse(stored) ?: error("Invalid stored language")
        snapshot = choice
        return choice
    }

    fun write(context: Context, choice: AppLanguageChoice): AppLanguageChoice {
        val stored = preferences(context)
        val previous = stored.all[KEY]
        if (!stored.edit().putString(KEY, choice.wire).commit()) {
            // commit() publishes to memory before disk and can then fail.
            val rollback = stored.edit()
            if (previous is String) rollback.putString(KEY, previous) else rollback.remove(KEY)
            rollback.commit()
            throw IllegalStateException("Language persistence failed")
        }
        return read(context)
    }

    /**
     * Resources in the language the app is showing. Android's own locale may
     * differ, so `context.getString` alone would answer in the wrong one.
     */
    fun localized(context: Context): Context {
        val configuration = Configuration(context.resources.configuration)
        val language = (snapshot ?: AppLanguageChoice.SYSTEM).language ?: AppLanguage.resolve(configuration.locales)
        configuration.setLocales(LocaleList(language.locale))
        return context.createConfigurationContext(configuration)
    }
}
