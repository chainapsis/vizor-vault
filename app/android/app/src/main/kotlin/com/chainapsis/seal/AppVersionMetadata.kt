package com.chainapsis.seal

internal fun appVersionMetadataPayload(name: String?, build: Long?): Map<String, Any?> {
    val valid = name != null && name.isNotEmpty() && name.length <= 80 &&
        name.all { it.code in 32..126 } && build != null && build >= 0
    return mapOf("version" to 1, "name" to name.takeIf { valid },
        "build" to build?.toString().takeIf { valid })
}
