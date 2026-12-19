package com.keplr.vizor.vault

import android.Manifest
import android.view.ViewGroup
import android.widget.FrameLayout
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.util.ReflectionHelpers

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class ScanSessionCancelTest {
    private class Reply : MethodChannel.Result {
        val values = mutableListOf<Any?>()
        val errors = mutableListOf<String>()
        override fun success(result: Any?) { values += result }
        override fun error(code: String, message: String?, details: Any?) { errors += code }
        override fun notImplemented() { errors += "not_implemented" }
    }

    private class RecordingMessenger : BinaryMessenger {
        val calls = mutableListOf<Pair<String, Any?>>()
        override fun send(channel: String, message: ByteBuffer?) = send(channel, message, null)
        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {
            val copy = checkNotNull(message).duplicate().apply { rewind() }
            val call = StandardMethodCodec.INSTANCE.decodeMethodCall(copy)
            calls += call.method to call.arguments
            callback?.reply(StandardMethodCodec.INSTANCE.encodeSuccessEnvelope(null).apply { flip() })
        }
        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) {}
    }

    private fun activityWithScope(kind: MainActivity.ScopeKind, id: String):
        Pair<MainActivity, MainActivity.NativeScope> {
        val activity = testMainActivityController().get()
        activity.setContentView(FrameLayout(activity))
        shadowOf(activity.application).grantPermissions(Manifest.permission.CAMERA)
        val owner = AndroidVaultStorageGate.process.reserveOwner()
        val scope = MainActivity.NativeScope(kind, id, owner, 1).apply { committed = true }
        ReflectionHelpers.setField(activity, "nativeScope", scope)
        return activity to scope
    }

    private fun receipts(record: ScanCaptureRecord) {
        record.observeConcealed(record.source)
        record.observeEndpointRetired(record.source)
        record.observeUnbound(record.source)
        record.observeCameraClosed(record.source)
    }

    private object IdleWork : PrivateWork {
        override val faulted = false
        override fun begin(): Long? = null
        override fun phase(ticket: Long, phase: PrivateWorkPhase) = true
        override fun retirement(ticket: Long) = PrivateWorkRetirement.LIVE
        override fun retained(ticket: Long, facts: Int) = true
        override fun end(ticket: Long) {}
        override fun fault() {}
    }

    private fun installIdleAddressScan(activity: MainActivity) {
        val flow = object : AddressFlowNative {
            override fun event(event: Int, ticket: Long, facts: Int) = LifecycleResult()
            override fun fragment(ticket: Long, text: ByteArray) = LifecycleResult()
            override fun snapshot(ticket: Long) = 0L
            override fun verify(ticket: Long): ByteArray? = null
        }
        val scan = AndroidVaultAddressScan(SystemVaultScheduler(), flow, { false }, {}, {},
            IdleWork, { null })
        ReflectionHelpers.setField(activity, "addressScans\$delegate", lazyOf(scan))
    }

    @Test fun cancelSigningScanWaitsForClosingCaptureBeforeAbsent() {
        val id = "a1".repeat(32)
        val handle = "b2".repeat(32)
        val (activity, scope) = activityWithScope(MainActivity.ScopeKind.SHARED_SPEND, id)
        var released = 0
        val admission = CameraAdmission(1, 7, handle, 1, CameraPurpose.REQUEST_REVIEW)
        val source = ScanCaptureSource(1, id, handle, 1, admission)
        val record = ScanCaptureRecord(source, object : ScanCaptureResources {
            override fun stop(record: ScanCaptureRecord) {}
            override fun appWorkDrained(record: ScanCaptureRecord) {
                record.observeChannelRetired(record.source)
                record.observeCaptureUseClosed(record.source)
            }
            override fun releasePresentation(record: ScanCaptureRecord) { released++ }
        })
        activity.scanSession.installTestCapture(record)
        val reply = Reply()
        try {
            assertTrue(activity.scanSession.handle(
                MethodCall("cancelSigningScan", mapOf("version" to 1, "id" to id, "handle" to handle)),
                reply,
            ))
            assertFalse("Cancel must wait for the closing capture", reply.values.isNotEmpty())
            assertTrue(reply.errors.isEmpty())
            receipts(record)
            assertEquals(1, reply.values.size)
            val result = reply.values.single() as Map<*, *>
            assertEquals("absent", result["status"])
            assertEquals(false, result["retained"])
            assertEquals(1, released)
            assertTrue(record.presentationReleased)
            assertNull(ReflectionHelpers.getField<MainActivity.NativeScope?>(activity, "nativeScope"))
            assertFalse(scope.owner.isCurrent)
        } finally {
            scope.owner.close()
        }
    }

    @Test fun acceptedAddressReplyIsDroppedWhenPhysicalCloseFails() {
        val id = "c3".repeat(32)
        val handle = "d4".repeat(32)
        val (activity, scope) = activityWithScope(MainActivity.ScopeKind.ADDRESS, id)
        val messenger = RecordingMessenger()
        val lease = RustCameraLease(9, 17, handle, 1, 1, CameraPurpose.RECEIVE_ADDRESS)
        val view = QrCameraView(activity, messenger, 17, handle, lease)
        try {
            val record = ReflectionHelpers.getField<ScanCaptureRecord?>(view, "record")
            checkNotNull(record)
            ReflectionHelpers.setField(view, "pendingAddressReply", "addressAccepted")
            view.captureClosedReported(false)
            assertTrue(record.hasCleanupFault)
            assertTrue(messenger.calls.none { it.first == "result" })
        } finally {
            view.releaseCameraHost()
            scope.owner.close()
        }
    }

    @Test fun cancelledAddressCloseStillReportsAcceptedReplyOnce() {
        val id = "e5".repeat(32)
        val handle = "f6".repeat(32)
        val (activity, scope) = activityWithScope(MainActivity.ScopeKind.ADDRESS, id)
        installIdleAddressScan(activity)
        val messenger = RecordingMessenger()
        val lease = RustCameraLease(9, 17, handle, 1, 1, CameraPurpose.RECEIVE_ADDRESS)
        val view = QrCameraView(activity, messenger, 17, handle, lease)
        try {
            ReflectionHelpers.setField(view, "pendingAddressReply", "addressAccepted")
            val reply = Reply()
            assertTrue(activity.scanSession.handle(
                MethodCall("cancelVaultAddressScan", mapOf("version" to 1, "id" to id)),
                reply,
            ))
            shadowOf(android.os.Looper.getMainLooper()).idle()
            assertEquals(1, reply.values.size)
            val cancelled = reply.values.single() as Map<*, *>
            assertEquals("absent", cancelled["status"])
            assertTrue(messenger.calls.none { it.first == "result" })
            view.captureClosedReported(true)
            val results = messenger.calls.filter { it.first == "result" }
            assertEquals(1, results.size)
            val accepted = JSONObject((results.single().second as ByteArray).toString(Charsets.UTF_8))
            assertTrue(accepted.getBoolean("ok"))
            assertEquals(handle, accepted.getString("handle"))
            assertEquals("addressAccepted", accepted.getString("status"))
            view.captureClosedReported(true)
            assertEquals(1, messenger.calls.count { it.first == "result" })
        } finally {
            view.releaseCameraHost()
            scope.owner.close()
        }
    }
}
