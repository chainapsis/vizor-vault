package com.keplr.vizor.vault

import android.os.Looper
import android.view.ViewGroup
import android.widget.FrameLayout
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.TimeUnit
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

private class ReadyEntryInspectActivity : MainActivity() {
    var inventory = AndroidVaultInventory(VaultInventoryState.LOCKED, AndroidVaultProfile.TEE, recoveryEligible = true)
    var whileReading: (() -> Unit)? = null
    override fun inspectNativeInventory(): AndroidVaultInventory {
        whileReading?.invoke()
        return inventory
    }
}

/** Native public-v2/context fences. A simulated renderer is not device evidence. */
@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35], shadows = [EntryWaitingTestBridge::class])
class MainActivityWalletEntryPresentationTest {
    @org.junit.Before fun bindCurrentNativeBridgeShadow() {
        EntryWaitingTestBridge.__staticInitializer__()
        assertTrue(org.robolectric.shadow.api.Shadow.extract<Any>(NativeBridge) is EntryWaitingTestBridge)
    }
    private class Messenger : BinaryMessenger {
        val calls = mutableListOf<MethodCall>()
        var callback: BinaryMessenger.BinaryReply? = null
        override fun send(channel: String, message: ByteBuffer?) = send(channel, message, null)
        override fun send(channel: String, message: ByteBuffer?, reply: BinaryMessenger.BinaryReply?) {
            calls += StandardMethodCodec.INSTANCE.decodeMethodCall(message!!.duplicate().apply { flip() })
            callback = reply
        }
        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) = Unit
        fun reply(value: Any?) = callback!!.reply(StandardMethodCodec.INSTANCE.encodeSuccessEnvelope(value).apply { flip() })
        fun replySurface(surface: String = (calls.last().arguments as Map<*, *>)["surface"] as String) {
            reply((calls.last().arguments as Map<*, *>) + mapOf("surface" to surface, "rendered" to true))
        }
    }
    private class Fixture(val messenger: Messenger? = null) {
        val controller = Robolectric.buildActivity(ReadyEntryInspectActivity::class.java)
        val activity = controller.get()
        val type = MainActivity::class.java.declaredClasses.single { it.simpleName == "EntryWaitingLease" }
        val lease = type.declaredConstructors.single().apply { isAccessible = true }.newInstance(1L, activity.window)
        val gate = type.getDeclaredField("gate").apply { isAccessible = true }.get(lease) as WalletEntryPresentationGate
        val parent: ViewGroup
        val renderer: CredentialTestRenderer
        val waiting get() = get("walletEntryWaiting")
        init {
            EntryWaitingTestBridge.opened = true
            EntryWaitingTestBridge.selected = true
            activity.setContentView(FrameLayout(activity))
            controller.visible()
            parent = activity.findViewById(android.R.id.content)
            set("isForeground", true)
            set("vaultInspectEpoch", 1L)
            renderer = CredentialTestRenderer.forActivity(activity)
            if (messenger == null) set("walletPublicPresentationHost", null)
            else {
                val public = WalletPublicPresentationHost(MethodChannel(messenger, "com.keplr.vizor.vault/native")) { true }
                set("walletPublicPresentationHost", public)
                public.attach(mapOf("version" to 2), Reply())
                shadowOf(Looper.getMainLooper()).idle()
            }
            call("publishWalletEntryWaiting", lease)
            gate.concealed() // Credential hidden/release ordering is covered by the real channel driver tests.
            type.getDeclaredField("credentialReleased").apply { isAccessible = true }.setBoolean(lease, true)
            if (messenger == null) gate.waitingRendered()
            else {
                call("emitWalletEntryWaiting", lease)
                assertEquals("waiting", (messenger.calls.single().arguments as Map<*, *>)["surface"])
                messenger.replySurface()
                messenger.calls.clear()
            }
        }
        fun get(name: String): Any? = MainActivity::class.java.getDeclaredField(name).apply { isAccessible = true }.get(activity)
        fun set(name: String, value: Any?) = MainActivity::class.java.getDeclaredField(name).apply { isAccessible = true }.set(activity, value)
        fun call(name: String, vararg args: Any?): Any? = MainActivity::class.java.declaredMethods
            .single { it.name == name }.apply { isAccessible = true }.invoke(activity, *args)
        fun completed(opened: Boolean) = call("completeWalletEntryWaiting", lease, opened,
            if (opened) AndroidVaultStorageGate.process.observationTicket() else null)
        fun acceptVerifiedSurface(surface: String) { gate.rendered(surface); call("releaseWalletEntryWaitingIfReady", lease) }
        fun close() { (get("probeExecutor") as ExecutorService).shutdown() }
    }
    private class Reply : MethodChannel.Result {
        val done = CountDownLatch(1)
        var value: Any? = null
        var error: String? = null
        var deliveries = 0
        override fun success(result: Any?) { deliveries++; value = result; done.countDown() }
        override fun error(code: String, message: String?, details: Any?) { deliveries++; error = code; done.countDown() }
        override fun notImplemented() = fail("Expected native handler")
    }
    private fun await(reply: Reply) {
        repeat(200) {
            shadowOf(Looper.getMainLooper()).idle()
            if (reply.done.await(10, TimeUnit.MILLISECONDS)) return
        }
        fail("Native observation did not settle")
    }
    private fun inspect(f: Fixture): Reply = Reply().also { f.call("inspectVaultWithViewing", it); await(it) }
    private fun drain(f: Fixture) {
        repeat(4) {
            (f.get("probeExecutor") as ExecutorService).submit {}.get(2, TimeUnit.SECONDS)
            f.renderer.idle()
        }
    }
    private fun context(f: Fixture) {
        val reply = Reply()
        f.activity.handlePassphraseWalletStatus(mapOf("version" to 1), reply)
        assertNull(reply.error)
        assertEquals(mapOf("version" to 1, "kind" to "base"), reply.value)
    }

    @Test fun waitingAndFinalUseDistinctV2RevisionsWithoutAnyNativeWaitingView() {
        val messenger = Messenger()
        val f = Fixture(messenger)
        try {
            assertTrue(f.gate.hasWaitingFrame())
            assertNotNull(f.waiting)
            assertEquals(1, f.parent.childCount)
            f.completed(true)
            val fields = messenger.calls.single().arguments as Map<*, *>
            assertEquals(setOf("version", "epoch", "revision", "surface"), fields.keys)
            assertEquals(2, fields["version"])
            assertEquals("home", fields["surface"])
            assertEquals(2L, (fields["revision"] as Number).toLong())
            messenger.replySurface()
            assertNull(f.waiting)
        } finally { f.close() }
    }

    @Test fun missingBadAndLostFinalRepliesNeedFreshNativeObservationBeforeReplacement() {
        for (failure in listOf("error", "notImplemented", "null", "nack", "lost")) {
            val messenger = Messenger()
            val f = Fixture(messenger)
            try {
                f.completed(true)
                val old = checkNotNull(messenger.callback)
                val oldFields = messenger.calls.single().arguments as Map<*, *>
                when (failure) {
                    "error" -> old.reply(StandardMethodCodec.INSTANCE.encodeErrorEnvelope("fixture", null, null).apply { flip() })
                    "notImplemented" -> old.reply(null)
                    "null" -> messenger.reply(null)
                    "nack" -> messenger.reply(oldFields + ("rendered" to false))
                }
                assertNotNull(f.waiting)
                assertEquals("opened", (inspect(f).value as Map<*, *>)["status"])
                assertEquals(2, messenger.calls.size)
                val replacement = f.waiting
                val nextFields = messenger.calls.last().arguments as Map<*, *>
                assertTrue((nextFields["epoch"] as Number).toLong() > (oldFields["epoch"] as Number).toLong())
                old.reply(StandardMethodCodec.INSTANCE.encodeSuccessEnvelope(oldFields + ("rendered" to true)).apply { flip() })
                assertSame(replacement, f.waiting)
                messenger.replySurface()
                assertNull(f.waiting)
            } finally { f.close() }
        }
    }

    @Test fun freshObservationRejectsEveryChangedNativeWindowOwnerAndGeneration() {
        for (change in listOf("rust", "background", "request", "mutation", "storage", "window")) {
            val messenger = Messenger()
            val f = Fixture(messenger)
            try {
                f.completed(true)
                assertNull(inspect(f).error)
                when (change) {
                    "rust" -> (f.get("rustAdmission") as AndroidRustAdmission).transition { Unit }
                    "background" -> f.set("isForeground", false)
                    "request" -> f.set("vaultInspectEpoch", 3L)
                    "mutation" -> f.set("walletEntryMutationGeneration", 1L)
                    "storage" -> AndroidVaultStorageGate.process.reserveOwner().close()
                    "window" -> f.type.getDeclaredField("window").apply { isAccessible = true }
                        .set(f.waiting, Robolectric.buildActivity(MainActivity::class.java).get().window)
                }
                messenger.replySurface()
                assertNotNull("Changed $change cannot retire the native visual owner", f.waiting)
            } finally { f.close() }
        }
    }

    @Test fun mutationDuringObservationCannotPublishFreshReadiness() {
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
                assertNotNull(f.waiting)
            } finally { f.close() }
        }
    }

    @Test fun mandatoryContextObservationPreservesBothExactSafeFinalSurfaces() {
        for (surface in listOf("home", "entryFailure")) {
            val messenger = Messenger()
            val f = Fixture(messenger)
            try {
                f.completed(true)
                context(f)
                messenger.replySurface(surface)
                assertNull(f.waiting)
            } finally { f.close() }
        }
    }

    @Test fun mutationAfterContextObservationRejectsHomeAndSafeFailureReplies() {
        for (surface in listOf("home", "entryFailure")) {
            val messenger = Messenger()
            val f = Fixture(messenger)
            try {
                f.completed(true)
                context(f)
                (f.get("rustAdmission") as AndroidRustAdmission).transition { Unit }
                messenger.replySurface(surface)
                assertNotNull(f.waiting)
            } finally { f.close() }
        }
    }

    @Test fun nativeResultAndVerifiedFinalFrameAreIndependentAndCannotGrantHomeOnFailure() {
        for (opened in listOf(true, false)) for (frameFirst in listOf(true, false)) {
            val f = Fixture()
            try {
                val surface = if (opened) "home" else "entryFailure"
                if (frameFirst) f.acceptVerifiedSurface(surface) else f.completed(opened)
                assertNotNull(f.waiting)
                if (frameFirst) f.completed(opened) else f.acceptVerifiedSurface(surface)
                assertNull(f.waiting)
            } finally { f.close() }
        }
        val f = Fixture()
        try { f.completed(false); f.acceptVerifiedSurface("home"); assertNotNull(f.waiting) }
        finally { f.close() }
    }

    @Test fun failureMayReplaceAnOpenedAttemptWithoutClearingItsNativeCustodyFault() {
        val f = Fixture()
        try {
            f.completed(true)
            f.set("recoveryFault", true)
            f.acceptVerifiedSurface("home")
            assertNotNull(f.waiting)
            f.acceptVerifiedSurface("entryFailure")
            assertNull(f.waiting)
            assertEquals(true, f.get("recoveryFault"))
        } finally { f.close() }
    }

    @Test fun lifecycleInstallsAnOpaqueSuccessorBeforeRetiringTheOldPublicTicket() {
        val f = Fixture()
        try {
            f.call("beginWalletRetirementCover", 100L)
            assertNull(f.waiting)
            val successor = f.parent.getChildAt(f.parent.childCount - 1)
            assertTrue(successor.isOpaque)
            assertTrue(successor.isClickable)
            f.completed(false)
            f.acceptVerifiedSurface("entryFailure")
            assertSame(f.parent, successor.parent)
        } finally { f.close() }
    }

    @Test fun acknowledgedLockFailureUncoversGuidanceWithoutReleasingFailedCredentialCleanup() {
        val messenger = Messenger()
        val f = Fixture(messenger)
        try {
            f.call("retireWalletEntryWaiting")
            messenger.calls.clear()
            val credential = f.renderer.present(FlutterCredentialRequest(
                CredentialFlow.UNLOCK, WalletPasscodePurpose.UNLOCK, WalletCredentialMethod.PASSWORD,
                setOf(CredentialAction.BACK), deadline = { null }, current = { true },
                attempt = { _, _ -> error("Fault guidance cannot authenticate") },
                cancel = { done -> done(Result.failure(VaultFailure(VaultFailureCode.STORAGE))) },
                completed = { assertTrue(it.isFailure) },
            ))
            f.renderer.idle()
            assertTrue(f.renderer.inputActive)
            f.call("beginWalletRetirementCover", 100L)
            f.set("recoveryFault", true)
            f.call("showWalletLockFailureGuidance")
            f.renderer.idle()
            assertEquals("lockFailure", (messenger.calls.single().arguments as Map<*, *>)["surface"])
            assertEquals(3, f.parent.childCount)
            assertFalse(f.renderer.inputActive)
            messenger.replySurface()
            assertEquals("The exact opaque guidance must be visible after its ACK", 1, f.parent.childCount)
            assertTrue(f.activity.recoveryCustodyFault())
            assertTrue(credential.isCurrentPresentation())
            assertTrue(credential.blocksUserBack)
            assertFalse(f.renderer.host.awaitRevokedRelease { fail("Failed cleanup cannot admit an inspection") })
            assertFalse(f.renderer.calls.any { it.method == "releaseCredential" })
            assertEquals(SecretCredentialStatus.STALE_ROUTE, f.renderer.submit())
            assertEquals(SecretCredentialStatus.STALE_ROUTE, f.renderer.action(CredentialAction.BACK))
            assertEquals("vault_storage", inspect(f).error)
        } finally { f.close() }
    }

    @Test fun acceptedUnlockRetirementPublishesNativeSelectionEventWithoutAnActivityPause() {
        for (flow in listOf(CredentialFlow.UNLOCK, CredentialFlow.CREATE)) {
            val messenger = Messenger()
            val f = Fixture(messenger)
            var locks = 0
            var cancellations = 0
            try {
                f.call("retireWalletEntryWaiting")
                messenger.calls.clear()
                f.set("accountChannel", MethodChannel(messenger, "com.keplr.vizor.vault/native"))
                f.activity.lifecycleWalletLock = { locks++; true }
                f.renderer.present(FlutterCredentialRequest(
                    flow, if (flow == CredentialFlow.UNLOCK) WalletPasscodePurpose.UNLOCK else WalletPasscodePurpose.SET,
                    WalletCredentialMethod.PASSWORD, setOf(CredentialAction.BACK),
                    deadline = { null }, current = { true },
                    attempt = { _, _ -> error("Retirement cannot authenticate") },
                    cancel = { done -> cancellations++; done(Result.success(Unit)) },
                    completed = { assertTrue(it.isFailure) },
                ))
                f.renderer.idle()
                val fields = f.renderer.calls.last { it.method == "presentCredential" }.arguments as Map<*, *>
                val ticket = checkNotNull(SecretCredentialProtocol.identity(fields))
                val epoch = f.get("vaultInspectEpoch")
                assertEquals(SecretCredentialStatus.ACCEPTED, f.renderer.retire(ticket))
                f.renderer.idle()
                assertEquals(SecretCredentialStatus.STALE_ROUTE, f.renderer.retire(ticket))
                assertEquals(1, cancellations)
                assertEquals(true, f.get("isForeground"))
                if (flow == CredentialFlow.UNLOCK) {
                    assertEquals(1, locks)
                    assertEquals((epoch as Long) + 1, f.get("vaultInspectEpoch"))
                    assertEquals("walletSelectionRetired", messenger.calls.single().method)
                } else {
                    assertEquals(0, locks)
                    assertEquals(epoch, f.get("vaultInspectEpoch"))
                    assertTrue(messenger.calls.isEmpty())
                }
                assertFalse(f.renderer.inputActive)
                assertFalse(f.renderer.calls.any { it.method == "releaseCredential" })
            } finally { f.close() }
        }
    }

    @Test fun openInspectionWithoutOldLeaseDoesNotInventAFrameAndNonReadyInventoryCannotAdoptOne() {
        val messenger = Messenger()
        val f = Fixture(messenger)
        try {
            f.call("retireWalletEntryWaiting")
            assertEquals("opened", (inspect(f).value as Map<*, *>)["status"])
            assertTrue(messenger.calls.isEmpty())
        } finally { f.close() }
        val other = Fixture(Messenger())
        try {
            other.completed(true)
            other.activity.inventory = AndroidVaultInventory(VaultInventoryState.UNAVAILABLE)
            assertEquals("observed", (inspect(other).value as Map<*, *>)["status"])
            assertNotNull(other.waiting)
            assertEquals(1, other.messenger!!.calls.size)
        } finally { other.close() }
    }

    @Test fun emptyInspectionAfterBackgroundSetupReleaseRequiresFreshPaintedWelcome() {
        val messenger = Messenger()
        val f = Fixture(messenger)
        try {
            f.call("retireWalletEntryWaiting")
            messenger.calls.clear()
            var cancelled = 0
            var completed = 0
            val credential = f.renderer.present(FlutterCredentialRequest(
                CredentialFlow.CREATE, WalletPasscodePurpose.SET, WalletCredentialMethod.PIN,
                setOf(CredentialAction.BACK), deadline = { null }, current = { true },
                attempt = { _, _ -> error("Cancelled setup cannot submit a credential") },
                cancel = { done -> cancelled++; done(Result.success(Unit)) },
                completed = { completed++ },
            ))
            f.renderer.idle()
            credential.interrupt(VaultFailure(VaultFailureCode.CANCELLED))
            f.renderer.idle()
            credential.nativeHandoffCompleted()
            assertEquals("waiting", (messenger.calls.last().arguments as Map<*, *>)["surface"])
            messenger.replySurface()
            assertTrue(f.renderer.calls.any { it.method == "releaseCredential" })
            f.set("isForeground", false)
            f.renderer.host.interrupt(VaultFailure(VaultFailureCode.INACTIVE))
            f.renderer.idle()
            assertEquals(1, cancelled)
            assertEquals(1, completed)
            assertEquals(2, f.parent.childCount)

            f.set("isForeground", true)
            f.activity.inventory = AndroidVaultInventory(VaultInventoryState.EMPTY)
            assertEquals("observed", (inspect(f).value as Map<*, *>)["status"])
            assertEquals("welcome", (messenger.calls.last().arguments as Map<*, *>)["surface"])
            assertEquals("Inspection alone must retain the cover until actual paint", 2, f.parent.childCount)
            messenger.replySurface()
            assertEquals(1, f.parent.childCount)
            assertEquals(1, cancelled)
            assertEquals(1, completed)
        } finally { f.close() }
    }

    @Test fun emptyInspectionWithoutCoverDebtDoesNotInventAWelcomeFrame() {
        val messenger = Messenger()
        val f = Fixture(messenger)
        try {
            f.call("retireWalletEntryWaiting")
            messenger.calls.clear()
            f.activity.inventory = AndroidVaultInventory(VaultInventoryState.EMPTY)
            assertEquals("observed", (inspect(f).value as Map<*, *>)["status"])
            assertTrue(messenger.calls.isEmpty())
            assertEquals(1, f.parent.childCount)
        } finally { f.close() }
    }

    @Test fun foregroundReadinessDrainsRevokedEntryAfterItsInspectionEpochWasRetired() {
        val messenger = Messenger()
        val f = Fixture(messenger)
        var cancellations = 0
        var completions = 0
        var releases = 0
        try {
            f.call("retireWalletEntryWaiting")
            messenger.calls.clear()
            val credential = f.renderer.present(FlutterCredentialRequest(
                CredentialFlow.UNLOCK, WalletPasscodePurpose.UNLOCK, WalletCredentialMethod.PASSWORD,
                setOf(CredentialAction.BACK), deadline = { null }, current = { true },
                attempt = { _, _ -> error("An unsubmitted revoked owner cannot authenticate") },
                cancel = { done -> cancellations++; done(Result.success(Unit)) },
                completed = { completions++ },
            ))
            val entry = f.type.declaredConstructors.single().apply { isAccessible = true }
                .newInstance(1L, f.activity.window)
            f.type.getDeclaredField("credential").apply { isAccessible = true }.set(entry, credential)
            f.call("publishWalletEntryWaiting", entry)
            assertSame(entry, f.waiting)
            credential.afterReleased { releases++ }
            f.renderer.idle()
            assertTrue(f.renderer.inputActive)

            // The exact hidden reply may already be in flight when Android
            // retires the inspect epoch. Native cleanup still completes once.
            f.set("isForeground", false)
            f.set("vaultInspectEpoch", 2L)
            credential.interrupt(VaultFailure(VaultFailureCode.INACTIVE))
            f.renderer.idle()
            credential.nativeHandoffCompleted()
            f.renderer.idle()
            assertEquals(1, cancellations)
            assertEquals(1, completions)
            assertEquals(0, releases)
            assertTrue(messenger.calls.isEmpty())

            f.set("isForeground", true)
            f.renderer.host.receive(SecretCredentialRequest.Attach).afterReply?.invoke()
            (f.get("walletPublicPresentationHost") as WalletPublicPresentationHost)
                .attach(mapOf("version" to 2), Reply())
            f.renderer.idle()
            assertEquals("A fresh public handoff must not depend on the retired inspect epoch", 1, messenger.calls.size)
            assertEquals("waiting", (messenger.calls.single().arguments as Map<*, *>)["surface"])
            assertEquals(0, releases)
            messenger.replySurface()
            f.renderer.idle()
            assertEquals(1, releases)
            assertFalse(credential.isCurrentPresentation())
            assertEquals(1, cancellations)
            assertEquals(1, completions)
            assertEquals(1, f.renderer.calls.count { it.method == "presentCredential" })
        } finally { f.close() }
    }

    @Test fun resumedInspectionWaitsForActualRevokedReleaseBeforePresentingFreshEmptyInput() {
        verifyResumedRelease()
    }

    @Test fun queuedInspectionRevalidatesEveryAdmissionFenceAfterRelease() {
        for (change in listOf("epoch", "rust", "storage", "owner", "fault", "engine", "background"))
            verifyResumedRelease(change)
    }

    @Test fun queuedInspectionCancelsPromptlyOnInterruptionAndOnlyNewestRequestCanContinue() {
        for (change in listOf("interrupt", "detach", "close", "transport", "newRequest"))
            verifyResumedRelease(change)
    }

    private fun verifyResumedRelease(change: String? = null) {
        val messenger = Messenger()
        val f = Fixture(messenger)
        val reply = Reply()
        var cancellations = 0
        var completions = 0
        var releases = 0
        var foreignOwner: AndroidVaultStorageGate.Owner? = null
        var currentReply = reply
        try {
            f.call("retireWalletEntryWaiting")
            messenger.calls.clear()
            val old = f.renderer.present(FlutterCredentialRequest(
                CredentialFlow.UNLOCK, WalletPasscodePurpose.UNLOCK, WalletCredentialMethod.PASSWORD,
                setOf(CredentialAction.BACK), deadline = { null }, current = { true },
                attempt = { _, _ -> error("A revoked owner cannot authenticate") },
                cancel = { done -> cancellations++; done(Result.success(Unit)) },
                completed = { completions++ },
            ))
            f.renderer.idle()
            val oldIdentity = f.renderer.calls.last { it.method == "presentCredential" }.arguments
            old.afterReleased { releases++ }
            f.set("isForeground", false)
            f.set("vaultInspectEpoch", 2L)
            old.interrupt(VaultFailure(VaultFailureCode.INACTIVE))
            f.renderer.idle()
            old.nativeHandoffCompleted()
            f.renderer.idle()
            EntryWaitingTestBridge.opened = false
            EntryWaitingTestBridge.selected = false
            f.set("isForeground", true)

            // Real inspect wins the race against the old release ACK. It must
            // remain pending without reserving a new native credential owner.
            f.call("inspectVaultWithViewing", reply)
            drain(f)
            assertNull(reply.error)
            assertEquals(1L, reply.done.count)
            assertNull(f.get("walletFlow"))
            assertEquals(1, f.renderer.calls.count { it.method == "presentCredential" })
            assertEquals(0, releases)

            when (change) {
                "epoch" -> f.set("vaultInspectEpoch", (f.get("vaultInspectEpoch") as Long) + 1)
                "rust" -> (f.get("rustAdmission") as AndroidRustAdmission).transition {}
                "storage" -> AndroidVaultStorageGate.process.reserveOwner().close()
                "owner" -> foreignOwner = AndroidVaultStorageGate.process.reserveOwner()
                "engine" -> f.set("flutterCredentialHost", null)
                "background" -> {
                    f.renderer.host.interrupt(VaultFailure(VaultFailureCode.INACTIVE))
                    f.set("isForeground", false)
                }
                "interrupt" -> f.renderer.host.interrupt(VaultFailure(VaultFailureCode.INACTIVE))
                "detach" -> f.renderer.host.receive(SecretCredentialRequest.Detach)
                "close" -> f.renderer.host.close()
                "transport" -> f.renderer.host.transportFailed()
                "newRequest" -> {
                    currentReply = Reply()
                    f.call("inspectVaultWithViewing", currentReply)
                    drain(f)
                    assertNull(currentReply.error)
                    assertEquals(1L, currentReply.done.count)
                }
            }
            if (change in listOf("interrupt", "detach", "close", "transport", "newRequest", "background")) {
                assertEquals("vault_inactive", reply.error)
                assertEquals(1, reply.deliveries)
            }
            if (change == "close" || change == "background") {
                assertNull(f.get("walletFlow"))
                assertEquals(1, f.renderer.calls.count { it.method == "presentCredential" })
                return
            }

            f.renderer.host.receive(SecretCredentialRequest.Attach).afterReply?.invoke()
            (f.get("walletPublicPresentationHost") as WalletPublicPresentationHost)
                .attach(mapOf("version" to 2), Reply())
            f.renderer.idle()
            assertEquals("waiting", (messenger.calls.last().arguments as Map<*, *>)["surface"])
            if (change == "fault") f.set("recoveryFault", true)
            messenger.replySurface()
            drain(f)
            assertEquals(1, cancellations)
            assertEquals(1, completions)
            if (change != null && change != "newRequest") {
                assertEquals("Fence $change", "vault_inactive", reply.error)
                assertEquals(1, reply.deliveries)
                assertNull(f.get("walletFlow"))
                assertFalse(f.renderer.inputActive)
                assertEquals(1, f.renderer.calls.count { it.method == "presentCredential" })
                return
            }
            assertEquals(1, releases)
            assertFalse(old.isCurrentPresentation())
            assertEquals(2, f.renderer.calls.count { it.method == "presentCredential" })
            assertNotEquals(oldIdentity, f.renderer.calls.last { it.method == "presentCredential" }.arguments)
            assertTrue(f.renderer.inputActive)
            assertEquals("pin", f.renderer.frame?.get("method"))
            assertEquals(1L, currentReply.done.count)
        } finally {
            foreignOwner?.close()
            (f.get("walletFlow") as? AndroidWalletFlow)?.close()
            drain(f)
            if (change == null || change == "newRequest") assertEquals(1, currentReply.deliveries)
            f.close()
        }
    }

    @Test fun emptyWelcomeCannotUncoverAfterInspectionStorageForegroundEngineFaultOrCredentialChanges() {
        for (change in listOf("inspection", "storage", "background", "engine", "fault", "credential")) {
            val messenger = Messenger()
            val f = Fixture(messenger)
            try {
                f.call("retireWalletEntryWaiting")
                messenger.calls.clear()
                f.renderer.host.transportFailed()
                f.activity.inventory = AndroidVaultInventory(VaultInventoryState.EMPTY)
                assertEquals("observed", (inspect(f).value as Map<*, *>)["status"])
                assertEquals("welcome", (messenger.calls.last().arguments as Map<*, *>)["surface"])
                when (change) {
                    "inspection" -> f.set("vaultInspectEpoch", (f.get("vaultInspectEpoch") as Long) + 1)
                    "storage" -> AndroidVaultStorageGate.process.reserveOwner().close()
                    "background" -> f.set("isForeground", false)
                    "engine" -> f.set("flutterCredentialHost", null)
                    "fault" -> f.set("recoveryFault", true)
                    "credential" -> f.renderer.present(FlutterCredentialRequest(
                        CredentialFlow.CREATE, WalletPasscodePurpose.SET, WalletCredentialMethod.PIN,
                        setOf(CredentialAction.BACK), deadline = { null }, current = { true },
                        attempt = { _, _ -> error("A stale public ACK cannot submit input") },
                        cancel = { it(Result.success(Unit)) }, completed = {},
                    ))
                }
                messenger.replySurface()
                assertEquals("Changed $change cannot uncover Welcome", 2, f.parent.childCount)
            } finally { f.close() }
        }
    }

    @Test fun missingSelectionStartsFreshCredentialInputInsteadOfAdoptingOldHomeProof() {
        val f = Fixture(Messenger())
        val reply = Reply()
        try {
            f.completed(true)
            EntryWaitingTestBridge.opened = false
            EntryWaitingTestBridge.selected = false
            f.call("inspectVaultWithViewing", reply)
            repeat(200) {
                f.renderer.idle()
                if (f.renderer.inputActive) return@repeat
                Thread.sleep(5)
            }
            assertEquals(1, f.get("walletFlowKind"))
            assertTrue(f.renderer.inputActive)
            assertEquals("pin", f.renderer.frame?.get("method"))
            assertNotSame(f.lease, f.waiting)
            assertEquals(1L, reply.done.count)
        } finally {
            (f.get("walletFlow") as? AndroidWalletFlow)?.close()
            await(reply)
            f.close()
        }
    }
}
