package com.keplr.vizor.vault

import java.io.File
import java.nio.file.Files
import java.security.MessageDigest
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*

/** Raw producer reviews have a separate manifest from the adapter mutation corpora. */
internal object IndependentNativeReviews {
    private const val MANIFEST_SHA256 = "ffca3423e292034bbc8c007ae6b04edf5531bf8e343a51b5b41e23f7c067046d"
    private val paths = setOf(
        "mixed.json", "owned-external.json", "owned-transparent.json", "plain-t-mainnet.json",
        "payments/external-ironwood.json", "payments/owned-transparent.json",
        "payments/transparent.json", "payments/transparent-script-hash.json",
        "sapling-consolidation.json", "sapling-self.json",
    )

    private fun File.pinned(hash: String): ByteArray {
        val bytes = readBytes()
        val actual = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        check(actual == hash) { "Native review hash mismatch: $name" }
        return bytes
    }

    private fun checkedRoot(): File {
        val root = File(checkNotNull(System.getProperty("vault.independentNativeReviews")))
        check(root.isAbsolute && root.isDirectory && root.canonicalFile == root)
        val files = mutableSetOf<String>()
        Files.walk(root.toPath()).use { entries ->
            entries.forEach { entry ->
                check(!Files.isSymbolicLink(entry))
                val path = entry.toFile().relativeTo(root).invariantSeparatorsPath
                if (path == "" || path == "payments") {
                    check(Files.isDirectory(entry))
                } else {
                    check(Files.isRegularFile(entry) && files.add(path))
                }
            }
        }
        check(files == paths + "manifest.json") { "Unexpected native review inventory" }
        return root
    }

    private fun decoded(value: Any?): Any? = when (value) {
        JSONObject.NULL -> null
        is JSONObject -> fields(value)
        is JSONArray -> List(value.length()) { decoded(value.get(it)) }
        else -> value
    }

    private fun fields(obj: JSONObject): Map<String, Any?> =
        obj.keys().asSequence().associateWith { decoded(obj.get(it)) }

    fun decode(bytes: ByteArray) = fields(JSONObject(bytes.toString(Charsets.UTF_8)))

    private val captures by lazy {
        val root = checkedRoot()
        val manifest = JSONObject(File(root, "manifest.json").pinned(MANIFEST_SHA256).toString(Charsets.UTF_8))
        check(manifest.get("synthetic_only") == true)
        val reviews = manifest.getJSONArray("reviews")
        val rows = List(reviews.length()) { reviews.getJSONObject(it) }
        check(rows.size == paths.size && rows.map { it.getString("path") }.toSet() == paths)
        for (key in listOf("request_digest", "review_binding")) {
            check(rows.map { it.getString(key) }.toSet().size == paths.size) { "Duplicate native review $key" }
        }
        rows.associate { row ->
            val path = row.getString("path")
            val bytes = File(root, path).pinned(row.getString("sha256"))
            check(bytes.size == row.getInt("bytes")) { "Native review length mismatch: $path" }
            val review = decode(bytes)
            for (key in listOf("network", "schema_version", "profile", "purpose", "request_digest", "review_binding")) {
                check(review[key] == row.get(key)) { "Native review $key mismatch: $path" }
            }
            path to Payment(review, row.getString("review_binding"))
        }
    }

    fun payment(path: String, network: String, feeZat: Int, responseBytes: Int): Payment {
        val payment = captures.getValue(path)
        payment.assertAccepted(network, feeZat, responseBytes)
        return payment
    }

    class Payment(private val root: Map<String, Any?>, private val binding: String) {
        private fun Any?.obj(): Map<String, Any?> = (this as Map<*, *>).mapKeys { it.key as String }
        private fun Any?.objects() = (this as List<*>).map { it.obj() }

        private val content = root["content"].obj()
        private val member = content["members"].objects().single()
        private val review = member["review"].obj()
        val inputs = review["inputs"].objects()
        val transparentInputs = review["transparent_inputs"].objects()
        val outputs = review["outputs"].objects()
        val pools = content["pools"].objects()

        fun assertAccepted(network: String, feeZat: Int, responseBytes: Int) {
            assertEquals(3, root["schema_version"])
            assertEquals("signing_request", root["profile"])
            assertEquals("payment", root["purpose"])
            assertEquals(network, root["network"])
            assertEquals(network, review["network"])
            assertTrue(review["account_commitment"] == root["account_commitment"])
            assertEquals(1, root["member_count"])
            assertEquals(0, member["ordinal"])
            assertTrue((content["verified_intermediates"] as List<*>).isEmpty())
            assertEquals(feeZat, content["fee_zat"])
            val geometry = root["projected_response_geometry"] as Map<*, *>
            assertEquals(responseBytes, geometry["canonical_bytes"])
            assertEquals(1, geometry["fragment_count"])

            assertTrue(validSigningRoundReview(root, binding) { network })
            val opposite = if (network == "mainnet") "testnet" else "mainnet"
            assertFalse(validSigningRoundReview(root, binding) { opposite })
            val other = (if (binding.first() == '0') "1" else "0") + binding.drop(1)
            assertFalse(validSigningRoundReview(root, other) { network })
        }

        fun assertSapling() {
            assertEquals(listOf("transparent", "sapling", "orchard", "ironwood"), pools.map { it["pool"] })
            val sapling = inputs.filter { it["pool"] == "sapling" }
            assertEquals(2, sapling.size)
            assertTrue(sapling.all { it["authorization"] == "required" && it["address_source"] == "standard" })
        }

        fun acceptsTestnetMutation(
            inputs: List<Map<String, Any?>> = this.inputs,
            pools: List<Map<String, Any?>> = this.pools,
        ): Boolean {
            val changed = member + ("review" to (review + ("inputs" to inputs)))
            val body = content + ("members" to listOf(changed)) + ("pools" to pools)
            return validSigningRoundReview(root + ("content" to body), binding) { "testnet" }
        }
    }
}
