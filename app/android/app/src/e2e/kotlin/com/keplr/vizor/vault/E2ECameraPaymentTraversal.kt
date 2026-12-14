package com.keplr.vizor.vault

/** One complete traversal of the Android-visible portion of the details page. */
internal class E2ECameraPaymentTraversal(val parentIdentity: Int) {
    private val nodes = linkedMapOf<Int, E2ECameraTextNode>()
    private val edges = linkedMapOf<Int, MutableSet<Int>>()
    private val poolObservations = mutableSetOf<List<Int>>()
    private var previousAnchors: Set<Int>? = null
    private var observations = 0
    private var ended = false
    private var finished = false

    fun observe(groups: List<List<E2ECameraTextNode>>, atStart: Boolean, atEnd: Boolean) {
        check(!ended && !finished && parentIdentity > 0 && ++observations <= 1024)
        if (previousAnchors == null) check(atStart) { "Details traversal did not begin at the top" }
        val visible = groups.map { siblings -> siblings.filter { it.visible && it.label.isNotEmpty() } }
            .filter { it.isNotEmpty() }
        val all = visible.flatten()
        check(all.map { it.identity }.distinct().size == all.size)
        check(all.all { it.identity > 0 && it.parentIdentity > 0 })
        check(visible.all { siblings -> siblings.map { it.parentIdentity }.distinct().size == 1 })
        val content = checkNotNull(visible.singleOrNull { it.first().parentIdentity == parentIdentity }) { "Details content parent changed" }
        val anchors = content.filter { isAnchor(it.label) }.map { it.identity }.toSet()
        previousAnchors?.let { check(it.intersect(anchors).isNotEmpty()) { "Details traversal lost its overlap" } }
        for (node in all) {
            nodes[node.identity]?.let { previous ->
                check(previous.label == node.label && previous.parentIdentity == node.parentIdentity) {
                    "Details node identity changed its facts or parent"
                }
            } ?: run { nodes[node.identity] = node }
        }
        check(nodes.size <= 1024)
        for (node in content) edges.getOrPut(node.identity) { linkedSetOf() }
        for ((before, after) in content.zipWithNext()) edges.getValue(before.identity).add(after.identity)
        // Pool geometry is evidence from one observation, never mixed coordinates
        // from separate scroll positions.
        content.windowed(3).filter(E2ECameraPaymentSemantics::poolGeometry).forEach {
            poolObservations += it.map { node -> node.identity }
        }
        order(requireUnique = false) // Reject contradictory observations immediately.
        previousAnchors = anchors
        ended = atEnd
    }

    private fun isAnchor(label: String): Boolean {
        if (label in listOf("Pools", "Inputs", "Outputs", "Expiry")) return true
        if (!label.contains('\n')) return false
        val role = label.substringBefore('\n')
        return role in listOf("Signing with", "Network", "Change", "Fee", "Expires at block") ||
            role.startsWith("To ") || role.startsWith("Inputs · ") || role.startsWith("Memo · ") ||
            Regex("^\\d+ notes? · (Ironwood|Orchard|Sapling)$").matches(role)
    }

    private fun order(requireUnique: Boolean): List<Int> {
        val incoming = edges.keys.associateWith { 0 }.toMutableMap()
        for (successors in edges.values) for (id in successors) incoming[id] = incoming.getValue(id) + 1
        val result = mutableListOf<Int>()
        val ready = incoming.filterValues { it == 0 }.keys.toMutableSet()
        while (ready.isNotEmpty()) {
            if (requireUnique) check(ready.size == 1) { "Details order is ambiguous" }
            val id = ready.first(); ready.remove(id); result += id
            for (next in edges.getValue(id)) {
                incoming[next] = incoming.getValue(next) - 1
                if (incoming.getValue(next) == 0) ready += next
            }
        }
        check(result.size == edges.size) { "Details observations contradict their order" }
        return result
    }

    fun finish(): E2ECameraPaymentPage {
        check(ended && !finished) { "Details traversal has not reached the bottom" }
        val content = order(requireUnique = true).map(nodes::getValue)
        val others = nodes.values.filter { it.parentIdentity != parentIdentity }.groupBy { it.parentIdentity }.values
        val groups = listOf(content) + others
        check(E2ECameraPaymentSemantics.hasCompleteSections(groups)) { "Details sections are incomplete" }
        finished = true
        return E2ECameraPaymentPage(groups, poolObservations.toSet(), content.size)
    }
}

internal class E2ECameraPaymentPage(
    private val groups: List<List<E2ECameraTextNode>>,
    private val poolObservations: Set<List<Int>>,
    val contentNodeCount: Int,
) {
    fun hasRow(section: E2ECameraPaymentSection, role: String, value: String, address: String? = null): Boolean =
        E2ECameraPaymentSemantics.hasRow(groups, section, role, value, address)

    fun hasPoolFlow(from: String, to: String): Boolean =
        E2ECameraPaymentSemantics.hasPoolFlow(groups, from, to) { triple ->
            triple.map { it.identity } in poolObservations
        }
}
