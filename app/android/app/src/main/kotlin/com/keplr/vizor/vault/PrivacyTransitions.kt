package com.keplr.vizor.vault

import java.nio.ByteBuffer

internal enum class PrivacyInventory(val code: Int) { DEFERRED(0), EMPTY(1), OCCUPIED(2), UNAVAILABLE(3) }

internal data class PrivacyTransitionResult(
    val reply: Int, val owner: Long, val tuple: AppPrivacyTuple, val flags: Int,
) {
    val held get() = flags and PrivacyCommand.FLAG_HELD != 0
    val publish get() = flags and PrivacyCommand.FLAG_PUBLISH != 0
    val install get() = flags and PrivacyCommand.FLAG_INSTALL != 0
    companion object {
        fun decode(packet: ByteArray?): PrivacyTransitionResult? {
            if (packet?.size != 40) return null
            val bytes = ByteBuffer.wrap(packet)
            val status = bytes.int; val reply = bytes.int; val owner = bytes.long
            val cover = bytes.long; val selection = bytes.long; val state = bytes.int; val flags = bytes.int
            if (status != 0 || reply !in 0..4 || owner <= 0 || cover <= 0 || selection <= 0 ||
                state !in 1..5 || flags and 63.inv() != 0) return null
            return PrivacyTransitionResult(reply, owner,
                AppPrivacyTuple(cover, selection, AppPrivacyState.entries[state - 1]), flags)
        }
    }
}

internal fun interface PrivacyTransitionDriver {
    fun call(event: Int, owner: Long, facts: Int, tuple: AppPrivacyTuple?): PrivacyTransitionResult?
}

internal object RustPrivacyTransitionDriver : PrivacyTransitionDriver {
    override fun call(event: Int, owner: Long, facts: Int, tuple: AppPrivacyTuple?): PrivacyTransitionResult? {
        val result = runCatching { PrivacyTransitionResult.decode(NativeBridge.privacyTransition(
            event, owner, facts, tuple?.coverEpoch ?: 0, tuple?.selectionEpoch ?: 0,
            tuple?.state?.let { it.ordinal + 1 } ?: 0)) }.getOrNull() ?: return null
        if (event != PrivacyCommand.BIND && result.owner != owner) return null
        val replies = when (event) {
            PrivacyCommand.READY -> setOf(PrivacyCommand.REPLY_REMOVE, PrivacyCommand.REPLY_UNSAFE, PrivacyCommand.REPLY_STALE)
            PrivacyCommand.REMOVED -> setOf(PrivacyCommand.REPLY_RELEASED, PrivacyCommand.REPLY_UNSAFE, PrivacyCommand.REPLY_STALE)
            else -> setOf(PrivacyCommand.REPLY_SNAPSHOT, PrivacyCommand.REPLY_UNSAFE)
        }
        return result.takeIf { it.reply in replies }
    }
}
