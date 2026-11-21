package com.keplr.vizor.vault

import android.app.Activity
import android.app.Instrumentation
import android.content.Intent
import android.graphics.Rect
import android.os.Bundle
import android.os.SystemClock
import android.view.InputDevice
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.Button
import android.widget.EditText
import android.widget.TextView
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/** Excluded UI-review driver. A completed recording is not acceptance evidence. */
internal class FlowMotionReviewCapture(private val test: Instrumentation, private val args: Bundle) {
    private val flow = checkNotNull(args.getString("flow"))
    private val theme = checkNotNull(args.getString("theme"))
    private val run = checkNotNull(args.getString("run"))
    private lateinit var app: E2EMainActivity
    private lateinit var directory: File
    private val events = JSONArray()
    private var recording = false
    private var step = "launch"
    private val pin = "123456"
    private fun main(body: () -> Unit) {
        var result: Result<Unit>? = null
        test.runOnMainSync { result = runCatching(body) }
        result!!.getOrThrow()
    }
    private fun views(v: View): List<View> = listOf(v) + if (v is ViewGroup)
        (0 until v.childCount).flatMap { views(v.getChildAt(it)) } else emptyList()
    private fun waitFor(label: String, timeout: Long = 15000, predicate: () -> Boolean) {
        step = label
        val until = SystemClock.uptimeMillis() + timeout
        while (!predicate()) {
            check(SystemClock.uptimeMillis() < until) { "UI deadline at $label" }
            Thread.sleep(35)
        }
    }
    private fun node(id: String): AccessibilityNodeInfo? {
        val root = test.uiAutomation.rootInActiveWindow ?: return null
        if (root.packageName?.toString() != test.targetContext.packageName) return null
        fun find(n: AccessibilityNodeInfo): AccessibilityNodeInfo? {
            if (n.isVisibleToUser && n.viewIdResourceName == id) return n
            repeat(n.childCount) { i -> n.getChild(i)?.let { find(it)?.let { found -> return found } } }
            return null
        }
        find(root)?.let { return it }
        val caption=when(id) {
            "vault.settings.add_wallet" -> "Add another wallet"
            "vault.action.back" -> "Back"
            "vault.retirement.entry" -> "Remove this wallet"
            else -> return null
        }
        fun captionNode(n: AccessibilityNodeInfo): AccessibilityNodeInfo? {
            if(sequenceOf(n.text,n.contentDescription).filterNotNull().any { value -> value.toString().lineSequence().any { it==caption || it.startsWith("$caption, ") } }) return n
            repeat(n.childCount) { i -> n.getChild(i)?.let { captionNode(it)?.let { found -> return found } } }
            return null
        }
        return captionNode(root)
    }
    private fun has(id: String) = node(id) != null
    private fun waitRole(id: String) = waitFor("role:$id") { has(id) }
    private fun tap(id: String) {
        waitRole(id)
        val role = checkNotNull(node(id))
        fun actions(n: AccessibilityNodeInfo): List<AccessibilityNodeInfo> =
            (if(n.isClickable && n.isEnabled && n.isVisibleToUser) listOf(n) else emptyList()) +
                (0 until n.childCount).flatMap { n.getChild(it)?.let(::actions) ?: emptyList() }
        val descendants = (0 until role.childCount).flatMap { role.getChild(it)?.let(::actions) ?: emptyList() }
        check(descendants.size<=1) { "Ambiguous action for $id" }
        var target = descendants.singleOrNull() ?: role
        if(!target.isClickable) {
            var parent=target.parent
            while(parent!=null && !parent.isClickable) parent=parent.parent
            target=checkNotNull(parent)
        }
        check(target.isClickable && target.isEnabled)
        val bounds = Rect().also(target::getBoundsInScreen)
        if(recording) events.put(JSONObject().put("id","touch:$id").put("uptime_ms",SystemClock.uptimeMillis())
            .put("bounds",bounds.toShortString()))
        touch(bounds.exactCenterX(), bounds.exactCenterY())
        Thread.sleep(120)
    }
    private fun nativeText(text: String): Boolean {
        var found = false
        main { found = views(app.window.decorView).filterIsInstance<TextView>().any {
            it.isShown && it.text.toString().replace('\n', ' ') == text
        } }
        return found
    }
    private fun waitNative(text: String) = waitFor("native:$text") { nativeText(text) }
    private fun touch(x: Float, y: Float) {
        val time = SystemClock.uptimeMillis()
        for (action in listOf(MotionEvent.ACTION_DOWN, MotionEvent.ACTION_UP)) {
            val event = MotionEvent.obtain(time,SystemClock.uptimeMillis(),action,x,y,0)
            event.source = InputDevice.SOURCE_TOUCHSCREEN
            try { check(test.uiAutomation.injectInputEvent(event,true)) } finally { event.recycle() }
            if(action==MotionEvent.ACTION_DOWN) Thread.sleep(75)
        }
    }
    private fun nativeTap(id: Int) {
        val bounds=Rect()
        main {
            val target = views(app.window.decorView).first { it.id == id && it.isShown && it.isEnabled }
            check(target.getGlobalVisibleRect(bounds))
            val point=IntArray(2).also(target::getLocationOnScreen)
            bounds.set(point[0],point[1],point[0]+target.width,point[1]+target.height)
        }
        if(recording) events.put(JSONObject().put("id","native-touch:$id").put("uptime_ms",SystemClock.uptimeMillis())
            .put("bounds",bounds.toShortString()))
        touch(bounds.exactCenterX(),bounds.exactCenterY())
    }
    private fun numericState(): JSONObject {
        val value=JSONObject()
        if(!::app.isInitialized) return value
        main {
            for(name in listOf("isForeground","custodyFault","nativeScope","walletFlow","walletFlowKind","vaultInspectEpoch")) {
                runCatching {
                    val field=MainActivity::class.java.getDeclaredField(name).apply { isAccessible=true }
                    val item=field.get(app)
                    value.put(name, when(item) { is Boolean,is Number -> item; null -> false; else -> true })
                }
            }
            value.put("inventory",app.lastInventoryState?.name)
            value.put("viewing_status",NativeBridge.viewingStatus())
            value.put("selected",runCatching { WalletPresentation.binding().also { it.fill(0) } }.isSuccess)
        }
        return value
    }
    private fun mark(name: String) {
        step = name
        if (recording) events.put(JSONObject().put("id", name).put("uptime_ms", SystemClock.uptimeMillis()))
    }
    private fun transition(name: String, action: () -> Unit, arrived: () -> Unit) {
        mark("$name-start")
        action()
        arrived()
        Thread.sleep(400)
        mark("$name-end")
    }
    private fun enterPIN(value: String = pin) {
        waitFor("native-keypad") {
            var found = false
            main { found = views(app.window.decorView).any { it is WalletPasscodeOverlay && it.isShown } }
            found
        }
        value.forEach { digit ->
            val bounds=Rect()
            main {
                val overlay = views(app.window.decorView).filterIsInstance<WalletPasscodeOverlay>().single { it.isShown }
                val key = views(overlay).filterIsInstance<Button>().single { it.text.toString() == digit.toString() }
                check(key.isEnabled && key.getGlobalVisibleRect(bounds))
            }
            touch(bounds.exactCenterX(),bounds.exactCenterY())
            Thread.sleep(100)
        }
    }
    private fun enterWord(value: String) {
        main {
            val input = views(app.window.decorView).filterIsInstance<EditText>()
                .single { it.id == R.id.vault_native_recovery_word_input && it.isShown }
            check(input.isEnabled)
            input.requestFocus()
            val ime=app.getSystemService(android.content.Context.INPUT_METHOD_SERVICE) as android.view.inputmethod.InputMethodManager
            ime.showSoftInput(input,android.view.inputmethod.InputMethodManager.SHOW_IMPLICIT)
        }
        value.forEach { test.sendStringSync(it.toString()); Thread.sleep(35) }
        main {
            views(app.window.decorView).filterIsInstance<EditText>()
                .single { it.id==R.id.vault_native_recovery_word_input && it.isShown }
                .onEditorAction(android.view.inputmethod.EditorInfo.IME_ACTION_NEXT)
        }
        Thread.sleep(130)
    }
    private fun home() {
        waitFor("Home or its introduction") {
            has("vault.home.dismiss_introduction") || has("vault.action.scan_request")
        }
        if(has("vault.home.dismiss_introduction")) {
            check(!has("vault.action.scan_request"))
            tap("vault.home.dismiss_introduction")
        }
        waitRole("vault.action.scan_request")
    }
    private fun settings() {
        tap("vault.settings.entry")
        Thread.sleep(260)
        scrollTo("vault.settings.lock_wallet")
    }
    private fun visibleText(text: String): Boolean {
        if(nativeText(text)) return true
        fun visit(n:AccessibilityNodeInfo):Boolean {
            if(n.isVisibleToUser && sequenceOf(n.text,n.contentDescription).filterNotNull().any { it.toString().lineSequence().any { line -> line==text || line.startsWith("$text, ") } }) return true
            repeat(n.childCount) { i -> n.getChild(i)?.let { if(visit(it)) return true } }
            return false
        }
        return test.uiAutomation.rootInActiveWindow?.let(::visit)==true
    }
    private fun nativeButton(text: String) {
        val bounds=Rect()
        main { check(views(app.window.decorView).filterIsInstance<Button>().single { it.isShown && it.text.toString()==text }.getGlobalVisibleRect(bounds)) }
        touch(bounds.exactCenterX(),bounds.exactCenterY())
    }
    private fun scrollTo(id: String) {
        repeat(8) {
            if (has(id)) return
            injectSwipe(200f, 650f, 200f, 280f)
            Thread.sleep(150)
        }
        waitRole(id)
    }
    private fun injectSwipe(x1: Float, y1: Float, x2: Float, y2: Float) {
        val density = app.resources.displayMetrics.density
        val down = SystemClock.uptimeMillis()
        fun send(action: Int, x: Float, y: Float) {
            val e = MotionEvent.obtain(down, SystemClock.uptimeMillis(), action, x * density, y * density, 0)
            e.source = InputDevice.SOURCE_TOUCHSCREEN
            try { check(test.uiAutomation.injectInputEvent(e, true)) } finally { e.recycle() }
        }
        send(MotionEvent.ACTION_DOWN, x1, y1)
        repeat(16) { i ->
            Thread.sleep(20)
            val t = (i + 1) / 16f
            send(MotionEvent.ACTION_MOVE, x1 + (x2-x1)*t, y1 + (y2-y1)*t)
        }
        send(MotionEvent.ACTION_UP, x2, y2)
    }
    private fun slide(id: String) {
        scrollTo(id)
        val bounds = Rect().also(checkNotNull(node(id))::getBoundsInScreen)
        val scale = app.resources.displayMetrics.density
        injectSwipe((bounds.left+28*scale)/scale,bounds.exactCenterY()/scale,
            (bounds.right-28*scale)/scale,bounds.exactCenterY()/scale)
    }
    private fun create(value: String = pin, second: Boolean = false) {
        transition("welcome-how", { tap("vault.setup.create") }, { waitRole("vault.setup.how_continue") })
        transition("how-prepare", { tap("vault.setup.how_continue") }, { waitRole("vault.setup.check_protection") })
        transition("prepare-offline-confirmation", { tap("vault.setup.check_protection") }, {
            waitRole("vault.setup.confirm_offline")
        })
        transition("offline-confirmation-readiness", { tap("vault.setup.confirm_offline") }, {
            waitFor("enabled readiness create") { node("vault.setup.create")?.isEnabled == true }
        })
        transition("create-words", { tap("vault.setup.create") }, { waitNative("Seed Phrase") })
        Thread.sleep(650)
        transition("words-second-page", { nativeTap(R.id.vault_native_recovery_primary) }, { waitFor("Words 13-24") {
            visibleText("Words 13-24")
        } })
        transition("words-confirm", { nativeTap(R.id.vault_native_recovery_primary) }, { waitNative("Enter word 1") })
        val packet = DirectRecoveryNative { false }.dictionary()
        val dictionary = packet.copyOfRange(4,packet.size).toString(Charsets.UTF_8).lines()
        val last = (if(second) 7 shl 8 else 0) or (java.security.MessageDigest.getInstance("SHA-256")
            .digest(ByteArray(32) { if(second) 0xff.toByte() else 0 })[0].toInt() and 255)
        listOf(if(second) "zoo" else "abandon", if(second) "zoo" else "abandon",dictionary[last]).forEach(::enterWord)
        waitFor("confirmation keyboard dismissed") {
            var hidden=false
            main { hidden=app.window.decorView.rootWindowInsets?.isVisible(android.view.WindowInsets.Type.ime()) != true }
            hidden
        }
        Thread.sleep(350)
        transition("confirm-backup", { nativeTap(R.id.vault_native_recovery_primary) }, { waitNative("Backup confirmed") })
        transition("backup-set-pin", { nativeTap(R.id.vault_native_recovery_primary) }, { waitNative("Set a passcode") })
        transition("set-confirm-pin", { enterPIN(value) }, { waitNative("Enter it again") })
        transition("confirm-ready", { enterPIN(value) }, { waitRole("vault.setup.open_vault") })
        transition("ready-home", { tap("vault.setup.open_vault") }, { home() })
        Thread.sleep(1400)
    }
    private fun lockToPIN() {
        settings()
        tap("vault.settings.lock_wallet")
        waitNative("Enter passcode")
    }
    private fun initializeWallet() { create() }
    private fun startRecording() {
        directory.resolve("start-ready").writeText(SystemClock.uptimeMillis().toString())
        val until = SystemClock.uptimeMillis()+60000
        while (!directory.resolve("start-go").exists()) {
            check(SystemClock.uptimeMillis()<until)
            Thread.sleep(30)
        }
        recording = true
        mark("recording-start")
        Thread.sleep(450)
    }
    fun run() {
        check(flow in setOf("create","unlock","wrong-six","lock-reopen","add-wallet","sign","phrase","remove"))
        check(theme in setOf("light","dark") && run.matches(Regex("[a-z0-9-]{1,80}")))
        check(test.targetContext.packageName == "com.keplr.vizor.vault.e2e")
        directory = File(test.targetContext.filesDir,"flow-motion/$run").apply { mkdirs() }
        var observation = "complete"
        var failureSite = ""
        try {
            AppAppearance.write(test.targetContext, if(theme=="dark") AppAppearance.Theme.DARK else AppAppearance.Theme.LIGHT)
            check(WalletNative.lock())
            app = test.startActivitySync(Intent(test.targetContext,E2EMainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra("vaultFlowMotionCapture",true)
                .putExtra("vaultMultiWalletStoreMode",true)
                .putExtra("vaultNativeCorpusCase","mainnet-ordinary")
                .putExtra("vaultE2ERootNamespace",run)) as E2EMainActivity
            waitRole("vault.setup.create")
            if (flow != "create") initializeWallet()
            if (flow in setOf("unlock","wrong-six")) lockToPIN()
            startRecording()
            when(flow) {
                "create" -> create()
                "unlock" -> transition("unlock-home", { enterPIN() }, { home() })
                "wrong-six" -> repeat(6) { attempt ->
                    transition("wrong-${attempt+1}", { enterPIN("999999") }, {
                        waitFor("wrong-feedback") {
                            var feedback=false
                            main { feedback=views(app.window.decorView).filterIsInstance<TextView>().any {
                                it.isShown && (it.text.toString()=="That passcode didn’t open a wallet." || it.text.toString().startsWith("Try again in "))
                            } }
                            feedback
                        }
                        if(attempt<5) waitFor("real-delay-expired",70000) {
                            var enabled=false
                            main { enabled=views(app.window.decorView).filterIsInstance<WalletPasscodeOverlay>().singleOrNull()?.let { o ->
                                views(o).filterIsInstance<Button>().any { it.text.toString()=="1" && it.isEnabled }
                            } == true }
                            enabled
                        }
                        Thread.sleep(200)
                    })
                }
                "lock-reopen" -> {
                    transition("home-settings", { settings() }, { waitRole("vault.settings.lock_wallet") })
                    transition("settings-lock", { tap("vault.settings.lock_wallet") }, { waitNative("Enter passcode") })
                    transition("reopen-home", { enterPIN() }, { home() })
                }
                "add-wallet" -> {
                    settings();scrollTo("vault.settings.add_wallet")
                    transition("add-back", { tap("vault.settings.add_wallet") }, { waitRole("vault.action.back") })
                    transition("cancel-add", { tap("vault.action.back") }, { waitNative("Enter passcode") })
                    transition("unlock-before-add", { enterPIN() }, { home() })
                    settings();scrollTo("vault.settings.add_wallet")
                    transition("add-from-settings", { tap("vault.settings.add_wallet") }, { waitRole("vault.setup.create") })
                    create("654321",second=true)
                }
                "phrase" -> {
                    settings();scrollTo("vault.phrase.entry")
                    transition("phrase-consent", { tap("vault.phrase.entry") }, { waitRole("vault.phrase.approve") })
                    transition("phrase-pin", { slide("vault.phrase.approve") }, { waitNative("Enter this wallet’s passcode") })
                    transition("phrase-words", { enterPIN() }, { waitNative("Seed Phrase") })
                    Thread.sleep(600)
                    transition("phrase-second-page", { nativeTap(R.id.vault_native_phrase_next) }, { waitFor("Words 13-24") {
                        visibleText("Words 13-24")
                    } })
                    transition("phrase-close", { nativeTap(R.id.vault_native_phrase_done) }, { waitRole("vault.settings.lock_wallet") })
                }
                "remove" -> {
                    settings();scrollTo("vault.retirement.entry")
                    transition("remove-intro", { tap("vault.retirement.entry") }, { waitRole("vault.retirement.approve") })
                    transition("remove-pin", { slide("vault.retirement.approve") }, { waitNative("Enter this wallet’s passcode") })
                    transition("removed", { enterPIN() }, { waitFor("Wallet removed") { visibleText("Wallet removed") } })
                }
                "sign" -> {
                    transition("home-scan", { tap("vault.action.scan_request") }, { waitRole("vault.review.approve") })
                    transition("review-sign-pin", { slide("vault.review.approve") }, { waitNative("Enter this wallet’s passcode") })
                    transition("sign-response", { enterPIN() }, { waitRole("vault.response.done") })
                    Thread.sleep(1800)
                    transition("response-home", { tap("vault.response.done") }, {
                        home()
                        check(!has("vault.action.close"))
                    })
                }
            }
        } catch (error: Throwable) {
            observation = "interrupted:${error.javaClass.simpleName}:$step"
            failureSite = error.stackTrace.firstOrNull { it.className.startsWith("com.keplr.vizor.vault") }
                ?.let { "${it.methodName}:${it.lineNumber}" } ?: "unknown"
        } finally {
            if(recording) { mark("recording-end"); Thread.sleep(700) }
            directory.resolve("manifest.json").writeText(JSONObject()
                .put("review_material_only",true).put("observation",observation)
                .put("flow",flow).put("theme",theme).put("events",events).put("failure_site",failureSite)
                .put("numeric_state",numericState())
                .put("capture_numeric_state",runCatching { app.unifiedCaptures.runtimeSnapshot() }.getOrNull())
                .put("public_capture_trace",runCatching { app.requestCaptures.snapshot() }.getOrNull())
                .put("shared_review_status",app.sharedSpendReviewStatus)
                .put("shared_viewing_status",app.viewingStatusAfterReview)
                .put("numeric_native_events",if(::app.isInitialized) JSONArray(app.multiWalletCommandSnapshot()) else JSONArray())
                .put("failure_threads", if(observation=="complete") JSONArray() else JSONArray(Thread.getAllStackTraces().entries.filter { it.key.name.contains("pool") || it.key.name=="main" }.map { (thread, stack) -> JSONObject().put("thread",thread.name).put("state",thread.state.toString()).put("stack",JSONArray(stack.take(14).map { it.toString() })) }))
                .put("fixture_backend","public restored draft behind real CREATE UI; synthetic backup check and restore-proof normalization; synthetic capability/root adapter")
                .put("camera","decoded public mainnet-ordinary frames; optical acquisition not exercised")
                .toString(2))
            directory.resolve("done").writeText(observation)
            if(recording) {
                val until=SystemClock.uptimeMillis()+30000
                while(!directory.resolve("recording-stopped").exists() && SystemClock.uptimeMillis()<until) Thread.sleep(30)
            }
            test.finish(Activity.RESULT_OK,Bundle().apply { putString("reviewCaptureObservation",observation) })
        }
    }
}
