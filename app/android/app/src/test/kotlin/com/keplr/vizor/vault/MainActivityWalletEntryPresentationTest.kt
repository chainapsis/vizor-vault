package com.keplr.vizor.vault

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.ExecutorService
import org.robolectric.Shadows.shadowOf
import android.os.Looper
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.TextView
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Implementation
import org.robolectric.annotation.Implements
import org.robolectric.util.ReflectionHelpers
import org.robolectric.annotation.Config

private class ReadyEntryInspectActivity : MainActivity() {
    var inventory = AndroidVaultInventory(VaultInventoryState.LOCKED, AndroidVaultProfile.TEE, recoveryEligible = true)
    var whileReading: (() -> Unit)? = null
    override fun inspectNativeInventory(): AndroidVaultInventory {
        whileReading?.invoke()
        return inventory
    }
}

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35], shadows = [EntryWaitingTestBridge::class])
class MainActivityWalletEntryPresentationTest {
    @org.junit.Before fun bindCurrentNativeBridgeShadow() {
        // A cached Kotlin singleton can retain a different test class's native shadow.
        EntryWaitingTestBridge.__staticInitializer__()
        assertTrue(org.robolectric.shadow.api.Shadow.extract<Any>(NativeBridge) is EntryWaitingTestBridge)
    }

    private class Messenger : BinaryMessenger {
        val calls = mutableListOf<MethodCall>()
        var callback: BinaryMessenger.BinaryReply? = null
        override fun send(channel: String, message: ByteBuffer?) = send(channel, message, null)
        override fun send(channel: String, message: ByteBuffer?, reply: BinaryMessenger.BinaryReply?) {
            val packet = checkNotNull(message).duplicate().apply { flip() }
            calls += StandardMethodCodec.INSTANCE.decodeMethodCall(packet)
            callback = reply
        }
        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) = Unit
        fun reply(value: Any?) {
            callback?.reply(StandardMethodCodec.INSTANCE.encodeSuccessEnvelope(value).apply { flip() })
        }
    }
    private class Fixture(messenger: Messenger? = null) {
        val controller = Robolectric.buildActivity(ReadyEntryInspectActivity::class.java)
        val activity = controller.get()
        val type = MainActivity::class.java.declaredClasses.single { it.simpleName == "EntryWaitingLease" }
        val lease = type.declaredConstructors.single().apply { isAccessible = true }.newInstance(1L, activity.window)
        val gate = type.getDeclaredField("gate").apply { isAccessible = true }.get(lease) as WalletEntryPresentationGate
        val parent: ViewGroup
        val plate: WalletEntryWaitingPlate
        val underlay = TextView(activity).apply { importantForAccessibility = android.view.View.IMPORTANT_FOR_ACCESSIBILITY_YES }
        init {
            EntryWaitingTestBridge.opened = true
            EntryWaitingTestBridge.selected = true
            activity.setContentView(FrameLayout(activity))
            controller.visible()
            parent = activity.findViewById(android.R.id.content)
            parent.addView(underlay)
            set("isForeground", true)
            set("vaultInspectEpoch", 1L)
            if (messenger != null) set("accountChannel", MethodChannel(messenger, "com.keplr.vizor.vault/native"))
            call("publishWalletEntryWaiting", lease)
            val credential = FrameLayout(activity)
            val heading = TextView(activity).apply { text = "Enter PIN" }
            val mark = ImageView(activity)
            credential.addView(heading, FrameLayout.LayoutParams(200, 40))
            credential.addView(mark, FrameLayout.LayoutParams(56, 56))
            parent.addView(credential)
            credential.measure(android.view.View.MeasureSpec.makeMeasureSpec(390, 1073741824),
                android.view.View.MeasureSpec.makeMeasureSpec(844, 1073741824))
            credential.layout(0, 0, 390, 844)
            plate = checkNotNull(WalletEntryWaitingPlate.take(credential, heading, mark, 0xff000000.toInt()))
            plate.adoptAccessibility(listOf(underlay to android.view.View.IMPORTANT_FOR_ACCESSIBILITY_YES))
            assertEquals(true, call("retainWalletEntryWaiting", lease, plate))
            parent.removeView(credential)
        }
        fun set(name: String, value: Any) = MainActivity::class.java.getDeclaredField(name)
            .apply { isAccessible = true }.set(activity, value)
        fun call(name: String, vararg args: Any?): Any? = MainActivity::class.java.declaredMethods
            .single { it.name == name }.apply { isAccessible = true }.invoke(activity, *args)
        fun reply(surface: String) { gate.rendered(mapOf("version" to 1, "epoch" to gate.epoch, "surface" to surface)) }
        fun completed(opened: Boolean) = call("completeWalletEntryWaiting", lease, opened,
            if (opened) AndroidVaultStorageGate.process.observationTicket() else null)
        fun release() = call("releaseWalletEntryWaitingIfReady", lease)
    }

    private class InspectReply : MethodChannel.Result {
        val done = CountDownLatch(1)
        var value: Any? = null
        var error: String? = null
        override fun success(result: Any?) { value = result; done.countDown() }
        override fun error(code: String, message: String?, details: Any?) { error = code; done.countDown() }
        override fun notImplemented() { error = "not_implemented"; done.countDown() }
    }
    private fun inspect(f: Fixture): InspectReply {
        val reply = InspectReply()
        f.call("inspectVaultWithViewing", reply)
        await(reply)
        return reply
    }
    private fun await(reply: InspectReply) {
        repeat(200) {
            shadowOf(Looper.getMainLooper()).idle()
            if (reply.done.await(10, TimeUnit.MILLISECONDS)) return
        }
        fail("Actual inspect completion did not settle")
    }
    private fun stopWorker(f: Fixture) {
        (MainActivity::class.java.getDeclaredField("probeExecutor").apply { isAccessible = true }
            .get(f.activity) as ExecutorService).shutdown()
    }

    @Test fun explicitReadyInspectReplacesFailedRenderEpochWithoutRemovingOrUnhidingItsPlate() {
        for (failed in listOf("error", "notImplemented", "null", "nack", "lost")) for (surface in listOf("home", "entryFailure")) {
            val messenger = Messenger()
            val f = Fixture(messenger)
            try {
                f.completed(true)
                val oldReply = checkNotNull(messenger.callback)
                when (failed) {
                    "error" -> oldReply.reply(StandardMethodCodec.INSTANCE.encodeErrorEnvelope("fixture_render", "Public fixture", null).apply { flip() })
                    "notImplemented" -> oldReply.reply(null)
                    "null" -> messenger.reply(null)
                    "nack" -> messenger.reply(mapOf("version" to 1, "epoch" to f.gate.epoch, "surface" to null))
                }
                assertSame(f.parent, f.plate.parent)
                val result = inspect(f)
                assertNull(result.error)
                assertEquals("opened", (result.value as Map<*, *>)["status"])
                assertEquals("Explicit native-ready inspect must publish a replacement event", 2, messenger.calls.size)
                val epoch = ((messenger.calls.last().arguments as Map<*, *>)["epoch"] as Number).toLong()
                assertTrue(epoch > f.gate.epoch)
                assertSame("Same public view transfers without detach", f.parent, f.plate.parent)
                assertEquals(android.view.View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS, f.underlay.importantForAccessibility)
                oldReply.reply(StandardMethodCodec.INSTANCE.encodeSuccessEnvelope(
                    mapOf("version" to 1, "epoch" to f.gate.epoch, "surface" to "home")).apply { flip() })
                assertSame(f.parent, f.plate.parent)
                messenger.reply(mapOf("version" to 1, "epoch" to epoch, "surface" to surface))
                assertNull(f.plate.parent)
                assertEquals(android.view.View.IMPORTANT_FOR_ACCESSIBILITY_YES, f.underlay.importantForAccessibility)
            } finally { stopWorker(f) }
        }
    }

    @Test fun freshInspectTransferStillRejectsMutationBackgroundRequestStorageAndWindowChanges() {
        for (change in listOf("rust", "background", "request", "mutation", "storage", "window")) {
            val messenger = Messenger()
            val f = Fixture(messenger)
            try {
                f.completed(true)
                assertNull(inspect(f).error)
                assertEquals(2, messenger.calls.size)
                val epoch = (messenger.calls.last().arguments as Map<*, *>)["epoch"]
                when (change) {
                    "rust" -> (MainActivity::class.java.getDeclaredField("rustAdmission").apply { isAccessible = true }
                        .get(f.activity) as AndroidRustAdmission).transition { Unit }
                    "background" -> f.set("isForeground", false)
                    "request" -> f.set("vaultInspectEpoch", 3L)
                    "mutation" -> f.set("walletEntryMutationGeneration", 1L)
                    "storage" -> AndroidVaultStorageGate.process.reserveOwner().close()
                    "window" -> {
                        val next = MainActivity::class.java.getDeclaredField("walletEntryWaiting").apply { isAccessible = true }.get(f.activity)
                        f.type.getDeclaredField("window").apply { isAccessible = true }
                            .set(next, Robolectric.buildActivity(MainActivity::class.java).get().window)
                    }
                }
                messenger.reply(mapOf("version" to 1, "epoch" to epoch, "surface" to "home"))
                assertSame("Changed $change cannot uncover", f.parent, f.plate.parent)
            } finally { stopWorker(f) }
        }
    }

    @Test fun backgroundOrStorageChangeDuringFreshObservationCannotPublishAReplacement() {
        for (change in listOf("background", "storage")) {
            val messenger = Messenger()
            val f = Fixture(messenger)
            try {
                f.completed(true)
                f.activity.whileReading = {
                    if (change == "background") f.set("isForeground", false)
                    else AndroidVaultStorageGate.process.reserveOwner().close()
                }
                assertEquals("vault_inactive", inspect(f).error)
                assertEquals(1, messenger.calls.size)
                assertSame(f.parent, f.plate.parent)
            } finally { stopWorker(f) }
        }
    }

    @Test fun missingNativeSelectionUsesRealUnlockInsteadOfAdoptingTheOldOpenedProof() {
        val messenger = Messenger()
        val f = Fixture(messenger)
        var reply: InspectReply? = null
        try {
            f.completed(true)
            EntryWaitingTestBridge.opened = false
            EntryWaitingTestBridge.selected = false
            reply = InspectReply()
            f.call("inspectVaultWithViewing", reply)
            repeat(200) {
                shadowOf(Looper.getMainLooper()).idle()
                if (MainActivity::class.java.getDeclaredField("walletFlowKind").apply { isAccessible = true }.get(f.activity) == 1)
                    return@repeat
                Thread.sleep(5)
            }
            assertEquals(1, MainActivity::class.java.getDeclaredField("walletFlowKind").apply { isAccessible = true }.get(f.activity))
            fun descendants(view: android.view.View): List<android.view.View> = listOf(view) + if (view is ViewGroup)
                (0 until view.childCount).flatMap { descendants(view.getChildAt(it)) } else emptyList()
            assertTrue(descendants(f.parent).any { it is WalletPasscodeOverlay && it.isShown })
            assertNull("The old plate retires beneath actual credential presentation", f.plate.parent)
            assertNull(reply.value)
            assertEquals(1L, reply.done.count)
        } finally {
            val flow = MainActivity::class.java.getDeclaredField("walletFlow").apply { isAccessible = true }.get(f.activity) as? AndroidWalletFlow
            flow?.close()
            reply?.let(::await)
            stopWorker(f)
        }
    }

    @Test fun alreadyOpenInspectWithoutAnOldRenderLeaseStillReturnsWithoutAnEvent() {
        val messenger = Messenger()
        val f = Fixture(messenger)
        try {
            f.call("retireWalletEntryWaiting", false)
            messenger.calls.clear()
            val result = inspect(f)
            assertNull(result.error)
            assertEquals("opened", (result.value as Map<*, *>)["status"])
            assertTrue(messenger.calls.isEmpty())
            assertNull(f.plate.parent)
        } finally { stopWorker(f) }
    }

    @Test fun nonReadyInventoryUsesTheOriginalObservedPathWithoutAdoptingTheOldPlate() {
        val messenger = Messenger()
        val f = Fixture(messenger)
        try {
            f.completed(true)
            f.activity.inventory = AndroidVaultInventory(VaultInventoryState.UNAVAILABLE)
            val result = inspect(f)
            assertEquals("observed", (result.value as Map<*, *>)["status"])
            assertEquals(1, messenger.calls.size)
            assertSame(f.parent, f.plate.parent)
        } finally { stopWorker(f) }
    }

    private class StatusReply : MethodChannel.Result {
        var value: Any? = null
        var error: String? = null
        override fun success(result: Any?) { value = result }
        override fun error(code: String, message: String?, details: Any?) { error = code }
        override fun notImplemented() = fail("Expected actual context status handler")
    }
    private fun context(f: Fixture) {
        val reply = StatusReply()
        f.activity.handlePassphraseWalletStatus(mapOf("version" to 1), reply)
        assertNull(reply.error)
        assertEquals(mapOf("version" to 1, "kind" to "base"), reply.value)
    }

    @Test fun mandatoryContextReadAfterOpenedCompletionPreservesExactHomeFrameAdmission() {
        for (surface in listOf("home", "entryFailure")) {
            val messenger = Messenger()
            val f = Fixture(messenger)
            f.completed(true)
            context(f) // The actual handler Dart always calls before final presentation readiness.
            messenger.reply(mapOf("version" to 1, "epoch" to f.gate.epoch, "surface" to surface))
            assertNull("A mandatory context observation must not permanently retain the waiting plate", f.plate.parent)
        }
    }

    @Test fun actualRustMutationAfterContextObservationStillRejectsBothFinalSurfaceReplies() {
        for (surface in listOf("home", "entryFailure")) {
            val messenger = Messenger()
            val f = Fixture(messenger)
            f.completed(true)
            context(f)
            val admission = MainActivity::class.java.getDeclaredField("rustAdmission")
                .apply { isAccessible = true }.get(f.activity) as AndroidRustAdmission
            admission.transition { Unit }
            messenger.reply(mapOf("version" to 1, "epoch" to f.gate.epoch, "surface" to surface))
            assertSame(f.parent, f.plate.parent)
        }
    }

    @Test fun lateFrameAfterContextReadCannotUncoverSuccessorRequestOrItsPlate() {
        val messenger = Messenger()
        val f = Fixture(messenger)
        f.completed(true)
        context(f)
        val oldReply = checkNotNull(messenger.callback)
        val credential = FrameLayout(f.activity)
        val heading = TextView(f.activity).apply { text = "Enter PIN" }
        val mark = ImageView(f.activity)
        credential.addView(heading, FrameLayout.LayoutParams(200, 40))
        credential.addView(mark, FrameLayout.LayoutParams(56, 56))
        f.parent.addView(credential, ViewGroup.LayoutParams(-1, -1))
        val next = f.type.declaredConstructors.single().apply { isAccessible = true }.newInstance(2L, f.activity.window)
        val nextGate = f.type.getDeclaredField("gate").apply { isAccessible = true }.get(next) as WalletEntryPresentationGate
        f.set("vaultInspectEpoch", 2L)
        f.call("publishWalletEntryWaiting", next)
        val plate = checkNotNull(WalletEntryWaitingPlate.take(credential, heading, mark, 0xff000000.toInt()))
        assertEquals(true, f.call("retainWalletEntryWaiting", next, plate))
        f.parent.removeView(credential)
        f.call("completeWalletEntryWaiting", next, true, AndroidVaultStorageGate.process.observationTicket())
        oldReply.reply(StandardMethodCodec.INSTANCE.encodeSuccessEnvelope(
            mapOf("version" to 1, "epoch" to f.gate.epoch, "surface" to "home")).apply { flip() })
        assertSame(f.parent, plate.parent)
        messenger.reply(mapOf("version" to 1, "epoch" to nextGate.epoch, "surface" to "home"))
        assertNull(plate.parent)
    }

    @Test fun eventUsesTheExistingChannelExactPublicSchemaAndDoesNotWaitForReply() {
        val messenger = Messenger()
        val f = Fixture(messenger)
        assertEquals(1, messenger.calls.size)
        val call = messenger.calls.single()
        assertEquals("walletEntryPresentation", call.method)
        assertEquals(mapOf("version" to 1, "epoch" to f.gate.epoch), call.arguments)
        f.completed(false)
        assertSame(f.parent, f.plate.parent)
        f.call("publishWalletEntryWaiting", f.lease)
        assertEquals(1, messenger.calls.size)
        messenger.reply(mapOf("version" to 1, "epoch" to f.gate.epoch, "surface" to "entryFailure"))
        assertNull(f.plate.parent)
        messenger.reply(mapOf("version" to 1, "epoch" to f.gate.epoch, "surface" to "entryFailure"))
        assertNull(f.plate.parent)
    }

    @Test fun failureFrameReleasesOnlyAfterNativeCompletionInEitherOrder() {
        for (replyFirst in listOf(true, false)) {
            val f = Fixture()
            assertTrue(f.plate.isAttachedToWindow)
            if (replyFirst) f.reply("entryFailure") else f.completed(false)
            f.release()
            assertSame(f.parent, f.plate.parent)
            if (replyFirst) f.completed(false) else f.reply("entryFailure")
            f.release()
            assertNull(f.plate.parent)
            f.release()
            assertNull(f.plate.parent)
        }
    }

    @Test fun openedProofAndHomeFrameReleaseInEitherOrderWithoutWaitingOnAVisualTimer() {
        for (replyFirst in listOf(true, false)) {
            val f = Fixture()
            if (replyFirst) f.reply("home") else f.completed(true)
            f.release()
            assertSame(f.parent, f.plate.parent)
            if (replyFirst) f.completed(true) else f.reply("home")
            f.release()
            assertNull(f.plate.parent)
        }
    }

    @Test fun storageMutationAfterOpenedProofPreventsHomeRelease() {
        val f = Fixture()
        f.completed(true)
        val owner = AndroidVaultStorageGate.process.reserveOwner()
        owner.close()
        f.reply("home")
        f.release()
        assertSame(f.parent, f.plate.parent)
        f.reply("entryFailure")
        f.release()
        assertSame("A stale attempt cannot uncover a newer storage generation", f.parent, f.plate.parent)
    }

    @Test fun nativeCleanupUncertaintyNeverGrantsHomeButCanShowTheActualFailureRoute() {
        val f = Fixture()
        f.completed(false)
        f.set("recoveryFault", true)
        f.reply("home")
        f.release()
        assertSame(f.parent, f.plate.parent)
        f.reply("entryFailure")
        f.release()
        assertNull(f.plate.parent)
    }

    @Test fun anotherActivityCannotPublishTheOriginalWindowsLease() {
        val f = Fixture()
        val other = Robolectric.buildActivity(MainActivity::class.java).get()
        val wrong = f.type.declaredConstructors.single().apply { isAccessible = true }.newInstance(1L, other.window)
        f.call("publishWalletEntryWaiting", wrong)
        f.completed(false)
        f.reply("entryFailure")
        f.release()
        assertNull(f.plate.parent)
    }

    @Test fun homeReplyCannotReleaseAFailedNativeAttempt() {
        val f = Fixture()
        f.completed(false)
        f.reply("home")
        f.release()
        assertSame(f.parent, f.plate.parent)
    }

    @Test fun backgroundNewRequestAndNewMutationRejectEvenAnExactFailureFrame() {
        for (change in listOf("isForeground" to false, "vaultInspectEpoch" to 2L,
            "walletEntryMutationGeneration" to 1L)) {
            val f = Fixture()
            f.completed(false)
            f.reply("entryFailure")
            f.set(change.first, change.second)
            f.release()
            assertSame(f.parent, f.plate.parent)
        }
    }

    @Test fun lifecycleRetiresOldPlateOnlyAfterAnOpaquePrivacySuccessorIsInstalled() {
        val f = Fixture()
        f.call("beginWalletRetirementCover", 100L)
        assertNull(f.plate.parent)
        assertEquals(android.view.View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS, f.underlay.importantForAccessibility)
        assertTrue(f.parent.childCount > 0)
        val successor = f.parent.getChildAt(f.parent.childCount - 1)
        f.reply("entryFailure")
        f.completed(false)
        f.release()
        assertSame(f.parent, successor.parent)
        assertEquals(android.view.View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS, f.underlay.importantForAccessibility)
        f.call("releaseWalletRetirementCoverIfReady", true)
        assertEquals(android.view.View.IMPORTANT_FOR_ACCESSIBILITY_YES, f.underlay.importantForAccessibility)
    }

    @Test fun currentOpenedAttemptMayReleaseToActualPostOpenFailureWithoutHomeAuthority() {
        val f = Fixture()
        f.completed(true)
        f.reply("entryFailure")
        f.release()
        assertNull(f.plate.parent)
    }
}

/** UI-only tests never execute JNI. Preserve the object for native method references. */
@Implements(value = NativeBridge::class, isInAndroidSdk = false)
class EntryWaitingTestBridge {
    @Implementation fun viewingStatus(): Int = if (opened) 0 else 14
    @Implementation fun walletCall(command: Int, input: ByteBuffer, length: Int): ByteArray {
        check(command in setOf(6, 10, 13))
        val extra = if (command == 13 && selected) ByteArray(32) { 1 } else ByteArray(0)
        return ByteBuffer.allocate(60 + extra.size).putInt(0).putInt(0).putLong(0).put(ByteArray(32))
            .putInt(0).putInt(0).putInt(extra.size).put(extra).array()
    }
    @Implementation fun passphraseStatus(): ByteArray = ByteBuffer.allocate(8).putInt(0).putInt(1).array()
    companion object {
        @Volatile var opened = true
        @Volatile var selected = true
        @JvmStatic @Implementation fun __staticInitializer__() {
            val constructor = NativeBridge::class.java.getDeclaredConstructor().apply { isAccessible = true }
            ReflectionHelpers.setStaticField(NativeBridge::class.java, "INSTANCE", constructor.newInstance())
        }
    }
}
