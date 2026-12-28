package com.keplr.vizor.vault

import java.io.File
import org.json.JSONObject

/** Rust's required adapter_contract_matches tests regenerate and compare these files. */
internal object IndependentAdapterCaptures {
    fun load(name: String): JSONObject {
        val root = checkNotNull(System.getProperty("vault.independentAdapterContracts"))
        return JSONObject(File(root, name).readText()).also {
            check(it.getBoolean("public_fixture"))
            check(it.getJSONArray("normalized_fields").length() == 0)
        }
    }

    fun review(name: String, family: String? = null, id: String = "valid"): Map<String, Any?> {
        val root = load("$name-review.json")
        val corpus = if (family == null) root else root.getJSONArray("families").let { families ->
            List(families.length(), families::getJSONObject).single { it.getString("family") == family }
        }
        val cases = corpus.getJSONArray("cases")
        val row = List(cases.length(), cases::getJSONObject).single { it.getString("id") == id }
        return IndependentNativeReviews.fields(row.getJSONObject("review"))
    }
}
