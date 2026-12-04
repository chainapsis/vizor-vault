package com.keplr.vizor.vault

import java.util.concurrent.atomic.AtomicLong

private val entryPresentationEpoch = AtomicLong(0)
internal fun nextWalletEntryPresentationEpoch(): Long = entryPresentationEpoch.incrementAndGet().also { check(it > 0) }

/** Presentation only: neither a native owner nor authority to open a wallet. */
internal class WalletEntryPresentationGate(val epoch: Long) {
    init { require(epoch > 0) }
    private var concealed = false
    private var opened: Boolean? = null
    private var surface: String? = null
    private var retired = false
    private var waitingRendered = false

    fun concealed() { concealed = true }
    fun completed(nativeOpened: Boolean) { if (!retired && opened == null) opened = nativeOpened }
    fun retire() { retired = true }
    fun waitingRendered() { if (!retired) waitingRendered = true }
    fun hasWaitingFrame() = waitingRendered
    fun nativeOpened() = opened
    /** Identity/schema already validated by the v2 public frame host. */
    fun rendered(reply: Any?) {
        if (!retired && reply in setOf("home", "entryFailure")) surface = reply as String
    }
    fun ready(): Boolean = !retired && concealed && opened != null &&
        (surface == "entryFailure" || (surface == "home" && opened == true))
    fun wantsHome(): Boolean = surface == "home"
}
