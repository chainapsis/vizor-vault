package com.chainapsis.seal

import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Rect
import android.view.View
import android.widget.FrameLayout
import androidx.camera.view.PreviewView
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.reflect.Proxy
import java.nio.ByteBuffer
import javax.crypto.Cipher
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Production MethodCall handlers in a host Activity; no engine, device, JNI or auth prompt is started. */
@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class MainActivityUnifiedClosureTest {
    private class Reply(val loseDelivery: Boolean = false) : MethodChannel.Result {
        var value: Any? = null
        var error: String? = null
        override fun success(result: Any?) {
            if (loseDelivery) throw IllegalStateException("synthetic channel delivery loss")
            value = result
        }
        override fun error(code: String, message: String?, details: Any?) { error = code }
        override fun notImplemented() = fail("Unexpected method")
    }

    private class Fixture(val ready: Boolean = true, val address: Boolean = false) {
        val id = "ab".repeat(32)
        val alias = "cd".repeat(32)
        val scheduler = RoundScheduler()
        val gate = AndroidVaultStorageGate()
        val owner = gate.reserveOwner()
        val cameras = CameraAdmissionRegistry()
        val native = RoundNativeFake().apply { lifetimeKind = 2; remaining = 0 }
        val protected = RoundProtectedFake(native)
        val admissionGate = AndroidRustAdmission()
        val vault = AndroidVaultCoordinator({ error("No protected store access") }, admissionGate,
            object : VaultAuthenticator {
                override fun authenticate(cipher: Cipher, reason: VaultAuthReason, success: (Cipher?) -> Unit,
                    failure: (VaultFailureCode) -> Unit): AutoCloseable = error("No authentication")
            }, scheduler, Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                arrayOf(VaultNativeSessions::class.java)) { _, _, _ -> error("No protected native session") } as VaultNativeSessions,
            { owner }, {})
        var addressCancels = 0
        val addresses = AndroidVaultAddressScan(vault, scheduler, { true }, { cameras.hasOwner },
            { error("Do not restart address scan") }, { addressClassification(category = 4) },
            { error("Adopted address cannot reopen a camera") }, {},
            { addressCancels++; 0 }, { field(activity, "addressPrivacyId", it) }, { 2 })
        val rounds = AndroidSigningRoundAdapter(scheduler, native, protected, { true },
            { cameras.beginScan(it, CameraPurpose.SHARED_SPEND) }, { cameras.clearHandle(it)?.invoke() }, {}, native::decode)
        val shared = AndroidSharedSpendCoordinator(scheduler, DirectSharedSpendNative, protected, { true },
            { cameras.beginScan(it, CameraPurpose.SHARED_SPEND) }, { cameras.clearHandle(it)?.invoke() }, {})
        val activity = Robolectric.buildActivity(MainActivity::class.java).get()
        val imageRoot = FrameLayout(activity)
        val imageCopies = mutableListOf<FrozenPreviewImage>()
        val frozen = AndroidFrozenPreviewHandoff(scheduler, { imageRoot }, { if (it == id && owner.isCurrent) owner else null },
            { false }, { _, _ -> error("No handoff timeout") }, { _, _ ->
                FrozenPreviewImage(Bitmap.createBitmap(16, 16, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.RED) },
                    Matrix(), Rect(0, 0, 16, 16)).also { imageCopies += it }
            })
        private val scopeKind = MainActivity::class.java.declaredClasses.single { it.simpleName == "ScopeKind" }
        private val scopeType = MainActivity::class.java.declaredClasses.single { it.simpleName == "NativeScope" }
        private fun kind(name: String) = checkNotNull(scopeKind.enumConstants).single { (it as Enum<*>).name == name }
        private val scope = scopeType.declaredConstructors.single().apply { isAccessible = true }
            .newInstance(kind("UNIFIED"), id, owner)
        var neutralCancels = 0
        var targetCancels = 0
        var targetHidden = 0
        var physicalStop: ((Result<CameraStopEvidence>) -> Unit)? = null
        val coordinator = AndroidUnifiedScanCoordinator(scheduler, object : UnifiedScanNative {
            override fun begin() = ByteBuffer.allocate(44).putInt(0).put(ByteArray(32) { 9 }).putInt(2).putInt(0).array()
            override fun classifyAddress(address: ByteArray) = if (this@Fixture.address)
                addressClassification() else addressClassification(category = 4)
            override fun selectedNetwork() = 2
            override fun adoptAddress(neutral: ByteArray, address: ByteArray): ByteArray = ByteBuffer.allocate(44)
                .putInt(0).put(ByteArray(32) { 2 }).putInt(2).putInt(0).array()
            override fun adoptRound(neutral: ByteArray, fragment: ByteArray) = ByteBuffer.allocate(56)
                .putInt(if (ready) 0 else 4).put(native.scan).putInt(1).putInt(if (ready) 1 else 2)
                .putInt(2).putInt(0).putInt(if (ready) 3 else 1).array()
            override fun cancel(neutral: ByteArray): Int { neutralCancels++; return 0 }
        }, object : UnifiedScanTarget {
            override fun address(id: String, lease: AndroidQrLifetimeLease, address: ByteArray,
                stop: UnifiedStoppedTransfer, network: Int)
                = addresses.adoptCandidate(id, lease, address, stop, network).map { adopted ->
                    mapOf("version" to 1, "id" to id, "handle" to adopted.handle,
                        "lifetime" to adopted.lifetime.channelValue(scheduler.now()))
                }
            override fun request(id: String, round: UnifiedRoundAdoption, stop: UnifiedStoppedTransfer, activate: Boolean)
                = shared.adoptUnifiedRound(id, round, stop, activate).map { adopted ->
                    mapOf("version" to 1, "id" to id, "handle" to adopted.handle, "phase" to "scanning",
                        "lifetime" to adopted.lifetime.channelValue(scheduler.now()), "stagedFinalCandidate" to false)
                }
            override fun current(id: String, selection: String, handle: String) =
                if (selection == "request") shared.ownsUnifiedRound(id, handle) else addresses.owns(id, handle)
            override fun cancel(id: String, selection: String, completion: (Result<Unit>) -> Unit) {
                targetCancels++
                if (selection == "request") shared.terminateRound(id) { completion(it.map { Unit }) }
                else addresses.cancelAndDrain(id, completion)
            }
            override fun hidden(id: String, selection: String, completion: (Result<Unit>) -> Unit) {
                targetHidden++
                if (selection == "request") completion(Result.success(Unit))
                else addresses.acknowledgeHidden(id) { completion(it.map { Unit }) }
            }
        }, { true }, { cameras.beginScan(it, CameraPurpose.UNIFIED) }, cameras::stopUnified, cameras::retireUnifiedStop,
            { _, selection -> scopeType.getDeclaredField("kind").apply { isAccessible = true }
                .set(scope, kind(if (selection == "request") "SHARED_SPEND" else "ADDRESS")) },
            {}, { field(activity, "unifiedPrivacyId", it) }, { _, verified ->
                invoke("finishScope", arrayOf(scopeType, Boolean::class.javaPrimitiveType!!, Function0::class.java), scope, verified,
                    { invoke("clearUnifiedPrivacy", arrayOf(String::class.java), id); Unit })
            }, { alias },
            beginPresentation = frozen::begin,
            preparePresentation = { frozen.freeze(it, PreviewView(activity)) },
            associatePresentation = frozen::associate,
            clearPresentation = frozen::clear,
            presentationAbsent = frozen::absent)

        init {
            field(shared, "rounds", rounds)
            field(activity, "sharedSpends\$delegate", lazyOf(shared))
            field(activity, "frozenPreview\$delegate", lazyOf(frozen))
            field(activity, "isForeground", true)
            field(activity, "addressScans\$delegate", lazyOf(addresses))
            field(activity, "unifiedScans\$delegate", lazyOf(coordinator))
            field(activity, "rustAdmission", admissionGate)
            field(activity, "nativeScope", scope)
        }

        private fun invoke(method: String, types: Array<Class<*>>, vararg values: Any?): Any? =
            MainActivity::class.java.getDeclaredMethod(method, *types).apply { isAccessible = true }.invoke(activity, *values)
        fun channel(handler: String, method: String, arguments: Map<String, Any?>, loseDelivery: Boolean = false): Reply {
            val reply = Reply(loseDelivery)
            assertEquals(true, invoke(handler, arrayOf(MethodCall::class.java, MethodChannel.Result::class.java), MethodCall(method, arguments), reply))
            return reply
        }
        fun transfer(): Map<*, *> {
            coordinator.start(id).getOrThrow()
            val admission = cameras.reserve(8, alias)!!
            assertTrue(cameras.attach(admission, {}, { physicalStop = it }))
            assertTrue(coordinator.frame(admission, if (address) syntheticReceiveAddress() else "ur:bytes/public".encodeToByteArray()))
            physicalStop!!.invoke(Result.success(CameraStopEvidence.CLOSED))
            val reply = channel("handleUnifiedCall", "acknowledgeUnifiedScanHidden", neutral())
            assertNull(reply.error)
            assertTrue(coordinator.passiveSelection(id)); assertTrue(owner.isCurrent)
            return reply.value as Map<*, *>
        }
        fun neutral() = mapOf("version" to 1, "id" to id, "handle" to alias, "generation" to 1L)
        fun terminate() = channel("handleRoundCall", "terminateSigningOperation", mapOf("version" to 1, "id" to id))
        fun assertReleased(reviewPrepared: Boolean = false) {
            assertTrue(frozen.absent(id))
            assertEquals(0, imageRoot.childCount)
            assertTrue(imageCopies.all { it.bitmap.isRecycled })
            assertFalse(shared.hasOwner)
            assertFalse(addresses.hasOwner)
            assertFalse(coordinator.hasOwner)
            assertFalse(cameras.hasOwner)
            assertFalse(coordinator.hasCleanupFault)
            assertFalse(owner.isCurrent)
            assertNull(MainActivity::class.java.getDeclaredField("nativeScope").apply { isAccessible = true }.get(activity))
            for (name in listOf("addressPrivacyId", "unifiedPrivacyId")) {
                assertNull(MainActivity::class.java.getDeclaredField(name).apply { isAccessible = true }.get(activity))
            }
            gate.reserveOwner().close()
            assertEquals(if (address || reviewPrepared) 0 else 1, native.cancellations)
            if (reviewPrepared) assertEquals(1, native.terminals)
            assertEquals(if (address) 1 else 0, addressCancels)
            assertEquals(0, neutralCancels)
            assertEquals(0, targetCancels)
            assertEquals(0, targetHidden)
            assertEquals(0, protected.reads)
        }
    }

    @Test fun selectionCallNeverReachedNativeAndOneSelectedTerminateReleasesPassiveRoot() {
        for (ready in listOf(false, true)) {
            val f = Fixture(ready); f.transfer()
            // No selection ACK, unified cancel or invented cancelled-hidden ACK is sent.
            val terminated = f.terminate(); f.scheduler.drain()
            assertNull(terminated.error)
            assertEquals("closed", (terminated.value as Map<*, *>)["status"])
            f.assertReleased()
        }
    }

    @Test fun selectionWasProcessedButItsReplyWasLostAndSelectedTerminateStillReleasesRoot() {
        val f = Fixture(); val transfer = f.transfer()
        val session = transfer["session"] as Map<*, *>
        f.channel("handleUnifiedCall", "acknowledgeUnifiedScanSelection", f.neutral() +
            mapOf("selection" to "request", "selectedHandle" to session["handle"]), loseDelivery = true)
        assertFalse(f.coordinator.hasOwner)
        assertTrue(f.owner.isCurrent)
        f.terminate(); f.scheduler.drain()
        f.assertReleased()
    }

    @Test fun selectedScanCancelWithoutSelectionReceiptClosesTheSameRoot() {
        val f = Fixture(false); val transfer = f.transfer()
        val session = transfer["session"] as Map<*, *>
        val cancelled = f.channel("handleRoundCall", "cancelSigningScan",
            mapOf("version" to 1, "id" to f.id, "handle" to session["handle"]))
        f.scheduler.drain()
        assertNull(cancelled.error)
        f.assertReleased()
    }

    @Test fun selectedAddressCancelKeepsTheRootUntilItsRealHiddenAcknowledgement() {
        val f = Fixture(address = true); f.transfer()
        val arguments = mapOf("version" to 1, "id" to f.id)
        val cancelled = f.channel("handleAddressCloseCall", "cancelVaultAddressScan", arguments)
        f.scheduler.drain()
        assertNull(cancelled.error)
        assertTrue(f.owner.isCurrent)
        assertTrue(f.coordinator.hasOwner)
        assertTrue(f.addresses.hasOwner)
        val hidden = f.channel("handleAddressCloseCall", "acknowledgeVaultAddressScanHidden", arguments)
        assertNull(hidden.error)
        assertEquals("closed", (hidden.value as Map<*, *>)["status"])
        f.assertReleased()
    }

    @Test fun foreignSelectedTerminalCallCannotReleaseThePendingDeliveryRoot() {
        val f = Fixture(); f.transfer()
        f.channel("handleRoundCall", "terminateSigningOperation", mapOf("version" to 1, "id" to "ef".repeat(32)))
        assertTrue(f.coordinator.hasOwner)
        assertTrue(f.owner.isCurrent)
        assertEquals(0, f.native.cancellations)
        f.terminate(); f.scheduler.drain()
        f.assertReleased()
    }

    @Test fun selectedTerminalCallbackWaitsForTheRealProtectedWorkerDrain() {
        val f = Fixture(); f.transfer()
        f.protected.deferCancellation = true
        val terminal = f.terminate(); f.scheduler.drain()
        assertNull(terminal.value)
        assertTrue(f.owner.isCurrent)
        assertTrue(f.coordinator.hasOwner)
        assertTrue(f.shared.hasOwner)
        assertEquals(1, f.native.cancellations)
        checkNotNull(f.protected.pendingCancellation).invoke(Result.success(Unit))
        f.scheduler.drain()
        assertNull(terminal.error)
        f.assertReleased()
    }


    @Test fun presentationReceiptIsStrictAndCannotHideOrAuthorizeAnUnreadyOwner() {
        val f = Fixture(); val transfer = f.transfer()
        val selected = (transfer["session"] as Map<*, *>)["handle"] as String
        val args = mapOf("version" to 1, "id" to f.id, "handle" to selected, "selection" to "request")
        assertEquals("invalid_argument", f.channel("handleScanPresentationCall", "acknowledgeScanPresentation", args + ("pixels" to byteArrayOf(1))).error)
        assertEquals("vault_cancelled", f.channel("handleScanPresentationCall", "acknowledgeScanPresentation", args).error)
        assertFalse(f.frozen.absent(f.id))
        f.channel("handleUnifiedCall", "acknowledgeUnifiedScanSelection", f.neutral() + mapOf("selection" to "request", "selectedHandle" to selected))
        assertEquals("vault_cancelled", f.channel("handleScanPresentationCall", "acknowledgeScanPresentation", args).error)
        var reviewed: Result<Map<String, Any?>>? = null
        f.rounds.acknowledgeHidden(f.id, selected) { reviewed = it }
        f.scheduler.drain(); assertTrue(reviewed!!.isSuccess)
        val wrong = f.channel("handleScanPresentationCall", "acknowledgeScanPresentation", args + ("handle" to "ee".repeat(32)))
        assertEquals("vault_cancelled", wrong.error); assertFalse(f.frozen.absent(f.id))
        val reply = f.channel("handleScanPresentationCall", "acknowledgeScanPresentation", args)
        assertNull(reply.error)
        assertEquals(args + ("status" to "hidden"), reply.value)
        assertTrue(f.frozen.absent(f.id)); assertTrue(f.imageCopies.single().bitmap.isRecycled)
        assertNull(f.channel("handleScanPresentationCall", "acknowledgeScanPresentation", args).error)
        f.terminate(); f.scheduler.drain(); f.assertReleased(reviewPrepared = true)
    }

    @Test fun missingNativeImageLeaseCannotBeInventedByAValidLookingPresentationCall() {
        val f = Fixture(); val transfer = f.transfer()
        val selected = (transfer["session"] as Map<*, *>)["handle"] as String
        f.channel("handleUnifiedCall", "acknowledgeUnifiedScanSelection", f.neutral() + mapOf("selection" to "request", "selectedHandle" to selected))
        f.rounds.acknowledgeHidden(f.id, selected) { }; f.scheduler.drain()
        assertTrue(f.frozen.clear(f.id))
        val reply = f.channel("handleScanPresentationCall", "acknowledgeScanPresentation", mapOf("version" to 1, "id" to f.id,
            "handle" to selected, "selection" to "request"))
        assertEquals("vault_cancelled", reply.error)
        assertEquals(0, f.protected.reads)
        f.terminate(); f.scheduler.drain(); f.assertReleased(reviewPrepared = true)
    }


    @Test fun lostContentPresentationReplyStillLeavesExactNativeAbsenceAndSelectedCleanup() {
        val f = Fixture(); val transfer = f.transfer()
        val selected = (transfer["session"] as Map<*, *>)["handle"] as String
        f.channel("handleUnifiedCall", "acknowledgeUnifiedScanSelection", f.neutral() + mapOf("selection" to "request", "selectedHandle" to selected))
        f.rounds.acknowledgeHidden(f.id, selected) { }; f.scheduler.drain()
        try {
            f.channel("handleScanPresentationCall", "acknowledgeScanPresentation", mapOf("version" to 1, "id" to f.id,
                "handle" to selected, "selection" to "request"), loseDelivery = true)
            fail("Expected synthetic channel delivery loss")
        } catch (expected: java.lang.reflect.InvocationTargetException) {
            assertTrue(expected.cause is IllegalStateException)
        }
        assertTrue(f.frozen.absent(f.id)); assertTrue(f.owner.isCurrent)
        assertEquals(0, f.protected.reads)
        f.terminate(); f.scheduler.drain(); f.assertReleased(reviewPrepared = true)
    }


    @Test fun multipartStreamingAbsenceAllowsLaterReadyReviewReceiptButNeverAnEarlyAck() {
        val f = Fixture(ready = false)
        val host = Robolectric.buildActivity(android.app.Activity::class.java).setup().get()
        host.setContentView(f.imageRoot)
        fun layout() {
            f.imageRoot.measure(View.MeasureSpec.makeMeasureSpec(200, View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(300, View.MeasureSpec.EXACTLY))
            f.imageRoot.layout(0, 0, 200, 300)
        }
        layout()
        val transfer = f.transfer()
        assertEquals("scanning", transfer["requestState"])
        val selected = (transfer["session"] as Map<*, *>)["handle"] as String
        val args = mapOf("version" to 1, "id" to f.id, "handle" to selected, "selection" to "request")
        f.channel("handleUnifiedCall", "acknowledgeUnifiedScanSelection", f.neutral() + mapOf("selection" to "request", "selectedHandle" to selected))
        val preview = PreviewView(host).apply { implementationMode = PreviewView.ImplementationMode.COMPATIBLE }
        f.imageRoot.addView(preview, FrameLayout.LayoutParams(16, 16)); layout()
        assertTrue(f.frozen.observeSelected(CameraAdmission(2, 9, selected, 0, CameraPurpose.SHARED_SPEND), preview))
        assertEquals("vault_cancelled", f.channel("handleScanPresentationCall", "acknowledgeScanPresentation", args).error)
        assertFalse(f.frozen.absent(f.id))
        (preview.previewStreamState as androidx.lifecycle.MutableLiveData<PreviewView.StreamState>).value = PreviewView.StreamState.STREAMING
        assertTrue(f.frozen.absent(f.id)); assertTrue(f.imageCopies.single().bitmap.isRecycled)
        // Image absence is not authority to acknowledge an unready native review.
        assertEquals("vault_cancelled", f.channel("handleScanPresentationCall", "acknowledgeScanPresentation", args).error)
        assertTrue(f.rounds.scanFrame(selected, byteArrayOf(1)).getOrThrow().complete)
        assertTrue(f.rounds.cameraStopped(selected))
        f.imageRoot.removeView(preview) // original selected live surface hidden before review preparation
        var reviewed: Result<Map<String, Any?>>? = null
        f.rounds.acknowledgeHidden(f.id, selected) { reviewed = it }; f.scheduler.drain()
        assertTrue(reviewed!!.isSuccess)
        val reply = f.channel("handleScanPresentationCall", "acknowledgeScanPresentation", args)
        assertNull(reply.error); assertEquals(args + ("status" to "hidden"), reply.value)
        assertNull(f.channel("handleScanPresentationCall", "acknowledgeScanPresentation", args).error)
        assertEquals("vault_cancelled", f.channel("handleScanPresentationCall", "acknowledgeScanPresentation", args + ("handle" to "ee".repeat(32))).error)
        f.terminate(); f.scheduler.drain(); f.assertReleased(reviewPrepared = true)
    }

    companion object {
        private fun field(target: Any, name: String, value: Any?) = target.javaClass.getDeclaredField(name)
            .apply { isAccessible = true }.set(target, value)
    }
}
