package com.keplr.vizor.vault

import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Looper
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import java.lang.reflect.Proxy
import org.junit.Assert.*
import org.robolectric.Shadows.shadowOf

/** Component fixtures enter through the same native Set/Confirm and coordinator check as setup. */
internal class CheckedRecoverySetup : AutoCloseable {
    private val owner = AndroidVaultStorageGate().reserveOwner()
    private val grant = ByteArray(32) { 7 }
    var checks = 0
        private set
    var releases = 0
        private set
    private val scheduler = object : VaultScheduler {
        override fun now() = SystemClock.elapsedRealtime()
        override fun requireMain() = check(Looper.myLooper() == Looper.getMainLooper())
        override fun worker(body: () -> Unit) = body()
        override fun main(body: () -> Unit) = body()
        override fun timeout(milliseconds: Long, body: () -> Unit) = AutoCloseable {}
    }
    private val prepared = Proxy.newProxyInstance(VaultProtectedCreation::class.java.classLoader,
        arrayOf(VaultProtectedCreation::class.java)) { _, method, arguments ->
        when (method.name) {
            "authorizeSetupPIN" -> {
                (arguments!![0] as AndroidVaultLifetime).requireActive(arguments[1] as AndroidVaultLifetime.Ticket)
                checks++
                grant.copyOf()
            }
            "close" -> Unit
            else -> error("No storage publication in the recovery component fixture: ${method.name}")
        }
    } as VaultProtectedCreation
    private val store = Proxy.newProxyInstance(VaultProtectedStore::class.java.classLoader,
        arrayOf(VaultProtectedStore::class.java)) { _, method, arguments ->
        check(method.name == "prepareCreation")
        assertArrayEquals("123456".encodeToByteArray(), arguments!![1] as ByteArray)
        prepared
    } as VaultProtectedStore
    private val nativeAccess = Proxy.newProxyInstance(VaultNativeAccess::class.java.classLoader,
        arrayOf(VaultNativeAccess::class.java)) { _, method, _ ->
        check(method.name == "viewingInstallBegin")
        // Component layout/input checks deliberately stop before Rust publication.
        throw VaultFailure(VaultFailureCode.UNAVAILABLE)
    } as VaultNativeAccess
    val coordinator = AndroidVaultCoordinator({ exact -> check(exact === owner); store },
        AndroidRustAdmission(), scheduler,
        Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
            arrayOf(VaultNativeSessions::class.java)) { _, _, _ -> error("No protected read in component fixture") } as VaultNativeSessions,
        { owner }, {}, nativeAccess = nativeAccess, walletAuthorizationCancel = { token ->
            assertArrayEquals(grant, token)
            releases++
            true
        }).apply { resume() }

    fun present(overlay: AndroidRecoveryOverlay, parent: ViewGroup) {
        val before = checks
        overlay.present(parent)
        paint(parent)
        repeat(2) {
            val credential = descendants(parent).filterIsInstance<WalletPasscodeOverlay>().single()
            for (digit in "123456") {
                assertTrue(descendants(credential).filterIsInstance<Button>().single {
                    it.isEnabled && it.text.toString() == digit.toString()
                }.performClick())
                shadowOf(Looper.getMainLooper()).idle()
            }
            // Set/Confirm advances only after the submitted sixth dot is drawn.
            paint(parent)
        }
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(before + 1, checks)
        assertTrue(descendants(parent).none { it is WalletPasscodeOverlay })
    }
    private fun paint(parent: ViewGroup) {
        parent.measure(View.MeasureSpec.makeMeasureSpec(390, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(844, View.MeasureSpec.EXACTLY))
        parent.layout(0, 0, 390, 844)
        val bitmap = Bitmap.createBitmap(390, 844, Bitmap.Config.ARGB_8888)
        try { parent.draw(Canvas(bitmap)) } finally { bitmap.recycle() }
        shadowOf(Looper.getMainLooper()).idleFor(java.time.Duration.ofMillis(20))
    }
    override fun close() {
        try { assertEquals("Every checked setup grant must retire", checks, releases) }
        finally { owner.close(); grant.fill(0) }
    }
    private fun descendants(view: View): List<View> = listOf(view) + if (view is ViewGroup)
        (0 until view.childCount).flatMap { descendants(view.getChildAt(it)) } else emptyList()
}
