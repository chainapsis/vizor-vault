package com.keplr.vizor.vault

internal fun appVersionMetadataPayload(
    name: String?, build: Long?, supportedNetworkUpgrade: String?,
): Map<String, Any?> {
    val valid = name != null && name.isNotEmpty() && name.length <= 80 &&
        name.all { it.code in 32..126 } && build != null && build >= 0 &&
        supportedNetworkUpgrade != null && supportedNetworkUpgrade.isNotEmpty() &&
        supportedNetworkUpgrade.length <= 80 && supportedNetworkUpgrade.all { it.code in 32..126 }
    return mapOf("version" to 1, "name" to name.takeIf { valid },
        "build" to build?.toString().takeIf { valid },
        "supportedNetworkUpgrade" to supportedNetworkUpgrade.takeIf { valid })
}
