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

    // Instrumentation and these two services share the isolated E2E process.
    // Sample even if a tap emits no event. All access is on the main thread.
    companion object {
        private val connected = mutableSetOf<SensitiveAxService>()

        fun observers(nonce: String) = connected.filter { it.runNonce == nonce }
    }

    private val keyProbe get() = keySamples > 0
    private var keySamples = 0
    private var keyEvents = 0
    private var keyNodes = 0
    private var keySourceDetected = false
    private var keyActionDetected = false
    private var runNonce = ""

    fun sampleKeys(heldRole: String?) {
        keySamples++
        val observed = inspectWindow(heldRole)
        if (heldRole != null && (serviceInfo.isAccessibilityTool || android.os.Build.VERSION.SDK_INT < 34)) {
            check(observed) { "Missing public button during credential touch" }
        }
        writeReceipt()
    }

    override fun onDestroy() {
        connected.remove(this)
        super.onDestroy()
    }

    override fun onServiceConnected() {
        val run = JSONObject(File(filesDir, "SensitiveAxRun.json").readText())
        runNonce = run.getString("nonce")
        check(runNonce.matches(Regex("[0-9a-f]{32}")))
        nodes = 0; events = 0; ordinalNodes = 0; taggedProbeEvents = 0
        rawNodeDetected = false; rawEventDetected = false; rawExtraDetected = false; examinedFields = 0
        keySamples = 0; keyEvents = 0; keyNodes = 0
        keySourceDetected = false; keyActionDetected = false
        connected.add(this)
        writeReceipt()
    }
    override fun onInterrupt() {}
    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event?.packageName?.toString() != "com.keplr.vizor.vault.e2e") return
        events++
        if (event.eventType == AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED &&
            event.action == AccessibilityNodeInfo.ACTION_SET_TEXT) taggedProbeEvents++
        if (keyProbe) {
            keyEvents++
            if (event.eventType == AccessibilityEvent.TYPE_VIEW_CLICKED ||
                event.eventType == AccessibilityEvent.TYPE_VIEW_LONG_CLICKED ||
                event.action == AccessibilityNodeInfo.ACTION_CLICK) keyActionDetected = true
        }
        fun record(value: AccessibilityRecord) {
            if (keyProbe && isKey(value.source?.viewIdResourceName)) keySourceDetected = true
            if (value.text.any(::containsProbe) || containsProbe(value.beforeText) ||
                containsProbe(value.contentDescription)) rawEventDetected = true
            // Inspect Bundle fields in place, never serialize parcelables.
            if (value.parcelableData is Bundle && bundleHasProbe(value.parcelableData as Bundle)) {
                rawExtraDetected = true
            }
        }
        record(event)
        for (index in 0 until event.recordCount) record(event.getRecord(index))
        inspectWindow()
        writeReceipt()
    }

    private fun isKey(id: String?) = id?.startsWith("vault.credential.pin.key.") == true ||
        id == "vault.credential.pin.delete" || id?.startsWith("vault.credential.keyboard.") == true

    private fun inspectWindow(heldRole: String? = null): Boolean {
        var observed = false
        var budget = 4096
        fun visit(node: AccessibilityNodeInfo?, depth: Int) {
            if (node == null || depth > 32 || budget-- <= 0) return
            if (node.packageName?.toString() != "com.keplr.vizor.vault.e2e") return
            nodes++
            val id = node.viewIdResourceName.orEmpty()
            val label = node.contentDescription?.toString()
            if (keyProbe && isKey(id)) {
                keyNodes++
                if (id == heldRole && node.isClickable && node.isVisibleToUser && isPublicKeyName(id, label)) {
                    observed = true
                }
                val selectedKey = node.isSelected && !id.endsWith(".shift") && !id.contains(".page.")
                if (node.isFocused || node.isAccessibilityFocused || selectedKey) keySourceDetected = true
            }
            // Only exact public descriptions are exempt. A key name on the
            // wrong node, in a state, event or extra still fails the probe.
            val publicLabel = keyProbe && if (isKey(id)) isPublicKeyName(id, label) else label in setupLabels
            val fields = mutableListOf(node.text, node.hintText, node.stateDescription, node.tooltipText, node.error)
            if (!publicLabel) fields.add(label)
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
        return observed
    }

    // Both the step count and the public format rule contain probe tokens.
    private val setupLabels = setOf(
        "Step 2 of 3: Lock",
        "English letters, numbers and symbols, not met",
        "English letters, numbers and symbols, met",
    )

    private fun isPublicKeyName(id: String, label: String?): Boolean {
        if (id.startsWith("vault.credential.pin.key.")) return label == id.substringAfterLast('.')
        if (id.startsWith("vault.credential.keyboard.key.")) {
            val code = id.substringAfterLast('.').toIntOrNull() ?: return false
            val c = code.toChar()
            return when (c) {
                in 'a'..'z' -> label == "Lowercase $c"
                in 'A'..'Z' -> label == "Capital $c"
                in '0'..'9' -> label == c.toString()
                '!' -> label == "Exclamation mark"
                '"' -> label == "Double quote"
                else -> false
            }
        }
        return when {
            id.endsWith(".delete") -> label == "Delete"
            id.endsWith(".shift") -> label == "Shift"
            id.endsWith(".page.1") -> label == "Numbers and symbols"
            id.endsWith(".page.2") -> label == "More symbols"
            else -> false
        }
    }

    // Public fixture characters, spoken names and multi-character echoes.
    private val keyPayload = Regex(
        """(?i)(?:vault\.credential\.(?:keyboard|pin)\.|\b(?:lowercase|capital) [a-z]\b|""" +
            """\b(?:delete|shift|exclamation mark|double quote|numbers and symbols|more symbols)\b|""" +
            """(?<![a-z0-9])[qweryt379!"]+(?![a-z0-9]))"""
    )

    private fun containsProbe(value: CharSequence?): Boolean {
        val text = value?.toString() ?: return false
        if (keyProbe && keyPayload.containsMatchIn(text)) return true
        return text.contains("aban") || text == "art" || text.contains("zzzz") || text.contains("public-ax-passphrase")
    }
    // Synthetic digits and ASCII codes used by the touch driver.
    private val probeNumbers = setOf(7, 3, 9) + "Qwerty7\"".map { it.code }

    private fun bundleHasProbe(bundle: Bundle, depth: Int = 0): Boolean {
        if (depth > 4) return false
        return bundle.keySet().take(128).any { key ->
            if (containsProbe(key)) return@any true
            @Suppress("DEPRECATION") val value = bundle.get(key)
            when (value) {
                is CharSequence -> containsProbe(value)
                is Char -> keyProbe && containsProbe(value.toString())
                is Number -> keyProbe && value.toInt() in probeNumbers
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
        if (keyProbe) receipt.put("keySamples", keySamples).put("keyEvents", keyEvents)
            .put("keyNodes", keyNodes).put("keySourceDetected", keySourceDetected)
            .put("keyActionDetected", keyActionDetected)
        val destination = File(filesDir, "${javaClass.simpleName}.json")
        val temporary = File(filesDir, "${javaClass.simpleName}.tmp")
        temporary.writeText(receipt.toString())
        check(temporary.renameTo(destination))
    }
}

class SensitiveAxToolService : SensitiveAxService()
class SensitiveAxNonToolService : SensitiveAxService()
