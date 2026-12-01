package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction

/** Nonsecret selected-slot cache. No file alias or account list can leak another wallet. */
internal class WalletPresentation(
    val name: String?,
    val avatar: Int,
    val origin: Int,
    val month: String?,
    private val sessionBytes: ByteArray,
    val walletStart: WalletStartChoice = WalletStartChoice.None,
) {
    init { require(sessionBytes.size == 8) }
    val avatarId: String? get() = if (avatar == 0) null else VaultAvatarId.entries[avatar - 1].wire
    val session: String get() = sessionBytes.joinToString("") { "%02x".format(it.toInt() and 0xff) }
    fun copySessionBytes(): ByteArray = sessionBytes.copyOf()

    companion object {
        /** Hidden wallets have their own default presentation, never the base-slot alias. */
        fun readForContext(
            kind: AndroidPassphraseContextKind,
            read: () -> WalletPresentation = ::read
        ): WalletPresentation? = when (kind) {
            AndroidPassphraseContextKind.BASE -> read()
            AndroidPassphraseContextKind.PASSPHRASE -> null
            AndroidPassphraseContextKind.UNAVAILABLE -> throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        }

        fun read(): WalletPresentation = WalletNative.call(11).use {
            if (it.outcome != 0) throw walletRefusal(it)
            decode(it.extra)
        }

        fun decode(bytes: ByteArray): WalletPresentation {
            if (bytes.size != 154) throw VaultFailure(VaultFailureCode.CORRUPT)
            val length = ByteBuffer.wrap(bytes, 0, 2).short.toInt() and 0xffff
            if (length > 128 || bytes.copyOfRange(2 + length, 130)
                    .any { it != 0.toByte() }
            ) throw VaultFailure(VaultFailureCode.CORRUPT)
            val name = Charsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
                .decode(ByteBuffer.wrap(bytes, 2, length)).toString()
            if (VaultAccountName.canonical(name) == null) throw VaultFailure(VaultFailureCode.CORRUPT)
            val avatar = bytes[130].toInt()

            val origin = bytes[132].toInt()

            val hasMonth = bytes[133].toInt()
            if (avatar !in 0..15 || bytes[131] != 1.toByte() || origin !in 0..2 || hasMonth !in 0..1) throw VaultFailure(
                VaultFailureCode.CORRUPT
            )
            val month = if (hasMonth == 1) String(bytes, 134, 7, Charsets.US_ASCII) else null
            if (month == null && bytes.copyOfRange(134, 141).any { it != 0.toByte() }) {
                throw VaultFailure(VaultFailureCode.CORRUPT)
            }
            if (month != null && !VaultSetupMonth.isCanonical(month)) throw VaultFailure(
                VaultFailureCode.CORRUPT
            )
            val startKind = bytes[141].toInt() and 0xff
            val startValue = ByteBuffer.wrap(bytes, 142, 4).int.toLong() and 0xffff_ffffL
            val walletStart = try { WalletStartChoice.decode(startKind, startValue) }
            catch (_: Exception) { throw VaultFailure(VaultFailureCode.CORRUPT) }
            if (!walletStart.isValidFor(origin, month)) {
                throw VaultFailure(VaultFailureCode.CORRUPT)
            }
            val session = bytes.copyOfRange(146, 154)
            if (session.all { it == 0.toByte() }) throw VaultFailure(VaultFailureCode.CORRUPT)
            return WalletPresentation(name.takeIf { it.isNotEmpty() }, avatar, origin, month, session, walletStart)
        }

        fun previewEffectiveHeight(
            session: ByteArray,
            wallet: WalletNativeClient = WalletNative,
        ): Long? {
            if (session.size != 8 || session.all { it == 0.toByte() }) {
                throw VaultFailure(VaultFailureCode.CORRUPT)
            }
            return wallet.call(
                19,
                ByteArray(0), ByteArray(0), ByteArray(0), ByteArray(0), ByteArray(0), ByteArray(0),
                session,
            ).use { reply ->
                if (reply.outcome != 0 || reply.token.any { it != 0.toByte() } ||
                    reply.counter.isNotEmpty() || reply.document.isNotEmpty()) {
                    throw walletRefusal(reply)
                }
                when (reply.extra.size) {
                    0 -> null
                    4 -> (ByteBuffer.wrap(reply.extra).int.toLong() and 0xffff_ffffL).also {
                        if (it !in WalletStartChoice.SAPLING_ACTIVATION_HEIGHT..WalletStartChoice.MAX_HEIGHT) {
                            throw VaultFailure(VaultFailureCode.CORRUPT)
                        }
                    }
                    else -> throw VaultFailure(VaultFailureCode.CORRUPT)
                }
            }
        }

        fun selectionSessionBytes(): ByteArray = WalletNative.call(15).use {
            if (it.outcome != 0 || it.extra.size != 8 || it.extra.all { byte -> byte == 0.toByte() }) {
                throw walletRefusal(it)
            }
            it.extra.copyOf()
        }

        fun selectionSession(): String = selectionSessionBytes().let { bytes ->
            try { bytes.joinToString("") { "%02x".format(it.toInt() and 0xff) } }
            finally { bytes.fill(0) }
        }

        fun selectedWalletSummary(session: ByteArray): Pair<Int, Int> = WalletNative.call(
            21, ByteArray(0), ByteArray(0), ByteArray(0), ByteArray(0), ByteArray(0),
            ByteArray(0), session
        ).use {
            if (it.outcome != 0 || it.extra.size != 2 ||
                it.extra.any { byte -> byte.toInt() !in 1..5 }
            ) throw walletRefusal(it)
            it.extra[0].toInt() to it.extra[1].toInt()
        }

        fun onboardingReminder(session: ByteArray, action: Int): Boolean = WalletNative.call(
            20, ByteArray(0), ByteArray(0), ByteArray(0), ByteArray(0), ByteArray(0),
            ByteArray(0), session, byteArrayOf(action.toByte())
        ).use {
            if (it.outcome != 0 || it.extra.size != 1 || it.extra[0].toInt() !in 0..1) {
                throw walletRefusal(it)
            }
            it.extra[0] == 1.toByte()
        }

        fun binding(networkToken: ByteArray = ByteArray(0)): ByteArray = WalletNative.call(
            13, ByteArray(0), ByteArray(0), ByteArray(0), ByteArray(0), ByteArray(0),
            ByteArray(0), networkToken
        ).use {
            if (it.outcome != 0 || it.extra.size != 32) throw walletRefusal(it)
            it.extra.copyOf()
        }
    }
}

/** Exact non-secret setup metadata channel boundary; hidden contexts omit base facts. */
internal object WalletSetupMetadataChannel {
    fun acceptsRead(arguments: Any?): Boolean = PresentationRequest.slotRead(arguments)

    fun encode(metadata: WalletPresentation?, network: Int, effectiveHeight: Long?): Map<String, Any?> =
        mapOf(
            "version" to 2,
            "network" to network,
            "origin" to when (metadata?.origin) {
                1 -> "created"
                2 -> "restored"
                else -> null
            },
            "month" to metadata?.month,
            "startKind" to metadata?.walletStart?.kind,
            "startValue" to metadata?.walletStart?.value?.takeUnless { metadata.walletStart is WalletStartChoice.None },
            "effectiveHeight" to effectiveHeight,
            "session" to metadata?.session,
        )
}
