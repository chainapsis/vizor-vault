package com.keplr.vizor.vault

import java.nio.ByteBuffer

internal enum class PrivacyInventory(val code: Int) { DEFERRED(0), EMPTY(1), OCCUPIED(2), UNAVAILABLE(3) }

internal object PrivacyCommand {
    const val BIND = 1; const val PROTECT = 2; const val OBSERVE = 3; const val SETTLE = 4
    const val WORD_SETTLED = 5; const val RETRY = 6; const val READY = 7
    const val REMOVED = 8; const val DETACH = 9; const val SNAPSHOT = 10
    const val OS_SAFE = 4; const val SURFACES_SAFE = 8; const val WORD_BORROW = 16
    const val NATIVE_FAULT = 32; const val FORCE = 64; const val SELECTION_RETIRED = 128
    const val DID_REMOVE = 256; const val ATTACH = 512
}

internal data class PrivacyTransitionResult(
    val reply: Int, val owner: Long, val tuple: AppPrivacyTuple, val flags: Int,
) {
    val held get() = flags and 1 != 0
    val publish get() = flags and 4 != 0
    val install get() = flags and 8 != 0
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
            PrivacyCommand.READY -> setOf(1, 3, 4)
            PrivacyCommand.REMOVED -> setOf(2, 3, 4)
            else -> setOf(0, 3)
        }
        return result.takeIf { it.reply in replies }
    }
}
