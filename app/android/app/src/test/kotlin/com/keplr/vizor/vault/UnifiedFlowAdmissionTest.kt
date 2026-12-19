package com.keplr.vizor.vault

import java.lang.reflect.Modifier
import java.util.Collections
import java.util.IdentityHashMap
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.Implementation
import org.robolectric.annotation.Implements
import org.robolectric.util.ReflectionHelpers

/** X1: the process-lived lifecycle driver must not hold an Activity's admission lock. */
@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35], shadows = [UnifiedAdoptNativeBridge::class])
class UnifiedFlowAdmissionTest {
    @Test fun olderActivityAdoptsUnderItsOwnLockAndDriverKeepsNoActivity() {
        UnifiedAdoptNativeBridge.__staticInitializer__()
        val firstController = testMainActivityController()
        val secondController = testMainActivityController()
        val first = firstController.get()
        val second = secondController.get()
        val shared = AndroidLifecycleDriver({ true }, RoundScheduler()) { _, _, _, _ -> LifecycleResult() }
        first.lifecycleDriver = shared
        second.lifecycleDriver = shared
        val firstNative = unifiedNative(first)
        val secondNative = unifiedNative(second)
        firstNative.adoptRound(11L)
        assertEquals("The older Activity adopts under its own admission lock", 1L, first.rustAdmission.ticket())
        assertEquals("The newer Activity's admission lock stays untouched", 0L, second.rustAdmission.ticket())
        secondNative.adoptRound(12L)
        assertEquals(1L, first.rustAdmission.ticket())
        assertEquals(1L, second.rustAdmission.ticket())
        assertFalse("The shared driver must not reference an Activity", referencesActivity(shared))
        firstController.pause().stop().destroy()
        secondController.pause().stop().destroy()
        assertFalse("Destroy leaves no Activity inside the shared driver", referencesActivity(shared))
    }

    private fun unifiedNative(activity: MainActivity): UnifiedFlowNative {
        val coordinator = activity.unifiedScans
        return AndroidUnifiedScanCoordinator::class.java.getDeclaredField("native")
            .apply { isAccessible = true }.get(coordinator) as UnifiedFlowNative
    }

    private fun referencesActivity(root: Any): Boolean {
        val seen = Collections.newSetFromMap(IdentityHashMap<Any, Boolean>())
        fun visit(value: Any?): Boolean {
            if (value == null) return false
            if (value is MainActivity) return true
            val type = value.javaClass
            if (type.isPrimitive || type.isArray || type.isEnum || value is String || value is Number ||
                value is Boolean || value is Class<*> || type.name.startsWith("java.") ||
                type.name.startsWith("kotlin.")) return false
            if (!seen.add(value)) return false
            if (value is Collection<*>) return value.any(::visit)
            if (value is Map<*, *>) return value.any { visit(it.key) || visit(it.value) }
            var current: Class<*>? = type
            while (current != null && current != Any::class.java) {
                for (field in current.declaredFields) {
                    if (Modifier.isStatic(field.modifiers)) continue
                    field.isAccessible = true
                    val found = try { visit(field.get(value)) } catch (_: Throwable) { false }
                    if (found) return true
                }
                current = current.superclass
            }
            return false
        }
        return visit(root)
    }
}

/** Robolectric boundary for the per-Activity admission test; no JNI is loaded. */
@Implements(value = NativeBridge::class, isInAndroidSdk = false)
class UnifiedAdoptNativeBridge {
    @Implementation fun unifiedScanAdoptRound(ticket: Long): ByteArray? {
        adopted += ticket
        return null
    }

    companion object {
        val adopted = mutableListOf<Long>()

        @JvmStatic @Implementation fun __staticInitializer__() {
            val constructor = NativeBridge::class.java.getDeclaredConstructor().apply { isAccessible = true }
            ReflectionHelpers.setStaticField(NativeBridge::class.java, "INSTANCE", constructor.newInstance())
        }
    }
}
