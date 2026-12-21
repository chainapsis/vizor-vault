package com.keplr.vizor.vault

import android.Manifest
import android.content.pm.PackageManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.util.ReflectionHelpers

/** Real Activity permission callbacks over a scripted Rust snapshot contract. */
@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [34])
class AndroidCameraPermissionBridgeTest {
    private class CaptureResult : MethodChannel.Result {
        var success: Any? = null
        var errorCode: String? = null
        var replies = 0
        override fun success(result: Any?) { success = result; replies++ }
        override fun error(code: String, message: String?, details: Any?) { errorCode = code; replies++ }
        override fun notImplemented() { errorCode = "notImplemented"; replies++ }
    }

    private class ChannelMessenger(private val armed: () -> Boolean) : BinaryMessenger {
        val methods = mutableListOf<String>()
        override fun send(channel: String, message: ByteBuffer?) = send(channel, message, null)
        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {
            val copy = message!!.also { it.rewind() }
            val call = StandardMethodCodec.INSTANCE.decodeMethodCall(copy)
            methods += call.method
            if (callback == null) return
            val envelope = if (call.method == "cameraPermissionTicketArmed") {
                StandardMethodCodec.INSTANCE.encodeSuccessEnvelope(
                    mapOf("version" to 1, "accepted" to armed()),
                )
            } else StandardMethodCodec.INSTANCE.encodeSuccessEnvelope(null)
            callback.reply(envelope.apply { flip() })
        }
        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) {}
    }

    private class Script {
        var phase = 0
        val ticket = 41L
        var requestCode = 0
        var outcome = 0
        var leaveConsumed = true
        val events = mutableListOf<Int>()
        fun snapshot(requested: Long = 0) =
            if (phase == 0 || requested != 0L && requested != ticket) PermissionSnapshot()
            else PermissionSnapshot(ticket, phase, requestCode, outcome)
        fun event(event: Int, arg: Long): LifecycleResult {
            events += event
            return when (event) {
                LifecycleEvent.PERMISSION_REQUEST -> {
                    phase = PermissionPhase.ARM; requestCode = 0x5e01; outcome = 0
                    LifecycleResult(dirtyOwners = DirtyOwner.PERMISSION)
                }
                LifecycleEvent.PERMISSION_ARMED -> if (arg == ticket && phase == PermissionPhase.ARM) {
                    phase = PermissionPhase.PROMPT
                    LifecycleResult(dirtyOwners = DirtyOwner.PERMISSION)
                } else LifecycleResult(status = VaultStatusCode.INVALID_HANDLE)
                LifecycleEvent.PERMISSION_GRANTED, LifecycleEvent.PERMISSION_DENIED -> {
                    if (arg == ticket) {
                        phase = PermissionPhase.COMPLETE
                        outcome = if (event == LifecycleEvent.PERMISSION_GRANTED)
                            LifecycleReply.PERMISSION_GRANTED else LifecycleReply.PERMISSION_DENIED
                        LifecycleResult(dirtyOwners = DirtyOwner.PERMISSION)
                    } else LifecycleResult(status = VaultStatusCode.INVALID_HANDLE)
                }
                LifecycleEvent.EFFECTS_DONE -> {
                    val marker = arg and (1L shl 63) != 0L
                    val claimed = ((arg ushr 60) and 0x7L).toInt()
                    if (marker && claimed == phase && phase == PermissionPhase.COMPLETE) {
                        phase = 0; outcome = 0
                    }
                    LifecycleResult()
                }
                LifecycleEvent.USER_LEAVE -> {
                    if (leaveConsumed && phase == PermissionPhase.PROMPT) {
                        leaveConsumed = false
                        LifecycleResult(flags = LifecycleFlag.USER_LEAVE_CONSUMED)
                    } else if (phase == PermissionPhase.PROMPT) {
                        phase = PermissionPhase.REVOKED; outcome = LifecycleReply.INTERRUPTED
                        LifecycleResult(dirtyOwners = DirtyOwner.PERMISSION)
                    } else LifecycleResult()
                }
                LifecycleEvent.BACKGROUND -> {
                    if (phase == PermissionPhase.PROMPT) {
                        phase = PermissionPhase.REVOKED; outcome = LifecycleReply.INTERRUPTED
                        LifecycleResult(dirtyOwners = DirtyOwner.PERMISSION)
                    } else LifecycleResult()
                }
                else -> LifecycleResult()
            }
        }
    }

    private class Fixture {
        val script = Script()
        val activity = testMainActivityController().get()
        val messenger = ChannelMessenger { true }
        val scheduler = RoundScheduler()
        val driver = AndroidLifecycleDriver({ true }, scheduler) { event, _, _, arg ->
            script.event(event, arg)
        }
        init {
            driver.readPermissionSnapshot = { script.snapshot(it) }
            driver.attach(activity.lifecycleHost)
            activity.lifecycleDriver = driver
            ReflectionHelpers.setField(activity, "isForeground", true)
            ReflectionHelpers.setField(activity, "accountChannel",
                MethodChannel(messenger, "test/account"))
        }
        fun permission(reply: MethodChannel.Result) =
            activity.scanSession.handlePermission(MethodCall("permission", null), reply)
    }

    @Test fun cameraWireShapesAndFailedDeliveryAreExplicit() {
        val invalid = org.json.JSONObject(addressInvalidFrame("scan").payload.decodeToString())
        assertEquals(3, invalid.length())
        assertEquals("addressInvalid", invalid.getString("status"))
        assertEquals("scan", invalid.getString("handle"))
        val failed = org.json.JSONObject(reviewCameraError(VaultFailureCode.EXPIRED).payload.decodeToString())
        assertEquals(2, failed.length())
        assertEquals("camera_timeout", failed.getString("error"))
        assertEquals(false, failed.getBoolean("ok"))
        val gate = AndroidVaultStorageGate()
        val adapter = AndroidVaultStorageGate()
        assertEquals(false, cameraStatusOK(VaultStatusCode.INTERNAL, adapter))
        assertTrue(adapter.hasCleanupFault)
        cameraDeliveryStatus(VaultStatusCode.INVALID_INPUT, gate)
        assertEquals(true, gate.hasCleanupFault)
    }

    @Test fun permissionArmsPromptsAndReturnsGrantedThroughActivityCallbacks() {
        val f = Fixture()
        val result = CaptureResult()
        f.permission(result)
        assertEquals(listOf("cameraPermissionTicketArmed"), f.messenger.methods)
        assertNull(result.success)
        assertEquals(0, result.replies)
        val requested = shadowOf(f.activity).lastRequestedPermission
        assertNotNull(requested)
        assertTrue(requested.requestedPermissions.contains(Manifest.permission.CAMERA))
        assertEquals(0x5e01, requested.requestCode)
        f.activity.onRequestPermissionsResult(
            0x5e01,
            arrayOf(Manifest.permission.CAMERA),
            intArrayOf(PackageManager.PERMISSION_GRANTED),
        )
        assertEquals(1, result.replies)
        assertEquals(true, result.success)
        assertNull(result.errorCode)
        assertEquals(0, f.script.phase)
    }

    @Test fun leaveHintIsExpectedOnceThenBackgroundAnswersInactiveUntilLateCallback() {
        val f = Fixture()
        val result = CaptureResult()
        f.permission(result)
        // The first OS leave hint belongs to the prompt and keeps the Activity foreground.
        f.activity.onUserLeaveHint()
        assertEquals(true, ReflectionHelpers.getField<Boolean>(f.activity, "isForeground"))
        assertEquals(0, result.replies)
        // A later unexpected hint revokes; the Activity answers camera_inactive.
        f.activity.onUserLeaveHint()
        assertEquals(1, result.replies)
        assertEquals("camera_inactive", result.errorCode)
        assertEquals(false, ReflectionHelpers.getField<Boolean>(f.activity, "isForeground"))
        // The late OS callback clears only the scripted exclusion, never replies twice.
        f.activity.onRequestPermissionsResult(
            0x5e01,
            arrayOf(Manifest.permission.CAMERA),
            intArrayOf(PackageManager.PERMISSION_GRANTED),
        )
        assertEquals(1, result.replies)
        assertEquals(0, f.script.phase)
    }
}
