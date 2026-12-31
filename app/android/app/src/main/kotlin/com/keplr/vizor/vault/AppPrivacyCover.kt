package com.keplr.vizor.vault

import android.app.Activity
import android.os.Handler
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager

/** The Activity/window's single OS privacy plate, independent of credential and route completion. */
internal class AppPrivacyCover(
    private val activity: Activity,
    private val osSafe: () -> Boolean,
    private val secretSurfacesSafe: () -> Boolean,
    private val nativeSecretSurface: () -> View? = { null },
    private val protectedWordBorrow: () -> Unit = {},
    private val wordBorrowOpen: () -> Boolean = { false },
    private val showGuidance: () -> Unit = {},
    private val driver: PrivacyTransitionDriver = RustPrivacyTransitionDriver,
    private val faulted: () -> Boolean = { false },
    private val coverReleased: () -> Unit = {},
    private val readInitialInventory: ((PrivacyInventory?) -> Unit) -> Unit,
) {
    private val window = activity.window
    private val main = Handler(Looper.getMainLooper())
    private var engine: Any? = null
    private var publisher: ((AppPrivacyTuple) -> Unit)? = null
    private var destroyed = false
    private var attached = false
    private var inventoryObserved = false
    private var pendingInventory: Any? = null
    private var cover: View? = null
    private val siblings = mutableMapOf<View, Int>()
    private val gate = AppPrivacyCoverGate(
        driver, faulted, ::protect, ::release,
        { tuple -> publisher?.invoke(tuple) }, coverReleased)
    val held: Boolean get() = gate.held || cover?.parent != null

    fun bind(engine: Any, publish: (AppPrivacyTuple) -> Unit) {
        attached = false
        inventoryObserved = false
        pendingInventory = null
        this.engine = engine
        publisher = publish
        gate.bindWindow()
    }

    fun attach(engine: Any, reply: (CredentialOperationReply) -> Unit) {
        reply(CredentialOperationReply.Attached)
        // Registration has returned before the first event can run on the engine.
        main.post {
            if (!current(engine)) return@post
            gate.attach()
            attached = true
            ensureInitialInventory()
        }
    }

    // Attach and the first admitted foreground can arrive in either order. Only
    // the current request may publish, and Rust still requires a fresh Ready.
    fun ensureInitialInventory() {
        val owner = engine ?: return
        if (!attached || inventoryObserved || pendingInventory != null || !current(owner) || !osSafe()) return
        val request = Any()
        pendingInventory = request
        readInitialInventory { observed ->
            if (pendingInventory !== request) return@readInitialInventory
            pendingInventory = null
            if (observed != null && current(owner) && osSafe()) observeInventory(observed)
        }
    }

    fun ready(engine: Any, tuple: AppPrivacyTuple): CredentialOperationReply = gate.ready(tuple,
        { current(engine) }, { osSafe() && window.decorView.isAttachedToWindow }, secretSurfacesSafe, wordBorrowOpen)

    fun protectForOsTransition() {
        pendingInventory = null
        gate.requireProtection(force = true)
    }
    fun wordBorrowSettled() {
        if (!destroyed) gate.wordBorrowSettled()
    }
    fun safeReturn() = gate.requireProtection(force = true)
    fun reconsiderSafety() {
        if (gate.held) gate.requireProtection(force = true)
        else if (nativeSecretSurface() == null) restoreAccessibility(null)
    }
    fun observeInventory(inventory: PrivacyInventory, selectionRetired: Boolean = false) {
        recordInventory(inventory)
        gate.observeInventory(inventory, selectionRetired)
        if (gate.current?.state == AppPrivacyState.UNAVAILABLE) showGuidance()
    }

    fun selectionTransition(selectionRetired: Boolean = false) {
        pendingInventory = null
        gate.selectionTransition(selectionRetired)
    }
    fun observeOperationSettlement(inventory: PrivacyInventory) {
        recordInventory(inventory)
        gate.observeOperationSettlement(inventory, osSafe())
    }

    private fun recordInventory(inventory: PrivacyInventory) {
        pendingInventory = null
        if (inventory != PrivacyInventory.DEFERRED) inventoryObserved = true
    }

    /** Reinstall after Activity.setContentView; this runs before the first app frame. */
    fun ensureProtected() {
        if (!gate.held) return
        val parent = window.decorView.findViewById<ViewGroup>(android.R.id.content)
        if (parent == null || cover?.parent !== parent) gate.requireProtection(force = true) else protect()
    }

    fun detach(engine: Any) {
        if (this.engine !== engine) return
        pendingInventory = null
        publisher = null
        this.engine = null
        gate.detach()
    }

    fun destroy() {
        destroyed = true
        pendingInventory = null
        publisher = null
        engine = null
        gate.detach()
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
            }.also {
                if (parent.findViewWithTag<View>(BiometricBrand) != null) addBiometricBrand(it)
                else addNativeVizorCoverMark(it)
                cover = it
            }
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
        check(parent != null && parent.isAttachedToWindow)
        if (cover == null) return
        check(cover?.parent === parent)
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

}
