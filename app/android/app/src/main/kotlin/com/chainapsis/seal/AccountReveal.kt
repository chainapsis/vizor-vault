package com.chainapsis.seal

internal object AccountReveal {
    fun parse(arguments: Any?): String? {
        val source = arguments as? Map<*, *> ?: return null
        if (source.keys != setOf("version", "id") || source["version"] !is Int || source["version"] != 1) return null
        val id = source["id"] as? String ?: return null
        return id.takeIf { it.length == 64 && it.all { c -> c in '0'..'9' || c in 'a'..'f' } }
    }

    fun display(account: ByteArray, texExtension: Boolean = false): ByteArray {
        if (account.isEmpty() || account.size > 1536) throw VaultFailure(VaultFailureCode.NATIVE)
        val hex = CharArray(account.size * 2)
        val alphabet = "0123456789abcdef"
        account.forEachIndexed { i, byte ->
            hex[i * 2] = alphabet[(byte.toInt() and 255) ushr 4]
            hex[i * 2 + 1] = alphabet[byte.toInt() and 15]
        }
        val input = org.json.JSONObject()
            .put("op", if (texExtension) "displaytexaccount" else "displayaccount")
            .put(if (texExtension) "extension" else "account", String(hex)).toString().encodeToByteArray()
        hex.fill('\u0000')
        var output: ByteArray? = null
        var transferred = false
        return try {
            val bytes = NativeBridge.call(input)
            output = bytes
            if (bytes.size > 96 * 1024 || !org.json.JSONObject(bytes.toString(Charsets.UTF_8)).optBoolean("ok", false))
                throw VaultFailure(VaultFailureCode.NATIVE)
            transferred = true
            bytes
        } catch (_: Exception) {
            throw VaultFailure(VaultFailureCode.NATIVE)
        } finally { input.fill(0); if (!transferred) output?.fill(0) }
    }
}
