package com.chainapsis.seal

import android.content.ComponentName
import android.content.Intent
import android.net.Uri
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.loader.FlutterLoader
import org.junit.After
import org.junit.Before
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class MainActivityLaunchTest {
    @Before fun installManifestLoader() {
        val loader = object : FlutterLoader() {
            override fun findAppBundlePath(): String = "manifest_selected_assets"
        }
        FlutterInjector.reset()
        FlutterInjector.setInstance(FlutterInjector.Builder().setFlutterLoader(loader).build())
    }
    @After fun resetInjector() { FlutterInjector.reset() }
    @Test fun externalExtrasCannotSelectTheEngineEntrypointRouteOrWindow() {
        val intent = Intent(Intent.ACTION_RUN, Uri.parse("file:///untrusted/assets"))
            .putExtra("cached_engine_id", "missing-engine")
            .putExtra("cached_engine_group_id", "foreign-group")
            .putExtra("background_mode", "not-an-enum")
            .putExtra("dart_entrypoint", "foreignEntrypoint")
            .putExtra("dart_entrypoint_args", 42)
            .putExtra("route", "/external-route")
            .putExtra("destroy_engine_with_activity", false)
            .putExtra("enable_state_restoration", false)
            .putExtra("trace-startup", true)
        val activity = Robolectric.buildActivity(MainActivity::class.java, intent).get()
        assertNull(activity.getCachedEngineId())
        assertNull(activity.getCachedEngineGroupId())
        assertEquals("main", activity.getDartEntrypointFunctionName())
        assertNull(activity.getDartEntrypointLibraryUri())
        assertNull(activity.getDartEntrypointArgs())
        assertEquals("manifest_selected_assets", activity.getAppBundlePath())
        assertEquals("/", activity.getInitialRoute())
        assertEquals("opaque", activity.getBackgroundMode().name)
        assertEquals(0, activity.getFlutterShellArgs().toArray().size)
        assertFalse(activity.shouldHandleDeeplinking())
        assertTrue(activity.shouldDestroyEngineWithHost())
        assertTrue(activity.shouldRestoreAndSaveState())
    }

    @Test fun forwardedLauncherIntentHasNoExternalUriExtrasOrForeignFlags() {
        val component = ComponentName("com.chainapsis.seal", MainActivity::class.java.name)
        val forwarded = vaultLauncherIntent(component)
        assertEquals(component, forwarded.component)
        assertEquals(Intent.ACTION_MAIN, forwarded.action)
        assertEquals(setOf(Intent.CATEGORY_LAUNCHER), forwarded.categories)
        assertNull(forwarded.data)
        assertNull(forwarded.extras)
        assertNull(forwarded.clipData)
        assertEquals(0, forwarded.flags)
    }
}
