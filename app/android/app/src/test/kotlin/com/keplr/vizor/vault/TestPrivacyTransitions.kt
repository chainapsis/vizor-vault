package com.keplr.vizor.vault

import org.robolectric.util.ReflectionHelpers

/** Test-only Rust I/O double for OS adapter tests; never selected by production. */
internal class TestPrivacyDriver(initial: AppPrivacyState = AppPrivacyState.LOCKED,
    deferred: Boolean = false,
    private val pending: () -> Boolean = { false }) : PrivacyTransitionDriver {
    var selected = initial
    var cover = 1L
    var selection = 1L
    private var serial = 0L
    private var currentOwner = 0L
    private var attached = false
    private var held = true
    private var waiting = false
    private var exhausted = false
    private var releasing: AppPrivacyTuple? = null
    private var currentState = AppPrivacyState.UNAVAILABLE
    private var inventory = if (deferred) 0 else when (initial) {
        AppPrivacyState.EMPTY -> 1
        AppPrivacyState.UNAVAILABLE -> 3
        else -> 2
    }
    val tuple get() = AppPrivacyTuple(cover, selection, currentState)
    var intercept: ((Int) -> Boolean)? = null

    override fun call(event: Int, owner: Long, facts: Int, tuple: AppPrivacyTuple?): PrivacyTransitionResult? {
        if (intercept?.invoke(event) == true) return null
        if (event != 1 && owner != currentOwner) return null
        val resolved = inventory == 0 && event != 10 && facts and 3 != 0
        if (event != 10 && facts and 3 != 0) inventory = facts and 3
        val next = if (event == 10) currentState else when {
            facts and 32 != 0 || inventory == 3 -> AppPrivacyState.UNAVAILABLE
            pending() || selected == AppPrivacyState.LOCK_UNCONFIRMED -> AppPrivacyState.LOCK_UNCONFIRMED
            selected == AppPrivacyState.OPEN -> AppPrivacyState.OPEN
            inventory == 1 -> AppPrivacyState.EMPTY
            inventory == 2 -> AppPrivacyState.LOCKED
            else -> AppPrivacyState.UNAVAILABLE
        }
        var effects = 0
        fun protect(retired: Boolean = false, force: Boolean = false, install: Boolean = true) {
            val changed = !held || currentState != next || retired || force || releasing != null
            held = true; releasing = null
            if (!changed) return
            try {
                cover = Math.addExact(cover, 1L)
                if (retired) selection = Math.addExact(selection, 1L)
                currentState = next
                effects = (if (install) 8 else 0) or if (attached) 4 else 0
            } catch (_: ArithmeticException) {
                exhausted = true; attached = false; effects = 8
            }
        }
        val safe = inventory != 0 && facts and 12 == 12 && facts and 16 == 0
        val changed = next != currentState
        val retired = facts and 128 != 0
        var reply = 0
        if (exhausted) reply = 3 else when (event) {
            1 -> { currentOwner = ++serial; attached = facts and 512 != 0; waiting = false
                protect(retired || changed && next != AppPrivacyState.OPEN, true) }
            2 -> protect(retired || changed && next != AppPrivacyState.OPEN, facts and 64 != 0)
            3 -> if (changed || retired || resolved) {
                if (!retired && currentState == AppPrivacyState.LOCKED && next == AppPrivacyState.OPEN) {
                    releasing = null
                    currentState = next; effects = if (attached) 4 else 0
                } else protect(retired || changed, true)
            }
            4 -> if (held || facts and 4 == 0 || next in setOf(AppPrivacyState.UNAVAILABLE, AppPrivacyState.LOCK_UNCONFIRMED))
                protect(retired || changed && next in setOf(AppPrivacyState.UNAVAILABLE, AppPrivacyState.LOCK_UNCONFIRMED), true)
                else {
                    if (changed) releasing = null
                    if (changed && next != AppPrivacyState.OPEN) { cover++; selection++ }
                    currentState = next
                    if (attached && next == AppPrivacyState.LOCKED) effects = 4
                }
            5 -> if (held) protect(retired || changed && next != AppPrivacyState.OPEN, true, false)
            6 -> if (waiting && held && attached && (changed || safe)) {
                waiting = false; protect(changed && next != AppPrivacyState.OPEN, true)
            }
            7, 8 -> when {
                event == 7 && facts and 16 != 0 -> reply = 3
                changed -> { protect(next != AppPrivacyState.OPEN, true); reply = 4 }
                tuple != this.tuple -> reply = 4
                event == 7 -> when {
                    !attached || !safe -> { waiting = true
                        if (!held) { protect(force = true); reply = 4 } else reply = 3 }
                    releasing != null -> reply = 3
                    else -> { releasing = this.tuple; waiting = false; reply = 1 }
                }
                releasing != tuple -> reply = 3
                else -> {
                    releasing = null
                    if (facts and 256 != 0 && attached && safe) { held = false; waiting = false; reply = 2 }
                    else { waiting = true; if (facts and 256 != 0) protect(force = true); reply = 3 }
                }
            }
            9 -> { attached = false; waiting = false; protect(force = true) }
        }
        val flags = effects or (if (held) 1 else 0) or
            (if (attached && !exhausted) 18 else 0) or (if (exhausted) 32 else 0)
        return PrivacyTransitionResult(reply, currentOwner, this.tuple, flags)
    }
}

private fun AppPrivacyCoverGate.testDriver(): TestPrivacyDriver =
    ReflectionHelpers.getField(this, "driver")

internal fun AppPrivacyCoverGate.testNativeState(state: AppPrivacyState, selectionRetired: Boolean = false) {
    testDriver().selected = state
    observeInventory(when (state) {
        AppPrivacyState.EMPTY -> PrivacyInventory.EMPTY
        AppPrivacyState.UNAVAILABLE -> PrivacyInventory.UNAVAILABLE
        else -> PrivacyInventory.OCCUPIED
    }, selectionRetired)
}

internal fun AppPrivacyCoverGate.testOperationSettlement(state: AppPrivacyState, safe: Boolean) {
    testDriver().selected = state
    observeOperationSettlement(when (state) {
        AppPrivacyState.EMPTY -> PrivacyInventory.EMPTY
        AppPrivacyState.UNAVAILABLE -> PrivacyInventory.UNAVAILABLE
        else -> PrivacyInventory.OCCUPIED
    }, safe)
}

internal fun AppPrivacyCover.testNativeState(state: AppPrivacyState, selectionRetired: Boolean = false) {
    val gate: AppPrivacyCoverGate = ReflectionHelpers.getField(this, "gate")
    gate.testDriver().selected = state
    observeInventory(when (state) {
        AppPrivacyState.EMPTY -> PrivacyInventory.EMPTY
        AppPrivacyState.UNAVAILABLE -> PrivacyInventory.UNAVAILABLE
        else -> PrivacyInventory.OCCUPIED
    }, selectionRetired)
}
