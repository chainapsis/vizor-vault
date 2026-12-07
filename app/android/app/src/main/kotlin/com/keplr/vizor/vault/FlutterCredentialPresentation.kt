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
    private var afterDrain: (() -> Unit)? = null

    fun bindEngine(generation: Long, reconsider: () -> Unit) {
        check(Looper.myLooper() == Looper.getMainLooper())
        check(generation > owner)
        owner = generation
        afterDrain = reconsider
    }

    fun hold(generation: Long) {
        check(Looper.myLooper() == Looper.getMainLooper())
        if (generation < owner) return
        owner = generation
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        val parent = activity.findViewById<ViewGroup>(android.R.id.content) ?: return
        cover?.let { if (it.parent === parent) { it.bringToFront(); return } }
        repeat(parent.childCount) { index ->
            parent.getChildAt(index).let { child ->
                hiddenSiblings += child to child.importantForAccessibility
                child.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            }
        }
        cover = nativeVizorPrivacyCover(activity).apply {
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

    /** Visual covers can exist without a native credential owner. */
    fun nativePending(generation: Long) {
        check(Looper.myLooper() == Looper.getMainLooper())
        check(generation == owner)
        pendingNativeDrains += generation
    }

    /** The mounted native modal now owns these views and their original AX baseline. */
    fun transferAccessibility(generation: Long, views: Set<View>) {
        check(Looper.myLooper() == Looper.getMainLooper())
        if (generation != owner) return
        hiddenSiblings.removeAll { it.first in views }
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

    fun isHeldBy(generation: Long): Boolean {
        check(Looper.myLooper() == Looper.getMainLooper())
        val held = cover ?: return false
        return generation == owner && held.parent === activity.findViewById<ViewGroup>(android.R.id.content)
    }

    fun nativeDrained(generation: Long) {
        check(Looper.myLooper() == Looper.getMainLooper())
        pendingNativeDrains.remove(generation)
        afterDrain?.invoke()
    }
}

/** The same native parent stays owned while Flutter temporarily renders its credential. */
internal class CredentialNativeSurface(
    private val view: ViewGroup,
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
        NativeEntryMotion.cancel(view)
        view.alpha = 1f
        view.translationY = 0f
        view.visibility = View.VISIBLE
        view.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_AUTO
        suspended = false
        return view
    }

    fun successorAccessibilityViews(successor: View): Set<View>? {
        if (successor !== view || suspended || !current() || view.parent !== parent || parent == null) return null
        return (siblings.map { it.first } + view).toSet()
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
    val deadline: () -> Long?,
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
    private val retired: (CredentialFlow) -> Unit = {},
    private val publicWaiting: (Presentation) -> Unit = {},
) : SecretCredentialEndpoint, AutoCloseable {
    private val main = Handler(Looper.getMainLooper())
    private val window = activity.window
    private val generation = nextCredentialPresentationSequence()
    private val channel = SecretCredentialChannel(messenger, this) {
        check(main.post(it)) { "Credential dispatch was not queued" }
    }
    private var attached = false
    private var closed = false
    private var route: Presentation? = null
    private var releaseAdmission: ((Result<Unit>) -> Unit)? = null
    private var safePublicSuccessor = false
    private var readiness = 0L
    val blocksUserBack: Boolean get() = route?.blocksUserBack == true

    init {
        nativeCover.bindEngine(generation) {
            if (currentWindow()) {
                val current = route
                if (current == null && safePublicSuccessor) removeOwnCover()
                else current?.reconsiderCover()
            }
        }
    }

    private fun requireMain() { check(Looper.myLooper() == Looper.getMainLooper()) }
    private fun currentWindow(): Boolean = !closed && activity.window === window &&
        foreground() && !activity.isFinishing && !activity.isDestroyed

    /** One fresh inspect may await only an already revoked, native-drained route. */
    fun awaitRevokedRelease(completed: (Result<Unit>) -> Unit): Boolean {
        requireMain()
        if (!currentWindow() || route?.canAwaitRelease() != true) return false
        if (releaseAdmission != null) {
            completed(Result.failure(VaultFailure(VaultFailureCode.BUSY)))
        } else releaseAdmission = completed
        return true
    }

    fun cancelReleaseAdmission(failure: VaultFailure) {
        requireMain()
        finishReleaseAdmission(Result.failure(failure))
    }

    private fun finishReleaseAdmission(result: Result<Unit>) {
        val completed = releaseAdmission.also { releaseAdmission = null }
        // A caller cannot retain this waiter or interrupt native cleanup.
        completed?.let { runCatching { it(result) } }
    }

    fun present(request: FlutterCredentialRequest): Presentation {
        requireMain()
        if (!currentWindow() || !request.current()) throw VaultFailure(VaultFailureCode.INACTIVE)
        if (route != null) throw VaultFailure(VaultFailureCode.BUSY)
        installCover()
        safePublicSuccessor = false
        return Presentation(request).also {
            route = it
            nativeCover.nativePending(generation)
            it.scheduleOriginalExpiry()
            if (attached) main.post { if (route === it) it.publish() }
        }
    }

    override fun receive(request: SecretCredentialRequest): SecretCredentialDispatch {
        requireMain()
        if (closed) return SecretCredentialDispatch(SecretCredentialStatus.UNAVAILABLE)
        return when (request) {
            SecretCredentialRequest.Attach -> {
                attached = true
                readiness = Math.addExact(readiness, 1)
                SecretCredentialDispatch(SecretCredentialStatus.ACCEPTED) { route?.clientReady() }
            }
            SecretCredentialRequest.Detach -> {
                cancelReleaseAdmission(VaultFailure(VaultFailureCode.CANCELLED))
                attached = false
                installCover()
                route?.interrupt(VaultFailure(VaultFailureCode.CANCELLED))
                SecretCredentialDispatch(SecretCredentialStatus.ACCEPTED)
            }
            is SecretCredentialRequest.Submit -> route?.submit(request)
                ?: SecretCredentialDispatch(SecretCredentialStatus.STALE_ROUTE)
            is SecretCredentialRequest.Action -> route?.action(request)
                ?: SecretCredentialDispatch(SecretCredentialStatus.STALE_ROUTE)
            is SecretCredentialRequest.Retire -> route?.retire(request.identity)
                ?: SecretCredentialDispatch(SecretCredentialStatus.STALE_ROUTE)
        }
    }

    override fun transportFailed() {
        requireMain()
        cancelReleaseAdmission(VaultFailure(VaultFailureCode.STORAGE))
        installCover()
        route?.interrupt(VaultFailure(VaultFailureCode.STORAGE))
    }

    override fun engineDetached() {
        requireMain()
        if (closed) return
        cancelReleaseAdmission(VaultFailure(VaultFailureCode.CANCELLED))
        installCover()
        attached = false
        route?.interrupt(VaultFailure(VaultFailureCode.CANCELLED))
        closed = true
    }

    fun interrupt(failure: VaultFailure) {
        requireMain()
        cancelReleaseAdmission(failure)
        if (route == null) return
        installCover()
        route?.interrupt(failure)
    }

    /** For a fresh exact public frame after an engine has no credential route. */
    fun publicSuccessorAccepted() {
        requireMain()
        if (route == null && currentWindow()) {
            safePublicSuccessor = true
            removeOwnCover()
        }
    }

    fun needsPublicSuccessor(): Boolean {
        requireMain()
        return route == null && !safePublicSuccessor && currentWindow() && nativeCover.isHeldBy(generation)
    }

    fun resumeNativeSuccessor(flow: CredentialFlow): Boolean {
        requireMain()
        return route?.resumeNativeSuccessor(flow) == true
    }

    fun afterRevokedHidden(callback: () -> Unit) {
        requireMain()
        val current = route
        if (current == null) callback()
        else {
            current.interrupt(VaultFailure(VaultFailureCode.STORAGE))
            current.afterSecretHidden(callback)
        }
    }

    fun publicGuidanceAccepted() {
        requireMain()
        route?.publicGuidanceAccepted() ?: publicSuccessorAccepted()
    }

    fun canPublishPublicOpaque(): Boolean = route?.isReadyForPublicOpaque() ?: true

    override fun close() { requireMain(); channel.close() }

    private fun installCover() {
        nativeCover.hold(generation)
    }

    private fun removeOwnCover() {
        nativeCover.release(generation)
    }

    inner class Presentation internal constructor(private val request: FlutterCredentialRequest) : WalletCredentialOverlay, WalletCredentialPresentation {
        private val lease = SecretCredentialLease(nextCredentialPresentationSequence(), generation)
        private val input = WalletCredentialEntry(request.purpose, request.method)
        private var originalDeadline = request.deadline()
        private var deadlineScheduled = false
        private var feedback = CredentialFeedback.NONE
        private var waitUntil = 0L
        private var waitWake: Runnable? = null
        private var ending = false
        private var delivered = false
        private var cancellationRunning = false
        private var queuedInput: ByteArray? = null
        private var hiddenContinuation: (() -> Unit)? = null
        private var nativeSuccessor: View? = null
        private var publicOpaque = false
        private var handoff = false
        private var waitingRequested = false
        private var credentialFrameAccepted = false
        private var visualPending = false
        private var visualFault = false
        private var concealReason = CredentialConcealReason.REPLACED
        private var published = false
        private var pendingBiometric: ((Boolean) -> Unit)? = null
        private var biometricWasPresented = false
        private val releasedWaiters = mutableListOf<() -> Unit>()

        internal fun canAwaitRelease(): Boolean = route === this && ending && handoff && !visualFault

        private fun failVisual() {
            visualFault = true
            cancelReleaseAdmission(VaultFailure(VaultFailureCode.UNAVAILABLE))
        }
        private val hiddenWaiters = mutableListOf<() -> Unit>()
        private val expire = Runnable {
            if (route === this && !ending) interrupt(VaultFailure(VaultFailureCode.EXPIRED))
        }
        override val blocksUserBack: Boolean get() = input.isPending || ending

        private fun live(): Boolean = route === this && currentWindow() && request.current() &&
            retainOriginalDeadline() &&
            (originalDeadline == null || SystemClock.elapsedRealtime() < checkNotNull(originalDeadline))

        private fun retainOriginalDeadline(): Boolean {
            val candidate = request.deadline()
            if (originalDeadline != null && candidate != originalDeadline) return false
            if (originalDeadline == null && candidate != null) originalDeadline = candidate
            scheduleOriginalExpiry()
            return true
        }

        internal fun scheduleOriginalExpiry() {
            if (deadlineScheduled) return
            originalDeadline?.let {
                deadlineScheduled = true
                main.postDelayed(expire, (it - SystemClock.elapsedRealtime()).coerceAtLeast(0))
            }
        }

        private fun allowedActions(): Set<CredentialAction> = if (input.method == WalletCredentialMethod.PIN)
            request.actions - CredentialAction.SWITCH_PIN else request.actions - CredentialAction.SWITCH_PASSWORD

        private fun metadata(): SecretCredentialFrame {
            val remaining = (waitUntil - SystemClock.elapsedRealtime()).coerceIn(0L, 3_600_000L)
            if (feedback == CredentialFeedback.DELAYED && remaining == 0L) {
                // This is already a fresh armed revision under a checked
                // native owner. Publish readiness, never delayed-zero input.
                feedback = CredentialFeedback.NONE
                waitUntil = 0
            }
            return SecretCredentialFrame(
            request.flow,
            when (input.purpose) {
                WalletPasscodePurpose.UNLOCK -> CredentialPurpose.UNLOCK
                WalletPasscodePurpose.OLD_PASSCODE -> CredentialPurpose.CURRENT
                WalletPasscodePurpose.DELETE -> CredentialPurpose.DELETE
                WalletPasscodePurpose.REAUTHORIZE -> CredentialPurpose.AUTHORIZE
                WalletPasscodePurpose.SET -> if (input.confirmingPin) CredentialPurpose.CONFIRM else CredentialPurpose.SET
            }, input.method, allowedActions(), feedback,
                remaining, request.vault, request.signing,
            )
        }

        internal fun publish() {
            requireMain()
            if (ending || !attached || lease.phase != SecretCredentialLease.Phase.ARMED) return
            if (!live()) { interrupt(VaultFailure(VaultFailureCode.INACTIVE)); return }
            val current = metadata()
            val identity = lease.identity
            val ready = readiness
            published = true
            channel.present(identity, current) { reply ->
                if (route !== this || lease.identity != identity || ending) return@present
                val surface = if (input.method == WalletCredentialMethod.PIN) "pin" else "password"
                if (SecretCredentialProtocol.renderedReply(reply, identity, surface) == false) {
                    pendingVisual(ready); return@present
                }
                if (!lease.presented(reply, surface)) {
                    failVisual()
                    interrupt(VaultFailure(VaultFailureCode.UNAVAILABLE)); return@present
                }
                if (!live()) { interrupt(VaultFailure(VaultFailureCode.INACTIVE)); return@present }
                if (current.feedback == CredentialFeedback.DELAYED) {
                    if (waitUntil <= SystemClock.elapsedRealtime()) {
                        feedback = CredentialFeedback.NONE
                        waitUntil = 0
                        replace(CredentialConcealReason.REPLACED)
                        return@present
                    }
                    if (request.nativeSurface?.suspend() == false) {
                        interrupt(VaultFailure(VaultFailureCode.INACTIVE)); return@present
                    }
                    // Delayed input stays disabled. Its acknowledged opaque
                    // frame may be visible without granting input admission.
                    removeOwnCover()
                    credentialFrameAccepted = true
                    val wake = Runnable {
                        if (!ending && route === this && lease.identity == identity) {
                            if (!live()) interrupt(VaultFailure(VaultFailureCode.EXPIRED))
                            else if (SystemClock.elapsedRealtime() >= waitUntil) {
                                feedback = CredentialFeedback.NONE
                                waitUntil = 0
                                replace(CredentialConcealReason.REPLACED)
                            }
                        }
                    }.also { waitWake = it }
                    main.postDelayed(wake, waitUntil - SystemClock.elapsedRealtime())
                    return@present
                }
                if (!lease.beginActivation()) return@present
                channel.activate(identity) { accepted ->
                    if (route !== this || lease.identity != identity || ending) return@activate
                    if (SecretCredentialProtocol.activationReply(accepted, identity) == false) {
                        pendingVisual(ready); return@activate
                    }
                    if (!lease.activated(accepted) || !live() ||
                        request.nativeSurface?.suspend() == false) {
                        interrupt(VaultFailure(VaultFailureCode.INACTIVE)); return@activate
                    }
                    removeOwnCover()
                    credentialFrameAccepted = true
                }
            }
        }

        private fun pendingVisual(sentAtReadiness: Long) {
            visualPending = true
            installCover()
            // The explicit mounted/resumed handshake may have crossed this
            // old reply. Reconcile that newer receipt once, without polling.
            if (readiness > sentAtReadiness) main.post { clientReady() }
        }

        internal fun clientReady() {
            if (route !== this || !attached || !currentWindow() || visualFault) return
            if (!published && !ending) { publish(); return }
            if (!visualPending) return
            visualPending = false
            if (ending || input.isPending || lease.phase == SecretCredentialLease.Phase.CONCEALING) {
                val continuation = hiddenContinuation
                hide(concealReason, continuation)
            } else if (live()) replace(CredentialConcealReason.REPLACED)
            else interrupt(VaultFailure(VaultFailureCode.INACTIVE))
        }

        internal fun retire(identity: SecretCredentialIdentity): SecretCredentialDispatch {
            if (route !== this || ending || identity != lease.identity)
                return SecretCredentialDispatch(SecretCredentialStatus.STALE_ROUTE)
            // Revocation remains valid after foreground/operation admission is
            // lost. Cover and cancel this owner before acknowledging control.
            this@FlutterCredentialHost.interrupt(VaultFailure(VaultFailureCode.INACTIVE))
            retired(request.flow)
            return SecretCredentialDispatch(SecretCredentialStatus.ACCEPTED)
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
            if (!live()) {
                interrupt(VaultFailure(VaultFailureCode.INACTIVE))
                return SecretCredentialDispatch(SecretCredentialStatus.INACTIVE)
            }
            val action = allowedActions().firstOrNull { it.wire == value.action }
                ?: return SecretCredentialDispatch(SecretCredentialStatus.DENIED)
            if (!adoptNavigation(value.identity, action)) return SecretCredentialDispatch(SecretCredentialStatus.INACTIVE)
            return SecretCredentialDispatch(SecretCredentialStatus.ACCEPTED) {
                if (route === this && !ending) navigate(action)
            }
        }

        private fun adoptNavigation(identity: SecretCredentialIdentity, action: CredentialAction): Boolean =
            lease.adopt(identity) ||
                feedback == CredentialFeedback.DELAYED && action in setOf(CredentialAction.BACK, CredentialAction.CANCEL) &&
                lease.adoptWaitingCancellation(identity)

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
                    val queued = main.post {
                        if (ending || route !== this) { outcome.getOrNull()?.fill(0); return@post }
                        val failure = outcome.exceptionOrNull() as? VaultFailure
                        val unlockBiometricRetry = biometricWasPresented && request.flow == CredentialFlow.UNLOCK &&
                            failure?.code in setOf(VaultFailureCode.CANCELLED, VaultFailureCode.UNAVAILABLE)
                        biometricWasPresented = false
                        val advance = input.settled(outcome.isSuccess)
                        when {
                            !live() -> {
                                outcome.getOrNull()?.fill(0)
                                interrupt(VaultFailure(VaultFailureCode.EXPIRED))
                            }
                            unlockBiometricRetry -> {
                                outcome.getOrNull()?.fill(0)
                                feedback = CredentialFeedback.NONE
                                waitUntil = 0
                                replace(CredentialConcealReason.REPLACED)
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
                                // The durable Rust budget's largest delay is one
                                // hour. Reject malformed native feedback instead
                                // of wrapping its clock or inventing a new budget.
                                if (failure!!.waitMs !in 0..3_600_000L) {
                                    interrupt(VaultFailure(VaultFailureCode.INVALID_INPUT))
                                    return@post
                                }
                                feedback = if (failure.waitMs > 0) CredentialFeedback.DELAYED
                                    else if (failure.code == VaultFailureCode.PASSCODE_UNAVAILABLE) CredentialFeedback.DUPLICATE
                                    else CredentialFeedback.MISMATCH
                                waitUntil = if (failure.waitMs > 0) Math.addExact(SystemClock.elapsedRealtime(), failure.waitMs) else 0
                                replace(CredentialConcealReason.REPLACED)
                            }
                            else -> finish(outcome)
                        }
                    }
                    // A terminating main looper never borrows the result. The
                    // native worker still owns its separate drain resources.
                    if (!queued) outcome.getOrNull()?.fill(0)
                }
            } catch (_: Exception) {
                interrupt(VaultFailure(VaultFailureCode.NATIVE))
            } finally {
                // Every existing ingress copies/adopts synchronously. The real
                // worker allocation remains owned by that native coordinator.
                bytes.fill(0)
                if (!ending && !retainOriginalDeadline()) interrupt(VaultFailure(VaultFailureCode.EXPIRED))
            }
        }

        private fun hide(reason: CredentialConcealReason, afterHidden: (() -> Unit)? = null) {
            waitWake?.let(main::removeCallbacks)
            waitWake = null
            credentialFrameAccepted = false
            publicOpaque = false
            waitingRequested = false
            installCover()
            hiddenContinuation = afterHidden
            concealReason = reason
            val identity = lease.conceal() ?: return
            if (!attached) { visualPending = true; return }
            val ready = readiness
            channel.conceal(identity, reason) { reply ->
                if (route !== this || lease.identity != identity) return@conceal
                if (SecretCredentialProtocol.renderedReply(reply, identity, "hidden") == false) {
                    pendingVisual(ready); return@conceal
                }
                if (!lease.hidden(reply)) {
                    failVisual()
                    if (!ending) interrupt(VaultFailure(VaultFailureCode.UNAVAILABLE))
                    return@conceal
                }
                val next = hiddenContinuation.also { hiddenContinuation = null }
                next?.invoke()
                if (ending) hiddenWaiters.toList().also { hiddenWaiters.clear() }.forEach { it() }
                ensurePublicWaiting()
                releaseIfReady()
            }
        }

        private fun replace(reason: CredentialConcealReason) = hide(reason) {
            if (!ending && live() && lease.presentNext() != null) publish()
        }

        override fun concealForBiometrics(ready: (Boolean) -> Unit) {
            requireMain()
            if (ending || !live() || !input.isPending || pendingBiometric != null) { ready(false); return }
            pendingBiometric = ready
            hide(CredentialConcealReason.BIOMETRIC) {
                val callback = pendingBiometric.also { pendingBiometric = null }
                val accepted = !ending && live() && input.isPending
                if (accepted) biometricWasPresented = true
                callback?.invoke(accepted)
            }
        }
        override fun handleBack(): Boolean {
            requireMain()
            if (blocksUserBack || CredentialAction.BACK !in allowedActions()) return true
            if (!live()) interrupt(VaultFailure(VaultFailureCode.INACTIVE))
            else if (adoptNavigation(lease.identity, CredentialAction.BACK)) navigate(CredentialAction.BACK)
            return true
        }
        override fun close() = interrupt(VaultFailure(VaultFailureCode.CANCELLED))

        override fun interrupt(failure: VaultFailure) {
            requireMain()
            if (ending) return
            ending = true
            main.removeCallbacks(expire)
            pendingBiometric?.also { pendingBiometric = null }?.invoke(false)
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

        fun afterReleased(callback: () -> Unit) {
            requireMain()
            if (lease.phase == SecretCredentialLease.Phase.RELEASED) callback()
            else if (route === this) releasedWaiters += callback
        }

        /** Called only after the caller's actual native drain/handoff receipt. */
        override fun nativeHandoffCompleted() {
            requireMain()
            if (route === this && ending) {
                handoff = true
                nativeCover.nativeDrained(generation)
                releaseIfReady()
                ensurePublicWaiting()
            }
        }

        private fun ensurePublicWaiting() {
            if (!ending || !handoff || route !== this || lease.phase != SecretCredentialLease.Phase.HIDDEN || waitingRequested) return
            if (nativeSuccessor?.let { it.isAttachedToWindow && it.isShown && it.alpha == 1f && it.isOpaque } == true) return
            waitingRequested = true
            publicWaiting(this)
        }

        internal fun reconsiderCover() {
            if (!ending && credentialFrameAccepted && live() &&
                (lease.phase == SecretCredentialLease.Phase.ACTIVE ||
                    lease.phase == SecretCredentialLease.Phase.FRAME_READY && waitUntil > SystemClock.elapsedRealtime()))
                removeOwnCover()
        }

        fun isCurrentPresentation(): Boolean = route === this && !closed
        fun isReadyForPublicOpaque(): Boolean = isCurrentPresentation() && ending && lease.phase == SecretCredentialLease.Phase.HIDDEN

        /** Exact v2 opaque waiting/guidance ACK; it grants no native authority. */
        fun publicOpaqueFrameAccepted() { requireMain(); if (route === this && ending) { publicOpaque = true; releaseIfReady() } }

        /** Exact fault-guidance ACK uncovers only public pixels, not the native owner. */
        fun publicGuidanceAccepted() {
            requireMain()
            if (!isReadyForPublicOpaque() || !currentWindow() || visualFault) return
            publicOpaque = true
            removeOwnCover()
            // Failed cleanup retains the hidden route and pending native drain.
            // Only an actual handoff can release the credential barrier.
            releaseIfReady()
        }

        /** Native words/OS successor must already be opaque and mounted. */
        fun nativeOpaqueSuccessorInstalled(view: View) {
            requireMain()
            if (route === this && ending && view.isAttachedToWindow && view.isShown && view.alpha == 1f && view.isOpaque) {
                nativeSuccessor = view
                request.nativeSurface?.successorAccessibilityViews(view)?.let {
                    nativeCover.transferAccessibility(generation, it)
                }
                releaseIfReady()
            }
        }

        internal fun resumeNativeSuccessor(flow: CredentialFlow): Boolean {
            if (route !== this || !ending || request.flow != flow || !currentWindow()) return false
            val successor = request.nativeSurface?.resume() ?: return false
            nativeOpaqueSuccessorInstalled(successor)
            return true
        }

        private fun releaseIfReady() {
            if (!ending || route !== this || !currentWindow()) return
            if (handoff) lease.nativeHandoffCompleted()
            if (publicOpaque) lease.publicOpaqueFrameAccepted()
            nativeSuccessor?.takeIf { it.isAttachedToWindow && it.isShown && it.alpha == 1f && it.isOpaque }
                ?.let { lease.nativeOpaqueSuccessorInstalled() }
            val identity = lease.beginRelease() ?: return
            val ready = readiness
            channel.release(identity) { reply ->
                if (route !== this || lease.identity != identity) return@release
                if (SecretCredentialProtocol.renderedReply(reply, identity, "released") == false) {
                    pendingVisual(ready); return@release
                }
                if (!lease.released(reply)) { failVisual(); return@release }
                route = null
                // A valid release retires this owner even while inactive. The
                // old public proof cannot uncover a later foreground frame.
                safePublicSuccessor = currentWindow()
                if (safePublicSuccessor) removeOwnCover() else installCover()
                val admission = releaseAdmission.also { releaseAdmission = null }
                releasedWaiters.toList().also { releasedWaiters.clear() }.forEach { runCatching { it() } }
                admission?.let { completed -> runCatching {
                    completed(if (currentWindow() && route == null) Result.success(Unit)
                        else Result.failure(VaultFailure(VaultFailureCode.INACTIVE)))
                } }
            }
        }
    }
}
