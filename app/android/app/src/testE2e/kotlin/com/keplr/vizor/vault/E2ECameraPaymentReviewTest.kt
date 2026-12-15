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
        val fixture = ZipFile(checkNotNull(System.getProperty("vault.camera.targetApk"))).use { apk ->
            E2ECameraFixtures.read { path ->
                apk.getInputStream(checkNotNull(apk.getEntry("assets/$path")))
            }
        }
        // Poison the retired shortcut. Only the role-tagged outputs are authoritative.
        check(!fixture.review.has("external"))
        fixture.review.put("external", JSONObject()
            .put("address", "retired-address")
            .put("amount_zat", 1)
            .put("memo", "retired memo"))
        return fixture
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
        override fun requireDetailRow(section: E2ECameraPaymentSection, role: String, value: String, address: String?) {
            check(details)
            show(role); show(value)
            if (address != null) showAddress(address)
        }
        override fun requirePoolFlow(from: String, to: String) { check(details); show(from); show(to) }
        override fun backToReview() { check(details); details = false }
        override fun showAddress(address: String) {
            check(address != missingAddress) { "Required visible address is absent" }
            seen += address
        }
    }

    // Each entry models one real merged DetailRow; summary facts stay correct.
    private class MutatedSurface(fixture: E2ECameraFixtures, mutation: String) : E2ECameraPaymentUi {
        private val outputs = fixture.review.getJSONArray("outputs")
        private val recipient = (0 until outputs.length()).map(outputs::getJSONObject)
            .single { it.getString("role") == "external_payment" }.getString("address")
        private val change = (0 until outputs.length()).map(outputs::getJSONObject)
            .single { it.getString("role") == "owned_internal" }.getString("address")
        private fun address(value: String) = "Full address, ${value.chunked(4).joinToString(" ") }"
        private val rows = buildList {
            add("Signing with\n${if (mutation == "identity") "Another public vault" else "Camera fixture vault"}\nVault ID A B C D")
            add("Network\nZcash testnet")
            add("Pools"); add("Ironwood"); add("To")
            add(if (mutation == "pool") "Sapling" else if (mutation == "late-pool") "Orchard" else "Ironwood")
            add("Inputs"); add("1 note · Ironwood\n0.01 TAZ")
            add("Outputs")
            add("To ${recipient.take(7)}…${recipient.takeLast(7)}\n" +
                "${if (mutation == "amounts") "0.0079" else "0.002"} TAZ\n" +
                address(if (mutation == "addresses") change else recipient))
            if (mutation != "missing-change") add(
                "Change\n${if (mutation == "amounts") "0.002" else "0.0079"} TAZ\n" +
                    address(if (mutation in setOf("addresses", "late-change")) recipient else change))
            add("Fee\n0.0001 TAZ")
            if (mutation == "duplicate-in-section") add("Change\n0.0079 TAZ\n" + address(change))
            add("Expiry"); add("Expires at block\n4,134,060")
            if (mutation in setOf("late-change", "missing-change", "duplicate-change")) add("Change\n0.0079 TAZ\n" + address(change))
            if (mutation == "conflicting-change-after") add("Change\n0.0079 TAZ\n" + address(recipient))
            if (mutation == "distant-conflict") {
                repeat(8) { add("Memo · Public fixture extra $it\nObserved") }
                add("Change\n0.0079 TAZ\n" + address(recipient))
            }
            if (mutation in setOf("late-pool", "duplicate-pool")) { add("Ironwood"); add("To"); add("Ironwood") }
        }
        private val summary = listOf(address(recipient), "Seal G1 synthetic external memo",
            "Tx fee", "0.0001 TAZ", "Total leaving", "0.0021 TAZ")
        var details = false
        var returned = false
        private var page: E2ECameraPaymentPage? = null
        override fun show(text: String) {
            check((if (details) rows else summary).any { it == text || text in it.lines() })
        }
        override fun requireSend(amount: String) { check(amount == "0.002 TAZ") }
        override fun openDetails() {
            details = true
            val traversal = E2ECameraPaymentTraversal(1)
            val snapshots = androidProjectedSnapshots()
            snapshots.forEachIndexed { index, groups -> traversal.observe(groups, index == 0, index == snapshots.lastIndex) }
            page = traversal.finish()
        }
        private fun groups(): List<List<E2ECameraTextNode>> = listOf(rows.mapIndexed { index, label ->
            // Real pool labels and arrow are adjacent siblings on one line.
            val arrow = rows.indices.firstOrNull { rows[it] == "To" && index in it - 1..it + 1 }
            val x = if (arrow == null) 0 else (index - arrow + 1) * 100
            val y = (arrow ?: index) * 100
            E2ECameraTextNode(label, x, y, x + 80, y + 80, identity = index + 2, parentIdentity = 1)
        })
        fun androidProjectedSnapshots(): List<List<List<E2ECameraTextNode>>> {
            val nodes = groups().single()
            val last = maxOf(0, nodes.size - 6)
            val starts = (0..last step 2).toList().let { if (it.last() == last) it else it + last }
            return starts.map { start ->
                listOf(nodes.mapIndexed { index, node -> node.copy(visible = index in start until start + 6) }
                    .filter { it.visible })
            }
        }
        override fun requireDetailRow(section: E2ECameraPaymentSection, role: String, value: String, address: String?) {
            check(details)
            check(checkNotNull(page).hasRow(section, role, value, address))
        }
        override fun requirePoolFlow(from: String, to: String) {
            check(details)
            check(checkNotNull(page).hasPoolFlow(from, to))
        }
        override fun backToReview() { returned = true; details = false }
    }

    private fun rejectMutation(mutation: String) {
        // Use exactly the factory and assets consumed by targetContext at runtime.
        ZipFile(checkNotNull(System.getProperty("vault.camera.targetApk"))).use { apk ->
            val fixture = E2ECameraFixtures.read { path ->
                apk.getInputStream(checkNotNull(apk.getEntry("assets/$path")))
            }
            val ui = MutatedSurface(fixture, mutation)
            if (mutation == "distant-conflict") assertTrue(ui.androidProjectedSnapshots().none { groups ->
                groups.flatten().count { it.label.startsWith("Change\n") } > 1
            })
            assertThrows(IllegalStateException::class.java) {
                E2ECameraPaymentReview.verify(fixture, "TAZ", "Camera fixture vault\nVault ID A B C D", ui)
            }
            assertFalse("A mismatched details surface must not return ready", ui.returned)
        }
    }

    @Test fun matchingMergedRowsReachBackToReview() {
        ZipFile(checkNotNull(System.getProperty("vault.camera.targetApk"))).use { apk ->
            val fixture = E2ECameraFixtures.read { path ->
                apk.getInputStream(checkNotNull(apk.getEntry("assets/$path")))
            }
            val ui = MutatedSurface(fixture, "none")
            E2ECameraPaymentReview.verify(fixture, "TAZ", "Camera fixture vault\nVault ID A B C D", ui)
            assertTrue(ui.returned)
        }
    }

    @Test fun androidHiddenChildrenProjectionReachesSigningIdentityAcrossScrolls() {
        ZipFile(checkNotNull(System.getProperty("vault.camera.targetApk"))).use { apk ->
            val fixture = E2ECameraFixtures.read { path ->
                apk.getInputStream(checkNotNull(apk.getEntry("assets/$path")))
            }
            val snapshots = MutatedSurface(fixture, "none").androidProjectedSnapshots()
            assertTrue(snapshots.size > 1)
            // AccessibilityBridge drops hidden children; no snapshot has all headings.
            assertTrue(snapshots.none { groups -> listOf("Pools", "Inputs", "Outputs", "Expiry").all { heading ->
                groups.flatten().any { it.label == heading }
            } })
            assertTrue(snapshots.none {
                E2ECameraPaymentSemantics.hasRow(it, E2ECameraPaymentSection.IDENTITY,
                    "Signing with", "Camera fixture vault\nVault ID A B C D")
            })
            fun checkTraversal(frames: List<Triple<List<List<E2ECameraTextNode>>, Boolean, Boolean>>) {
                val traversal = E2ECameraPaymentTraversal(frames.first().first.single().first().parentIdentity)
                frames.forEach { (groups, start, end) -> traversal.observe(groups, start, end) }
                val page = traversal.finish()
                assertEquals(frames.flatMap { it.first.flatten() }.map { it.identity }.distinct().size, page.contentNodeCount)
                assertTrue(page.hasRow(E2ECameraPaymentSection.IDENTITY, "Signing with", "Camera fixture vault\nVault ID A B C D"))
                assertTrue(page.hasRow(E2ECameraPaymentSection.IDENTITY, "Network", "Zcash testnet"))
                assertTrue(page.hasPoolFlow("Ironwood", "Ironwood"))
                assertTrue(page.hasRow(E2ECameraPaymentSection.INPUTS, "1 note · Ironwood", "0.01 TAZ"))
                val outputs = fixture.review.getJSONArray("outputs")
                val recipient = (0 until outputs.length()).map(outputs::getJSONObject)
                    .single { it.getString("role") == "external_payment" }.getString("address")
                val change = (0 until outputs.length()).map(outputs::getJSONObject)
                    .single { it.getString("role") == "owned_internal" }.getString("address")
                assertTrue(page.hasRow(E2ECameraPaymentSection.OUTPUTS, "To ${recipient.take(7)}…${recipient.takeLast(7)}", "0.002 TAZ", recipient))
                assertTrue(page.hasRow(E2ECameraPaymentSection.OUTPUTS, "Change", "0.0079 TAZ", change))
                assertTrue(page.hasRow(E2ECameraPaymentSection.OUTPUTS, "Fee", "0.0001 TAZ"))
                assertTrue(page.hasRow(E2ECameraPaymentSection.EXPIRY, "Expires at block", "4,134,060"))
            }
            checkTraversal(snapshots.mapIndexed { index, groups -> Triple(groups, index == 0, index == snapshots.lastIndex) })
            // The normal unit gate always exercises synthetic projected observations.
            // A widget run can additionally supply its actual Android-visible trace.
            System.getenv("VAULT_CAMERA_PROJECTION_PATH")?.let { path ->
                val source = org.json.JSONArray(File(path).readText())
                val actual = (0 until source.length()).map { index ->
                    val frame = source.getJSONObject(index)
                    val values = frame.getJSONArray("nodes")
                    val nodes = (0 until values.length()).map { i ->
                        val node = values.getJSONObject(i)
                        E2ECameraTextNode(node.getString("label"), node.getInt("left"), node.getInt("top"),
                            node.getInt("right"), node.getInt("bottom"), true, node.getInt("identity"), node.getInt("parentIdentity"))
                    }
                    Triple(listOf(nodes), frame.getBoolean("atStart"), frame.getBoolean("atEnd"))
                }
                println("Camera traversal real Flutter Android projection: ${actual.size} observations; sparse stride 64")
                assertTrue(actual.none { E2ECameraPaymentSemantics.hasCompleteSections(it.first) })
                checkTraversal(actual)
                checkTraversal(actual.filterIndexed { index, _ -> index % 64 == 0 || index == actual.lastIndex })
            }
        }
    }

    private fun node(label: String, left: Int = 0, top: Int = 0, visible: Boolean = true) =
        E2ECameraTextNode(label, left, top, left + 20, top + 20, visible)

    private fun page(pools: List<E2ECameraTextNode> = emptyList(), outputs: List<E2ECameraTextNode> = emptyList()) =
        listOf(listOf(node("Pools", visible = false)) + pools + listOf(node("Inputs", visible = false),
            node("Outputs", visible = false)) + outputs + listOf(node("Expiry", visible = false)))

    @Test fun poolSidesMustBeAdjacentDirectionalSiblingsOnTheSameLine() {
        val input = node("Ironwood", 0)
        val arrow = node("To", 30)
        val output = node("Sapling", 60)
        assertTrue(E2ECameraPaymentSemantics.hasPoolFlow(page(listOf(input, arrow, output)), "Ironwood", "Sapling"))
        assertFalse(E2ECameraPaymentSemantics.hasPoolFlow(page(listOf(input, arrow, output)), "Sapling", "Ironwood"))
        assertFalse(E2ECameraPaymentSemantics.hasPoolFlow(page(listOf(input, arrow)) + listOf(listOf(output)), "Ironwood", "Sapling"))
        assertFalse(E2ECameraPaymentSemantics.hasPoolFlow(page(listOf(input, arrow, node("Sapling", 60, 30))), "Ironwood", "Sapling"))
        assertFalse(E2ECameraPaymentSemantics.hasPoolFlow(page(listOf(input, node("Unrelated", 25), arrow, output)), "Ironwood", "Sapling"))
    }

    @Test fun aBagOfSeparateFactsCannotStandInForOneMergedOutputRow() {
        val facts = listOf("Change", "0.0079 TAZ", "Full address, publ ic").map { node(it) }
        assertFalse(E2ECameraPaymentSemantics.hasRow(page(outputs = facts), E2ECameraPaymentSection.OUTPUTS,
            "Change", "0.0079 TAZ", "public"))
    }

    @Test fun assembledSectionsDoNotRequireTheirHeadingsToBeVisibleTogether() {
        val label = E2ECameraPaymentSemantics.rowLabel("Change", "0.0079 TAZ", "public")
        assertTrue(E2ECameraPaymentSemantics.hasRow(page(outputs = listOf(node(label))),
            E2ECameraPaymentSection.OUTPUTS, "Change", "0.0079 TAZ", "public"))
        assertFalse(E2ECameraPaymentSemantics.hasRow(page(outputs = listOf(node(label, visible = false))),
            E2ECameraPaymentSection.OUTPUTS, "Change", "0.0079 TAZ", "public"))
    }

    @Test fun incompleteDuplicatedOrReorderedSectionContextFailsClosed() {
        val label = E2ECameraPaymentSemantics.rowLabel("Change", "0.0079 TAZ", "public")
        val valid = page(outputs = listOf(node(label))).single()
        for (broken in listOf(valid.filter { it.label != "Inputs" }, valid + node("Outputs"), valid.reversed())) {
            assertFalse(E2ECameraPaymentSemantics.hasRow(listOf(broken), E2ECameraPaymentSection.OUTPUTS,
                "Change", "0.0079 TAZ", "public"))
        }
    }

    private fun identified(groups: List<List<E2ECameraTextNode>>): List<List<E2ECameraTextNode>> =
        listOf(groups.single().mapIndexed { index, node -> node.copy(visible = true, identity = index + 2, parentIdentity = 1) })

    @Test fun traversalRequiresTopBottomAndConsecutiveAnchorOverlap() {
        val full = identified(page(outputs = listOf(node("Change\n0.0079 TAZ")))).single()
        assertThrows(IllegalStateException::class.java) {
            E2ECameraPaymentTraversal(1).observe(listOf(full), false, true)
        }
        val incomplete = E2ECameraPaymentTraversal(1)
        incomplete.observe(listOf(full), true, false)
        assertThrows(IllegalStateException::class.java) { incomplete.finish() }
        val gap = E2ECameraPaymentTraversal(1)
        gap.observe(listOf(full.take(2)), true, false)
        assertThrows(IllegalStateException::class.java) { gap.observe(listOf(full.takeLast(2)), false, true) }
    }

    @Test fun overlapMustContainAKnownRowOrHeadingRatherThanUnrelatedText() {
        val first = identified(page()).single()
        val unrelated = node("Unrelated paragraph\ntext").copy(identity = 100, parentIdentity = 1)
        val traversal = E2ECameraPaymentTraversal(1)
        traversal.observe(listOf(first + unrelated), true, false)
        assertThrows(IllegalStateException::class.java) {
            traversal.observe(listOf(listOf(unrelated, first.last().copy(identity = 101))), false, true)
        }
    }

    @Test fun traversalRejectsChangedIdentityFactsAndContradictoryOrder() {
        val full = identified(page(outputs = listOf(node("Change\n0.0079 TAZ")))).single()
        val facts = E2ECameraPaymentTraversal(1)
        facts.observe(listOf(full), true, false)
        assertThrows(IllegalStateException::class.java) {
            facts.observe(listOf(full.map { if (it.label.startsWith("Change")) it.copy(label = "Change\nwrong") else it }), false, true)
        }
        val order = E2ECameraPaymentTraversal(1)
        order.observe(listOf(full), true, false)
        assertThrows(IllegalStateException::class.java) { order.observe(listOf(full.reversed()), false, true) }
    }

    @Test fun traversalRejectsAmbiguousOrderAndReparentedIdentity() {
        val full = identified(page()).single()
        val ambiguous = E2ECameraPaymentTraversal(1)
        ambiguous.observe(listOf(full), true, false)
        ambiguous.observe(listOf(full.dropLast(1) + node("Fee\n0.0001 TAZ").copy(identity = 100, parentIdentity = 1) + full.last()), false, false)
        ambiguous.observe(listOf(full.dropLast(1) + node("Change\n0.0079 TAZ").copy(identity = 101, parentIdentity = 1) + full.last()), false, true)
        assertThrows(IllegalStateException::class.java) { ambiguous.finish() }
        val parent = E2ECameraPaymentTraversal(1)
        parent.observe(listOf(full), true, false)
        assertThrows(IllegalStateException::class.java) {
            parent.observe(listOf(full.map { it.copy(parentIdentity = 2) }), false, true)
        }
    }

    @Test fun poolSidesMustHaveBeenObservedTogetherRatherThanAcrossDifferentFrames() {
        val full = identified(page(listOf(node("Ironwood", 0), node("To", 30), node("Sapling", 60)))).single()
        val input = full.single { it.label == "Ironwood" }
        val output = full.single { it.label == "Sapling" }
        val traversal = E2ECameraPaymentTraversal(1)
        traversal.observe(listOf(full.filter { it.identity != output.identity }), true, false)
        traversal.observe(listOf(full.filter { it.identity != input.identity }), false, true)
        assertFalse(traversal.finish().hasPoolFlow("Ironwood", "Sapling"))
    }

    @Test fun swappedDetailAmountsAreRejectedWithBothAmountsStillVisible() = rejectMutation("amounts")
    @Test fun swappedDetailAddressesAreRejectedWithBothAddressesStillVisible() = rejectMutation("addresses")
    @Test fun wrongSigningIdentityIsRejected() = rejectMutation("identity")
    @Test fun wrongOutputPoolIsRejectedWithCorrectInputPoolStillVisible() = rejectMutation("pool")

    @Test fun wrongChangeInOutputsCannotBeMaskedByCorrectCopyAfterExpiry() = rejectMutation("late-change")
    @Test fun missingChangeInOutputsCannotBeSatisfiedAfterExpiry() = rejectMutation("missing-change")
    @Test fun wrongPoolsOutputCannotBeMaskedByUnrelatedCorrectTripleAfterExpiry() = rejectMutation("late-pool")

    @Test fun correctChangeCannotMaskConflictingRoleAfterExpiry() = rejectMutation("conflicting-change-after")
    @Test fun duplicateCorrectChangeAfterExpiryIsRejected() = rejectMutation("duplicate-change")
    @Test fun duplicateChangeInsideOutputsIsRejected() = rejectMutation("duplicate-in-section")
    @Test fun duplicateCorrectPoolFlowAfterExpiryIsRejected() = rejectMutation("duplicate-pool")

    @Test fun aConflictingRoleInADistantNonoverlappingViewportStillRejects() = rejectMutation("distant-conflict")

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
            E2ECameraPaymentReview.verify(actual, "TAZ", "Camera fixture vault\nVault ID A B C D", Ui(strictSurface = true))
        }
    }

    @Test fun currentDetailsSurfaceNeverRequestsAnotherPagesTechnicalDisclosure() {
        E2ECameraPaymentReview.verify(fixture(), "TAZ", "Camera fixture vault\nVault ID A B C D", Ui(strictSurface = true))
    }

    @Test fun actualByteMemoIsDecodedRatherThanReadAsAJsonString() {
        val ui = Ui()
        E2ECameraPaymentReview.verify(fixture(), "TAZ", "Camera fixture vault\nVault ID A B C D", ui)
        assertTrue(ui.seen.contains("Seal G1 synthetic external memo"))
    }

    @Test fun detailsArePoppedBeforeLateFrameReadiness() {
        val ui = Ui()
        E2ECameraPaymentReview.verify(fixture(), "TAZ", "Camera fixture vault\nVault ID A B C D", ui)
        assertFalse("Actor must return from the pushed details route", ui.details)
    }

    @Test fun allPriorVisibleValueFlowFactsRemainRequired() {
        val source = fixture()
        val outputs = source.review.getJSONArray("outputs")
        val external = (0 until outputs.length()).map(outputs::getJSONObject).single { it.getString("role") == "external_payment" }
        val change = (0 until outputs.length()).map(outputs::getJSONObject).single { it.getString("role") == "owned_internal" }
        val ui = Ui()
        E2ECameraPaymentReview.verify(source, "TAZ", "Camera fixture vault\nVault ID A B C D", ui)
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
        E2ECameraPaymentReview.verify(source, "TAZ", "Camera fixture vault\nVault ID A B C D", ui)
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
            E2ECameraPaymentReview.verify(source, "TAZ", "Camera fixture vault\nVault ID A B C D", Ui())
        }
    }

    @Test fun aMissingChangeDestinationFailsBeforeReturningReadyReview() {
        val source = fixture()
        val outputs = source.review.getJSONArray("outputs")
        val address = (0 until outputs.length()).map(outputs::getJSONObject)
            .single { it.getString("role") == "owned_internal" }.getString("address")
        val ui = Ui(missingAddress = address)
        assertThrows(IllegalStateException::class.java) {
            E2ECameraPaymentReview.verify(source, "TAZ", "Camera fixture vault\nVault ID A B C D", ui)
        }
        assertTrue(ui.details)
    }
}
