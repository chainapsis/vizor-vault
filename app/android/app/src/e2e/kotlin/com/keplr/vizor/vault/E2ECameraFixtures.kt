package com.keplr.vizor.vault

import java.io.InputStream
import java.security.MessageDigest
import org.json.JSONObject

internal data class E2ECameraFixtures(
    val review: JSONObject,
    val requestDigest: String,
    val reviewHash: String,
    val effectHash: String,
    val reviewSha256: String,
    val requestFrameCount: Int,
) {
    companion object {
        fun read(open: (String) -> InputStream): E2ECameraFixtures {
            val bytes = open("native-vault/review.json").use { it.readBytes() }
            val review = JSONObject(bytes.toString(Charsets.UTF_8))
            val frames = open("native-vault/request-frames.json").use {
                JSONObject(it.readBytes().toString(Charsets.UTF_8)).getJSONArray("frames").length()
            }
            return E2ECameraFixtures(review,
                review.getString("request_digest"), review.getString("review_hash"),
                review.getString("effect_hash"), MessageDigest.getInstance("SHA-256")
                    .digest(bytes).joinToString("") { "%02x".format(it) }, frames)
        }
    }
}

internal interface E2ECameraPaymentUi {
    fun show(text: String)
    fun requireSend(amount: String)
    fun openDetails()
    fun backToReview()
    fun showAddress(address: String) = show("Full address, ${address.chunked(4).joinToString(" ")}")
    fun showMemo(text: String) = show(text)
}

internal object E2ECameraPaymentReview {
    fun verify(fixture: E2ECameraFixtures, unit: String, ui: E2ECameraPaymentUi) {
        val review = fixture.review
        val outputs = review.getJSONArray("outputs").let { values ->
            (0 until values.length()).map(values::getJSONObject)
        }
        val recipient = outputs.single { it.getString("role") == "external_payment" }
        val change = outputs.single { it.getString("role") == "owned_internal" }
        fun amount(value: Long) = "${decimal(value)} $unit"
        ui.requireSend(amount(recipient.getLong("amount_zat")))
        ui.showAddress(recipient.getString("address"))
        ui.showMemo(decodedMemo(recipient))
        ui.show("Tx fee"); ui.show(amount(review.getLong("fee_zat")))
        ui.show("Total leaving")
        ui.show(amount(recipient.getLong("amount_zat") + review.getLong("fee_zat")))
        ui.openDetails()
        ui.show(if (review.getString("network") == "testnet") "Zcash testnet" else "Zcash mainnet")
        val inputs = review.getJSONArray("inputs").let { values ->
            (0 until values.length()).map(values::getJSONObject)
        }
        val pools = review.getJSONArray("pool_balances")
        repeat(pools.length()) { index ->
            val pool = pools.getJSONObject(index)
            if (pool.getLong("input_zat") > 0) {
                val name = pool.getString("pool").replaceFirstChar(Char::uppercase)
                val count = inputs.count { it.getString("pool") == pool.getString("pool") &&
                    it.getString("authorization") == "required" }
                ui.show(if (name == "Transparent") "Inputs · $name" else
                    "$count ${if (count == 1) "note" else "notes"} · $name")
                ui.show(amount(pool.getLong("input_zat")))
            }
        }
        ui.showAddress(recipient.getString("address"))
        ui.show(amount(recipient.getLong("amount_zat")))
        ui.show("Change"); ui.show(amount(change.getLong("amount_zat")))
        ui.showAddress(change.getString("address"))
        ui.show("Fee"); ui.show(amount(review.getLong("fee_zat")))
        ui.show("Expires at block")
        ui.show(review.getLong("expiry_height").toString().replace(Regex("\\B(?=(\\d{3})+(?!\\d))"), ","))
        ui.backToReview()
    }

    private fun decodedMemo(output: JSONObject): String {
        check(output.getString("memo_kind") == "text")
        val hex = output.getString("memo_hex")
        check(hex.length == 1024 && hex.all { it in '0'..'9' || it in 'a'..'f' })
        val bytes = hex.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
        try {
            var end = bytes.size
            while (end > 0 && bytes[end - 1] == 0.toByte()) end--
            return Charsets.UTF_8.newDecoder()
                .onMalformedInput(java.nio.charset.CodingErrorAction.REPORT)
                .onUnmappableCharacter(java.nio.charset.CodingErrorAction.REPORT)
                .decode(java.nio.ByteBuffer.wrap(bytes, 0, end)).toString()
        } finally { bytes.fill(0) }
    }

    private fun decimal(value: Long): String = java.math.BigDecimal.valueOf(value, 8)
        .stripTrailingZeros().toPlainString()
}
