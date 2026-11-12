package com.chainapsis.seal


internal enum class VaultAvatarId(val wire: String) {
    PROFILE_01("01"), PROFILE_02("02"), PROFILE_03("03"), PROFILE_04("04"), PROFILE_05("05"),
    PROFILE_06("06"), PROFILE_07("07"), PROFILE_08("08"), PROFILE_09("09"), PROFILE_10("10"),
    PROFILE_11("11"), PROFILE_12("12"), PROFILE_13("13"), PROFILE_14("14"), PROFILE_15("15");

    companion object {
        private val byWire = entries.associateBy(VaultAvatarId::wire)
        fun parse(value: String): VaultAvatarId? = byWire[value]
        fun isValid(value: String): Boolean = parse(value) != null
        fun writeV2(arguments: Any?): Pair<String, String>? {
            val source = arguments as? Map<*, *> ?: return null
            val session = PresentationRequest.session(
                source,
                setOf("version", "avatar", "session"),
            ) ?: return null
            val avatar = (source["avatar"] as? String)?.let(::parse)?.wire ?: return null
            return avatar to session
        }
    }
}
