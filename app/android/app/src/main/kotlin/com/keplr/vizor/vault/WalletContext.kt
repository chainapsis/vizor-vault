package com.keplr.vizor.vault

import io.flutter.plugin.common.MethodChannel
import java.nio.ByteBuffer

/** Value-free observation; it carries no native capability or private identity material. */
internal data class WalletContext(val kind: AndroidPassphraseContextKind, val generation: ULong) {
    fun fields(): Map<String, Any> = mapOf("kind" to kind.name.lowercase(), "generation" to generation.toString())
    companion object {
        fun consume(packet: ByteArray): WalletContext? = try {
            require(packet.size == 16)
            val source = ByteBuffer.wrap(packet)
            val status = source.int; val kind = source.int; val generation = source.long.toULong()
            if (status != 0) { require(generation == 0uL && (status == 4 && kind in 0..1 || kind == 0)); null }
            else {
                require(kind in 1..2 && generation != 0uL)
                WalletContext(if (kind == 1) AndroidPassphraseContextKind.BASE else AndroidPassphraseContextKind.PASSPHRASE, generation)
            }
        } finally { packet.fill(0) }
    }
}

/** Bracket every value-producing read with the same monotonically changing native generation. */
internal class WalletContextRead(val expected: WalletContext, private val current: () -> WalletContext?) {
    fun wrap(result: MethodChannel.Result, published: (Any?) -> Unit = {}): MethodChannel.Result = object : MethodChannel.Result {
        override fun success(value: Any?) {
            if (current() != expected) { error("vault_context_changed", "Wallet context changed.", null); return }
            published(value)
            result.success(if (value is Map<*, *>) value + ("context" to expected.fields()) else value)
        }
        override fun error(code: String, message: String?, details: Any?) = result.error(code, message, details)
        override fun notImplemented() = result.notImplemented()
    }
    companion object {
        fun successorOwner(id: String, value: Any?): String? {
            val reply = value as? Map<*, *> ?: return null
            val owner = reply["ownerId"] as? String ?: return null
            val reviewed = reply["phase"] == "reviewing" && reply["outcome"] in setOf("reviewed", "replaced")
            val replay = reply["phase"] == "response" && reply["outcome"] == "replay"
            return owner.takeIf { reply["version"] == 1 && reply["id"] == id && (reviewed || replay) &&
                CredentialOperationProtocol.operation(it) && it.any { digit -> digit != '0' } }
        }
        val starts = setOf("revealAccount", "revealReceiveAddress", "startUnifiedScan", "startSigningScan", "startVaultAddressScan")
        val methods = starts + setOf("readAccountReveal", "adoptUnifiedScan", "readSelectedScanState", "consumeSelectedScanState",
            "acknowledgeSigningScanHidden", "finishSharedSpend", "sharedSpendResponseFrame", "redisplaySharedSpendResponse", "verifyVaultAddress")
    }
}
