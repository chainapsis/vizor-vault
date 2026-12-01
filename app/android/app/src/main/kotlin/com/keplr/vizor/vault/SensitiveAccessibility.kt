package com.keplr.vizor.vault

import android.os.Build
import android.os.Bundle
import android.view.View
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityRecord

/** Native visual content remains private; AX receives purpose and actions only. */
internal object SensitiveAccessibility {
    fun protect(view: View, purpose: () -> String) {
        protect(view, purpose, purpose)
    }

    fun protect(
        view: View,
        nodeDescription: () -> String,
        eventDescription: () -> String,
        suppressActivationEvents: Boolean = false,
    ) {
        view.accessibilityDelegate = SecretDelegate(nodeDescription, eventDescription, suppressActivationEvents)
        if (Build.VERSION.SDK_INT >= 34) {
            // Android 14 filters sensitive nodes/events to services declared as
            // accessibility tools. Older releases have no equivalent OS trust
            // filter, so the delegate still removes secret event payloads.
            view.setAccessibilityDataSensitive(View.ACCESSIBILITY_DATA_SENSITIVE_YES)
        }
    }

    private class SecretDelegate(
        private val nodeDescription: () -> String,
        private val eventDescription: () -> String,
        private val suppressActivationEvents: Boolean,
    ) : View.AccessibilityDelegate() {
        private fun blocks(type: Int): Boolean = suppressActivationEvents &&
            (type == AccessibilityEvent.TYPE_VIEW_CLICKED ||
                type == AccessibilityEvent.TYPE_VIEW_FOCUSED ||
                type == AccessibilityEvent.TYPE_VIEW_SELECTED)

        override fun sendAccessibilityEvent(host: View, eventType: Int) {
            // Redacting text is insufficient: the event source still identifies
            // the static digit node. Keep accessibility exploration focus usable.
            if (!blocks(eventType)) super.sendAccessibilityEvent(host, eventType)
        }

        override fun onInitializeAccessibilityNodeInfo(host: View, info: AccessibilityNodeInfo) {
            super.onInitializeAccessibilityNodeInfo(host, info)
            redactNode(info)
        }

        override fun addExtraDataToAccessibilityNodeInfo(
            host: View, info: AccessibilityNodeInfo, key: String, arguments: Bundle?,
        ) {
            // Do not ask an editable widget to derive secret text extra data.
            redactNode(info)
        }

        override fun onInitializeAccessibilityEvent(host: View, event: AccessibilityEvent) {
            super.onInitializeAccessibilityEvent(host, event)
            redactEvent(event)
        }

        override fun onPopulateAccessibilityEvent(host: View, event: AccessibilityEvent) {
            super.onPopulateAccessibilityEvent(host, event)
            redactEvent(event)
        }

        override fun dispatchPopulateAccessibilityEvent(
            host: View,
            event: AccessibilityEvent
        ): Boolean {
            if (blocks(event.eventType)) return true
            val populated = super.dispatchPopulateAccessibilityEvent(host, event)
            redactEvent(event)
            return populated
        }

        override fun sendAccessibilityEventUnchecked(host: View, event: AccessibilityEvent) {
            if (blocks(event.eventType)) return
            redactEvent(event)
            super.sendAccessibilityEventUnchecked(host, event)
        }

        private fun redactNode(info: AccessibilityNodeInfo) {
            info.text = null
            info.contentDescription = nodeDescription()
            info.hintText = null
            info.stateDescription = null
            info.tooltipText = null
            info.error = null
            info.paneTitle = null
            info.extras.clear()
            info.availableExtraData = emptyList()
            if (Build.VERSION.SDK_INT >= 34) {
                info.isAccessibilityDataSensitive = true
                info.containerTitle = null
            }
            if (Build.VERSION.SDK_INT >= 36) info.supplementalDescription = null
        }

        private fun redactRecord(record: AccessibilityRecord) {
            record.text.clear()
            record.beforeText = null
            record.contentDescription = eventDescription()
            record.parcelableData = null
        }

        private fun redactEvent(event: AccessibilityEvent) {
            // Preserve only the existing nonsecret position acknowledgement.
            val announcement = if (event.eventType == AccessibilityEvent.TYPE_ANNOUNCEMENT) {
                event.text.filter { it?.toString()?.matches(POSITION_ACKNOWLEDGEMENT) == true }
            } else emptyList()
            redactRecord(event)
            for (index in 0 until event.recordCount) redactRecord(event.getRecord(index))
            event.text.addAll(announcement)
            if (Build.VERSION.SDK_INT >= 34) event.isAccessibilityDataSensitive = true
        }
    }

    private val POSITION_ACKNOWLEDGEMENT =
        Regex("Word (?:[1-9]|1[0-9]|2[0-4]) (?:accepted|replaced)")
}
