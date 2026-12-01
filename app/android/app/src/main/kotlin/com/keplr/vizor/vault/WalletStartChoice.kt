package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.nio.ByteOrder

/** Public recovery metadata bound to one native recovery draft. */
internal sealed interface WalletStartChoice {
    val kind: Int
    val value: Long

    data object None : WalletStartChoice {
        override val kind = 0
        override val value = 0L
        override fun toString() = "None"
    }

    data class Month(override val value: Long) : WalletStartChoice {
        init { requireValid(kind = 1, value = value) }
        override val kind = 1
        constructor(value: Int) : this(value.toLong())
        override fun toString() = "Month"
    }

    data class Height(override val value: Long) : WalletStartChoice {
        init { requireValid(kind = 2, value = value) }
        override val kind = 2
        override fun toString() = "Height"
    }

    fun encode(): ByteArray = ByteBuffer.allocate(5).order(ByteOrder.BIG_ENDIAN)
        .put(kind.toByte()).putInt(value.toInt()).array()

    fun setupCommand(origin: Int, setupMonth: String): ByteArray {
        if (origin !in 1..2 || !isValidFor(origin, setupMonth)) {
            throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        }
        return ByteBuffer.allocate(13).order(ByteOrder.BIG_ENDIAN)
            .put(origin.toByte())
            .put(setupMonth.toByteArray(Charsets.US_ASCII))
            .put(kind.toByte())
            .putInt(value.toInt())
            .array()
    }

    fun isValidFor(origin: Int, setupMonth: String?): Boolean {
        if (origin !in 0..2 || setupMonth?.let(VaultSetupMonth::isCanonical) == false) {
            return false
        }
        if (this == None) return true
        if (origin != 2) return false
        return this !is Month || setupMonth?.let {
            value <= it.substring(0, 4).toLong() * 100 + it.substring(5, 7).toLong()
        } == true
    }

    companion object {
        const val SAPLING_ACTIVATION_HEIGHT = 419_200L
        const val MAX_HEIGHT = 0xffff_ffffL
        const val MIN_MONTH = 201810L

        fun decode(kind: Int, value: Long): WalletStartChoice {
            requireValid(kind, value)
            return when (kind) {
                0 -> None
                1 -> Month(value)
                2 -> Height(value)
                else -> throw VaultFailure(VaultFailureCode.CORRUPT)
            }
        }

        private fun requireValid(kind: Int, value: Long) {
            val valid = when (kind) {
                0 -> value == 0L
                1 -> value in MIN_MONTH..999912L && value % 100 in 1..12
                2 -> value in SAPLING_ACTIVATION_HEIGHT..MAX_HEIGHT
                else -> false
            }
            if (!valid) throw VaultFailure(VaultFailureCode.CORRUPT)
        }
    }
}
