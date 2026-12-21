package com.keplr.vizor.vault

import android.content.res.AssetManager
import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest

/** Excluded fixtures retain only bounded seeds, schedules and progress aggregates. */
internal class E2EIntakeBudgetInput private constructor(
    val id: String,
    val failureId: String,
    val recovery: Boolean,
    val expected: JSONObject,
    val sourceParts: Int?,
    private val fragments: List<String>,
    private val schedule: List<Int>,
) {
    val attempts get() = schedule.size
    val nativeLengthProbe get() = !recovery && failureId == "decoded-ascii-limit"
    fun frame(index: Int): String = fragments[schedule[index]]

    companion object {
        val failureIds = listOf(
            "ingest-attempt-limit", "cumulative-byte-limit", "conflicting-shard", "decoded-ascii-limit",
        )

        fun parse(assets: AssetManager, id: String): E2EIntakeBudgetInput {
            val recovery = id.endsWith("-recovery")
            val failureId = if (recovery) id.removeSuffix("-recovery") else id
            check(failureId in failureIds)
            val manifest = JSONObject(read(assets, "manifest.json", 16 * 1024).toString(Charsets.UTF_8))
            check(manifest.getString("schema") == "seal.intake-budget-fixtures.v1")
            check(manifest.getBoolean("syntheticOnly"))
            check(manifest.getString("sourceCase") == "test-immediate-17")
            check(manifest.getString("requestSha256") == "5a341a0ef36812d2a0d330bf28b2560de067fbfed34fdc2aee956d82d903f0ee")
            val cases = manifest.getJSONArray("failureCases")
            check((0 until cases.length()).map { cases.getJSONObject(it).getString("id") } == failureIds)
            val expected = if (recovery) manifest.getJSONObject("recovery") else
                (0 until cases.length()).map { cases.getJSONObject(it) }.single { it.getString("id") == failureId }
            val name = if (recovery) "recovery-request" else failureId
            check(expected.getString("frames") == "$name/frames.json")
            val bytes = read(assets, "$name/frames.json", 256 * 1024)
            check(sha256(bytes) == expected.getString("framesSha256"))
            val carrier = JSONObject(bytes.toString(Charsets.UTF_8))
            check(carrier.getString("schema") == "seal.intake-budget-carrier.v1")
            check(carrier.getBoolean("syntheticOnly") && carrier.getString("id") == name)
            val seeds = carrier.getJSONArray("fragments")
            check(seeds.length() in 1..(ResponseLimits.requestUniqueFragments + 1))
            val fragments = List(seeds.length()) { index ->
                seeds.getString(index).also { frame ->
                    check(frame.isNotEmpty() && frame.all { it.code < 128 })
                    if (!recovery && failureId == "decoded-ascii-limit") {
                        val prefix = "VQ:08011004"
                        check(frame == prefix + "x".repeat(4097 - prefix.length))
                    } else check(frame.length <= 4096 && E2ECameraFixturePolicy.fragmentError(frame) == null)
                }
            }
            val indexes = carrier.getJSONArray("schedule")
            check(indexes.length() in 1..1025)
            val schedule = List(indexes.length()) { index ->
                indexes.getInt(index).also { check(it in fragments.indices) }
            }
            val expectedAttempts = if (recovery) expected.getInt("sourceParts") else expected.getInt("deliveredAttempts")
            check(schedule.size == expectedAttempts)
            check(schedule.zipWithNext().all { (a, b) -> fragments[a] != fragments[b] })
            val sourceParts = if (carrier.isNull("sourceParts")) null else carrier.getInt("sourceParts")
            check(sourceParts == if (expected.isNull("sourceParts")) null else expected.getInt("sourceParts"))
            return E2EIntakeBudgetInput(id, failureId, recovery, expected, sourceParts, fragments, schedule)
        }

        fun read(assets: AssetManager, path: String, maximum: Int): ByteArray =
            assets.open("intake-budgets/$path").use { stream ->
                stream.readBytes().also { check(it.size in 1..maximum) }
            }

        private fun sha256(bytes: ByteArray) = MessageDigest.getInstance("SHA-256")
            .digest(bytes).joinToString("") { "%02x".format(it) }
    }
}

internal class E2EIntakeBudgetCapture(private val input: E2EIntakeBudgetInput) {
    private var handle: String? = null
    private var responses = 0
    private var accepted = 0
    private var acceptedBytes = 0
    private var unique = 0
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
        if (!input.recovery && last) {
            val error = if (input.failureId == "conflicting-shard") "native" else "resource_limit"
            check(!value.getBoolean("ok") && value.getString("error") == error)
            check(value.keys().asSequence().toSet() == setOf("ok", "handle", "error"))
            check(accepted == input.expected.getInt("acceptedAttempts"))
            check(acceptedBytes == input.expected.getInt("acceptedCumulativeBytes"))
            check(input.frame(index).length == input.expected.getInt("rejectedFrameBytes"))
            check(unique == input.expected.getInt("uniqueBeforeRejection"))
            terminal = error
            return
        }
        check(value.getBoolean("ok"))
        accepted++
        acceptedBytes += input.frame(index).length
        if (input.recovery && last) {
            check(value.getString("status") == "preflightComplete")
            check(value.getInt("uniqueFragments") == 0 && value.getInt("expectedFragments") == 0)
            terminal = "preflightComplete"
        } else {
            check(value.getString("status") == "incomplete")
            unique = if (input.recovery) accepted else minOf(accepted, 2)
            check(value.getInt("uniqueFragments") == unique)
            check(value.getInt("expectedFragments") == input.sourceParts)
        }
    }

    @Synchronized fun snapshot(): JSONObject {
        check(responses == input.attempts && terminal != null)
        return JSONObject().put("id", input.id).put("ownerHandle", handle)
            .put("nativeResponses", responses).put("acceptedAttempts", accepted)
            .put("acceptedCumulativeBytes", acceptedBytes).put("uniqueBeforeTerminal", unique)
            .put("nativeTerminal", terminal).put("nativeResponsesValidated", true)
            .put("nativeLengthProbe", input.nativeLengthProbe)
    }
}
