package com.keplr.vizor.vault

import android.graphics.Rect
import android.view.accessibility.AccessibilityNodeInfo
import java.util.zip.ZipFile
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.Implementation
import org.robolectric.annotation.Implements
import org.robolectric.annotation.RealObject
import org.robolectric.shadows.ShadowAccessibilityNodeInfo

/** Advertised children remain counted when a selected SDK lookup is unreadable. */
@Implements(AccessibilityNodeInfo::class)
class CameraChildLookupShadow : ShadowAccessibilityNodeInfo() {
    @RealObject private lateinit var node: AccessibilityNodeInfo
    companion object {
        val children = mutableMapOf<AccessibilityNodeInfo, List<AccessibilityNodeInfo>>()
        var deny: (AccessibilityNodeInfo, Int) -> Boolean = { _, _ -> false }
        fun reset() { children.clear(); deny = { _, _ -> false } }
    }
    @Implementation public override fun getChildCount(): Int = children[node]?.size ?: super.getChildCount()
    @Implementation public override fun getChild(index: Int): AccessibilityNodeInfo? =
        if (deny(node, index)) null else children[node]?.get(index) ?: super.getChild(index)
}

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35], shadows = [CameraChildLookupShadow::class])
class E2ECameraIncompleteObservationTest {
    @Before fun setup() = CameraChildLookupShadow.reset()
    @After fun cleanup() = CameraChildLookupShadow.reset()

    private fun fixture(): E2ECameraFixtures = ZipFile(checkNotNull(System.getProperty("vault.camera.targetApk"))).use { apk ->
        E2ECameraFixtures.read { path -> apk.getInputStream(checkNotNull(apk.getEntry("assets/$path"))) }
    }

    private class Run(val fixture: E2ECameraFixtures, conflict: Boolean, val unread: Boolean, val recoverAfter: Int? = null) : E2ECameraPaymentUi {
        private val packageName = "com.keplr.vizor.vault.e2e"
        private fun node(label: String, x: Int = 0, y: Int = 0) = AccessibilityNodeInfo.obtain().apply {
            this.packageName = this@Run.packageName
            contentDescription = label; isVisibleToUser = true; isEnabled = true
            setBoundsInScreen(Rect(x, y, x + 80, y + 80))
        }
        private val root = node("root")
        private val content = node("")
        private val identities = mutableMapOf<AccessibilityNodeInfo, Int>()
        private var page: E2ECameraPaymentPage? = null
        var returned = false
        var position = 0
        var readsAtEnd = 0
        var polls = 0
        var observations = 0
        private val outputs = fixture.review.getJSONArray("outputs")
        private val recipient = (0 until outputs.length()).map(outputs::getJSONObject)
            .single { it.getString("role") == "external_payment" }.getString("address")
        private val change = (0 until outputs.length()).map(outputs::getJSONObject)
            .single { it.getString("role") == "owned_internal" }.getString("address")
        private val nodes = buildList {
            fun row(role: String, value: String, address: String? = null) = node(E2ECameraPaymentSemantics.rowLabel(role, value, address))
            add(row("Signing with", "Camera fixture vault\nVault ID A B C D")); add(row("Network", "Zcash testnet"))
            add(node("Pools")); add(node("Ironwood", 0, 100)); add(node("To", 100, 100)); add(node("Ironwood", 200, 100))
            add(node("Inputs")); add(row("1 note · Ironwood", "0.01 TAZ")); add(node("Outputs"))
            add(row("To ${recipient.take(7)}…${recipient.takeLast(7)}", "0.002 TAZ", recipient))
            add(row("Change", "0.0079 TAZ", change)); add(row("Fee", "0.0001 TAZ"))
            add(node("Expiry")); add(row("Expires at block", "4,134,060"))
            repeat(8) { add(row("Memo · Public fixture $it", "Observed")) }
            if (conflict) add(row("Change", "0.0079 TAZ", recipient))
        }
        private val starts = (0..nodes.size - 6 step 2).toList().let {
            if (it.last() == nodes.size - 6) it else it + (nodes.size - 6)
        }
        init { CameraChildLookupShadow.children[root] = listOf(content) }
        private fun read(): E2ECameraPaymentObservation {
            val final = position == starts.lastIndex
            if (final) readsAtEnd++
            val visible = nodes.subList(starts[position], starts[position] + 6)
            CameraChildLookupShadow.children[content] = visible
            content.removeAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_FORWARD)
            content.removeAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_BACKWARD)
            if (!final) content.addAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD)
            if (position > 0) content.addAction(AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD)
            CameraChildLookupShadow.deny = { parent, index -> unread && final &&
                (recoverAfter == null || readsAtEnd <= recoverAfter) && parent == content && index == visible.lastIndex }
            assertEquals(6, content.childCount)
            return E2ECameraPaymentObservation.read(root, packageName, identities)
        }
        override fun show(text: String) = Unit
        override fun requireSend(amount: String) { check(amount == "0.002 TAZ") }
        override fun openDetails() {
            var traversal: E2ECameraPaymentTraversal? = null
            while (true) {
                val sample = E2ECameraPaymentObservation.awaitComplete(::read) { polls++ }
                val parentId = checkNotNull(identities[content])
                val current = traversal ?: E2ECameraPaymentTraversal(parentId).also { traversal = it }
                val atEnd = parentId !in sample.forward
                current.observe(sample.groups, parentId !in sample.backward, atEnd); observations++
                if (atEnd) { page = current.finish(); return }
                position++
            }
        }
        override fun requireDetailRow(section: E2ECameraPaymentSection, role: String, value: String, address: String?) {
            check(checkNotNull(page).hasRow(section, role, value, address))
        }
        override fun requirePoolFlow(from: String, to: String) { check(checkNotNull(page).hasPoolFlow(from, to)) }
        override fun backToReview() { returned = true }
        fun verify() = E2ECameraPaymentReview.verify(fixture, "TAZ", "Camera fixture vault\nVault ID A B C D", this)
    }

    @Test fun advertisedUnreadableDistantConflictMustNotReachBack() {
        val run = Run(fixture(), conflict = true, unread = true)
        val failure = assertThrows(IllegalStateException::class.java) { run.verify() }
        assertTrue(failure.message!!.contains("INCOMPLETE"))
        assertEquals(5, run.readsAtEnd); assertEquals(4, run.polls)
        assertEquals("Incomplete final frame must not reach the assembly", run.position, run.observations)
        assertFalse(run.returned)
    }
    @Test fun readableDistantConflictStillBlocks() {
        val run = Run(fixture(), conflict = true, unread = false)
        assertThrows(IllegalStateException::class.java) { run.verify() }
        assertFalse(run.returned)
    }
    @Test fun normalAdvertisedChildrenReachBack() {
        val run = Run(fixture(), conflict = false, unread = false)
        run.verify(); assertTrue(run.returned)
    }
    @Test fun aReadableRetryRevealsTheConflictBeforeBack() {
        val run = Run(fixture(), conflict = true, unread = true, recoverAfter = 1)
        val failure = assertThrows(IllegalStateException::class.java) { run.verify() }
        assertFalse(failure.message.orEmpty().contains("INCOMPLETE"))
        assertEquals(2, run.readsAtEnd); assertEquals(1, run.polls)
        assertFalse(run.returned)
    }
    @Test fun aTransientHarmlessHoleRetriesAtTheSamePositionBeforeFinishing() {
        val run = Run(fixture(), conflict = false, unread = true, recoverAfter = 1)
        run.verify()
        assertTrue(run.returned)
        assertEquals(2, run.readsAtEnd); assertEquals(1, run.polls)
        assertEquals(run.position + 1, run.observations)
    }

    private fun node() = AccessibilityNodeInfo.obtain().apply {
        packageName = "com.keplr.vizor.vault.e2e"; isVisibleToUser = true
        setBoundsInScreen(Rect(0, 0, 100, 100))
    }
    @Test fun nestedUnreadableChildDiscardsAllPartialFactsExtentsAndIdentities() {
        val root = node().apply { addAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD) }
        val nested = node(); val child = node(); val existing = node()
        CameraChildLookupShadow.children[root] = listOf(nested)
        CameraChildLookupShadow.children[nested] = listOf(child)
        CameraChildLookupShadow.deny = { parent, index -> parent == nested && index == 0 }
        val identities = mutableMapOf(existing to 1)
        val sample = E2ECameraPaymentObservation.read(root, root.packageName.toString(), identities)
        assertEquals(1, nested.childCount)
        assertEquals(E2ECameraObservationStatus.INCOMPLETE, sample.status)
        assertTrue(sample.groups.isEmpty()); assertTrue(sample.forward.isEmpty())
        assertTrue(sample.backward.isEmpty()); assertTrue(sample.bounds.isEmpty())
        assertEquals(mapOf(existing to 1), identities)
    }
    @Test fun legitimatelyUnadvertisedHiddenChildrenStillFormACompleteSnapshot() {
        val root = node()
        CameraChildLookupShadow.children[root] = emptyList()
        val sample = E2ECameraPaymentObservation.read(root, root.packageName.toString(), mutableMapOf())
        assertEquals(0, root.childCount)
        assertEquals(E2ECameraObservationStatus.COMPLETE, sample.status)
    }
    @Test fun missingRootRetriesWithinTheSameBoundAndPublishesNoSnapshot() {
        var reads = 0; var polls = 0
        val identities = mutableMapOf<AccessibilityNodeInfo, Int>()
        assertThrows(IllegalStateException::class.java) {
            E2ECameraPaymentObservation.awaitComplete(
                read = { reads++; E2ECameraPaymentObservation.read(null, "com.keplr.vizor.vault.e2e", identities) },
                poll = { polls++ },
            )
        }
        assertEquals(5, reads); assertEquals(4, polls); assertTrue(identities.isEmpty())
    }

}
