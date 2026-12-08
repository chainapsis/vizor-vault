package com.keplr.vizor.vault

import android.app.Activity
import android.os.Handler
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import java.util.concurrent.atomic.AtomicLong

/** The Activity/window's single OS privacy plate, independent of credential and route completion. */
internal class AppPrivacyCover(
    private val activity: Activity,
    private val osSafe: () -> Boolean,
    private val secretSurfacesSafe: () -> Boolean,
    private val nativeSecretSurface: () -> View? = { null },
    private val protectedWordBorrow: () -> Unit = {},
    private val wordBorrowOpen: () -> Boolean = { false },
    private val showGuidance: () -> Unit = {},
) {
    private val window = activity.window
    private val main = Handler(Looper.getMainLooper())
    private var engine: Any? = null
    private var publisher: ((AppPrivacyTuple) -> Unit)? = null
    private var destroyed = false
    private var cover: View? = null
    private val siblings = mutableMapOf<View, Int>()
    private val gate = AppPrivacyCoverGate(
        AppPrivacyTuple(next(coverEpoch), next(selectionEpoch), AppPrivacyState.UNAVAILABLE),
        { next(coverEpoch) }, { next(selectionEpoch) }, ::protect, ::release,
        { tuple -> publisher?.invoke(tuple) })
    val held: Boolean get() = gate.held

    fun bind(engine: Any, publish: (AppPrivacyTuple) -> Unit) {
        this.engine = engine
        publisher = publish
        gate.requireProtection()
    }

    fun attach(engine: Any, reply: (CredentialOperationReply) -> Unit) {
        reply(CredentialOperationReply.Attached)
        // Registration has returned before the first event can run on the engine.
        main.post { if (current(engine)) publisher?.invoke(gate.current) }
    }

    fun ready(engine: Any, tuple: AppPrivacyTuple): CredentialOperationReply = gate.ready(tuple,
        current(engine), osSafe() && window.decorView.isAttachedToWindow, secretSurfacesSafe(), wordBorrowOpen())

    fun protectForOsTransition() = gate.requireProtection()
    fun wordBorrowSettled() {
        if (!destroyed) gate.wordBorrowSettled()
    }
    fun safeReturn() = gate.requireProtection()
    fun reconsiderSafety() {
        if (gate.held) gate.requireProtection()
        else if (nativeSecretSurface() == null) restoreAccessibility(null)
    }
    fun nativeState(state: AppPrivacyState, selectionRetired: Boolean = false) {
        if (state == AppPrivacyState.UNAVAILABLE) showGuidance()
        val previous = gate.current.state
        val unlock = previous == AppPrivacyState.LOCKED && state == AppPrivacyState.OPEN
        gate.nativeState(state, selectionRetired || state != previous && !unlock)
    }

    fun observeLockSettlement() = gate.observeLockSettlement()

    /** Reinstall after Activity.setContentView; this runs before the first app frame. */
    fun ensureProtected() {
        if (!gate.held) return
        val parent = window.decorView.findViewById<ViewGroup>(android.R.id.content)
        if (parent == null || cover?.parent !== parent) gate.requireProtection() else protect()
    }

    fun detach(engine: Any) {
        if (this.engine !== engine) return
        publisher = null
        this.engine = null
        gate.requireProtection()
    }

    fun destroy() {
        destroyed = true
        publisher = null
        engine = null
        protect()
    }

    private fun current(candidate: Any): Boolean = !destroyed && engine === candidate &&
        !activity.isDestroyed && !activity.isFinishing && activity.window === window

    private fun protect() {
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        val parent = window.decorView.findViewById<ViewGroup>(android.R.id.content)
        if (parent == null) { protectedWordBorrow(); return }
        val previous = cover
        val plate = if (previous?.parent === parent) checkNotNull(previous) else {
            // A content-view replacement removed our old plate; no old proof can release a new window.
            previous?.let { (it.parent as? ViewGroup)?.removeView(it) }
            nativeVizorPrivacyCover(activity).apply {
                isSaveEnabled = false
                isSaveFromParentEnabled = false
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
                importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
                importantForContentCapture = View.IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
                filterTouchesWhenObscured = true
                parent.addView(this, ViewGroup.LayoutParams(-1, -1))
            }.also { addNativeVizorCoverMark(it); cover = it }
        }
        repeat(parent.childCount) { index ->
            val child = parent.getChildAt(index)
            if (child !== plate) {
                siblings.putIfAbsent(child, child.importantForAccessibility)
                child.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            }
        }
        plate.bringToFront()
        // The opaque plate is installed before native starts interrupting any in-flight W read.
        protectedWordBorrow()
    }

    private fun release() {
        check(!destroyed && activity.window === window && osSafe() && secretSurfacesSafe())
        val parent = window.decorView.findViewById<ViewGroup>(android.R.id.content)
        check(parent != null && cover?.parent === parent && parent.isAttachedToWindow)
        parent.removeView(cover)
        cover = null
        restoreAccessibility(nativeSecretSurface())
    }

    private fun restoreAccessibility(native: View?) {
        val iterator = siblings.iterator()
        while (iterator.hasNext()) {
            val (view, original) = iterator.next()
            // A verified native word surface owns its siblings until actual conceal/dismissal.
            if (native != null && view !== native) continue
            if (view.importantForAccessibility == View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS)
                view.importantForAccessibility = original
            iterator.remove()
        }
    }

    companion object {
        private val coverEpoch = AtomicLong()
        private val selectionEpoch = AtomicLong()
        private fun next(counter: AtomicLong) = counter.updateAndGet { Math.addExact(it, 1L) }
    }
}
