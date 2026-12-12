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
    fun requireDetailRow(role: String, value: String, address: String? = null)
    fun requirePoolFlow(from: String, to: String)
    fun backToReview()
    fun showAddress(address: String) = show("Full address, ${address.chunked(4).joinToString(" ")}")
    fun showMemo(text: String) = show(text)
}

internal object E2ECameraPaymentReview {
    fun verify(fixture: E2ECameraFixtures, unit: String, signingIdentity: String, ui: E2ECameraPaymentUi) {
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
        ui.requireDetailRow("Signing with", signingIdentity)
        ui.requireDetailRow("Network",
            if (review.getString("network") == "testnet") "Zcash testnet" else "Zcash mainnet")
        val inputs = review.getJSONArray("inputs").let { values ->
            (0 until values.length()).map(values::getJSONObject)
        }
        val pools = review.getJSONArray("pool_balances")
        fun poolSide(field: String): String = (0 until pools.length()).map(pools::getJSONObject)
            .filter { it.getLong(field) > 0 }.single().getString("pool").replaceFirstChar(Char::uppercase)
        ui.requirePoolFlow(poolSide("input_zat"), poolSide("output_zat"))
        repeat(pools.length()) { index ->
            val pool = pools.getJSONObject(index)
            if (pool.getLong("input_zat") > 0) {
                val name = pool.getString("pool").replaceFirstChar(Char::uppercase)
                val count = inputs.count { it.getString("pool") == pool.getString("pool") &&
                    it.getString("authorization") == "required" }
                ui.requireDetailRow(if (name == "Transparent") "Inputs · $name" else
                    "$count ${if (count == 1) "note" else "notes"} · $name",
                    amount(pool.getLong("input_zat")))
            }
        }
        val address = recipient.getString("address")
        ui.requireDetailRow("To ${address.take(7)}…${address.takeLast(7)}",
            amount(recipient.getLong("amount_zat")), address)
        ui.requireDetailRow("Change", amount(change.getLong("amount_zat")), change.getString("address"))
        ui.requireDetailRow("Fee", amount(review.getLong("fee_zat")))
        ui.requireDetailRow("Expires at block",
            review.getLong("expiry_height").toString().replace(Regex("\\B(?=(\\d{3})+(?!\\d))"), ","))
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

/** Exact merged rows and directional siblings exposed by the current Flutter surface. */
internal data class E2ECameraTextNode(
    val label: String, val left: Int, val top: Int, val right: Int, val bottom: Int,
)

internal object E2ECameraPaymentSemantics {
    fun rowLabel(role: String, value: String, address: String? = null): String =
        listOfNotNull(role, value, address?.let { "Full address, ${it.chunked(4).joinToString(" ")}" })
            .joinToString("\n")

    fun hasRow(groups: List<List<E2ECameraTextNode>>, role: String, value: String, address: String? = null): Boolean {
        val expected = rowLabel(role, value, address)
        return groups.any { siblings -> siblings.any { it.label == expected } }
    }

    fun hasPoolFlow(groups: List<List<E2ECameraTextNode>>, from: String, to: String): Boolean =
        groups.any { siblings -> siblings.windowed(3).any { (input, arrow, output) ->
            input.label == from && arrow.label == "To" && output.label == to &&
                input.left < input.right && arrow.left < arrow.right && output.left < output.right &&
                input.right <= arrow.left && arrow.right <= output.left &&
                maxOf(input.top, arrow.top, output.top) < minOf(input.bottom, arrow.bottom, output.bottom)
        } }
}
