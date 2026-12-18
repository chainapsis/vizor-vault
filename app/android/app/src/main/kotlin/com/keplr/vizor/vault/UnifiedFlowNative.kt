package com.keplr.vizor.vault

/** Rust owns classification, mailbox, selection and retirement for one unified flow. */
internal interface UnifiedFlowNative {
    fun event(event: Int, ticket: Long, facts: Int): LifecycleResult
    fun fragment(ticket: Long, bytes: ByteArray): LifecycleResult
    /** Packed phase, kind and flags from the Rust unified snapshot. */
    fun state(ticket: Long): Int
    /** Packed unique and expected fragment counts from the Rust mailbox. */
    fun progress(ticket: Long): Long
    fun adoptAddress(ticket: Long): Int
    fun adoptRound(ticket: Long): ByteArray?
    fun consume(ticket: Long, revision: Int): Int
    fun report(ticket: Long, report: Int, value: Int, extra: Int): LifecycleResult
    fun flowCodeNamed(name: String): Int
    fun selectedRead(ticket: Long, id: String, handle: String): String?
    fun selectedEvent(ticket: Long, event: ByteArray, handle: String): LifecycleResult
    fun notice(ticket: Long): String?
}
