package com.keplr.vizor.vault

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer

/** Keep credential start packets bounded before the work MethodChannel's generic decoder. */
internal class CredentialWorkMessenger(
    private val messenger: BinaryMessenger,
    private val failed: () -> Unit,
) : BinaryMessenger by messenger {
    override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) {
        messenger.setMessageHandler(channel, handler?.let { incoming ->
            BinaryMessenger.BinaryMessageHandler { message, reply ->
                val method = CredentialCodecBounds.methodName(message)
                val credential = method in bounded
                val smallReply = credential && method != "readAccountReveal"
                val once = java.util.concurrent.atomic.AtomicBoolean(false)
                val ownedReply = BinaryMessenger.BinaryReply { response ->
                    if (once.compareAndSet(false, true)) {
                        try {
                            if (smallReply && response != null && response.position() > CredentialOperationProtocol.maxEnvelopeBytes) {
                                val empty = StandardMethodCodec.INSTANCE.encodeSuccessEnvelope(null)
                                try { reply.reply(empty) } finally { erase(empty) }
                                failed()
                            } else reply.reply(response)
                        } finally {
                            // Pinned Android Flutter JNI copies native-owned replies synchronously.
                            response?.let(::erase)
                        }
                    } else response?.let(::erase)
                }
                if (credential && !CredentialCodecBounds.methodCall(message, maxKeys = 7)) {
                    ownedReply.reply(StandardMethodCodec.INSTANCE.encodeErrorEnvelope("invalid_argument", null, null))
                } else incoming.onMessage(message, ownedReply)
            }
        })
    }

    private fun erase(buffer: ByteBuffer) {
        for (index in 0 until buffer.position()) buffer.put(index, 0)
    }

    companion object {
        val starts = setOf("vaultInspect", "configureVaultBiometrics", "configureVaultSigningSettings",
            "launchVaultPasscodeChange", "launchPhraseView", "revealAccount", "revealReceiveAddress",
            "revealQuantumSafeAddress", "revealQuantumSafeAccount", "launchVaultRetirement", "finishSharedSpend",
            "continueSetupFlow", "networkSwitch")
        private val bounded = starts + setOf("readAccountReveal")
    }
}
