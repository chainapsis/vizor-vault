package com.keplr.vizor.vault

import android.graphics.Rect
import android.view.accessibility.AccessibilityNodeInfo

internal enum class E2ECameraObservationStatus { COMPLETE, INCOMPLETE }

internal data class E2ECameraPaymentObservation(
    val status: E2ECameraObservationStatus,
    val groups: List<List<E2ECameraTextNode>>,
    val forward: Set<Int>, val backward: Set<Int>,
    val bounds: Map<Int, Rect>,
) {
    companion object {
        private fun incomplete() = E2ECameraPaymentObservation(
            E2ECameraObservationStatus.INCOMPLETE, emptyList(), emptySet(), emptySet(), emptyMap(),
        )

        fun read(rootValue: AccessibilityNodeInfo?, packageName: String,
            identities: MutableMap<AccessibilityNodeInfo, Int>): E2ECameraPaymentObservation {
            val root = rootValue ?: return incomplete()
            check(root.packageName?.toString() == packageName)
            // Stage identity bookkeeping too: a rejected snapshot publishes no
            // partial facts, scroll extents, or newly assigned identities.
            val stagedIdentities = identities.toMutableMap()
            fun identity(node: AccessibilityNodeInfo): Int = stagedIdentities.getOrPut(node) { stagedIdentities.size + 1 }
            val groups = mutableListOf<List<E2ECameraTextNode>>()
            val forward = mutableSetOf<Int>(); val backward = mutableSetOf<Int>()
            val parentBounds = mutableMapOf<Int, Rect>()
            var complete = true
            fun visit(parent: AccessibilityNodeInfo) {
                val parentId = identity(parent)
                parentBounds[parentId] = Rect().also(parent::getBoundsInScreen)
                val actions = parent.actionList.map { it.id }.toSet()
                if (AccessibilityNodeInfo.ACTION_SCROLL_FORWARD in actions) forward += parentId
                if (AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD in actions) backward += parentId
                val children = mutableListOf<AccessibilityNodeInfo>()
                repeat(parent.childCount) { index ->
                    val child = parent.getChild(index)
                    if (child == null) complete = false else children += child
                }
                groups += children.map { node ->
                    val bounds = Rect().also(node::getBoundsInScreen)
                    E2ECameraTextNode(
                        node.contentDescription?.toString() ?: node.text?.toString().orEmpty(),
                        bounds.left, bounds.top, bounds.right, bounds.bottom, node.isVisibleToUser,
                        identity(node), parentId,
                    )
                }
                children.forEach(::visit)
            }
            visit(root)
            if (!complete) return incomplete()
            identities.clear(); identities.putAll(stagedIdentities)
            return E2ECameraPaymentObservation(E2ECameraObservationStatus.COMPLETE, groups, forward, backward, parentBounds)
        }

        fun awaitComplete(read: () -> E2ECameraPaymentObservation, poll: () -> Unit): E2ECameraPaymentObservation {
            repeat(5) { attempt ->
                val sample = read()
                if (sample.status == E2ECameraObservationStatus.COMPLETE) return sample
                if (attempt < 4) poll()
            }
            error("Camera payment observation INCOMPLETE")
        }
    }
}
