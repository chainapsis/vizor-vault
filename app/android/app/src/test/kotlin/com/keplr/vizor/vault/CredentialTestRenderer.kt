package com.keplr.vizor.vault

import android.app.Activity
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.lang.ref.WeakReference
import java.nio.ByteBuffer
import org.robolectric.Shadows.shadowOf

/**
 * A simulated Dart renderer for native component tests. Uses the real bounded
 * channel and native owner; it is not Flutter/device rendering evidence.
 */
internal class CredentialTestRenderer private constructor(val activity: Activity) {
    private val codec = StandardMethodCodec.INSTANCE
    private val main = Handler(Looper.getMainLooper())
    private val handlers = mutableMapOf<String, BinaryMessenger.BinaryMessageHandler>()
    val calls = mutableListOf<MethodCall>()
    var frame: Map<*, *>? = null
        private set
    var inputActive = false
        private set
    var autoRender = true
    private var identity: SecretCredentialIdentity? = null
    private val messenger = object : BinaryMessenger {
        override fun send(channel: String, message: ByteBuffer?) = send(channel, message, null)
        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {
            val call = codec.decodeMethodCall(message!!.duplicate().apply { flip() })
            calls += call
            if (!autoRender || callback == null) return
            val fields = call.arguments as Map<*, *>
            if (channel != SecretCredentialProtocol.channel) {
                if (call.method == "walletEntryPresentation") main.post {
                    callback.reply(codec.encodeSuccessEnvelope(fields + ("rendered" to true)).apply { flip() })
                }
                return
            }
            val ticket = checkNotNull(SecretCredentialProtocol.identity(fields))
            main.post {
                val reply = when (call.method) {
                    "presentCredential" -> {
                        frame = fields
                        identity = ticket
                        inputActive = false
                        ticket.fields() + mapOf("surface" to fields["method"], "rendered" to true)
                    }
                    "activateCredential" -> {
                        inputActive = identity == ticket
                        ticket.fields() + ("accepted" to inputActive)
                    }
                    "concealCredential" -> {
                        inputActive = false
                        frame = null
                        identity = ticket
                        ticket.fields() + mapOf("surface" to "hidden", "rendered" to true)
                    }
                    "releaseCredential" -> {
                        inputActive = false
                        frame = null
                        identity = null
                        ticket.fields() + mapOf("surface" to "released", "rendered" to true)
                    }
                    else -> error("Unexpected credential frame method")
                }
                callback.reply(codec.encodeSuccessEnvelope(reply).apply { flip() })
            }
        }
        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) {
            if (handler == null) handlers.remove(channel) else handlers[channel] = handler
        }
    }
    private fun foreground(): Boolean = if (activity is MainActivity) {
        MainActivity::class.java.getDeclaredField("isForeground").apply { isAccessible = true }.getBoolean(activity)
    } else true

    val host = FlutterCredentialHost(activity, messenger, ::foreground, CredentialNativeCover(activity),
        retired = { flow -> if (activity is MainActivity) activity.retireFlutterCredential(flow) }) { presentation ->
        if (activity is MainActivity) {
            MainActivity::class.java.getDeclaredMethod("publishCredentialWaiting", FlutterCredentialHost.Presentation::class.java)
                .apply { isAccessible = true }.invoke(activity, presentation)
        } else main.post { presentation.publicOpaqueFrameAccepted() }
    }
    private val public = WalletPublicPresentationHost(MethodChannel(messenger, "com.keplr.vizor.vault/native"), ::foreground)

    init {
        if (activity is MainActivity) {
            MainActivity::class.java.getDeclaredField("flutterCredentialHost").apply { isAccessible = true }.set(activity, host)
            MainActivity::class.java.getDeclaredField("walletPublicPresentationHost").apply { isAccessible = true }.set(activity, public)
        }
        request("attach", mapOf("version" to 1))
        publicReady()
        idle()
    }

    fun publicReady() {
        public.attach(mapOf("version" to 2), object : MethodChannel.Result {
            override fun success(result: Any?) = Unit
            override fun error(code: String, message: String?, details: Any?) = error("Public test renderer did not attach")
            override fun notImplemented() = error("Public test renderer is required")
        })
    }

    fun present(request: FlutterCredentialRequest): FlutterCredentialHost.Presentation = host.present(request)
    fun idle() { shadowOf(Looper.getMainLooper()).idle() }

    fun submit(primary: ByteArray = byteArrayOf(49, 50, 51, 52, 53, 54), confirmation: ByteArray? = null): SecretCredentialStatus {
        val ticket = checkNotNull(identity)
        return try { request("submitCredential", ticket.fields() + mapOf("primary" to primary, "confirmation" to confirmation)) }
        finally { primary.fill(0); confirmation?.fill(0) }
    }

    fun action(action: CredentialAction): SecretCredentialStatus =
        request("credentialAction", checkNotNull(identity).fields() + ("action" to action.wire))

    fun retire(ticket: SecretCredentialIdentity): SecretCredentialStatus =
        request("retireCredential", ticket.fields())

    private fun request(method: String, fields: Map<String, Any?>): SecretCredentialStatus {
        val packet = codec.encodeMethodCall(MethodCall(method, fields)).apply { flip() }
        var status: SecretCredentialStatus? = null
        try {
            checkNotNull(handlers[SecretCredentialProtocol.channel]).onMessage(packet) { response ->
                val bytes = response!!.duplicate().apply { flip() }
                val raw = ByteArray(bytes.remaining()).also(bytes::get)
                status = SecretCredentialStatus.entries.single { it.envelope().contentEquals(raw) }
            }
            return checkNotNull(status)
        } finally { for (index in 0 until packet.limit()) packet.put(index, 0.toByte()) }
    }

    companion object {
        private val renderers = mutableListOf<WeakReference<CredentialTestRenderer>>()
        fun forActivity(activity: Activity): CredentialTestRenderer {
            renderers.removeAll { it.get() == null }
            return renderers.firstNotNullOfOrNull { it.get()?.takeIf { renderer -> renderer.activity === activity } }
                ?: CredentialTestRenderer(activity).also { renderers += WeakReference(it) }
        }
    }
}
