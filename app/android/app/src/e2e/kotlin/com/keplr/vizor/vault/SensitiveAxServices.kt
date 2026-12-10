package com.keplr.vizor.vault

import android.accessibilityservice.AccessibilityService
import android.os.Bundle
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityRecord
import org.json.JSONObject
import java.io.File

// Test APK only. Inspect public probes in the isolated E2E target and persist
// booleans/counts, never node text, events, screenshots or hierarchy dumps.
abstract class SensitiveAxService : AccessibilityService() {
    private var nodes = 0
    private var events = 0
    private var taggedProbeEvents = 0
    private var ordinalNodes = 0
    private var rawNodeDetected = false
    private var rawEventDetected = false
    private var rawExtraDetected = false
    private var examinedFields = 0

    private var runNonce = ""
    override fun onServiceConnected() {
        val run = JSONObject(File(filesDir, "SensitiveAxRun.json").readText())
        runNonce = run.getString("nonce")
        check(runNonce.matches(Regex("[0-9a-f]{32}")))
        nodes = 0; events = 0; ordinalNodes = 0; taggedProbeEvents = 0
        rawNodeDetected = false; rawEventDetected = false; rawExtraDetected = false; examinedFields = 0
        writeReceipt()
    }
    override fun onInterrupt() {}
    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event?.packageName?.toString() != "com.keplr.vizor.vault.e2e") return
        events++
        if (event.eventType == AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED &&
            event.action == AccessibilityNodeInfo.ACTION_SET_TEXT) taggedProbeEvents++
        fun record(value: AccessibilityRecord) {
            if (value.text.any(::containsProbe) || containsProbe(value.beforeText) ||
                containsProbe(value.contentDescription)) rawEventDetected = true
            // Parcelable payloads are not serialized. Only a Bundle's primitive
            // character data is checked; unknown objects are counted, not logged.
            if (value.parcelableData is Bundle && bundleHasProbe(value.parcelableData as Bundle)) {
                rawExtraDetected = true
            }
        }
        record(event)
        for (index in 0 until event.recordCount) record(event.getRecord(index))
        var budget = 4096
        fun visit(node: AccessibilityNodeInfo?, depth: Int) {
            if (node == null || depth > 32 || budget-- <= 0) return
            if (node.packageName?.toString() != "com.keplr.vizor.vault.e2e") return
            nodes++
            val fields = mutableListOf(node.text, node.contentDescription, node.hintText,
                node.stateDescription, node.tooltipText, node.error)
            fields.addAll(node.actionList.map { it.label })
            if (android.os.Build.VERSION.SDK_INT >= 34) fields.add(node.containerTitle)
            if (android.os.Build.VERSION.SDK_INT >= 36) fields.add(node.supplementalDescription)
            examinedFields += fields.size
            if (fields.any(::containsProbe)) rawNodeDetected = true
            if (node.contentDescription?.toString()?.matches(Regex("(?:Recovery|Starting) word [0-9]+")) == true) {
                ordinalNodes++
            }
            if (bundleHasProbe(node.extras)) rawExtraDetected = true
            for (key in node.availableExtraData) {
                if (containsProbe(key)) rawExtraDetected = true
                // Exercise the advertised extra-data route, then inspect its
                // returned extras without storing an intermediate payload.
                if (node.refreshWithExtraData(key, Bundle()) && bundleHasProbe(node.extras)) {
                    rawExtraDetected = true
                }
            }
            for (index in 0 until node.childCount) visit(node.getChild(index), depth + 1)
        }
        visit(rootInActiveWindow, 0)
        writeReceipt()
    }

    private fun containsProbe(value: CharSequence?): Boolean {
        val text = value?.toString() ?: return false
        return text.contains("aban") || text == "art" || text.contains("zzzz") || text.contains("public-ax-passphrase")
    }
    private fun bundleHasProbe(bundle: Bundle, depth: Int = 0): Boolean {
        if (depth > 4) return false
        return bundle.keySet().take(128).any { key ->
            if (containsProbe(key)) return@any true
            @Suppress("DEPRECATION") val value = bundle.get(key)
            when (value) {
                is CharSequence -> containsProbe(value)
                is Bundle -> bundleHasProbe(value, depth + 1)
                is Array<*> -> value.take(128).filterIsInstance<CharSequence>().any(::containsProbe)
                is List<*> -> value.take(128).filterIsInstance<CharSequence>().any(::containsProbe)
                else -> false
            }
        }
    }
    private fun writeReceipt() {
        val receipt = JSONObject().put("schema", "vault.sensitive-ax-service.v1")
            .put("syntheticOnly", true).put("connected", true).put("runNonce", runNonce)
            .put("isAccessibilityTool", serviceInfo.isAccessibilityTool)
            .put("eventsExamined", events).put("taggedProbeEvents", taggedProbeEvents).put("nodesExamined", nodes)
            .put("fieldsExamined", examinedFields).put("ordinalNodes", ordinalNodes)
            .put("rawNodeDetected", rawNodeDetected).put("rawEventDetected", rawEventDetected)
            .put("rawExtraDetected", rawExtraDetected).put("rawValuesRetained", false)
        val destination = File(filesDir, "${javaClass.simpleName}.json")
        val temporary = File(filesDir, "${javaClass.simpleName}.tmp")
        temporary.writeText(receipt.toString())
        check(temporary.renameTo(destination))
    }
}

class SensitiveAxToolService : SensitiveAxService()
class SensitiveAxNonToolService : SensitiveAxService()
