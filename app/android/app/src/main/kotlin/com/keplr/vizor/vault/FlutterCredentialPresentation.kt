package com.keplr.vizor.vault

import android.app.Activity
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.FrameLayout
import io.flutter.plugin.common.BinaryMessenger
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

private val credentialPresentationSequence = AtomicLong(0)
private fun nextCredentialPresentationSequence(): Long =
    credentialPresentationSequence.incrementAndGet().also { check(it > 0) }

/** One Activity cover. New engines inherit it; stale engines cannot remove it. */
internal class CredentialNativeCover(private val activity: Activity) {
    private val window = activity.window
    private var owner = 0L
    private var cover: View? = null
    private val hiddenSiblings = mutableListOf<Pair<View, Int>>()
    private val pendingNativeDrains = mutableSetOf<Long>()

    fun hold(generation: Long) {
        check(Looper.myLooper() == Looper.getMainLooper())
        if (generation < owner) return
        owner = generation
        pendingNativeDrains += generation
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        val parent = activity.findViewById<ViewGroup>(android.R.id.content) ?: return
        cover?.let { if (it.parent === parent) { it.bringToFront(); return } }
        repeat(parent.childCount) { index ->
            parent.getChildAt(index).let { child ->
                hiddenSiblings += child to child.importantForAccessibility
                child.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            }
        }
        cover = FrameLayout(activity).apply {
            setBackgroundColor(NativeVizorStyle(activity).ground)
            isClickable = true
            isFocusableInTouchMode = true
            isSaveEnabled = false
            isSaveFromParentEnabled = false
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
            importantForContentCapture = View.IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
            filterTouchesWhenObscured = true
            parent.addView(this, ViewGroup.LayoutParams(-1, -1))
        }
    }

    fun release(generation: Long) {
        check(Looper.myLooper() == Looper.getMainLooper())
        if (generation != owner || pendingNativeDrains.any { it != generation }) return
        (cover?.parent as? ViewGroup)?.removeView(cover)
        cover = null
        hiddenSiblings.forEach { (view, previous) ->
            if (view.importantForAccessibility == View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS)
                view.importantForAccessibility = previous
        }
        hiddenSiblings.clear()
    }

    fun nativeDrained(generation: Long) {
        check(Looper.myLooper() == Looper.getMainLooper())
        pendingNativeDrains.remove(generation)
    }
}

/** The same native parent stays owned while Flutter temporarily renders its credential. */
internal class CredentialNativeSurface(
    private val view: View,
    private val siblings: List<Pair<View, Int>>,
    private val current: () -> Boolean,
) {
    private val parent = view.parent
    private var suspended = false
    fun suspend(): Boolean {
        if (!current() || view.parent !== parent || parent == null) return false
        suspended = true
        view.visibility = View.INVISIBLE
        view.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        siblings.forEach { (sibling, previous) -> sibling.importantForAccessibility = previous }
        return true
    }

    /** Caller renders the authorized successor first, beneath the native cover. */
    fun resume(): View? {
        if (!suspended || !current() || view.parent !== parent || parent == null) return null
        siblings.forEach { (sibling, _) ->
            sibling.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        }
        view.visibility = View.VISIBLE
        view.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_AUTO
        suspended = false
        return view
    }
}

internal class FlutterCredentialRequest(
    val flow: CredentialFlow,
    val purpose: WalletPasscodePurpose,
    val method: WalletCredentialMethod,
    val actions: Set<CredentialAction>,
    val vault: CredentialVaultLabel? = null,
    val signing: CredentialSigningHeader? = null,
    /** Original native authorization deadline; presentation never renews it. */
    val deadline: Long?,
    /** Exact operation, selection/mutation and native admission check. */
    val current: () -> Boolean,
    val nativeSurface: CredentialNativeSurface? = null,
    /** Native ingress must synchronously copy/adopt before returning. */
    val attempt: (ByteArray, (Result<ByteArray?>) -> Unit) -> Unit,
    val cancel: ((Result<Unit>) -> Unit) -> Unit,
    val currentAccepted: (() -> Unit)? = null,
    val completed: (Result<ByteArray?>) -> Unit,
)

/** One engine/window registry; contains no authentication or custody authority. */
internal class FlutterCredentialHost(
    private val activity: Activity,
    messenger: BinaryMessenger,
    private val foreground: () -> Boolean,
    private val nativeCover: CredentialNativeCover,
) : SecretCredentialEndpoint, AutoCloseable {
    private val main = Handler(Looper.getMainLooper())
    private val window = activity.window
    private val generation = nextCredentialPresentationSequence()
    private val channel = SecretCredentialChannel(messenger, this) { main.post(it) }
    private var attached = false
    private var closed = false
    private var route: Presentation? = null

    private fun requireMain() { check(Looper.myLooper() == Looper.getMainLooper()) }
    private fun currentWindow(): Boolean = !closed && activity.window === window &&
        foreground() && !activity.isFinishing && !activity.isDestroyed

    fun present(request: FlutterCredentialRequest): Presentation {
        requireMain()
        if (!currentWindow() || !request.current()) throw VaultFailure(VaultFailureCode.INACTIVE)
        if (route != null) throw VaultFailure(VaultFailureCode.BUSY)
        installCover()
        return Presentation(request).also {
            route = it
            it.scheduleOriginalExpiry()
            if (attached) main.post { if (route === it) it.publish() }
        }
    }

    override fun receive(request: SecretCredentialRequest): SecretCredentialDispatch {
        requireMain()
        if (closed) return SecretCredentialDispatch(SecretCredentialStatus.UNAVAILABLE)
        return when (request) {
            SecretCredentialRequest.Attach -> {
                if (attached) SecretCredentialDispatch(SecretCredentialStatus.DENIED)
                else {
                    attached = true
                    SecretCredentialDispatch(SecretCredentialStatus.ACCEPTED) { route?.publish() }
                }
            }
            SecretCredentialRequest.Detach -> {
                attached = false
                installCover()
                route?.interrupt(VaultFailure(VaultFailureCode.CANCELLED))
                SecretCredentialDispatch(SecretCredentialStatus.ACCEPTED)
            }
            is SecretCredentialRequest.Submit -> route?.submit(request)
                ?: SecretCredentialDispatch(SecretCredentialStatus.STALE_ROUTE)
            is SecretCredentialRequest.Action -> route?.action(request)
                ?: SecretCredentialDispatch(SecretCredentialStatus.STALE_ROUTE)
        }
    }

    override fun transportFailed() {
        requireMain()
        installCover()
        route?.interrupt(VaultFailure(VaultFailureCode.STORAGE))
    }

    override fun engineDetached() {
        requireMain()
        if (closed) return
        installCover()
        attached = false
        route?.interrupt(VaultFailure(VaultFailureCode.CANCELLED))
        closed = true
    }

    fun interrupt(failure: VaultFailure) {
        requireMain()
        if (route == null) return
        installCover()
        route?.interrupt(failure)
    }

    override fun close() { requireMain(); channel.close() }

    private fun installCover() {
        nativeCover.hold(generation)
    }

    private fun removeOwnCover() {
        nativeCover.release(generation)
    }

    inner class Presentation internal constructor(private val request: FlutterCredentialRequest) : WalletCredentialOverlay {
        private val lease = SecretCredentialLease(nextCredentialPresentationSequence(), generation)
        private val input = WalletCredentialEntry(request.purpose, request.method)
        private var feedback = CredentialFeedback.NONE
        private var waitUntil = 0L
        private var ending = false
        private var delivered = false
        private var cancellationRunning = false
        private var queuedInput: ByteArray? = null
        private var hiddenContinuation: (() -> Unit)? = null
        private var nativeSuccessor: View? = null
        private var publicOpaque = false
        private var handoff = false
        private val hiddenWaiters = mutableListOf<() -> Unit>()
        private val expire = Runnable {
            if (route === this && !ending) interrupt(VaultFailure(VaultFailureCode.EXPIRED))
        }
        override val blocksUserBack: Boolean get() = input.isPending || ending

        private fun live(): Boolean = route === this && currentWindow() && request.current() &&
            (request.deadline == null || SystemClock.elapsedRealtime() < request.deadline)

        internal fun scheduleOriginalExpiry() {
            request.deadline?.let { main.postDelayed(expire, (it - SystemClock.elapsedRealtime()).coerceAtLeast(0)) }
        }

        private fun allowedActions(): Set<CredentialAction> = if (input.method == WalletCredentialMethod.PIN)
            request.actions - CredentialAction.SWITCH_PIN else request.actions - CredentialAction.SWITCH_PASSWORD

        private fun metadata(): SecretCredentialFrame = SecretCredentialFrame(
            request.flow,
            when (input.purpose) {
                WalletPasscodePurpose.UNLOCK -> CredentialPurpose.UNLOCK
                WalletPasscodePurpose.OLD_PASSCODE -> CredentialPurpose.CURRENT
                WalletPasscodePurpose.DELETE -> CredentialPurpose.DELETE
                WalletPasscodePurpose.REAUTHORIZE -> CredentialPurpose.AUTHORIZE
                WalletPasscodePurpose.SET -> if (input.confirmingPin) CredentialPurpose.CONFIRM else CredentialPurpose.SET
            }, input.method, allowedActions(), feedback,
            (waitUntil - SystemClock.elapsedRealtime()).coerceIn(0L, 3_600_000L), request.vault, request.signing,
        )

        internal fun publish() {
            requireMain()
            if (ending || !attached || lease.phase != SecretCredentialLease.Phase.ARMED) return
            if (!live()) { interrupt(VaultFailure(VaultFailureCode.INACTIVE)); return }
            val current = metadata()
            val identity = lease.identity
            channel.present(identity, current) { reply ->
                if (route !== this || lease.identity != identity || ending) return@present
                if (!lease.presented(reply, if (input.method == WalletCredentialMethod.PIN) "pin" else "password")) {
                    interrupt(VaultFailure(VaultFailureCode.UNAVAILABLE)); return@present
                }
                if (!live()) { interrupt(VaultFailure(VaultFailureCode.INACTIVE)); return@present }
                if (waitUntil > SystemClock.elapsedRealtime()) {
                    if (request.nativeSurface?.suspend() == false) {
                        interrupt(VaultFailure(VaultFailureCode.INACTIVE)); return@present
                    }
                    // Delayed input stays disabled. Its acknowledged opaque
                    // frame may be visible without granting input admission.
                    removeOwnCover()
                    main.postDelayed({
                        if (!ending && route === this && lease.identity == identity) {
                            if (!live()) interrupt(VaultFailure(VaultFailureCode.EXPIRED))
                            else if (SystemClock.elapsedRealtime() >= waitUntil) {
                                feedback = CredentialFeedback.NONE
                                waitUntil = 0
                                replace(CredentialConcealReason.REPLACED)
                            }
                        }
                    }, waitUntil - SystemClock.elapsedRealtime())
                    return@present
                }
                if (!lease.beginActivation()) return@present
                channel.activate(identity) { accepted ->
                    if (route !== this || lease.identity != identity || ending) return@activate
                    if (!lease.activated(accepted) || !live() ||
                        request.nativeSurface?.suspend() == false) {
                        interrupt(VaultFailure(VaultFailureCode.INACTIVE)); return@activate
                    }
                    removeOwnCover()
                }
            }
        }

        internal fun submit(value: SecretCredentialRequest.Submit): SecretCredentialDispatch {
            if (ending || value.identity != lease.identity) return SecretCredentialDispatch(SecretCredentialStatus.STALE_ROUTE)
            if (!live()) {
                interrupt(VaultFailure(VaultFailureCode.EXPIRED))
                return SecretCredentialDispatch(SecretCredentialStatus.EXPIRED)
            }
            if (!lease.adopt(value.identity)) return SecretCredentialDispatch(SecretCredentialStatus.INACTIVE)
            val received = input.consume(value.primary, value.confirmation)
            if (received is WalletCredentialEntry.Input.Submit) queuedInput = received.credential
            return SecretCredentialDispatch(SecretCredentialStatus.ACCEPTED) {
                if (route !== this || ending || !live()) {
                    queuedInput?.fill(0); queuedInput = null
                    if (!ending) interrupt(VaultFailure(VaultFailureCode.INACTIVE))
                } else when (received) {
                    WalletCredentialEntry.Input.ConfirmPin -> replace(CredentialConcealReason.REPLACED)
                    WalletCredentialEntry.Input.ConfirmationMismatch -> {
                        feedback = CredentialFeedback.CONFIRMATION_MISMATCH
                        replace(CredentialConcealReason.REPLACED)
                    }
                    is WalletCredentialEntry.Input.Submit -> runAttempt(received.credential)
                    else -> interrupt(VaultFailure(VaultFailureCode.INVALID_INPUT))
                }
            }
        }

        internal fun action(value: SecretCredentialRequest.Action): SecretCredentialDispatch {
            if (ending || value.identity != lease.identity) return SecretCredentialDispatch(SecretCredentialStatus.STALE_ROUTE)
            if (!live()) return SecretCredentialDispatch(SecretCredentialStatus.INACTIVE)
            val action = allowedActions().firstOrNull { it.wire == value.action }
                ?: return SecretCredentialDispatch(SecretCredentialStatus.DENIED)
            if (!lease.adopt(value.identity)) return SecretCredentialDispatch(SecretCredentialStatus.INACTIVE)
            return SecretCredentialDispatch(SecretCredentialStatus.ACCEPTED) {
                if (route === this && !ending) navigate(action)
            }
        }

        private fun navigate(action: CredentialAction) {
            when (action) {
                CredentialAction.BACK -> if (input.backToSet()) {
                    feedback = CredentialFeedback.NONE
                    replace(CredentialConcealReason.BACK)
                } else interrupt(VaultFailure(VaultFailureCode.CANCELLED, cancelledByUser = true))
                CredentialAction.CANCEL -> interrupt(VaultFailure(VaultFailureCode.CANCELLED, cancelledByUser = true))
                CredentialAction.SWITCH_PIN, CredentialAction.SWITCH_PASSWORD -> {
                    val method = if (action == CredentialAction.SWITCH_PIN) WalletCredentialMethod.PIN else WalletCredentialMethod.PASSWORD
                    if (!input.switchTo(method)) interrupt(VaultFailure(VaultFailureCode.INVALID_INPUT))
                    else { feedback = CredentialFeedback.NONE; replace(CredentialConcealReason.REPLACED) }
                }
            }
        }

        private fun runAttempt(bytes: ByteArray) {
            queuedInput = null
            val settled = AtomicBoolean(false)
            try {
                request.attempt(bytes) { outcome ->
                    if (!settled.compareAndSet(false, true)) {
                        outcome.getOrNull()?.fill(0)
                        return@attempt
                    }
                    main.post {
                    if (ending || route !== this) { outcome.getOrNull()?.fill(0); return@post }
                    val failure = outcome.exceptionOrNull() as? VaultFailure
                    val advance = input.settled(outcome.isSuccess)
                    when {
                        !live() -> {
                            outcome.getOrNull()?.fill(0)
                            interrupt(VaultFailure(VaultFailureCode.EXPIRED))
                        }
                        advance -> {
                            outcome.getOrNull()?.fill(0)
                            request.currentAccepted?.invoke()
                            feedback = CredentialFeedback.NONE
                            replace(CredentialConcealReason.REPLACED)
                        }
                        failure?.code in setOf(VaultFailureCode.PASSCODE_MISMATCH,
                                VaultFailureCode.PASSCODE_UNAVAILABLE, VaultFailureCode.PASSCODE_DELAYED) -> {
                            outcome.getOrNull()?.fill(0)
                            feedback = if (failure!!.waitMs > 0) CredentialFeedback.DELAYED
                                else if (failure.code == VaultFailureCode.PASSCODE_UNAVAILABLE) CredentialFeedback.DUPLICATE
                                else CredentialFeedback.MISMATCH
                            waitUntil = if (failure.waitMs > 0) Math.addExact(SystemClock.elapsedRealtime(), failure.waitMs) else 0
                            replace(CredentialConcealReason.REPLACED)
                        }
                        else -> finish(outcome)
                    }
                    }
                }
            } catch (_: Exception) {
                interrupt(VaultFailure(VaultFailureCode.NATIVE))
            } finally {
                // Every existing ingress copies/adopts synchronously. The real
                // worker allocation remains owned by that native coordinator.
                bytes.fill(0)
            }
        }

        private fun hide(reason: CredentialConcealReason, afterHidden: (() -> Unit)? = null) {
            installCover()
            hiddenContinuation = afterHidden
            val identity = lease.conceal() ?: return
            if (!attached) return
            channel.conceal(identity, reason) { reply ->
                if (route !== this || lease.identity != identity || !lease.hidden(reply)) return@conceal
                val next = hiddenContinuation.also { hiddenContinuation = null }
                next?.invoke()
                if (ending) hiddenWaiters.toList().also { hiddenWaiters.clear() }.forEach { it() }
                releaseIfReady()
            }
        }

        private fun replace(reason: CredentialConcealReason) = hide(reason) {
            if (!ending && live() && lease.presentNext() != null) publish()
        }

        override fun showUnlockBiometrics() { requireMain(); if (!ending) hide(CredentialConcealReason.BIOMETRIC) }
        override fun handleBack(): Boolean {
            requireMain()
            if (blocksUserBack || CredentialAction.BACK !in allowedActions()) return true
            if (lease.adopt(lease.identity)) navigate(CredentialAction.BACK)
            return true
        }
        override fun close() = interrupt(VaultFailure(VaultFailureCode.CANCELLED))

        override fun interrupt(failure: VaultFailure) {
            requireMain()
            if (ending) return
            ending = true
            main.removeCallbacks(expire)
            input.close()
            queuedInput?.fill(0); queuedInput = null
            hide(when (failure.code) {
                VaultFailureCode.EXPIRED -> CredentialConcealReason.EXPIRED
                VaultFailureCode.INACTIVE -> CredentialConcealReason.BACKGROUND
                VaultFailureCode.CANCELLED -> CredentialConcealReason.CANCELLED
                else -> CredentialConcealReason.UNAVAILABLE
            })
            if (cancellationRunning) return
            cancellationRunning = true
            try { request.cancel { cleanup -> main.post {
                deliver(Result.failure(if (cleanup.isSuccess) failure else VaultFailure(VaultFailureCode.STORAGE)))
            } } } catch (_: Exception) { deliver(Result.failure(VaultFailure(VaultFailureCode.STORAGE))) }
        }

        private fun finish(result: Result<ByteArray?>) {
            if (ending) { result.getOrNull()?.fill(0); return }
            ending = true
            main.removeCallbacks(expire)
            input.close()
            hide(CredentialConcealReason.COMPLETED)
            // Actual native completion must not wait for a Dart frame ACK.
            deliver(result)
        }

        private fun deliver(result: Result<ByteArray?>) {
            if (delivered) { result.getOrNull()?.fill(0); return }
            delivered = true
            request.completed(result)
        }

        /** Public waiting/guidance is published only after the hidden ACK. */
        fun afterSecretHidden(callback: () -> Unit) {
            requireMain()
            if (route !== this || !ending) return
            if (lease.phase == SecretCredentialLease.Phase.HIDDEN) callback()
            else hiddenWaiters += callback
        }

        /** Called only after the caller's actual native drain/handoff receipt. */
        fun nativeHandoffCompleted() {
            requireMain()
            if (route === this && ending) {
                handoff = true
                nativeCover.nativeDrained(generation)
                releaseIfReady()
            }
        }

        /** Exact v2 opaque waiting/guidance ACK; it grants no native authority. */
        fun publicOpaqueFrameAccepted() { requireMain(); if (route === this && ending) { publicOpaque = true; releaseIfReady() } }

        /** Native words/OS successor must already be opaque and mounted. */
        fun nativeOpaqueSuccessorInstalled(view: View) {
            requireMain()
            if (route === this && ending && view.isAttachedToWindow && view.isShown && view.alpha == 1f && view.isOpaque) {
                nativeSuccessor = view
                releaseIfReady()
            }
        }

        private fun releaseIfReady() {
            if (!ending || route !== this || !currentWindow()) return
            if (handoff) lease.nativeHandoffCompleted()
            if (publicOpaque) lease.publicOpaqueFrameAccepted()
            nativeSuccessor?.takeIf { it.isAttachedToWindow && it.isShown && it.alpha == 1f && it.isOpaque }
                ?.let { lease.nativeOpaqueSuccessorInstalled() }
            val identity = lease.beginRelease() ?: return
            channel.release(identity) { reply ->
                if (route !== this || lease.identity != identity || !lease.released(reply) || !currentWindow()) return@release
                route = null
                removeOwnCover()
            }
        }
    }
}
