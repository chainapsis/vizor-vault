package com.keplr.vizor.vault

import android.app.Activity
import android.content.Context
import android.os.LocaleList
import java.io.File
import org.json.JSONArray
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
class AppLanguagePreferencesTest {
    private val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
    private val stored = activity.getSharedPreferences("vizor_app_appearance", Context.MODE_PRIVATE)

    @After fun followTheDeviceAgain() {
        stored.edit().clear().commit()
        AppLanguagePreferences.read(activity)
    }

    @Test fun deviceLanguagesResolveLikeFlutter() {
        val cases = JSONArray(File("../../../fixtures/app/language-resolution.json").readText())
        for (index in 0 until cases.length()) {
            val case = cases.getJSONObject(index)
            val tags = case.getJSONArray("preferred").join(",").replace("\"", "")
            assertEquals(tags, case.getString("language"),
                AppLanguage.resolve(LocaleList.forLanguageTags(tags)).locale.toLanguageTag())
        }
    }

    @Test fun aChoicePersistsAndOnlyKnownValuesAreAccepted() {
        assertEquals(AppLanguageChoice.SYSTEM, AppLanguagePreferences.read(activity))
        for (choice in AppLanguageChoice.entries) {
            assertEquals(choice, AppLanguagePreferences.write(activity, choice))
            assertEquals(choice.wire, stored.getString("language", null))
        }
        stored.edit().putString("language", "zh-Hant").commit()
        assertThrows(IllegalStateException::class.java) { AppLanguagePreferences.read(activity) }
    }

    @Test @Config(qualifiers = "ko-rKR") fun promptCopyFollowsTheAppNotTheDevice() {
        fun title() = AppLanguagePreferences.localized(activity).getString(R.string.native_biometric_title)
        AppLanguagePreferences.read(activity)
        assertEquals("Vizor Vault 인증", title())
        AppLanguagePreferences.write(activity, AppLanguageChoice.SIMPLIFIED_CHINESE)
        assertEquals("Vizor Vault 身份验证", title())
        AppLanguagePreferences.write(activity, AppLanguageChoice.ENGLISH)
        assertEquals("Authenticate with Vizor Vault", title())
    }

    @Test @Config(qualifiers = "zh-rTW") fun aTraditionalChineseDeviceGetsEnglishPromptCopy() {
        AppLanguagePreferences.read(activity)
        assertEquals("Authenticate with Vizor Vault",
            AppLanguagePreferences.localized(activity).getString(R.string.native_biometric_title))
    }
}
