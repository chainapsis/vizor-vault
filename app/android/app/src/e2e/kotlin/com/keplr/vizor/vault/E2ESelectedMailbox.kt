package com.keplr.vizor.vault

import org.json.JSONObject

/** Excluded-lane observation of the Rust-owned selected scan mailbox and flow. */
internal object E2ESelectedMailbox {
    external fun flowSelectedObservation(ticket: Long, id: String, handle: String): String?

    fun read(ticket: Long, id: String, handle: String): Map<String, Any?> {
        fun value(raw: Any?): Any? = when {
            raw == null || raw == JSONObject.NULL -> null
            raw is JSONObject -> raw.keys().asSequence().associateWith { key -> value(raw.get(key)) }
            raw is String || raw is Int || raw is Long || raw is Boolean -> raw
            raw is Number -> raw.toLong().takeIf { it > Int.MAX_VALUE || it < Int.MIN_VALUE } ?: raw.toInt()
            else -> null
        }
        @Suppress("UNCHECKED_CAST")
        return checkNotNull(value(JSONObject(checkNotNull(flowSelectedObservation(ticket, id, handle)))) as? Map<String, Any?>)
    }
}
