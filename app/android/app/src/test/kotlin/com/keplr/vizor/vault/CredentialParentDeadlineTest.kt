package com.keplr.vizor.vault

import android.os.Looper
import android.os.SystemClock
import java.time.Duration
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.LooperMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
@LooperMode(LooperMode.Mode.PAUSED)
class CredentialParentDeadlineTest {
    @Test fun confirmRewindWithoutReentryCannotLeaveAParentGrantPastItsOriginalDeadline() {
        var childAttached = true
        var released = 0
        val lifetime = CredentialParentDeadline({
            assertFalse(childAttached)
            released++
        })
        lifetime.retain(SystemClock.elapsedRealtime() + 1_000)
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(900))
        childAttached = false
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(100))
        assertEquals(1, released)
        lifetime.close()
    }

    @Test fun childReattachmentCannotRenewTheNativeParentsAcceptedDeadline() {
        var released = 0
        val lifetime = CredentialParentDeadline({ released++ })
        val original = SystemClock.elapsedRealtime() + 1_000
        lifetime.retain(original)
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(900))
        lifetime.retain(original)
        val failure = assertThrows(VaultFailure::class.java) { lifetime.retain(original + 1_000) }
        assertEquals(VaultFailureCode.EXPIRED, failure.code)
        assertEquals(original, lifetime.value)
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(100))
        assertEquals(1, released)
        assertEquals(VaultFailureCode.EXPIRED,
            assertThrows(VaultFailure::class.java) { lifetime.retain(original) }.code)
        lifetime.close()
    }

    @Test fun settledParentRemovesItsTimerAndCannotAdmitAReplacementGrant() {
        var released = 0
        val lifetime = CredentialParentDeadline({ released++ })
        lifetime.retain(SystemClock.elapsedRealtime() + 1_000)
        lifetime.close()
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofSeconds(2))
        assertEquals(0, released)
        assertEquals(VaultFailureCode.CANCELLED, assertThrows(VaultFailure::class.java) {
            lifetime.retain(SystemClock.elapsedRealtime() + 1_000)
        }.code)
    }
}
