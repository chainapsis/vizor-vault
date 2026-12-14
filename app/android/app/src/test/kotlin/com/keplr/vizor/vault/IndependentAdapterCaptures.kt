package com.keplr.vizor.vault

import java.io.File
import java.security.MessageDigest
import org.json.JSONObject

/** Actual public exporter bytes; historical bundled corpora are never a fallback. */
internal object IndependentAdapterCaptures {
    private val hashes = mapOf(
        "ordinary-send-review.json" to "b020a575d8a7570980a894667bb6e48a7dd5dd7fd10c27167b75761983557784",
        "batch-review.json" to "0e242c609e7b1a35793cc1a21296d1c0ca9c177b35c1cbb66dae2060f2bdfe14",
        "voting-review.json" to "eb8f19155d1ad4495e47e10d59f5510f888ab47372d1587cabf59f294f6c9bcb",
        "pq-review.json" to "da3bc291e736920b373cd3e4e9c34c11ca0c780b258accb8776df515724c8fcf",
    )

    fun load(name: String): JSONObject {
        val root = checkNotNull(System.getenv("VAULT_ADAPTER_CONTRACT_ROOT")) {
            "Set VAULT_ADAPTER_CONTRACT_ROOT to the verified independent-request public exports"
        }
        val bytes = File(root, name).readBytes()
        val hash = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        check(hash == hashes.getValue(name)) { "Independent-request capture hash mismatch: $name" }
        return JSONObject(bytes.toString(Charsets.UTF_8)).also {
            check(it.getBoolean("public_fixture"))
            check(it.getJSONArray("normalized_fields").length() == 0)
        }
    }
}

/** Only the existing signer-network JNI query is shadowed, never review decoding. */
@org.robolectric.annotation.Implements(NativeBridge::class)
class IndependentPqNetworkBridge {
    @org.robolectric.annotation.Implementation fun signerNetwork(): Int = 2
    companion object {
        @JvmStatic @org.robolectric.annotation.Implementation fun __staticInitializer__() =
            LockTestDictionaryBridge.__staticInitializer__()
    }
}
