package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

class QrLifetimeTest {
    @Test fun `native lifetime tags are strict`() {
        assertEquals(AndroidQrLifetime.Timed(1_100), AndroidQrLifetime.capture(1, 100, 1_000))
        assertSame(AndroidQrLifetime.Untimed, AndroidQrLifetime.capture(2, 0, 1_000))
        assertNull(AndroidQrLifetime.capture(0, 100, 1_000))
        assertNull(AndroidQrLifetime.capture(1, 0, 1_000))
        assertNull(AndroidQrLifetime.capture(2, 1, 1_000))
    }

    @Test fun `untimed presentation still bounds protected actions`() {
        assertNull(AndroidQrLifetime.Untimed.remainingMilliseconds(1_000))
        assertEquals(121_000L, AndroidQrLifetime.Untimed.protectedActionDeadline(1_000))
        assertEquals(mapOf("kind" to "untimed"), AndroidQrLifetime.Untimed.channelValue(1_000))
    }

    @Test fun `timed observations never extend the captured deadline`() {
        val original = AndroidQrLifetime.Timed(11_000)
        assertEquals(
            AndroidQrLifetime.Timed(10_000),
            original.tightened(AndroidQrLifetime.TIMED_TAG, 8_000, 2_000),
        )
        assertNull(original.tightened(AndroidQrLifetime.UNTIMED_TAG, 0, 2_000))
        assertEquals(11_000L, original.protectedActionDeadline(2_000))
    }

    @Test fun `expiry between adoption and publication waits for exact cleanup`() {
        var now = 999L
        val adopted = AndroidQrLifetime.Timed(1_000)
        assertNotNull(adopted.channelValue(now))
        now = 1_000
        var cleanup: ((Result<Unit>) -> Unit)? = null
        var published = false
        var failure: VaultFailureCode? = null
        publishQrWithLifetime(adopted, { now }, { cleanup = it }, { published = true }, { failure = it })
        assertFalse(published)
        assertNull(failure)
        assertNotNull(cleanup)
        cleanup!!(Result.success(Unit))
        assertEquals(VaultFailureCode.EXPIRED, failure)
        assertFalse(published)
    }

    @Test fun `expiry cleanup uncertainty blocks instead of publishing or reporting clean expiry`() {
        var failure: VaultFailureCode? = null
        publishQrWithLifetime(AndroidQrLifetime.Timed(1_000), { 1_000 },
            { it(Result.failure(VaultFailure(VaultFailureCode.STORAGE))) },
            { fail("An expired response cannot be published") }, { failure = it })
        assertEquals(VaultFailureCode.STORAGE, failure)
    }
}
