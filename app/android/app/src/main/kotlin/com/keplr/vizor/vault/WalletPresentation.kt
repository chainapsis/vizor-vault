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
            if (bytes.size != 149) throw VaultFailure(VaultFailureCode.CORRUPT)
            val length = ByteBuffer.wrap(bytes, 0, 2).short.toInt() and 0xffff
            if (length > 128 || bytes.copyOfRange(2 + length, 130)
                    .any { it != 0.toByte() }
            ) throw VaultFailure(VaultFailureCode.CORRUPT)
            val name = Charsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
                .decode(ByteBuffer.wrap(bytes, 2, length)).toString()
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
            val session = bytes.copyOfRange(141, 149)
            if (session.all { it == 0.toByte() }) throw VaultFailure(VaultFailureCode.CORRUPT)
            return WalletPresentation(name.takeIf { it.isNotEmpty() }, avatar, origin, month, session)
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

        fun decodeDisplayIdentity(bytes: ByteArray): Triple<String, Int, String> {
            if (bytes.size !in 11..138 || bytes[4] != 32.toByte() || bytes[9].toInt() !in 1..15 ||
                (0..8).any { i -> i != 4 && bytes[i].toInt().let { it !in 48..57 && it !in 65..70 } }
            ) throw VaultFailure(VaultFailureCode.CORRUPT)
            val name = try {
                Charsets.UTF_8.newDecoder()
                    .onMalformedInput(java.nio.charset.CodingErrorAction.REPORT)
                    .onUnmappableCharacter(java.nio.charset.CodingErrorAction.REPORT)
                    .decode(java.nio.ByteBuffer.wrap(bytes, 10, bytes.size - 10)).toString()
            } catch (_: java.nio.charset.CharacterCodingException) {
                throw VaultFailure(VaultFailureCode.CORRUPT)
            }
            return Triple(String(bytes, 0, 9, Charsets.US_ASCII), bytes[9].toInt(), name)
        }

        fun selectedDisplayIdentity(session: ByteArray, generation: ULong): Triple<String, Int, String> {
            require(generation > 0uL)
            val bytes = ByteArray(8) { index -> (generation shr (index * 8)).toByte() }
            return WalletNative.call(
            27, ByteArray(0), ByteArray(0), ByteArray(0), ByteArray(0), ByteArray(0),
            ByteArray(0), session, bytes
        ).use {
            if (it.outcome != 0) throw walletRefusal(it)
            decodeDisplayIdentity(it.extra)
        }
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
