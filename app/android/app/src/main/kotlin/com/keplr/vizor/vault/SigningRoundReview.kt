package com.keplr.vizor.vault

/** Closed public schema; private openings stay inside the Rust owner. */
private fun validateShieldedInputAddressSource(input: Map<*, *>): Boolean =
    input["pool"] in setOf("sapling", "orchard", "ironwood") &&
    input["address_source"] in setOf("standard", "one_time", "refund") &&
        (input["address_source"] == "standard" ||
            input["authorization"] == "required")

private val reviewPools = setOf("transparent", "sapling", "orchard", "ironwood")

internal fun validSigningRoundReview(
    root: Map<String, Any?>,
    expectedBinding: String,
    selectedNetwork: () -> String = { VaultNetwork.selected().label },
): Boolean {
    val money = ResponseLimits.maximumMoney
    fun uint(value: Any?, max: Long = money): Long? = when (value) {
        is Int -> value.toLong().takeIf { it in 0..max }
        is Long -> value.takeIf { it in 0..max }
        else -> null
    }
    fun digest(value: Any?, bytes: Int = 32) = value is String && value.length == bytes * 2 && value.all { it in "0123456789abcdef" }
    fun obj(value: Any?): Map<*, *>? = value as? Map<*, *>
    fun objects(value: Any?, max: Int): List<Map<*, *>>? {
        val list = value as? List<*> ?: return null
        if (list.size > max || list.any { it !is Map<*, *> }) return null
        return list.map { it as Map<*, *> }
    }
    val fields = setOf("schema_version", "profile", "purpose", "operation_id", "request_digest", "network", "account_commitment",
        "member_count", "review_binding", "projected_response_geometry", "content")
    if (root.keys != fields || uint(root["schema_version"]) != 1L || root["profile"] != "signing_request" || root["review_binding"] != expectedBinding ||
        listOf("operation_id", "request_digest", "account_commitment", "review_binding").any { !digest(root[it]) }) return false
    val network = root["network"]
    if (network !in setOf("mainnet", "testnet") || network != selectedNetwork()) return false
    val count = uint(root["member_count"], ResponseLimits.maximumMembers.toLong()) ?: return false
    if (count == 0L) return false
    val geometry = obj(root["projected_response_geometry"]) ?: return false
    // Unclassified metadata has wider structural limits. The captured review already knows its purpose.
    val (maxBytes, maxFrames) = when (root["purpose"]) {
        "payment", "voting_delegation" -> ResponseLimits.ordinaryResponseBytes.toLong() to ResponseLimits.ordinaryResponseFrames.toLong()
        "pq_transparent" -> ResponseLimits.pqResponseBytes.toLong() to ResponseLimits.pqResponseFrames.toLong()
        else -> return false
    }
    if (geometry.keys != setOf("canonical_bytes", "fragment_count", "max_qr_side", "qr_payload_bytes") ||
        uint(geometry["canonical_bytes"], maxBytes) !in 1L..maxBytes ||
        uint(geometry["fragment_count"], maxFrames) !in 1L..maxFrames ||
        geometry["max_qr_side"] != null || geometry["qr_payload_bytes"] != null) return false
    val content = obj(root["content"]) ?: return false
    if (root["purpose"] == "pq_transparent") {
        return count == 1L && content["network"] == network && content["account_commitment"] == root["account_commitment"] &&
            content.keys == pqReviewContentKeys
    }
    val members = objects(content["members"], ResponseLimits.maximumMembers) ?: return false
    if (members.size.toLong() != count) return false
    val memberFields = if (root["purpose"] == "payment") setOf("ordinal", "review", "change_index_unusual")
        else setOf("ordinal", "review")
    if (members.withIndex().any { (index, member) ->
        val review = obj(member["review"])
        member.keys != memberFields || uint(member["ordinal"], 0xffff_ffffL) != index.toLong() || review == null ||
            review["network"] != network || review["account_commitment"] != root["account_commitment"]
    }) return false
    when (root["purpose"]) {
        "payment" -> {
            if (members.any { member ->
                val review = obj(member["review"]) ?: return false
                val inputs = objects(review["inputs"], ResponseLimits.maximumTotalActions) ?: return false
                inputs.any { !validateShieldedInputAddressSource(it) }
            }) return false
            if (content.keys != setOf("fee_zat", "fee_above_standard", "change_index_unusual", "total_leaving_zat", "pools", "verified_intermediates", "members")) return false
            val intermediates = objects(content["verified_intermediates"], ResponseLimits.maximumIntermediates) ?: return false
            return intermediates.all { it.keys == setOf("parent_ordinal", "pool", "action_index", "value_zat") &&
                uint(it["parent_ordinal"], 0xffff_ffffL) != null && uint(it["action_index"], 0xffff_ffffL) != null && uint(it["value_zat"]) != null && it["pool"] in reviewPools }
        }
        "voting_delegation" -> {
            if (content.keys != setOf("round_id", "round_name", "snapshot_height", "hotkey_address", "hotkey_receiver", "raw_amount_zat", "delegated_amount_zat", "ballot_count", "members") || !digest(content["round_id"]) || !digest(content["hotkey_receiver"], 43)) return false
            val title = content["round_name"] as? String ?: return false
            if (title.toByteArray(Charsets.UTF_8).size !in 1..ResponseLimits.maximumRoundNameBytes ||
                !java.text.Normalizer.isNormalized(title, java.text.Normalizer.Form.NFC) ||
                title.codePoints().anyMatch { c ->
                    Character.isISOControl(c) || Character.isIdentifierIgnorable(c) ||
                        Character.getType(c) == Character.PRIVATE_USE.toInt() ||
                        c == 0x034f || c in 0x115f..0x1160 || c in 0x17b4..0x17b5 ||
                        c in 0x180b..0x180f || c in 0x2028..0x2029 || c in 0x2060..0x206f ||
                        c == 0x3164 || c in 0xfdd0..0xfdef || c in 0xfe00..0xfe0f || c == 0xffa0 ||
                        c in 0xfff0..0xfffb || c in 0xe0000..0xe0fff || (c and 0xfffe) == 0xfffe
                }) return false
            val snapshot = uint(content["snapshot_height"], 0xffff_ffffL) ?: return false
            val address = content["hotkey_address"] as? String ?: return false
            if (address.isEmpty() || address.toByteArray(Charsets.UTF_8).size > ResponseLimits.maximumRoundAddressBytes) return false
            // Rust binds amounts and signature positions to the verified voting request.
            fun boundedAmounts(value: Map<*, *>) =
                uint(value["raw_amount_zat"]) != null && uint(value["delegated_amount_zat"]) != null &&
                    uint(value["ballot_count"], ResponseLimits.maximumBallots.toLong())?.let { it > 0 } == true
            if (!boundedAmounts(content)) return false
            val memberFields = setOf("schema_version", "request_id", "request_digest", "review_hash", "network", "account_commitment", "consensus_branch_id", "round_id", "round_name", "snapshot_height", "raw_amount_zat", "delegated_amount_zat", "ballot_count", "hotkey_address", "hotkey_receiver", "effect_hash", "shielded_sighash", "context_digest", "required_signatures")
            var branch: Long? = null
            for (envelope in members) {
                val member = obj(envelope["review"]) ?: return false
                if (member.keys != memberFields || uint(member["schema_version"]) != 1L || member["network"] != network ||
                    listOf("request_id", "request_digest", "review_hash", "account_commitment", "round_id", "effect_hash", "shielded_sighash", "context_digest").any { !digest(member[it]) } ||
                    member["round_id"] != content["round_id"] || member["round_name"] != title || uint(member["snapshot_height"], 0xffff_ffffL) != snapshot || member["hotkey_address"] != address || member["hotkey_receiver"] != content["hotkey_receiver"]) return false
                val nextBranch = uint(member["consensus_branch_id"], 0xffff_ffffL) ?: return false
                if ((branch != null && branch != nextBranch) || !boundedAmounts(member)) return false
                branch = nextBranch
                val signatures = objects(member["required_signatures"], 1) ?: return false
                val signature = signatures.singleOrNull() ?: return false
                if (signature.keys != setOf("pool", "action_index") || signature["pool"] !in reviewPools ||
                    uint(signature["action_index"], 0xffff_ffffL) == null) return false
            }
            return true
        }
        else -> return false
    }
}
