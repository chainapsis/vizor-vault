package com.keplr.vizor.vault

import java.io.File
import java.util.zip.ZipFile
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class E2ECameraPaymentReviewTest {
    private fun fixture(): E2ECameraFixtures {
        val root = File(checkNotNull(System.getProperty("vault.camera.fixtureRoot")))
        val core = JSONObject(File(root, "review.json").readText())
        // Poisoned retired fields isolate regressions back to the old actor schema.
        val retired = JSONObject(File(root, "native-review.json").readText())
        core.put("external", retired.getJSONObject("external"))
        return E2ECameraFixtures(core, core.getString("request_digest"), core.getString("review_hash"),
            core.getString("effect_hash"), "public-fixture", 1)
    }

    private class Ui(val strictSurface: Boolean = false, val missingAddress: String? = null) : E2ECameraPaymentUi {
        var details = false
        val seen = mutableListOf<String>()
        var send: String? = null
        override fun show(text: String) {
            if (strictSurface && details) check(text !in setOf(
                "Hashes and memo bytes", "Request digest", "Effect hash", "Shielded signature hash",
            )) { "Requested content is not on PaymentDetailsScreen" }
            seen += text
        }
        override fun requireSend(amount: String) { send = amount }
        override fun openDetails() { details = true }
        override fun backToReview() { check(details); details = false }
        override fun showAddress(address: String) {
            check(address != missingAddress) { "Required visible address is absent" }
            seen += address
        }
    }

    @Test fun everyActorAssetReadExistsInTheActualTargetApk() {
        ZipFile(checkNotNull(System.getProperty("vault.camera.targetApk"))).use { apk ->
            val opened = mutableListOf<String>()
            val actual = E2ECameraFixtures.read { path ->
                opened += path
                apk.getInputStream(checkNotNull(apk.getEntry("assets/$path")) { "Missing target APK asset: $path" })
            }
            assertEquals(setOf("native-vault/review.json", "native-vault/request-frames.json"), opened.toSet())
            assertEquals(2, opened.size)
            assertTrue(actual.requestFrameCount > 0)
            val source = File(checkNotNull(System.getProperty("vault.camera.fixtureRoot")), "review.json")
            val expectedSha = java.security.MessageDigest.getInstance("SHA-256")
                .digest(source.readBytes()).joinToString("") { "%02x".format(it) }
            assertEquals(expectedSha, actual.reviewSha256)
            assertNull(apk.getEntry("assets/native-vault/manifest.json"))
            assertNull(apk.getEntry("assets/native-vault/native-review.json"))
            E2ECameraPaymentReview.verify(actual, "TAZ", Ui(strictSurface = true))
        }
    }

    @Test fun currentDetailsSurfaceNeverRequestsAnotherPagesTechnicalDisclosure() {
        E2ECameraPaymentReview.verify(fixture(), "TAZ", Ui(strictSurface = true))
    }

    @Test fun actualByteMemoIsDecodedRatherThanReadAsAJsonString() {
        val ui = Ui()
        E2ECameraPaymentReview.verify(fixture(), "TAZ", ui)
        assertTrue(ui.seen.contains("Seal G1 synthetic external memo"))
    }

    @Test fun detailsArePoppedBeforeLateFrameReadiness() {
        val ui = Ui()
        runCatching { E2ECameraPaymentReview.verify(fixture(), "TAZ", ui) }
        assertFalse("Actor must return from the pushed details route", ui.details)
    }

    @Test fun allPriorVisibleValueFlowFactsRemainRequired() {
        val source = fixture()
        val outputs = source.review.getJSONArray("outputs")
        val external = (0 until outputs.length()).map(outputs::getJSONObject).single { it.getString("role") == "external_payment" }
        val change = (0 until outputs.length()).map(outputs::getJSONObject).single { it.getString("role") == "owned_internal" }
        val ui = Ui()
        runCatching { E2ECameraPaymentReview.verify(source, "TAZ", ui) }
        for (text in listOf("1 note · Ironwood", "0.01 TAZ", external.getString("address"),
            "0.002 TAZ", "Change", "0.0079 TAZ", change.getString("address"), "Expires at block", "4,134,060")) {
            assertTrue("Missing visible value-flow assertion", text in ui.seen)
        }
    }

    @Test fun recipientAndChangeAreSelectedByRoleRegardlessOfArrayOrder() {
        val source = fixture()
        val outputs = source.review.getJSONArray("outputs")
        source.review.put("outputs", org.json.JSONArray((0 until outputs.length()).reversed().map(outputs::getJSONObject)))
        val ui = Ui(strictSurface = true)
        E2ECameraPaymentReview.verify(source, "TAZ", ui)
        assertEquals("0.002 TAZ", ui.send)
        assertTrue("0.0079 TAZ" in ui.seen)
        assertFalse(ui.details)
    }

    @Test fun malformedTextMemoNeverReachesReadyReview() {
        val source = fixture()
        val outputs = source.review.getJSONArray("outputs")
        (0 until outputs.length()).map(outputs::getJSONObject)
            .single { it.getString("role") == "external_payment" }
            .put("memo_hex", "ff" + "00".repeat(511))
        assertThrows(java.nio.charset.CharacterCodingException::class.java) {
            E2ECameraPaymentReview.verify(source, "TAZ", Ui())
        }
    }

    @Test fun aMissingChangeDestinationFailsBeforeReturningReadyReview() {
        val source = fixture()
        val outputs = source.review.getJSONArray("outputs")
        val address = (0 until outputs.length()).map(outputs::getJSONObject)
            .single { it.getString("role") == "owned_internal" }.getString("address")
        val ui = Ui(missingAddress = address)
        assertThrows(IllegalStateException::class.java) {
            E2ECameraPaymentReview.verify(source, "TAZ", ui)
        }
        assertTrue(ui.details)
    }
}
