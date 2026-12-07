package com.keplr.vizor.vault

import android.app.Activity
import android.os.Looper
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer
import java.time.Duration
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class FlutterCredentialPresentationTest {
    private val codec = StandardMethodCodec.INSTANCE
    private class Wire(val call: MethodCall, val reply: BinaryMessenger.BinaryReply?) {
        val fields get() = call.arguments as Map<*, *>
        val identity get() = checkNotNull(SecretCredentialProtocol.identity(fields))
        fun rendered(surface: String, rendered: Boolean = true) = reply!!.reply(StandardMethodCodec.INSTANCE.encodeSuccessEnvelope(
            identity.fields() + mapOf("surface" to surface, "rendered" to rendered)).apply { flip() })
        fun activated() = reply!!.reply(StandardMethodCodec.INSTANCE.encodeSuccessEnvelope(
            identity.fields() + ("accepted" to true)).apply { flip() })
    }
    private class Messenger : BinaryMessenger {
        val calls = mutableListOf<Wire>()
        var handler: BinaryMessenger.BinaryMessageHandler? = null
        override fun send(channel: String, message: ByteBuffer?) = send(channel, message, null)
        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {
            calls += Wire(StandardMethodCodec.INSTANCE.decodeMethodCall(message!!.duplicate().apply { flip() }), callback)
        }
        override fun setMessageHandler(channel: String, value: BinaryMessenger.BinaryMessageHandler?) { handler = value }
        fun request(method: String, fields: Map<String, Any?>): SecretCredentialStatus {
            var result: ByteArray? = null
            handler!!.onMessage(StandardMethodCodec.INSTANCE.encodeMethodCall(MethodCall(method, fields)).apply { flip() }) {
                val packet = it!!.duplicate().apply { flip() }
                result = ByteArray(packet.remaining()).also(packet::get)
            }
            return SecretCredentialStatus.entries.single { it.envelope().contentEquals(result) }
        }
        fun last(method: String) = calls.last { it.call.method == method }
    }
    private inner class Fixture(val purpose: WalletPasscodePurpose = WalletPasscodePurpose.UNLOCK) {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        val parent: ViewGroup = activity.findViewById(android.R.id.content)
        val underlay = FrameLayout(activity).apply { setBackgroundColor(0xffeeeeee.toInt()) }
        val messenger = Messenger()
        val cover = CredentialNativeCover(activity)
        var foreground = true
        var ownerCurrent = true
        var cancelled = 0
        var completions = 0
        var nativeCallback: ((Result<ByteArray?>) -> Unit)? = null
        var nativeAttempts = 0
        var nativeBorrow: ByteArray? = null
        var forwarded: ByteArray? = null
        var deadline: Long? = null
        val host = FlutterCredentialHost(activity, messenger, { foreground }, cover)
        lateinit var route: FlutterCredentialHost.Presentation
        init { parent.addView(underlay, ViewGroup.LayoutParams(-1, -1)) }
        fun begin(attach: Boolean = true, nativeSurface: CredentialNativeSurface? = null,
            actions: Set<CredentialAction> = setOf(CredentialAction.BACK, CredentialAction.CANCEL)) {
            route = host.present(FlutterCredentialRequest(
                when (purpose) {
                    WalletPasscodePurpose.SET -> CredentialFlow.CREATE
                    WalletPasscodePurpose.REAUTHORIZE -> CredentialFlow.PHRASE
                    else -> CredentialFlow.UNLOCK
                },
                purpose, WalletCredentialMethod.PIN, actions,
                deadline = { deadline }, current = { ownerCurrent }, nativeSurface = nativeSurface,
                attempt = { bytes, reply ->
                    nativeAttempts++
                    forwarded = bytes
                    nativeBorrow = bytes.copyOf()
                    nativeCallback = reply
                }, cancel = { done -> cancelled++; done(Result.success(Unit)) },
                completed = { completions++; it.getOrNull()?.fill(0) },
            ))
            if (attach) {
                assertEquals(SecretCredentialStatus.ACCEPTED, messenger.request("attach", mapOf("version" to 1)))
                idle()
            }
        }
        fun activate() {
            messenger.last("presentCredential").rendered("pin")
            messenger.last("activateCredential").activated()
        }
        fun submit(): SecretCredentialStatus = messenger.request("submitCredential",
            messenger.last("presentCredential").identity.fields() + mapOf(
                "primary" to byteArrayOf(49, 50, 51, 52, 53, 54), "confirmation" to null))
        fun result() {
            nativeBorrow?.fill(0)
            nativeCallback!!.invoke(Result.success(ByteArray(0)))
            idle()
        }
        fun stop() { host.close(); idle(); controller.pause().stop().destroy() }
    }
    private fun idle() = shadowOf(Looper.getMainLooper()).idle()

    private enum class PendingAck { PRESENT, ACTIVATE, CONCEAL, RELEASE }
    private enum class Interruption { SINGLE_INACTIVE, REPEATED_INACTIVE, RETURN_BEFORE_ACK, BACKGROUND_TERMINATION }

    private fun verifyPendingAckInterruptions(kind: PendingAck, rearm: Boolean = false) {
        for (interruption in Interruption.entries) {
            val label = "$kind/$interruption/rearm=$rearm"
            val f = Fixture()
            try {
                val deadline = SystemClock.elapsedRealtime() + 120_000
                f.deadline = deadline
                f.begin()
                val held = when (kind) {
                    PendingAck.PRESENT -> f.messenger.last("presentCredential")
                    PendingAck.ACTIVATE -> {
                        f.messenger.last("presentCredential").rendered("pin")
                        f.messenger.last("activateCredential")
                    }
                    PendingAck.CONCEAL, PendingAck.RELEASE -> {
                        f.activate(); f.submit(); idle()
                        if (rearm) {
                            f.nativeBorrow?.fill(0)
                            f.nativeCallback!!.invoke(Result.failure(VaultFailure(VaultFailureCode.PASSCODE_MISMATCH)))
                            idle()
                        } else f.result()
                        if (kind == PendingAck.RELEASE) {
                            f.route.nativeHandoffCompleted()
                            f.messenger.last("concealCredential").rendered("hidden")
                            f.route.publicOpaqueFrameAccepted()
                            f.messenger.last("releaseCredential")
                        } else f.messenger.last("concealCredential")
                    }
                }
                val attempts = f.nativeAttempts
                val activations = f.messenger.calls.count { it.call.method == "activateCredential" }
                var released = 0
                f.route.afterReleased { released++ }
                val acknowledged = mutableSetOf<Wire>()
                fun acknowledge(wire: Wire) {
                    if (!acknowledged.add(wire)) return
                    when (wire.call.method) {
                        "presentCredential" -> wire.rendered("pin")
                        "activateCredential" -> wire.activated()
                        "concealCredential" -> wire.rendered("hidden")
                        "releaseCredential" -> wire.rendered("released")
                        else -> error(label)
                    }
                }
                fun inactive() {
                    f.foreground = false
                    f.host.interrupt(VaultFailure(VaultFailureCode.INACTIVE))
                    idle()
                }
                fun resume() {
                    f.foreground = true
                    f.messenger.request("attach", mapOf("version" to 1)); idle()
                }
                inactive()
                if (interruption == Interruption.REPEATED_INACTIVE) { resume(); inactive() }
                if (interruption == Interruption.RETURN_BEFORE_ACK) resume()
                acknowledge(held); idle()
                assertEquals(label, 1, f.completions)
                assertEquals(label, attempts, f.nativeAttempts)
                assertEquals(label, 1, f.messenger.calls.count { it.call.method == "presentCredential" })
                assertEquals(label, activations, f.messenger.calls.count { it.call.method == "activateCredential" })
                assertEquals(label, SecretCredentialStatus.STALE_ROUTE, f.submit())
                f.route.nativeHandoffCompleted()
                if (!f.foreground) assertEquals(label, 2, f.parent.childCount)

                if (interruption == Interruption.BACKGROUND_TERMINATION) {
                    // Engine disposal still cannot rearm input or undo the
                    // native cancellation/completion that already drained.
                    f.host.close(); idle()
                    assertEquals(label, 2, f.parent.childCount)
                } else {
                    resume()
                    f.messenger.calls.lastOrNull { it.call.method == "concealCredential" }?.let(::acknowledge)
                    f.route.publicOpaqueFrameAccepted()
                    f.messenger.calls.lastOrNull { it.call.method == "releaseCredential" }?.let(::acknowledge)
                    f.host.publicSuccessorAccepted()
                    assertEquals(label, 1, released)
                    assertEquals(label, 1, f.parent.childCount)
                }
                shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(120_001))
                assertEquals(label, deadline, f.deadline)
                assertEquals(label, 1, f.completions)
                assertEquals(label, attempts, f.nativeAttempts)
                assertEquals(label, 1, f.messenger.calls.count { it.call.method == "presentCredential" })
            } finally { f.stop() }
        }
    }

    @Test fun presentAckInterruptionMatrix() = verifyPendingAckInterruptions(PendingAck.PRESENT)
    @Test fun activateAckInterruptionMatrix() = verifyPendingAckInterruptions(PendingAck.ACTIVATE)
    @Test fun terminalConcealAckInterruptionMatrix() = verifyPendingAckInterruptions(PendingAck.CONCEAL)
    @Test fun releaseAckInterruptionMatrix() = verifyPendingAckInterruptions(PendingAck.RELEASE)
    @Test fun rearmConcealAckInterruptionMatrix() = verifyPendingAckInterruptions(PendingAck.CONCEAL, rearm = true)

    @Test fun realTransportAdoptsOnceAndNativeCompletionDoesNotWaitForHiddenAck() {
        val f = Fixture()
        try {
            f.begin()
            assertEquals(2, f.parent.childCount)
            assertEquals(SecretCredentialStatus.INACTIVE, f.submit())
            f.activate()
            assertEquals(1, f.parent.childCount)
            assertEquals(SecretCredentialStatus.ACCEPTED, f.submit())
            assertNull(f.nativeBorrow)
            assertEquals(SecretCredentialStatus.INACTIVE, f.submit())
            idle()
            assertTrue(f.forwarded!!.all { it == 0.toByte() })
            assertTrue(f.nativeBorrow!!.any { it != 0.toByte() })
            f.result()
            assertEquals(1, f.completions)
            assertEquals(2, f.parent.childCount)
            var publicPublished = false
            f.route.afterSecretHidden { publicPublished = true }
            f.route.nativeHandoffCompleted()
            assertFalse(publicPublished)
            assertTrue(f.messenger.calls.none { it.call.method == "releaseCredential" })
            f.messenger.last("concealCredential").rendered("hidden")
            assertTrue(publicPublished)
            assertTrue(f.messenger.calls.none { it.call.method == "releaseCredential" })
            f.route.publicOpaqueFrameAccepted()
            f.messenger.last("releaseCredential").rendered("released")
            assertEquals(1, f.parent.childCount)
        } finally { f.stop() }
    }

    @Test fun successfulReleaseWhileBackgroundedRetiresOwnerButWaitsForFreshPublicUncovering() {
        val f = Fixture()
        try {
            f.begin(); f.activate(); f.submit(); idle(); f.result()
            f.route.nativeHandoffCompleted()
            f.messenger.last("concealCredential").rendered("hidden")
            f.route.publicOpaqueFrameAccepted()
            val release = f.messenger.last("releaseCredential")
            var released = 0
            f.route.afterReleased { released++ }
            f.foreground = false
            f.host.interrupt(VaultFailure(VaultFailureCode.INACTIVE))
            release.rendered("released")
            assertEquals(1, released)
            assertEquals(2, f.parent.childCount)
            assertEquals(SecretCredentialStatus.STALE_ROUTE, f.submit())
            f.host.publicSuccessorAccepted()
            assertEquals(2, f.parent.childCount)
            f.foreground = true
            f.messenger.request("attach", mapOf("version" to 1)); idle()
            assertEquals(2, f.parent.childCount)
            f.host.publicSuccessorAccepted()
            assertEquals(1, f.parent.childCount)
            f.begin()
            release.rendered("released")
            assertEquals(2, f.parent.childCount)
            assertEquals(1, released)
            f.activate()
            assertEquals(1, f.parent.childCount)
        } finally { f.stop() }
    }

    @Test fun malformedBackgroundReleaseCannotRetireOwnerOrUsePublicProofToUncover() {
        val f = Fixture()
        try {
            f.begin(); f.activate(); f.submit(); idle(); f.result()
            f.route.nativeHandoffCompleted()
            f.messenger.last("concealCredential").rendered("hidden")
            f.route.publicOpaqueFrameAccepted()
            val release = f.messenger.last("releaseCredential")
            var released = 0
            f.route.afterReleased { released++ }
            f.foreground = false
            f.host.interrupt(VaultFailure(VaultFailureCode.INACTIVE))
            release.reply!!.reply(codec.encodeSuccessEnvelope(release.identity.fields() +
                mapOf("revision" to release.identity.revision + 1, "surface" to "released", "rendered" to true)).apply { flip() })
            f.foreground = true
            f.messenger.request("attach", mapOf("version" to 1)); idle()
            f.host.publicSuccessorAccepted()
            assertEquals(0, released)
            assertEquals(2, f.parent.childCount)
            assertEquals(SecretCredentialStatus.STALE_ROUTE, f.submit())
        } finally { f.stop() }
    }

    @Test fun pinSetConfirmationCannotSkipHiddenFrameOrCallNativeComparisonTwice() {
        val f = Fixture(WalletPasscodePurpose.SET)
        try {
            f.begin(); f.activate()
            val old = f.messenger.last("presentCredential").identity
            assertEquals(SecretCredentialStatus.ACCEPTED, f.submit())
            idle()
            assertNull(f.nativeBorrow)
            assertEquals(1, f.messenger.calls.count { it.call.method == "presentCredential" })
            f.messenger.last("concealCredential").rendered("hidden")
            assertEquals("confirm", f.messenger.last("presentCredential").fields["purpose"])
            assertTrue(f.messenger.last("presentCredential").identity.revision > old.revision)
            assertEquals(SecretCredentialStatus.STALE_ROUTE, f.messenger.request("submitCredential", old.fields() + mapOf(
                "primary" to byteArrayOf(49, 50, 51, 52, 53, 54), "confirmation" to null)))
            f.activate()
            assertEquals(SecretCredentialStatus.ACCEPTED, f.submit())
            idle()
            assertNotNull(f.nativeBorrow)
            f.result()
            assertEquals(1, f.completions)
        } finally { f.stop() }
    }

    @Test fun backgroundBeforeActivationRevokesInputAndLateAckCannotUncover() {
        val f = Fixture()
        try {
            f.begin()
            f.messenger.last("presentCredential").rendered("pin")
            val activation = f.messenger.last("activateCredential")
            f.foreground = false
            f.host.interrupt(VaultFailure(VaultFailureCode.INACTIVE))
            activation.activated()
            idle()
            assertEquals(1, f.cancelled)
            assertEquals(1, f.completions)
            assertEquals(2, f.parent.childCount)
            assertEquals(SecretCredentialStatus.STALE_ROUTE, f.submit())
            assertNull(f.nativeBorrow)
        } finally { f.stop() }
    }

    @Test fun originalDeadlineCancelsWithoutAnyDartInputOrRenewal() {
        val f = Fixture()
        try {
            f.deadline = SystemClock.elapsedRealtime() + 1000
            f.begin(); f.activate()
            shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(1001))
            assertEquals(1, f.cancelled)
            assertEquals(1, f.completions)
            assertEquals(2, f.parent.childCount)
            assertNull(f.nativeBorrow)
        } finally { f.stop() }
    }

    @Test fun negativeFrameAckRequiresMountedReadinessAndFreshHiddenBarrier() {
        val f = Fixture()
        try {
            f.deadline = SystemClock.elapsedRealtime() + 1000
            f.begin()
            val old = f.messenger.last("presentCredential")
            old.rendered("pin", false)
            assertEquals(SecretCredentialStatus.INACTIVE, f.submit())
            assertEquals(2, f.parent.childCount)
            assertEquals(SecretCredentialStatus.ACCEPTED, f.messenger.request("attach", mapOf("version" to 1)))
            idle()
            val hidden = f.messenger.last("concealCredential")
            assertTrue(hidden.identity.revision > old.identity.revision)
            old.rendered("pin")
            assertTrue(f.messenger.calls.none { it.call.method == "activateCredential" })
            hidden.rendered("hidden")
            assertTrue(f.messenger.last("presentCredential").identity.revision > hidden.identity.revision)
            f.activate()
            assertEquals(1, f.parent.childCount)
            shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(1001))
            assertEquals(1, f.cancelled)
            assertEquals(2, f.parent.childCount)
        } finally { f.stop() }
    }

    @Test fun biometricProviderReceivesReadinessOnlyAfterExactHiddenAck() {
        val f = Fixture()
        try {
            f.begin(); f.activate()
            f.submit(); idle()
            var ready: Boolean? = null
            f.route.concealForBiometrics { ready = it }
            assertNull(ready)
            assertEquals(2, f.parent.childCount)
            val hidden = f.messenger.last("concealCredential")
            hidden.rendered("hidden", false)
            assertNull(ready)
            assertEquals(SecretCredentialStatus.STALE_ROUTE, f.submit())
            assertEquals(SecretCredentialStatus.ACCEPTED, f.messenger.request("attach", mapOf("version" to 1)))
            idle()
            val fresh = f.messenger.last("concealCredential")
            assertTrue(fresh.identity.revision > hidden.identity.revision)
            hidden.rendered("hidden")
            assertNull(ready)
            fresh.rendered("hidden")
            assertEquals(true, ready)
        } finally { f.stop() }
    }

    @Test fun backgroundRevokesPendingBiometricAndResumeCannotRearmOriginalTicket() {
        val f = Fixture()
        try {
            f.begin(); f.activate(); f.submit(); idle()
            var ready: Boolean? = null
            f.route.concealForBiometrics { ready = it }
            val hidden = f.messenger.last("concealCredential")
            f.foreground = false
            f.host.interrupt(VaultFailure(VaultFailureCode.INACTIVE))
            assertEquals(false, ready)
            f.foreground = true
            assertEquals(SecretCredentialStatus.ACCEPTED, f.messenger.request("attach", mapOf("version" to 1)))
            idle()
            hidden.rendered("hidden")
            assertEquals(1, f.messenger.calls.count { it.call.method == "presentCredential" })
            assertEquals(SecretCredentialStatus.STALE_ROUTE, f.submit())
            assertEquals(2, f.parent.childCount)
        } finally { f.stop() }
    }

    @Test fun staleOwnerActionImmediatelyCoversAndRevokesThePresentation() {
        val f = Fixture()
        try {
            f.begin(); f.activate()
            f.ownerCurrent = false
            assertEquals(SecretCredentialStatus.INACTIVE, f.messenger.request("credentialAction",
                f.messenger.last("presentCredential").identity.fields() + ("action" to "cancel")))
            idle()
            assertEquals(2, f.parent.childCount)
            assertEquals(1, f.cancelled)
            assertNull(f.nativeBorrow)
        } finally { f.stop() }
    }

    @Test fun delayedFrameAckAfterNativeWaitExpiresRequiresFreshReadyRevision() {
        val f = Fixture()
        try {
            f.deadline = SystemClock.elapsedRealtime() + 120_000
            f.begin(); f.activate(); f.submit(); idle()
            f.nativeBorrow?.fill(0)
            f.nativeCallback!!.invoke(Result.failure(VaultFailure(VaultFailureCode.PASSCODE_DELAYED, waitMs = 60_000)))
            idle()
            f.messenger.last("concealCredential").rendered("hidden")
            val delayed = f.messenger.last("presentCredential")
            assertEquals("delayed", delayed.fields["feedback"])
            val activations = f.messenger.calls.count { it.call.method == "activateCredential" }
            shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(60_001))
            delayed.rendered("pin")
            assertEquals(activations, f.messenger.calls.count { it.call.method == "activateCredential" })
            val hidden = f.messenger.last("concealCredential")
            assertTrue(hidden.identity.revision > delayed.identity.revision)
            assertEquals(2, f.parent.childCount)
            hidden.rendered("hidden")
            val ready = f.messenger.last("presentCredential")
            assertTrue(ready.identity.revision > hidden.identity.revision)
            assertEquals("none", ready.fields["feedback"])
            assertEquals(0L, ready.fields["remainingMs"])
            f.activate()
            assertEquals(1, f.parent.childCount)
        } finally { f.stop() }
    }

    @Test fun cancelledOrExpiredBeforeFirstAttachReconcilesOnlyAHiddenReleaseBarrier() {
        for (expired in listOf(false, true)) {
            val f = Fixture()
            try {
                f.deadline = SystemClock.elapsedRealtime() + 1000
                f.begin(attach = false)
                if (expired) shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(1001))
                else { f.host.interrupt(VaultFailure(VaultFailureCode.INACTIVE)); idle() }
                assertEquals(1, f.cancelled)
                assertEquals(1, f.completions)
                f.route.nativeHandoffCompleted()
                assertTrue(f.messenger.calls.isEmpty())
                assertEquals(SecretCredentialStatus.ACCEPTED, f.messenger.request("attach", mapOf("version" to 1)))
                idle()
                val hidden = f.messenger.last("concealCredential")
                assertTrue(hidden.identity.revision >= 3)
                assertTrue(f.messenger.calls.none { it.call.method == "presentCredential" })
                hidden.rendered("hidden")
                f.route.publicOpaqueFrameAccepted()
                f.messenger.last("releaseCredential").rendered("released")
                assertEquals(1, f.parent.childCount)
                assertNull(f.nativeBorrow)
            } finally { f.stop() }
        }
    }

    @Test fun engineWithoutCredentialOwnerCannotLeaveAPhantomDrainOnItsSuccessor() {
        val f = Fixture()
        var next: FlutterCredentialHost? = null
        try {
            f.host.close()
            assertEquals(2, f.parent.childCount)
            next = FlutterCredentialHost(f.activity, Messenger(), { true }, f.cover)
            // Only the replacement engine's actual public frame receipt can
            // release its cover. Closing an empty old host owns no native work.
            f.host.publicSuccessorAccepted()
            assertEquals(2, f.parent.childCount)
            next.publicSuccessorAccepted()
            assertEquals(1, f.parent.childCount)
        } finally { next?.close(); f.stop() }
    }

    @Test fun nativeWordSuccessorKeepsFlutterSiblingsHiddenAfterCredentialCoverRelease() {
        val f = Fixture(WalletPasscodePurpose.REAUTHORIZE)
        try {
            val native = FrameLayout(f.activity).apply { setBackgroundColor(0xffeeeeee.toInt()) }
            f.underlay.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            f.parent.addView(native, ViewGroup.LayoutParams(-1, -1))
            val surface = CredentialNativeSurface(native,
                listOf(f.underlay to View.IMPORTANT_FOR_ACCESSIBILITY_AUTO)) { true }
            f.begin(nativeSurface = surface); f.activate()
            assertEquals(View.INVISIBLE, native.visibility)
            assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_AUTO, f.underlay.importantForAccessibility)
            f.submit(); idle(); f.result()
            f.route.nativeOpaqueSuccessorInstalled(checkNotNull(surface.resume()))
            f.route.nativeHandoffCompleted()
            f.messenger.last("concealCredential").rendered("hidden")
            f.messenger.last("releaseCredential").rendered("released")
            assertTrue(native.isShown)
            assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_AUTO, native.importantForAccessibility)
            assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS, f.underlay.importantForAccessibility)
        } finally { f.stop() }
    }

    @Test fun acknowledgedCooldownAllowsOnlyAdvertisedCancellationAndNoInputOrMethodSwitch() {
        for (action in listOf("back", "cancel", "systemBack")) {
            val f = Fixture()
            try {
                f.deadline = SystemClock.elapsedRealtime() + 120_000
                f.begin(actions = setOf(CredentialAction.BACK, CredentialAction.CANCEL, CredentialAction.SWITCH_PASSWORD))
                f.activate(); f.submit(); idle()
                f.nativeBorrow?.fill(0)
                f.nativeCallback!!.invoke(Result.failure(VaultFailure(VaultFailureCode.PASSCODE_DELAYED, waitMs = 60_000)))
                idle()
                f.messenger.last("concealCredential").rendered("hidden")
                val delayed = f.messenger.last("presentCredential")
                assertEquals("delayed", delayed.fields["feedback"])
                fun navigate(value: String) = f.messenger.request("credentialAction", delayed.identity.fields() + ("action" to value))
                assertEquals(SecretCredentialStatus.INACTIVE, navigate("cancel"))
                delayed.rendered("pin")
                assertEquals(SecretCredentialStatus.INACTIVE, f.submit())
                assertEquals(SecretCredentialStatus.INACTIVE, navigate("switchToPassword"))
                assertEquals(0, f.cancelled)
                if (action == "systemBack") assertTrue(f.route.handleBack())
                else {
                    assertEquals(SecretCredentialStatus.ACCEPTED, navigate(action))
                    assertEquals(SecretCredentialStatus.INACTIVE, navigate(action))
                }
                idle()
                assertEquals(1, f.cancelled)
                assertEquals(1, f.completions)
            } finally { f.stop() }
        }
    }

    @Test fun releaseAdmissionIsBoundedAndRequiresNativeDrainAndActualReleaseReply() {
        val f = Fixture()
        var completed = 0
        var rejected = 0
        try {
            f.begin(); f.activate()
            assertFalse(f.host.awaitRevokedRelease { fail("A live owner cannot queue admission") })
            f.route.interrupt(VaultFailure(VaultFailureCode.INACTIVE)); idle()
            f.messenger.last("concealCredential").rendered("hidden")
            assertFalse(f.host.awaitRevokedRelease { fail("An undrained owner cannot queue admission") })
            f.route.nativeHandoffCompleted()
            assertTrue(f.host.awaitRevokedRelease {
                assertTrue(it.isSuccess)
                completed++
                error("Caller failure cannot retain admission or stop release")
            })
            assertTrue(f.host.awaitRevokedRelease {
                assertEquals(VaultFailureCode.BUSY, (it.exceptionOrNull() as VaultFailure).code)
                rejected++
            })
            f.route.publicOpaqueFrameAccepted()
            val release = f.messenger.last("releaseCredential")
            assertEquals(0, completed)
            assertEquals(1, rejected)
            assertEquals(0, f.nativeAttempts)
            release.rendered("released")
            release.rendered("released")
            assertEquals(1, completed)
            assertFalse(f.route.isCurrentPresentation())
            assertFalse(f.host.awaitRevokedRelease { fail("There is no revoked route") })
            f.begin(); f.activate()
            assertEquals(0, f.nativeAttempts)
        } finally { f.stop() }
    }

    @Test fun publicGuidanceCannotUncoverLiveUnhiddenOrInactiveCredentialOwners() {
        val f = Fixture()
        try {
            f.begin()
            f.host.publicGuidanceAccepted()
            assertEquals(2, f.parent.childCount)
            f.activate()
            f.route.interrupt(VaultFailure(VaultFailureCode.STORAGE)); idle()
            f.host.publicGuidanceAccepted()
            assertEquals(2, f.parent.childCount)
            f.messenger.last("concealCredential").rendered("hidden")
            f.foreground = false
            f.host.publicGuidanceAccepted()
            assertEquals(2, f.parent.childCount)
            f.foreground = true
            f.host.publicGuidanceAccepted()
            assertEquals(1, f.parent.childCount)
            assertTrue(f.route.isCurrentPresentation())
            assertFalse(f.messenger.calls.any { it.call.method == "releaseCredential" })
            assertFalse(f.host.awaitRevokedRelease { fail("Guidance cannot invent native drain") })
            assertEquals(SecretCredentialStatus.STALE_ROUTE, f.submit())
            f.host.interrupt(VaultFailure(VaultFailureCode.INACTIVE))
            assertEquals("A later lifecycle cover cannot reuse old guidance", 2, f.parent.childCount)
            assertEquals(0, f.nativeAttempts)
        } finally { f.stop() }
    }

    @Test fun identityOnlyRetirementRevokesOnceWithoutRearmingInputOrInventingNativeHandoff() {
        val f = Fixture()
        try {
            f.begin(); f.activate()
            val old = f.messenger.last("presentCredential").identity.fields()
            for (field in listOf("id", "generation", "revision")) {
                assertEquals(SecretCredentialStatus.STALE_ROUTE,
                    f.messenger.request("retireCredential", old + (field to Long.MAX_VALUE)))
            }
            assertEquals(0, f.cancelled)
            assertEquals(1, f.parent.childCount)
            f.foreground = false
            f.ownerCurrent = false
            assertEquals(SecretCredentialStatus.ACCEPTED, f.messenger.request("retireCredential", old))
            assertEquals("Revocation covers synchronously before replying", 2, f.parent.childCount)
            assertEquals(SecretCredentialStatus.STALE_ROUTE, f.messenger.request("retireCredential", old))
            idle()
            assertEquals(1, f.cancelled)
            assertEquals(1, f.completions)
            f.messenger.last("concealCredential").rendered("hidden", rendered = false)
            assertFalse(f.messenger.calls.any { it.call.method == "releaseCredential" })
            f.route.nativeHandoffCompleted()
            f.foreground = true
            f.host.receive(SecretCredentialRequest.Attach).afterReply?.invoke()
            f.messenger.last("concealCredential").rendered("hidden")
            assertEquals(1, f.messenger.calls.count { it.call.method == "presentCredential" })
            assertFalse(f.messenger.calls.any { it.call.method == "releaseCredential" })
            f.route.publicOpaqueFrameAccepted()
            f.messenger.last("releaseCredential").rendered("released")
            assertFalse(f.route.isCurrentPresentation())
            f.ownerCurrent = true
            f.begin(); f.activate()
            assertEquals(SecretCredentialStatus.STALE_ROUTE, f.messenger.request("retireCredential", old))
            assertEquals(1, f.cancelled)
            assertEquals(1, f.parent.childCount)
            assertEquals(0, f.nativeAttempts)
        } finally { f.stop() }
    }

    @Test fun pendingReleaseAdmissionFailsOnceAndLateAckCannotReviveIt() {
        for (change in listOf("malformed", "close", "transport", "detach", "interrupt")) {
            val f = Fixture()
            var completions = 0
            try {
                f.begin(); f.activate()
                f.route.interrupt(VaultFailure(VaultFailureCode.INACTIVE)); idle()
                f.messenger.last("concealCredential").rendered("hidden")
                f.route.nativeHandoffCompleted()
                assertTrue(f.host.awaitRevokedRelease {
                    assertTrue("$change must cancel admission", it.isFailure)
                    completions++
                })
                f.route.publicOpaqueFrameAccepted()
                val release = f.messenger.last("releaseCredential")
                when (change) {
                    "malformed" -> release.rendered("hidden")
                    "close" -> f.host.close()
                    "transport" -> f.host.transportFailed()
                    "detach" -> f.host.receive(SecretCredentialRequest.Detach)
                    "interrupt" -> f.host.interrupt(VaultFailure(VaultFailureCode.INACTIVE))
                }
                assertEquals("$change cancels without waiting for a frame", 1, completions)
                release.rendered("released")
                f.host.interrupt(VaultFailure(VaultFailureCode.INACTIVE))
                assertEquals(1, completions)
                assertEquals(1, f.messenger.calls.count { it.call.method == "presentCredential" })
                assertEquals(0, f.nativeAttempts)
            } finally { f.stop() }
        }
    }

    @Test fun nativeSurfaceCannotRestoreAnotherOwnerAndOldEngineCannotRemoveSuccessorCover() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        val parent = activity.findViewById<ViewGroup>(android.R.id.content)
        val flutter = FrameLayout(activity).apply { importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES }
        val native = FrameLayout(activity).apply { setBackgroundColor(0xffeeeeee.toInt()) }
        parent.addView(flutter); parent.addView(native)
        var current = true
        val surface = CredentialNativeSurface(native, listOf(flutter to View.IMPORTANT_FOR_ACCESSIBILITY_YES)) { current }
        val cover = CredentialNativeCover(activity)
        cover.hold(1)
        cover.nativePending(1)
        assertTrue(surface.suspend())
        cover.release(1)
        assertEquals(View.INVISIBLE, native.visibility)
        assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_YES, flutter.importantForAccessibility)
        cover.hold(2)
        cover.release(1)
        assertEquals(3, parent.childCount)
        current = false
        assertNull(surface.resume())
        assertEquals(View.INVISIBLE, native.visibility)
        cover.release(2)
        assertEquals(3, parent.childCount)
        cover.nativeDrained(1)
        cover.release(2)
        assertEquals(2, parent.childCount)
        controller.pause().stop().destroy()
    }
}
