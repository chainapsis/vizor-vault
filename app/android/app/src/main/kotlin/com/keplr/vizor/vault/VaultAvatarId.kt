package com.keplr.vizor.vault

/** The profile image's two-digit channel name and Rust's number for it. */
internal object VaultAvatarId {
    fun name(number: Int): String = "%02d".format(java.util.Locale.ROOT, number)
    fun parse(name: String): Int? = (1..VaultLimits.AVATARS).firstOrNull { name(it) == name }
    fun writeV2(arguments: Any?): Pair<Int, String>? {
        val source = arguments as? Map<*, *> ?: return null
        val session = PresentationRequest.session(source, setOf("version", "avatar", "session")) ?: return null
        val avatar = (source["avatar"] as? String)?.let(::parse) ?: return null
        return avatar to session
    }
}
