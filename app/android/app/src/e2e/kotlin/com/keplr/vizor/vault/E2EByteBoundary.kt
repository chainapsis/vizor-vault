package com.keplr.vizor.vault

import android.content.res.AssetManager
import org.json.JSONObject
import java.security.MessageDigest

/** Excluded exact-byte vectors retain bounded frames and response aggregates. */
internal class E2EByteBoundaryInput private constructor(
    val id: String,
    val expected: JSONObject,
    val frames: List<String>,
    val expectedReview: ByteArray?,
) {
    val reviews get() = expected.getString("expectedPacketCategory") == "review"
    val sourceParts get() = expected.getInt("sourceParts")
    val nativeTerminal get() = expected.getString("expectedTerminal").let { if (it == "invalid_input") "native" else it }
    val attempts get() = frames.size

    companion object {
        val caseIds = listOf("pczt-at-limit", "pczt-over-limit", "envelope-at-limit", "envelope-over-limit")
        val sequence = listOf("pczt-at-limit", "pczt-over-limit", "pczt-over-limit-recovery",
            "envelope-at-limit", "envelope-at-limit-recovery", "envelope-over-limit", "envelope-over-limit-recovery")

        fun parse(assets: AssetManager, id: String): E2EByteBoundaryInput {
            check(id in sequence)
            val manifest = JSONObject(read(assets, "manifest.json", 16 * 1024).toString(Charsets.UTF_8))
            check(manifest.getString("schema") == "seal.byte-boundary-fixtures.v1" && manifest.getBoolean("syntheticOnly"))
            check(manifest.getString("sourceCase") == "test-immediate-17")
            check(manifest.getString("sourceRequestSha256") == "fe622714b79c926dd2b80f7e694dd02b5e4b54d6de01bf7a6db61a112249001a")
            val cases = manifest.getJSONArray("cases")
            check((0 until cases.length()).map { cases.getJSONObject(it).getString("id") } == caseIds)
            val recovery = id.endsWith("-recovery")
            val expected = if (recovery) manifest.getJSONObject("recovery") else
                (0 until cases.length()).map { cases.getJSONObject(it) }.single { it.getString("id") == id }
            val name = if (recovery) "recovery-request" else id
            check(expected.getString("frames") == "$name/frames.json")
            val bytes = read(assets, "$name/frames.json", 288 * 1024)
            check(sha256(bytes) == expected.getString("framesSha256"))
            val carrier = JSONObject(bytes.toString(Charsets.UTF_8))
            check(carrier.getString("schema") == "seal.byte-boundary-carrier.v1" && carrier.getBoolean("syntheticOnly"))
            check(carrier.getString("id") == name && carrier.getInt("sourceParts") == expected.getInt("sourceParts"))
            check(carrier.getInt("fragmentDataBytes") == if (recovery) 200 else 1024)
            val array = carrier.getJSONArray("frames")
            check(array.length() in 1..ResponseLimits.requestSourceParts)
            val delivered = expected.getInt("deliveredAttempts")
            check(delivered == if (id == "envelope-over-limit") 1 else array.length())
            val frames = List(array.length()) { index -> array.getString(index).also { frame ->
                check(frame.length in 1..4096 && frame.all { it.code < 128 } && E2ECameraFixturePolicy.fragmentError(frame) == null)
            } }
            check(frames.toSet().size == frames.size && frames.size == carrier.getInt("sourceParts"))
            check(frames.sumOf(String::length) == expected.getInt("cumulativeFrameBytes"))
            val review = if (expected.getString("expectedPacketCategory") == "review") {
                val path = expected.getString("expectedReview")
                check(path == "$name/expected-review.json")
                read(assets, path, 32 * 1024).also { check(sha256(it) == expected.getString("expectedReviewSha256")) }
            } else null
            check((review != null) == (id == "pczt-at-limit" || recovery))
            return E2EByteBoundaryInput(id, expected, frames.take(delivered), review)
        }

        fun read(assets: AssetManager, path: String, maximum: Int): ByteArray {
            check(path.matches(Regex("^[a-z0-9-]+(?:/[a-z0-9-]+)?\\.(json|protobuf)$")))
            return assets.open("byte-boundaries/$path").use { stream ->
                stream.readNBytes(maximum + 1).also { check(it.size in 1..maximum) }
            }
        }

        private fun sha256(bytes: ByteArray) = MessageDigest.getInstance("SHA-256")
            .digest(bytes).joinToString("") { "%02x".format(it) }
    }
}

internal class E2EByteBoundaryCapture(private val input: E2EByteBoundaryInput) {
    private var handle: String? = null
    private var responses = 0
    private var accepted = 0
    private var acceptedBytes = 0
    private var terminal: String? = null

    @Synchronized fun begin(owner: String) {
        check(handle == null && owner.matches(Regex("^[0-9a-f]{64}$")))
        handle = owner
    }

    @Synchronized fun response(bytes: ByteArray) {
        check(handle != null && responses < input.attempts && bytes.size in 1..4096)
        val value = JSONObject(bytes.toString(Charsets.UTF_8))
        check(value.getString("handle") == handle)
        val index = responses++
        val last = responses == input.attempts
        if (last && !input.reviews) {
            check(!value.getBoolean("ok") && value.getString("error") == input.nativeTerminal)
            check(value.keys().asSequence().toSet() == setOf("ok", "handle", "error"))
            terminal = value.getString("error")
        } else {
            check(value.getBoolean("ok"))
            accepted++
            acceptedBytes += input.frames[index].length
            if (last) {
                check(value.getString("status") == "preflightComplete")
                check(value.getInt("uniqueFragments") == 0 && value.getInt("expectedFragments") == 0)
                terminal = "preflightComplete"
            } else {
                check(value.getString("status") == "incomplete")
                check(value.getInt("uniqueFragments") == accepted && value.getInt("expectedFragments") == input.sourceParts)
            }
        }
        if (last) {
            check(accepted == input.expected.getInt("acceptedAttempts"))
            check(acceptedBytes == input.expected.getInt("acceptedCumulativeBytes"))
        }
    }

    @Synchronized fun snapshot(): JSONObject {
        check(responses == input.attempts && terminal != null)
        return JSONObject().put("id", input.id).put("ownerHandle", handle)
            .put("nativeResponses", responses).put("acceptedAttempts", accepted)
            .put("acceptedCumulativeBytes", acceptedBytes).put("nativeTerminal", terminal)
            .put("nativeResponsesValidated", true)
    }
}
