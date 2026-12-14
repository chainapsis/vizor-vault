package com.keplr.vizor.vault

import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class E2ECameraReviewObservationTest {
    private val request = "11".repeat(32)
    private val reviewHash = "22".repeat(32)
    private val effect = "33".repeat(32)

    private fun observation(): MutableMap<String, Any?> = mutableMapOf(
        "review_binding" to "44".repeat(32), "operation_id" to request,
        "manifest_digest" to "55".repeat(32), "round_index" to 0,
        "first_ordinal" to 0, "end_ordinal" to 1, "final_round" to true,
        "content" to mapOf("members" to listOf(mapOf(
            "global_ordinal" to 0, "review" to mapOf(
                "request_digest" to request, "review_hash" to reviewHash, "effect_hash" to effect,
            ),
        ))),
    )

    @Test fun actualActivityWithoutAnAdmittedReviewHasNoCameraBinding() {
        val activity = Robolectric.buildActivity(E2EMainActivity::class.java).get()
        assertNull(activity.cameraReviewBindingSnapshot())
    }

    @Test fun actualActivityWithoutAnAdmittedReviewHasNoCameraOwner() {
        val activity = Robolectric.buildActivity(E2EMainActivity::class.java).get()
        assertFalse(activity.hasCameraReviewOwner())
    }

    @Test fun currentBindingAndRoundIdentityBindTheSingleFixtureMember() {
        val value = E2ECameraRoundReview.from(observation())
        value.requireFixture(request, reviewHash, effect)
        assertEquals(64, value.reviewBinding.length)
        value.requireSameRound(E2ECameraRoundReview.from(observation()))
    }

    @Test fun retired128ByteBindingCannotBeAcceptedAsTheCurrentHash() {
        assertThrows(IllegalStateException::class.java) {
            E2ECameraRoundReview.from(observation().also { it["review_binding"] = "44".repeat(128) })
        }
    }

    @Test fun everyChangedRoundCommitmentRejectsLateFrameEvidence() {
        val value = E2ECameraRoundReview.from(observation())
        val changed = "66".repeat(32)
        listOf(
            value.copy(reviewBinding = changed), value.copy(operationId = changed),
            value.copy(manifestDigest = changed), value.copy(roundIndex = 1),
            value.copy(firstOrdinal = 1), value.copy(endOrdinal = 2),
            value.copy(finalRound = false), value.copy(requestDigest = changed),
            value.copy(reviewHash = changed), value.copy(effectHash = changed),
        ).forEach { mutation ->
            assertThrows(IllegalStateException::class.java) { value.requireSameRound(mutation) }
        }
    }

    @Test fun anotherRequestOrMemberCannotPassTheFixtureBindingAssertion() {
        val value = E2ECameraRoundReview.from(observation())
        val changed = "66".repeat(32)
        listOf(value.copy(operationId = changed), value.copy(requestDigest = changed),
            value.copy(reviewHash = changed), value.copy(effectHash = changed),
            value.copy(roundIndex = 1), value.copy(finalRound = false)).forEach { mutation ->
            assertThrows(IllegalStateException::class.java) {
                mutation.requireFixture(request, reviewHash, effect)
            }
        }
    }

    @Test fun missingOrMalformedBindingAndIdentityFailClosed() {
        for (key in listOf("review_binding", "operation_id", "manifest_digest")) {
            for (replacement in listOf(null, "not-a-hash", "FF".repeat(32))) {
                assertThrows(IllegalStateException::class.java) {
                    E2ECameraRoundReview.from(observation().also { it[key] = replacement })
                }
            }
        }
        for (replacement in listOf(-1L, 0.5, Int.MAX_VALUE.toLong() + 1)) {
            assertThrows(IllegalStateException::class.java) {
                E2ECameraRoundReview.from(observation().also { it["round_index"] = replacement })
            }
        }
    }

    @Test fun aDifferentMemberOrdinalCannotBeProjectedIntoTheRound() {
        val source = observation()
        source["first_ordinal"] = 1
        source["end_ordinal"] = 2
        assertThrows(IllegalStateException::class.java) { E2ECameraRoundReview.from(source) }
    }

    @Test fun retainedObservationDoesNotFollowLaterMapChanges() {
        val source = observation()
        val value = E2ECameraRoundReview.from(source)
        source["review_binding"] = "66".repeat(32)
        assertEquals("44".repeat(32), value.reviewBinding)
        assertThrows(IllegalStateException::class.java) {
            value.requireSameRound(E2ECameraRoundReview.from(source))
        }
    }
}
