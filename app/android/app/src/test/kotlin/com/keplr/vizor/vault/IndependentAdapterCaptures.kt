package com.keplr.vizor.vault

import java.io.File
import java.security.MessageDigest
import org.json.JSONObject

/** Actual public exporter bytes; historical bundled corpora are never a fallback. */
internal object IndependentAdapterCaptures {
    private val hashes = mapOf(
        "ordinary-send-review.json" to "c1b439e1b3cd388651b1c274d9ded1cd0db8e3423f0e9f17c65dc0381104564b",
        "batch-review.json" to "6ed45f633165b935096a3bd27f624a6739f8cc09b57a45f80cdc917893ef5dc2",
        "voting-review.json" to "de8b5faa0f0be7c4e68d053600f502a6557221eb24568c3aae7ee6c1f4339cee",
        "pq-review.json" to "020a3cc28c6cd83ee085f010d8c643ba98c53b6ec856cb9dec7ff3bfe338b33b",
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
