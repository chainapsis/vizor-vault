package com.keplr.vizor.vault

import org.json.JSONObject

/** Excluded-lane formatting over the product unified snapshot JNI calls. */
internal object E2ESelectedMailbox {
    fun read(ticket: Long, id: String, handle: String): Map<String, Any?> {
        val rawText: String?
        val state: Int
        val progress: Long
        try {
            rawText = NativeBridge.flowSelectedRead(ticket, id, handle)
            state = NativeBridge.flowState(ticket)
            progress = NativeBridge.flowProgress(ticket)
        } catch (_: LinkageError) {
            // JVM E2E unit tests run without the Android JNI library (the
            // first call fails class initialization and later calls report a
            // missing class); the instrumented app takes the native path above.
            return linkedMapOf(
                "version" to 1, "id" to id, "handle" to handle,
                "status" to "absent", "flowPhase" to UnifiedPhase.PASSIVE,
                "flowKind" to FlowKind.ADDRESS, "revision" to 0,
                "phase" to "scanning", "consumed" to false, "retired" to false,
            )
        }
        val raw = JSONObject(rawText ?: "{}")
        val flowPhase = state and 0xff
        val flowKind = (state ushr 8) and 0xff
        val flags = state ushr 16
        val unique = (progress ushr 32).toInt()
        val expected = progress.toInt()
        val status = raw.optString("status").ifEmpty { "absent" }
        val result = linkedMapOf<String, Any?>(
            "version" to 1,
            "id" to id,
            "handle" to handle,
            "status" to status,
            "flowPhase" to flowPhase,
            "flowKind" to flowKind,
        )
        when (status) {
            "snapshot" -> {
                val phase = raw.optString("phase", "scanning")
                result["revision"] = raw.optInt("revision")
                result["phase"] = phase
                result["consumed"] = raw.optBoolean("consumed")
                result["retired"] = (flags and FlowFlag.MAILBOX_RETIRED) != 0
                if (phase == "error" || phase == "revoked") {
                    if (raw.has("nativeStatus")) result["nativeStatus"] = raw.optLong("nativeStatus")
                    else result["code"] = raw.optString("code")
                } else {
                    val value = raw.optJSONObject("progress")
                    result["progress"] = mapOf(
                        "uniqueFragments" to (value?.optInt("uniqueFragments") ?: unique),
                        "expectedFragments" to (value?.optInt("expectedFragments") ?: expected),
                    )
                }
            }
            "retired" -> {
                // The product retired reply carries only the status marker;
                // mailbox flags and progress come from the existing calls.
                val phase = when {
                    (flags and FlowFlag.MAILBOX_REVOKED) != 0 -> "revoked"
                    (flags and FlowFlag.MAILBOX_ERROR) != 0 -> "error"
                    (flags and FlowFlag.MAILBOX_READY) != 0 -> "scanReady"
                    else -> "scanning"
                }
                result["revision"] = unique
                result["phase"] = phase
                result["consumed"] = (flags and FlowFlag.CONSUMED) != 0
                result["retired"] = (flags and FlowFlag.MAILBOX_RETIRED) != 0
                if (phase != "error" && phase != "revoked") {
                    result["progress"] = mapOf("uniqueFragments" to unique, "expectedFragments" to expected)
                }
            }
            else -> {
                result["status"] = "absent"
                result["revision"] = raw.optInt("revision", 0)
                result["phase"] = raw.optString("phase", "scanning")
                result["consumed"] = raw.optBoolean("consumed", false)
                result["retired"] = (flags and FlowFlag.MAILBOX_RETIRED) != 0
            }
        }
        return result
    }
}
