package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test
import java.nio.ByteBuffer
import org.objectweb.asm.ClassReader
import org.objectweb.asm.Opcodes
import org.objectweb.asm.Type
import org.objectweb.asm.tree.ClassNode
import org.objectweb.asm.tree.IntInsnNode
import org.objectweb.asm.tree.MethodInsnNode
import org.objectweb.asm.tree.MethodNode
import org.objectweb.asm.tree.VarInsnNode

private fun ByteArray.hex() = joinToString("") { "%02x".format(it) }

class SigningRoundAdapterTest {
    @Test fun onlyReviewedRequestRefusalsKeepTheirNativeStatus() {
        // Independent of the generated set. New codes require a policy decision.
        val expected = setOf(1, 3, 8, 11, 13, 19, 20, 21, 22, 23, 26, 27, 28, 29, 30, 31, 33, 34, 35)
        for (status in (0..36) + listOf(Int.MAX_VALUE, -1)) {
            val event = nativeStatusFailure(status).signingRefusal("test")
            if (status in expected) {
                assertEquals("status $status", mapOf("nativeStatus" to status.toLong()), event?.get("result"))
            } else {
                assertNull("status $status", event)
            }
        }
    }

    // The fake sees JNI packets, not copies made after JNI returns. Check the
    // compiled ownership/copy boundary too; inspecting only packets misses leaks.
    private fun adapterClasses(): List<ClassNode> {
        val owners = listOf(
            AndroidSharedSpendCoordinator::class.java,
            SigningRoundLifecycle::class.java,
            SigningRoundPackets::class.java,
        )
        val prefixes = owners.map { it.name.replace('.', '/') }
        val seen = mutableMapOf<String, ClassNode>()
        fun read(name: String) {
            if (name in seen) return
            val stream = AndroidSharedSpendCoordinator::class.java.getResourceAsStream("/$name.class")
            checkNotNull(stream) { "Missing compiled round adapter class" }
            val node = ClassNode()
            stream.use { ClassReader(it).accept(node, 0) }
            seen[name] = node
            node.innerClasses.filter { inner ->
                prefixes.any { inner.name.startsWith("$it\$") }
            }.forEach { read(it.name) }
        }
        prefixes.forEach(::read)
        return seen.values.toList()
    }

    private fun MethodNode.calls() = instructions.toArray().filterIsInstance<MethodInsnNode>()

    @Test fun pairValidationDoesNotAllocateTokenSlices() {
        val validator = adapterClasses().flatMap { it.methods }.single { it.name == "requirePair" }
        assertFalse("validation must borrow both pair halves", validator.calls().any {
            it.name.startsWith("copyOf") && it.desc.startsWith("([B")
        })
        assertFalse("validation must not allocate a token buffer", validator.instructions.toArray().any {
            it.opcode == Opcodes.NEWARRAY || it.opcode == Opcodes.ANEWARRAY
        })
    }

    @Test fun replayHandlesHaveCleanupOnNormalAndExceptionalExits() {
        for (malformed in listOf(false, true)) {
            val f = Fixture()
            f.response()
            f.native.outcome = 2
            if (malformed) f.native.responseCount++
            val alias = f.capture()
            var reply: Result<Map<String, Any?>>? = null
            f.coordinator.acknowledgeRoundHidden(f.id, alias) { reply = it }
            f.scheduler.drain()
            assertEquals(!malformed, checkNotNull(reply).isSuccess)
            assertTrue(f.native.hiddenPacket!!.all { it == 0.toByte() })
            assertEquals(1, f.native.approvals)
            assertEquals(1, f.protected.reads)
        }
        val owner = adapterClasses().single { it.name.endsWith("\$PreparedReview") }
        val erase = owner.methods.single { it.name == "erase" }
        val pairField = erase.instructions.toArray().indexOfLast {
            it is org.objectweb.asm.tree.FieldInsnNode && it.name == "pair"
        }
        assertTrue(pairField >= 0)
        assertTrue(erase.instructions.toArray().drop(pairField).any {
            it is MethodInsnNode && it.name.startsWith("fill") && it.desc.startsWith("([B")
        })
    }

    @Test fun transientInactivityClosesFrameIntakeWithoutRetiringTheScanningStage() {
        val f = Fixture()
        f.native.frameState = 1
        val alias = f.coordinator.startRound(f.id).getOrThrow().handle
        f.foreground = false
        val refused = f.coordinator.scanFrame(alias, byteArrayOf(1))
        assertEquals(VaultFailureCode.INACTIVE, (refused.exceptionOrNull() as VaultFailure).code)
        assertEquals(0, f.native.intakeFrames)
        assertTrue(f.events.none { it["phase"] == "error" })
        assertTrue(f.coordinator.hasOwner)
        assertFalse(f.coordinator.allowsCamera(alias))
        f.foreground = true
        assertTrue(f.coordinator.allowsCamera(alias))
        val progress = f.coordinator.scanFrame(alias, byteArrayOf(2)).getOrThrow()
        assertFalse(progress.complete)
        assertEquals(1, f.native.intakeFrames)
        assertEquals(0, f.native.cancellations)
    }

    @Test fun aFinalFrameConsumedAsInactivityBeginsStillStopsTheCameraBehindTheCover() {
        val f = Fixture()
        val alias = f.coordinator.startRound(f.id).getOrThrow().handle
        f.native.frameDelay = { f.foreground = false }
        assertTrue(f.coordinator.scanFrame(alias, byteArrayOf(1)).getOrThrow().complete)
        assertTrue(f.events.none { it["phase"] == "error" })
        assertTrue(f.coordinator.allowsTerminalResponse(alias))
        assertTrue(f.coordinator.cameraStopped(alias))
        assertTrue(f.coordinator.hasOwner)
        // Expiry still applies to the retained stage.
        val expired = Fixture()
        val late = expired.coordinator.startRound(expired.id).getOrThrow().handle
        expired.native.frameDelay = { expired.foreground = false; expired.scheduler.clock += 120_000 }
        assertTrue(expired.coordinator.scanFrame(late, byteArrayOf(1)).getOrThrow().complete)
        assertTrue(expired.coordinator.allowsTerminalResponse(late))
    }

    @Test fun keepAwakeIsRestoredOnlyForALiveScanningStageAfterRevocation() {
        val f = Fixture()
        f.native.frameState = 1
        f.coordinator.startRound(f.id).getOrThrow()
        assertTrue(f.awake)
        f.keepAwake.revokeAll(); assertFalse(f.awake)
        f.foreground = false
        f.coordinator.restoreKeepAwake(); assertFalse(f.awake)
        f.foreground = true
        f.coordinator.restoreKeepAwake(); assertTrue(f.awake)
        f.keepAwake.revokeAll()
        f.scheduler.clock += 120_000
        f.coordinator.restoreKeepAwake(); assertTrue(f.awake)
        val review = Fixture()
        review.reviewed()
        review.keepAwake.revokeAll()
        review.coordinator.restoreKeepAwake(); assertFalse(review.awake)
    }

    @Test fun workerCancellationReleasesWakeOnMainBeforeCleanupAndPreservesSameIdReplacement() {
        for (terminal in listOf(false, true)) {
            val f = Fixture()
            val alias = f.coordinator.startRound(f.id).getOrThrow().handle
            f.native.cancellationCheck = { f.scheduler.requireMain(); assertFalse(f.awake) }
            var completed = false
            val failure = java.util.concurrent.atomic.AtomicReference<Throwable?>()
            Thread {
                try {
                    if (terminal) f.coordinator.terminateRound(f.id) { completed = true }
                    else f.coordinator.cancelRoundScan(f.id, alias) { completed = true }
                } catch (error: Throwable) { failure.set(error) }
            }.also { it.start(); it.join() }
            assertNull(failure.get())
            assertFalse(f.coordinator.allowsCamera(alias))
            assertTrue(f.awake)
            assertFalse(completed)
            assertEquals(0, f.native.cancellations)
            f.scheduler.drain()
            assertTrue(completed)
            assertFalse(f.awake)
            assertFalse(f.coordinator.hasOwner)
            val replacement = f.coordinator.startRound(f.id).getOrThrow().handle
            f.coordinator.cancelRoundScan(f.id, alias) {}
            f.scheduler.drain()
            assertTrue(f.awake)
            assertTrue(f.coordinator.allowsCamera(replacement))
        }
    }

    @Test fun workerScanFailurePublishesTerminalMailboxWithoutThrowingOrFaultingCleanup() {
        val f = Fixture()
        val physical = CameraAdmission(1, 2, "cc".repeat(32), 1, CameraPurpose.UNIFIED)
        val record = ScanCaptureRecord(ScanCaptureSource(1, f.id, physical.handle, 1, physical), object : ScanCaptureResources {
            override fun stop(record: ScanCaptureRecord) {}
            override fun releasePresentation(record: ScanCaptureRecord) {}
        }).also { it.fence {} }
        val packet = ByteBuffer.allocate(48).putInt(4).put(f.native.scan).putInt(1).putInt(2)
            .putInt(1).array()
        f.native.adopted(ready = false)
        val alias = UnifiedRoundAdoption.consume(packet).use {
            f.coordinator.adoptUnifiedRound(f.id, it, record, true).getOrThrow().handle
        }
        assertTrue(record.acknowledgeSelection(record.source, alias))
        f.native.frameStatusOverride = 26
        val failure = java.util.concurrent.atomic.AtomicReference<Throwable?>()
        Thread {
            try { assertTrue(f.coordinator.scanFrame(alias, byteArrayOf(1)).isFailure) }
            catch (error: Throwable) { failure.set(error) }
        }.also { it.start(); it.join() }
        assertNull(failure.get())
        val snapshot = record.selectedMailbox!!.read(record.selectedBinding!!)
        assertEquals("error", snapshot["phase"])
        assertEquals(26L, snapshot["nativeStatus"])
        assertFalse(snapshot.containsKey("code"))
        f.scheduler.drain()
        assertFalse(f.awake)
        assertEquals(1, f.native.cancellations)
        assertFalse(f.coordinator.hasCleanupFault)
    }

    @Test fun queuedStageCancellationCannotReleaseReplacementFromTerminalCallback() {
        val f = Fixture()
        val alias = f.coordinator.startRound(f.id).getOrThrow().handle
        Thread { f.coordinator.cancelRoundScan(f.id, alias) {} }.also { it.start(); it.join() }
        var replacement: String? = null
        f.coordinator.terminateRound(f.id) { replacement = f.coordinator.startRound(f.id).getOrThrow().handle }
        f.scheduler.drain()
        assertTrue(f.awake)
        assertTrue(f.coordinator.allowsCamera(checkNotNull(replacement)))
        assertEquals(1, f.native.cancellations)
    }

    @Test fun paymentMoneySemanticsBelongToTheProducer() {
        val native = RoundNativeFake().apply { memberCount = 2 }
        val root = native.decode(byteArrayOf(1))
        assertNotNull(signingRoundReviewFacts(root))
        val content = root["content"] as Map<*, *>
        assertNotNull(signingRoundReviewFacts(root + ("content" to content +
            ("total_leaving_zat" to 2_100_000_000_000_001L))))
    }

    @Test fun productionSigningMetadataFitsTheCredentialEnvelopeWithoutAnyResponseMatrix() {
        val response = Fixture().response()
        val done = CredentialOperationStep.Done("a".repeat(64), "completed", null, false, response)
        val encoded = io.flutter.plugin.common.StandardMethodCodec.INSTANCE.encodeSuccessEnvelope(done.fields())
        assertTrue(encoded.position() <= CredentialOperationProtocol.maxEnvelopeBytes)
        assertFalse(response.containsKey("modules"))
        println("CredentialSigningMetadataEnvelopeBytes=" + encoded.position())
    }

    private class Fixture {
        val scheduler = RoundScheduler()
        val native = RoundNativeFake()
        val protected = RoundProtectedFake(native)
        val events = mutableListOf<Map<String, Any?>>()
        val gate = AndroidVaultStorageGate()
        val owner = gate.reserveOwner()
        var foreground = true
        var cameraRegistrations = 0
        var onRegistration: () -> Unit = {}
        var presentationClear = true
        var awake = false
        val idle = AndroidIdlePreferenceController({ awake }, { awake = it }, scheduler)
        val keepAwake = AndroidRequestKeepAwakeController(idle)
        val coordinator = roundCoordinator(scheduler, native, protected, { foreground }, { cameraRegistrations++; onRegistration(); true },
            event = events::add, jsonDecoder = native::decode, approvalPresentationClear = { presentationClear },
            beginKeepAwake = keepAwake::begin, endKeepAwake = { keepAwake.end(it) })
        val id = "ab".repeat(32)
        fun capture(id: String = this.id): String {
            val alias = coordinator.startRound(id).getOrThrow().handle
            assertNotEquals(native.scan.hex(), alias)
            assertTrue(coordinator.scanFrame(alias, byteArrayOf(1)).getOrThrow().complete)
            assertTrue(coordinator.cameraStopped(alias))
            return alias
        }
        fun reviewed(id: String = this.id): Map<String, Any?> {
            val alias = capture(id)
            var result: Result<Map<String, Any?>>? = null
            coordinator.acknowledgeRoundHidden(id, alias) { result = it }
            scheduler.drain()
            return result!!.getOrThrow()
        }
        fun requestFrame(display: String, index: Int, completion: (Result<RoundResponseFrame>) -> Unit) =
            coordinator.roundResponseFrame(id, display, index, owner.acquireUse(), { owner.isCurrent }, completion)
        fun frame(display: String, index: Int): ByteArray? {
            var bytes: ByteArray? = null
            requestFrame(display, index) { bytes = it.getOrNull()?.modules?.copyOf() }
            scheduler.drain()
            return bytes
        }
        fun conceal(display: String): Boolean {
            var concealed: Boolean? = null
            coordinator.concealRound(id, display) { concealed = it.getOrThrow() }
            scheduler.drain()
            return checkNotNull(concealed)
        }
        fun finish(id: String, reviewId: String, binding: String, admitted: () -> Unit = {},
            completion: (Result<Map<String, Any?>>) -> Unit) {
            coordinator.finishRound(id, reviewId, binding, admitted, completion)
            scheduler.drain()
        }
        fun response(): Map<String, Any?> {
            val review = reviewed()
            var response: Result<Map<String, Any?>>? = null
            finish(id, review["reviewId"] as String, review["binding"] as String) { response = it }
            return response!!.getOrThrow()
        }
    }

    @Test fun scanRegistrationAndApprovalHoldTheSameAdapterMonitor() {
        val f = Fixture()
        val callbacks = mutableListOf<String>()
        f.onRegistration = {
            assertTrue(Thread.holdsLock(f.coordinator))
            callbacks.add("registration")
        }
        val review = f.reviewed()
        f.finish(f.id, review["reviewId"] as String, review["binding"] as String, {
            assertTrue(Thread.holdsLock(f.coordinator))
            callbacks.add("approval")
        }) { result ->
            assertTrue(Thread.holdsLock(f.coordinator))
            result.getOrThrow()
            callbacks.add("response")
        }
        assertEquals(listOf("registration", "approval", "response"), callbacks)
    }

    private fun cancelOutcome(f: Fixture, alias: String, ownerCurrent: () -> Boolean = { true }): SigningScanCancelOutcome {
        var reply: Result<SigningScanCancelOutcome>? = null
        f.coordinator.cancelRoundScan(f.id, alias, ownerCurrent = ownerCurrent) { reply = it }
        f.scheduler.drain()
        return checkNotNull(reply).getOrThrow()
    }

    private fun assertCancelReply(f: Fixture, alias: String, status: SigningScanCancelStatus, retained: Boolean) {
        assertEquals(mapOf("version" to 1, "id" to f.id, "status" to status.wire, "retained" to retained),
            cancelOutcome(f, alias).wire(f.id))
    }

    @Test fun independentScanCancelReportsAbsentAndInitialAbortWithoutRetention() {
        val absent = Fixture()
        assertCancelReply(absent, "ce".repeat(32), SigningScanCancelStatus.ABSENT, false)
        assertEquals(0, absent.native.commits + absent.native.cancellations + absent.native.aborts)
        val initial = Fixture()
        val alias = initial.coordinator.startRound(initial.id).getOrThrow().handle
        assertCancelReply(initial, alias, SigningScanCancelStatus.REVOKED, false)
        assertCancelReply(initial, alias, SigningScanCancelStatus.ABSENT, false)
        assertEquals(1, initial.native.cancellations)
        assertEquals(0, initial.native.approvals + initial.protected.reads + initial.native.commits)
    }

    @Test fun independentScanCancelWaitsForPreparedAbortAndBoundsRepeatToExactPredecessor() {
        val f = Fixture()
        val response = f.response()
        val committed = f.native.commits
        f.native.outcome = 3; f.native.nativeId = "99".repeat(32)
        val alias = f.capture()
        var hidden: Result<Map<String, Any?>>? = null
        f.coordinator.acknowledgeRoundHidden(f.id, alias) { hidden = it }
        f.scheduler.workers.removeFirst()()
        var cancelled: Result<SigningScanCancelOutcome>? = null
        f.coordinator.cancelRoundScan(f.id, alias) { cancelled = it }
        assertNull(cancelled)
        f.scheduler.drain()
        assertEquals(SigningScanCancelOutcome(SigningScanCancelStatus.REVOKED, true), checkNotNull(cancelled).getOrThrow())
        assertTrue(checkNotNull(hidden).isFailure)
        assertEquals(1, f.native.aborts)
        assertEquals(committed, f.native.commits)
        assertEquals(1, f.native.approvals)
        assertEquals(1, f.protected.reads)
        assertEquals(0, f.native.terminals)
        assertTrue(f.coordinator.ownsRound(f.id))
        assertCancelReply(f, "ce".repeat(32), SigningScanCancelStatus.ABSENT, false)
        assertCancelReply(f, alias, SigningScanCancelStatus.ABSENT, true)
        // Restore only the fake's response metadata to inspect the retained response.
        f.native.nativeId = "11".repeat(32)
        assertTrue(f.coordinator.redisplayRound(f.id).isSuccess)
        assertNull(f.frame(response["displayId"] as String, 0))
        val next = f.coordinator.startRound(f.id).getOrThrow().handle
        assertCancelReply(f, alias, SigningScanCancelStatus.ABSENT, false)
        assertTrue(f.coordinator.allowsCamera(next))
        assertCancelReply(f, next, SigningScanCancelStatus.REVOKED, true)
    }

    @Test fun independentScanCancelCannotRetainAStaleStorageOwnerOrRetiredAssociation() {
        val f = Fixture()
        f.response()
        var current = true
        val alias = f.coordinator.startRound(f.id).getOrThrow().handle
        assertEquals(SigningScanCancelOutcome(SigningScanCancelStatus.REVOKED, true), cancelOutcome(f, alias) { current })
        current = false
        assertCancelReply(f, alias, SigningScanCancelStatus.ABSENT, false)
        current = true
        assertCancelReply(f, alias, SigningScanCancelStatus.ABSENT, false)
        f.coordinator.terminateRound(f.id) {}
        f.scheduler.drain()
        assertCancelReply(f, alias, SigningScanCancelStatus.ABSENT, false)
        assertEquals(1, f.native.approvals)
        assertEquals(1, f.protected.reads)
    }

    @Test fun independentScanCancelClosesCommittedUndeliveredOwnerWithoutRollback() {
        val f = Fixture()
        f.response()
        f.native.outcome = 3; f.native.nativeId = "99".repeat(32)
        val alias = f.capture()
        var hidden: Result<Map<String, Any?>>? = null
        f.coordinator.acknowledgeRoundHidden(f.id, alias) { hidden = it }
        f.scheduler.drain()
        val owner = checkNotNull(hidden).getOrThrow()["ownerId"] as String
        assertNotEquals(f.id, owner)
        assertCancelReply(f, alias, SigningScanCancelStatus.REVOKED, false)
        assertCancelReply(f, alias, SigningScanCancelStatus.ABSENT, false)
        assertFalse(f.coordinator.hasOwner)
        assertEquals(2, f.native.commits)
        assertEquals(1, f.native.terminals)
        assertEquals(1, f.native.approvals)
        assertEquals(1, f.protected.reads)
    }

    @Test fun independentScanCancelReturnsTypedFailureWhenPreparedCleanupIsUnprovable() {
        val f = Fixture()
        f.response()
        f.native.outcome = 3; f.native.nativeId = "99".repeat(32)
        val alias = f.capture()
        f.coordinator.acknowledgeRoundHidden(f.id, alias) {}
        f.scheduler.workers.removeFirst()()
        f.native.cancellationStatus = 9
        var reply: Result<SigningScanCancelOutcome>? = null
        f.coordinator.cancelRoundScan(f.id, alias) { reply = it }
        f.scheduler.drain()
        assertEquals(VaultFailureCode.STORAGE, (checkNotNull(reply).exceptionOrNull() as VaultFailure).code)
        assertTrue(f.coordinator.hasCleanupFault)
        assertTrue(f.coordinator.startRound("cd".repeat(32)).isFailure)
        assertEquals(1, f.native.commits)
        assertEquals(1, f.native.approvals)
        assertEquals(1, f.protected.reads)
    }

    @Test fun aQuantumStorageKeyTheSeedDoesNotOwnReachesFlutterWithItsCause() {
        val f = Fixture()
        val review = f.reviewed()
        var result: Result<Map<String, Any?>>? = null
        f.protected.failure = VaultFailureCode.PQ_TRANSPARENT_NOT_OWNED
        f.finish(f.id, review["reviewId"] as String, review["binding"] as String) { result = it }
        f.scheduler.drain()
        val failure = result!!.exceptionOrNull() as VaultFailure
        assertEquals(VaultFailureCode.PQ_TRANSPARENT_NOT_OWNED, failure.code)
        assertEquals("vault_pq_transparent_not_owned", androidVaultChannelCode(failure.code))
        assertEquals(0, f.native.displays)
        // After admission the credential reply is closed, so the cause reaches Flutter
        // only as the round's coded error event, before it closes.
        val error = f.events.first { it["phase"] == "error" }
        assertEquals(mapOf("code" to "pq_transparent_not_owned"), error["result"])
        assertTrue(f.events.indexOf(error) < f.events.indexOfFirst { it["phase"] == "revoked" })
    }

    @Test fun aFinishFailureThatIsNoRequestRefusalKeepsTheRevokedClose() {
        for (code in listOf(VaultFailureCode.CANCELLED, VaultFailureCode.STORAGE, VaultFailureCode.DENIED,
            VaultFailureCode.EXPIRED, VaultFailureCode.BUSY, VaultFailureCode.BIOMETRIC_POLICY_CHANGED_FINGERPRINT,
            VaultFailureCode.NATIVE)) {
            val f = Fixture()
            val review = f.reviewed()
            f.protected.failure = code
            f.finish(f.id, review["reviewId"] as String, review["binding"] as String) { }
            f.scheduler.drain()
            assertTrue("$code", f.events.none { it["phase"] == "error" })
        }
    }

    @Test fun hiddenAcknowledgementPreservesNetworkCauseAndOtherFailureCleanup() {
        for ((status, expected) in listOf(5 to VaultFailureCode.EXPIRED,
            11 to VaultFailureCode.NETWORK_MISMATCH,
            21 to VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED, 3 to VaultFailureCode.BINDING_MISMATCH,
            1 to VaultFailureCode.INVALID_INPUT, 8 to VaultFailureCode.SIGNING_FAILED,
            26 to VaultFailureCode.ROUND_CONTINUATION_UNAVAILABLE,
            27 to VaultFailureCode.EXTERNAL_SAPLING_RECIPIENT,
            28 to VaultFailureCode.ORCHARD_INFLOW,
            29 to VaultFailureCode.SAPLING_NEW_FUNDS,
            31 to VaultFailureCode.EXPIRY_OUT_OF_RANGE,
            30 to VaultFailureCode.MIXED_PURPOSE,
            9 to VaultFailureCode.STORAGE, 99 to VaultFailureCode.NATIVE)) {
            val f = Fixture(); f.native.hiddenStatus = status
            val alias = f.capture()
            var result: Result<Map<String, Any?>>? = null
            f.coordinator.acknowledgeRoundHidden(f.id, alias) { result = it }; f.scheduler.drain()
            val failure = result!!.exceptionOrNull() as VaultFailure
            assertEquals("native status $status", if (status in setOf(5, 9)) expected else VaultFailureCode.NATIVE, failure.code)
            assertEquals("native status $status", if (status in vaultRequestRefusalStatuses) status.toLong() else null, failure.nativeStatus)
            assertEquals(0, f.protected.reads)
            assertEquals(0, f.native.approvals); assertEquals(0, f.native.displays)
            assertEquals(1, f.native.cancellations)
            assertFalse(f.coordinator.hasOwner)
            assertEquals(status == 9, f.coordinator.hasCleanupFault)
            f.native.hiddenStatus = 0
            if (status == 9) {
                val begins = f.native.begins
                val next = f.coordinator.startRound(f.id)
                assertEquals(VaultFailureCode.STORAGE, (next.exceptionOrNull() as VaultFailure).code)
                assertEquals(begins, f.native.begins)
                continue
            }
            val next = f.coordinator.startRound(f.id).getOrThrow()
            assertNotEquals(alias, next.handle)
            f.coordinator.cancelRoundScan(f.id, next.handle) {}; f.scheduler.drain()
            assertFalse(f.coordinator.hasOwner)
        }
    }

    @Test fun unifiedReadyWaitsForTheSameCaptureStopAndSelectedHiddenWithoutReplaying() {
        val f = Fixture()
        val capture = CameraAdmission(1, 2, "cc".repeat(32), 1, CameraPurpose.UNIFIED)
        val stop = ScanCaptureRecord(ScanCaptureSource(1, f.id, capture.handle, 1, capture), object : ScanCaptureResources {
            override fun stop(record: ScanCaptureRecord) {}
            override fun releasePresentation(record: ScanCaptureRecord) {}
        }).also { it.fence {} }
        val packet = ByteBuffer.allocate(48).putInt(0).put(f.native.scan).putInt(1).putInt(1)
            .putInt(3).array()
        f.native.adopted(ready = true)
        UnifiedRoundAdoption.consume(packet).use { first ->
            val adopted = f.coordinator.adoptUnifiedRound(f.id, first, stop, true).getOrThrow()
            assertEquals(0, f.native.begins)
            assertEquals(0, f.native.intakeFrames)
            assertEquals(0, f.native.physicalStops)
            stop.close {}
            stop.observeConcealed(stop.source); stop.observeEndpointRetired(stop.source); stop.observeUnbound(stop.source)
            stop.observeCameraClosed(stop.source); stop.observeChannelRetired(stop.source); stop.observeCaptureUseClosed(stop.source)
            assertTrue(f.coordinator.cameraStopped(adopted.handle))
            assertEquals(1, f.native.physicalStops)
            assertTrue(stop.acknowledgeHidden(f.id, adopted.handle, "request"))
            assertEquals(0, f.cameraRegistrations)
            assertTrue(f.events.isEmpty())
            assertFalse(f.coordinator.allowsCamera(adopted.handle))
            var reviewed: Result<Map<String, Any?>>? = null
            f.coordinator.acknowledgeRoundHidden(f.id, adopted.handle) { reviewed = it }
            assertNull(reviewed)
            f.scheduler.drain()
            assertEquals("reviewing", reviewed!!.getOrThrow()["phase"])
            assertEquals(0, f.protected.reads)
        }
    }

    @Test fun unifiedIncompleteNeverRegistersAnotherCameraAndCancellationBeforePublicationRejectsIt() {
        for (activate in listOf(true, false)) {
            val f = Fixture()
            val capture = CameraAdmission(1, 2, "cc".repeat(32), 1, CameraPurpose.UNIFIED)
            val stop = ScanCaptureRecord(ScanCaptureSource(1, f.id, capture.handle, 1, capture), object : ScanCaptureResources {
            override fun stop(record: ScanCaptureRecord) {}
            override fun releasePresentation(record: ScanCaptureRecord) {}
        }).also { it.fence {} }
            val packet = ByteBuffer.allocate(48).putInt(4).put(f.native.scan).putInt(1).putInt(2)
                .putInt(1).array()
            f.native.adopted(ready = false)
            UnifiedRoundAdoption.consume(packet).use { first ->
                val adopted = f.coordinator.adoptUnifiedRound(f.id, first, stop, activate)
                assertEquals(activate, adopted.isSuccess)
                assertEquals(0, f.cameraRegistrations)
                assertEquals(0, f.native.begins + f.native.intakeFrames + f.native.physicalStops)
                if (activate) {
                    f.scheduler.advance(120_001)
                    assertTrue(f.coordinator.allowsCamera(adopted.getOrThrow().handle))
                }
                f.coordinator.terminateRound(f.id) {}
                f.scheduler.drain()
                assertEquals(1, f.native.cancellations)
            }
        }
    }

    @Test fun pendingPartialScanCancellationDrainsBeforeFreshFullReview() {
        for (terminate in listOf(false, true)) {
            val f = Fixture()
            val alias = f.coordinator.startRound(f.id).getOrThrow().handle
            f.native.frameState = 1
            assertFalse(f.coordinator.scanFrame(alias, byteArrayOf(1)).getOrThrow().complete)
            f.scheduler.drain()
            f.native.cancellationStatus = 4
            var cleaned: Result<Boolean>? = null
            if (terminate) f.coordinator.terminateRound(f.id) { cleaned = it }
            else f.coordinator.cancelRoundScan(f.id, alias) { cleaned = it.map { outcome -> outcome.retained } }
            f.scheduler.drain()
            assertNull(cleaned)
            assertEquals(1, f.native.cancellations)
            assertTrue(f.coordinator.hasOwner)
            assertFalse(f.coordinator.hasCleanupFault)
            val nextId = "cd".repeat(32)
            assertTrue(f.coordinator.startRound(nextId).isFailure)
            assertEquals(0, f.native.approvals + f.protected.reads)

            f.native.cancellationStatus = 0
            f.scheduler.advance(20)
            assertTrue(cleaned!!.isSuccess)
            assertEquals(2, f.native.cancellations)
            assertFalse(f.coordinator.hasOwner)
            assertFalse(f.coordinator.hasCleanupFault)
            assertTrue(f.coordinator.scanFrame(alias, byteArrayOf(2)).isFailure)
            f.native.frameState = 3
            val review = f.reviewed(nextId)
            assertEquals("reviewing", review["phase"])
            assertEquals(0, f.native.approvals + f.protected.reads)
            assertFalse(f.coordinator.hasCleanupFault)
            f.coordinator.terminateRound(nextId) {}
            f.scheduler.drain()
            assertFalse(f.coordinator.hasOwner)
        }
    }

    @Test fun `queued hidden reply aborts exact candidate before terminal escalation`() {
        val f = Fixture()
        f.response()
        f.native.outcome = 3; f.native.nativeId = "99".repeat(32)
        val alias = f.capture()
        f.scheduler.drain()
        // Record the actual native cleanup argument, before the adapter erases it.
        f.native.cancellationStatus = 4
        var hidden: Result<Map<String, Any?>>? = null
        var cancelled: Result<SigningScanCancelOutcome>? = null
        f.coordinator.acknowledgeRoundHidden(f.id, alias) { hidden = it }
        f.coordinator.cancelRoundScan(f.id, alias) { cancelled = it }
        f.coordinator.interrupt()
        f.scheduler.drain()
        assertNull(cancelled)
        assertNull(hidden) // Prepared abort must drain before reporting the refusal.
        assertTrue(f.coordinator.hasOwner)
        assertTrue(f.coordinator.startRound("cd".repeat(32)).isFailure)
        assertTrue(f.native.cancelledScans.isEmpty())
        assertArrayEquals(f.native.candidate, f.native.abortedCandidates.single())
        assertTrue(f.native.hiddenPacket!!.all { it == 0.toByte() })
        assertEquals(0, f.native.terminals)

        f.native.cancellationStatus = 0
        f.scheduler.advance(20)
        assertTrue(cancelled!!.isSuccess)
        assertEquals(VaultFailureCode.CANCELLED, (hidden!!.exceptionOrNull() as VaultFailure).code)
        assertFalse(f.coordinator.hasOwner)
        assertTrue(f.native.cancelledScans.isEmpty())
        assertEquals(2, f.native.abortedCandidates.size)
        f.native.abortedCandidates.forEach { assertArrayEquals(f.native.candidate, it) }
        assertArrayEquals(f.native.terminal, f.native.cancelledRounds.single())
        assertEquals(1, f.native.approvals)
        assertEquals(1, f.protected.reads)
        assertFalse(f.coordinator.hasCleanupFault)
        f.native.outcome = 1
        val replacement = f.reviewed("cd".repeat(32))
        assertEquals("reviewing", replacement["phase"])
        assertEquals(1, f.native.approvals)
        assertEquals(1, f.protected.reads)
        f.coordinator.terminateRound("cd".repeat(32)) {}
        f.scheduler.drain()
    }

    @Test fun lateCapturedFramePreservesTheFirstTerminalWhileCancellationDrains() {
        for (stageClosing in listOf(true, false)) {
            for (firstCode in listOf(VaultFailureCode.CANCELLED, VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED)) {
                val f = Fixture()
                val physical = CameraAdmission(1, 2, "cc".repeat(32), 1, CameraPurpose.UNIFIED)
                var stops = 0
                val record = ScanCaptureRecord(ScanCaptureSource(1, f.id, physical.handle, 1, physical), object : ScanCaptureResources {
                    override fun stop(record: ScanCaptureRecord) { stops++ }
                    override fun cleanupFailed(record: ScanCaptureRecord) { f.owner.block() }
                    override fun releasePresentation(record: ScanCaptureRecord) = error("No physical close or hidden ACK in this component test")
                }).also { it.fence {} }
                val packet = ByteBuffer.allocate(48).putInt(4).put(f.native.scan).putInt(1).putInt(2)
                    .putInt(1).array()
                f.native.adopted(ready = false)
                val alias = UnifiedRoundAdoption.consume(packet).use {
                    f.coordinator.adoptUnifiedRound(f.id, it, record, true).getOrThrow().handle
                }
                val key = record.selectedBinding!!
                val mailbox = record.selectedMailbox!!
                assertTrue(record.acknowledgeSelection(record.source, alias))
                if (firstCode != VaultFailureCode.CANCELLED) assertTrue(mailbox.failure(key, "error", firstCode))
                var physicalClosed: Result<Unit>? = null
                record.cancelSelected(key) { physicalClosed = it }
                val before = mailbox.read(key)
                f.native.cancellationStatus = 4
                var nativeClosed: Result<SigningScanCancelOutcome>? = null
                if (stageClosing) f.coordinator.cancelRoundScan(f.id, alias) { nativeClosed = it }
                else f.native.frameStatusOverride = 21

                // The Activity's active check won before cancellation; coordinator entry arrives late.
                val late = f.coordinator.scanFrame(alias, byteArrayOf(1))
                assertTrue(late.isFailure)
                assertEquals(if (stageClosing) VaultFailureCode.CANCELLED else VaultFailureCode.NATIVE,
                    (late.exceptionOrNull() as VaultFailure).code)
                assertEquals(if (stageClosing) null else 21L, (late.exceptionOrNull() as VaultFailure).nativeStatus)
                assertEquals(before, mailbox.read(key))
                assertFalse(mailbox.hasContractFault)
                assertFalse(record.hasCleanupFault)
                assertTrue(f.owner.isCurrent)
                assertEquals(if (stageClosing) 0 else 1, f.native.intakeFrames)
                if (!stageClosing) f.coordinator.cancelRoundScan(f.id, alias) { nativeClosed = it }
                f.scheduler.drain()
                assertNull(nativeClosed)
                assertNull(physicalClosed)
                assertEquals(1, stops)
                assertFalse(record.closedAndDrained)
                assertEquals(0, f.protected.reads + f.native.approvals + f.native.displays)
                assertTrue(f.coordinator.scanFrame("ee".repeat(32), byteArrayOf(2)).isFailure)
                assertEquals(before, mailbox.read(key))

                f.native.cancellationStatus = 0
                f.scheduler.advance(20)
                assertTrue(nativeClosed!!.isSuccess)
                assertFalse(f.coordinator.hasOwner)
                assertFalse(f.coordinator.hasCleanupFault)
                assertFalse(record.hasCleanupFault)
                assertNull(physicalClosed)
                assertTrue(f.owner.isCurrent)
                assertFalse(f.gate.hasCleanupFault)
            }
        }
    }

    @Test fun failedNativeCancellationStillBlocksAfterALateCapturedFrame() {
        val f = Fixture()
        val alias = f.coordinator.startRound(f.id).getOrThrow().handle
        f.native.cancellationStatus = 9
        var closed: Result<SigningScanCancelOutcome>? = null
        f.coordinator.cancelRoundScan(f.id, alias) { closed = it }
        assertTrue(f.coordinator.scanFrame(alias, byteArrayOf(1)).isFailure)
        f.scheduler.drain()
        assertTrue(closed!!.isFailure)
        assertTrue(f.coordinator.hasCleanupFault)
        assertTrue(f.coordinator.startRound("cd".repeat(32)).isFailure)
        assertEquals(0, f.native.intakeFrames + f.protected.reads + f.native.approvals + f.native.displays)
    }

    @Test fun backgroundJoinsAnAlreadyCancellingStageInsteadOfDispatchingAnotherNativeCancel() {
        val f = Fixture()
        val alias = f.coordinator.startRound(f.id).getOrThrow().handle
        var cleaned: Result<SigningScanCancelOutcome>? = null
        f.coordinator.cancelRoundScan(f.id, alias) { cleaned = it }
        f.coordinator.interrupt()
        f.scheduler.drain()
        assertTrue(cleaned!!.isSuccess)
        assertEquals(1, f.native.cancellations)
        assertFalse(f.coordinator.hasOwner)
    }

    @Test fun coveredFrameRefusesBeforeAndAfterWorkAndResumesTheSameDisplay() {
        val f = Fixture()
        val display = f.response()["displayId"] as String
        var failure: VaultFailureCode? = null
        fun request() = f.requestFrame(display, 0) { failure = (it.exceptionOrNull() as VaultFailure).code }
        f.foreground = false
        request()
        assertEquals(VaultFailureCode.INACTIVE, failure)
        assertEquals(0, f.native.frameCalls)
        assertEquals(VaultFailureCode.INACTIVE, (f.coordinator.redisplayRound(f.id).exceptionOrNull() as VaultFailure).code)
        f.foreground = true
        failure = null
        request()
        f.scheduler.workers.removeFirst()()
        f.foreground = false
        f.scheduler.drain()
        assertEquals(VaultFailureCode.INACTIVE, failure)
        assertTrue(f.native.lastPacket!!.all { it == 0.toByte() })
        f.foreground = true
        assertNotNull(f.frame(display, 0))
        assertEquals(1, f.native.approvals)
    }

    @Test fun coveredApprovalRequiresFreshGestureAndCancelledApprovalRollsBack() {
        val f = Fixture()
        val alias = f.capture()
        var pending: Result<Map<String, Any?>>? = null
        f.foreground = false
        f.coordinator.acknowledgeRoundHidden(f.id, alias) { pending = it }
        f.scheduler.drain()
        assertNull(pending)
        f.foreground = true
        f.coordinator.restoreKeepAwake()
        f.scheduler.drain()
        val review = pending!!.getOrThrow()
        fun finish(coverAfterAdmission: Boolean): Result<Map<String, Any?>> {
            var result: Result<Map<String, Any?>>? = null
            f.finish(f.id, review["reviewId"] as String, review["binding"] as String,
                { if (coverAfterAdmission) f.foreground = false }) { result = it }
            return result!!
        }
        f.foreground = false
        assertEquals(VaultFailureCode.INACTIVE, (finish(false).exceptionOrNull() as VaultFailure).code)
        assertEquals(0, f.native.approvals)
        f.foreground = true
        f.protected.failure = VaultFailureCode.CANCELLED
        assertEquals(VaultFailureCode.CANCELLED, (finish(true).exceptionOrNull() as VaultFailure).code)
        assertEquals(1, f.native.rollbacks)
        f.foreground = true
        f.protected.failure = null
        val display = finish(true).getOrThrow()["displayId"] as String
        assertNull(f.frame(display, 0))
        f.foreground = true
        assertNotNull(f.frame(display, 0))
        assertEquals(0, f.native.terminals)
    }

    @Test fun backgroundResponsePublishesTheExactEmptyRevocationContract() {
        val f = Fixture()
        f.response(); f.events.clear(); f.foreground = false
        f.coordinator.interrupt()
        f.scheduler.drain()
        assertFalse(f.coordinator.hasOwner)
        assertFalse(f.coordinator.hasCleanupFault)
        val event = f.events.single()
        assertEquals(setOf("version", "kind", "id", "phase", "result"), event.keys)
        assertEquals(1, event["version"])
        assertEquals("sharedSpend", event["kind"])
        assertEquals(f.id, event["id"])
        assertEquals("revoked", event["phase"])
        assertEquals(emptyMap<String, Any?>(), event["result"])
    }

    @Test fun failedBackgroundCleanupPublishesAStorageErrorInsteadOfRevocation() {
        val f = Fixture()
        f.response(); f.events.clear(); f.native.terminalStatus = 9
        f.coordinator.interrupt()
        f.scheduler.drain()
        assertEquals(1, f.native.terminals)
        assertTrue(f.coordinator.hasCleanupFault)
        val event = f.events.single()
        assertEquals("error", event["phase"])
        assertEquals(mapOf("code" to "storage"), event["result"])
    }

    @Test fun missingCaptureMailboxFailsProgressAndReadyClosed() {
        for (ready in listOf(false, true)) {
            val f = Fixture()
            val capture = CameraAdmission(1, 2, "cc".repeat(32), 1, CameraPurpose.UNIFIED)
            val record = ScanCaptureRecord(ScanCaptureSource(1, f.id, capture.handle, 1, capture), object : ScanCaptureResources {
                override fun stop(record: ScanCaptureRecord) {}
                override fun releasePresentation(record: ScanCaptureRecord) {}
            }).also { it.fence {} }
            val packet = if (ready) ByteBuffer.allocate(48).putInt(0).put(f.native.scan).putInt(1).putInt(1)
                .putInt(3).array() else ByteBuffer.allocate(48).putInt(4).put(f.native.scan).putInt(1).putInt(2)
                .putInt(1).array()
            f.native.adopted(ready = ready)
            val alias = UnifiedRoundAdoption.consume(packet).use {
                f.coordinator.adoptUnifiedRound(f.id, it, record, true).getOrThrow().handle
            }
            ScanCaptureRecord::class.java.getDeclaredField("mailbox").apply { isAccessible = true }.set(record, null)
            if (ready) {
                record.close {}
                record.observeConcealed(record.source); record.observeEndpointRetired(record.source); record.observeUnbound(record.source)
                record.observeCameraClosed(record.source); record.observeChannelRetired(record.source); record.observeCaptureUseClosed(record.source)
                assertFalse(f.coordinator.cameraStopped(alias))
            } else {
                f.native.frameState = 1
                val frame = f.coordinator.scanFrame(alias, byteArrayOf(1))
                assertTrue(frame.isFailure)
                assertEquals(VaultFailureCode.STORAGE, (frame.exceptionOrNull() as VaultFailure).code)
            }
            f.scheduler.drain()
        }
    }

    @Test fun refusedMailboxFailureStillReportsOneStorageErrorOnClose() {
        val f = Fixture()
        val capture = CameraAdmission(1, 2, "cc".repeat(32), 1, CameraPurpose.UNIFIED)
        val stop = ScanCaptureRecord(ScanCaptureSource(1, f.id, capture.handle, 1, capture), object : ScanCaptureResources {
            override fun stop(record: ScanCaptureRecord) {}
            override fun releasePresentation(record: ScanCaptureRecord) {}
        }).also { it.fence {} }
        val packet = ByteBuffer.allocate(48).putInt(0).put(f.native.scan).putInt(1).putInt(1)
            .putInt(3).array()
        f.native.adopted(ready = true)
        UnifiedRoundAdoption.consume(packet).use { first ->
            val adopted = f.coordinator.adoptUnifiedRound(f.id, first, stop, true).getOrThrow()
            stop.close {}
            stop.observeConcealed(stop.source); stop.observeEndpointRetired(stop.source); stop.observeUnbound(stop.source)
            stop.observeCameraClosed(stop.source); stop.observeChannelRetired(stop.source); stop.observeCaptureUseClosed(stop.source)
            val key = stop.selectedBinding!!
            assertTrue(stop.selectedMailbox!!.failure(key, "error", VaultFailureCode.CANCELLED))
            f.native.stoppedStatus = 9
            assertFalse(f.coordinator.cameraStopped(adopted.handle))
            f.scheduler.drain()
            assertTrue(f.coordinator.hasCleanupFault)
            assertFalse(f.coordinator.hasOwner)
            val event = f.events.single()
            assertEquals("error", event["phase"])
            assertEquals(mapOf("code" to "storage"), event["result"])
        }
    }

    @Test fun stoppedStorageFailurePublishesOneErrorEventForItsClose() {
        val f = Fixture()
        val alias = f.coordinator.startRound(f.id).getOrThrow().handle
        assertTrue(f.coordinator.scanFrame(alias, byteArrayOf(1)).getOrThrow().complete)
        f.native.stoppedStatus = 9
        assertFalse(f.coordinator.cameraStopped(alias))
        f.scheduler.drain()
        assertTrue(f.coordinator.hasCleanupFault)
        assertFalse(f.coordinator.hasOwner)
        val event = f.events.single()
        assertEquals("error", event["phase"])
        assertEquals(mapOf("code" to "storage"), event["result"])
    }

    @Test fun `native progress and physical stop publish the events that advance Flutter`() {
        val f = Fixture()
        val alias = f.coordinator.startRound(f.id).getOrThrow().handle
        f.native.frameState = 1
        assertFalse(f.coordinator.scanFrame(alias, byteArrayOf(1)).getOrThrow().complete)
        f.scheduler.drain()
        assertEquals("scanProgress", f.events.single()["phase"])
        assertEquals(0, f.protected.reads)
        f.native.frameState = 3
        assertTrue(f.coordinator.scanFrame(alias, byteArrayOf(2)).getOrThrow().complete)
        f.scheduler.drain()
        assertEquals(1, f.events.size)
        assertTrue(f.coordinator.cameraStopped(alias))
        assertFalse(f.coordinator.cameraStopped(alias))
        f.scheduler.drain()
        assertEquals(1, f.events.count { it["phase"] == "scanReady" })
        assertEquals("scanReady", f.events.last()["phase"])
        val result = f.events.last()["result"] as Map<*, *>
        assertEquals(alias, result["handle"])
        assertEquals(f.id, f.events.last()["id"])
        assertEquals(0, f.protected.reads)
    }

    @Test fun `cancelled stage and replacement alias discard queued progress and ready`() {
        for (ready in listOf(false, true)) {
            val f = Fixture(); f.response(); f.events.clear()
            val stale = f.coordinator.startRound(f.id).getOrThrow().handle
            f.native.frameState = if (ready) 3 else 1
            f.coordinator.scanFrame(stale, byteArrayOf(1)).getOrThrow()
            if (ready) assertTrue(f.coordinator.cameraStopped(stale))
            val delayedEvent = f.scheduler.mains.removeFirst()
            f.coordinator.cancelRoundScan(f.id, stale) {}
            f.scheduler.drain()
            val replacement = f.coordinator.startRound(f.id).getOrThrow().handle
            assertNotEquals(stale, replacement)
            f.scheduler.mains.addLast(delayedEvent)
            f.scheduler.drain()
            assertTrue(f.events.isEmpty())
            assertTrue(f.coordinator.ownsCamera(replacement))
            assertEquals(1, f.protected.reads)
        }
    }

    @Test fun `replacement logical owner discards the old queued scan events`() {
        val f = Fixture()
        val stale = f.coordinator.startRound(f.id).getOrThrow().handle
        f.native.frameState = 1
        f.coordinator.scanFrame(stale, byteArrayOf(1)).getOrThrow()
        f.coordinator.terminateRound(f.id) {}
        val replacementId = "cd".repeat(32)
        assertTrue(f.coordinator.startRound(replacementId).isFailure)
        f.scheduler.drain()
        f.coordinator.startRound(replacementId).getOrThrow()
        f.scheduler.drain()
        assertTrue(f.events.none { it["phase"] in setOf("scanProgress", "scanReady") })
        assertTrue(f.coordinator.ownsRound(replacementId))
        assertEquals(0, f.protected.reads)
    }

    @Test fun `canonical local round refusals stay typed without protected access`() {
        for ((status, expected) in mapOf(
            1 to VaultFailureCode.INVALID_INPUT, 3 to VaultFailureCode.BINDING_MISMATCH,
            8 to VaultFailureCode.SIGNING_FAILED, 11 to VaultFailureCode.NETWORK_MISMATCH,
            23 to VaultFailureCode.UNSUPPORTED_VERSION,
            35 to VaultFailureCode.RETIRED_REQUEST,
            26 to VaultFailureCode.ROUND_CONTINUATION_UNAVAILABLE,
            27 to VaultFailureCode.EXTERNAL_SAPLING_RECIPIENT,
            28 to VaultFailureCode.ORCHARD_INFLOW,
            29 to VaultFailureCode.SAPLING_NEW_FUNDS,
            31 to VaultFailureCode.EXPIRY_OUT_OF_RANGE,
            30 to VaultFailureCode.MIXED_PURPOSE,
        )) {
            val f = Fixture()
            val alias = f.coordinator.startRound(f.id).getOrThrow().handle
            f.native.framePacketOverride = ByteBuffer.allocate(48).putInt(status).array()
            val result = f.coordinator.scanFrame(alias, byteArrayOf(1))
            assertEquals(VaultFailureCode.NATIVE, (result.exceptionOrNull() as VaultFailure).code)
            assertEquals(status.toLong(), (result.exceptionOrNull() as VaultFailure).nativeStatus)
            assertTrue(f.native.returnedScanPacket!!.all { it == 0.toByte() })
            f.scheduler.drain()
            assertEquals(mapOf("nativeStatus" to status.toLong()), f.events.single()["result"])
            var cleaned: Result<SigningScanCancelOutcome>? = null
            f.coordinator.cancelRoundScan(f.id, alias) { cleaned = it }
            f.scheduler.drain()
            assertTrue(cleaned!!.isSuccess)
            assertEquals(1, f.native.cancellations)
            assertEquals(0, f.protected.reads + f.native.approvals + f.native.displays)
            assertFalse(f.coordinator.hasOwner)
        }
    }

    @Test fun `round progress token mismatch and truncated refusals keep native failure and cleanup`() {
        val wrongToken = ByteBuffer.allocate(48).putInt(0).put(ByteArray(32) { 9 })
            .putInt(1).putInt(1).putInt(3).array()
        val malformed = listOf(wrongToken) + listOf(1, 3, 8, 11).map {
            ByteBuffer.allocate(48).putInt(it).array().copyOf(55)
        }
        for (packet in malformed) {
            val f = Fixture()
            val alias = f.coordinator.startRound(f.id).getOrThrow().handle
            f.native.framePacketOverride = packet
            val result = f.coordinator.scanFrame(alias, byteArrayOf(1))
            assertEquals(VaultFailureCode.NATIVE, (result.exceptionOrNull() as VaultFailure).code)
            assertTrue(f.native.returnedScanPacket!!.all { it == 0.toByte() })
            var cleaned: Result<SigningScanCancelOutcome>? = null
            f.coordinator.cancelRoundScan(f.id, alias) { cleaned = it }
            f.scheduler.drain()
            assertTrue(cleaned!!.isSuccess)
            assertEquals(1, f.native.cancellations)
            assertEquals(0, f.protected.reads + f.native.approvals + f.native.displays)
            assertFalse(f.coordinator.hasOwner)
        }
    }

    @Test fun `rejected staged frames publish actionable errors and preserve the predecessor`() {
        for ((status, code) in listOf(
            1 to "invalid_input", 3 to "binding_mismatch", 8 to "signing_failed", 11 to "network_mismatch",
            13 to "resource_limit",
            19 to "unsupported_address",
            20 to "consensus_branch_expiry",
            23 to "unsupported_version",
            35 to "retired_request",
        )) {
            val f = Fixture(); f.response(); f.events.clear()
            val alias = f.coordinator.startRound(f.id).getOrThrow().handle
            f.native.frameStatusOverride = status
            assertTrue(f.coordinator.scanFrame(alias, byteArrayOf(1)).isFailure)
            f.scheduler.drain()
            assertEquals("error", f.events.single()["phase"])
            assertEquals(mapOf("nativeStatus" to status.toLong()), f.events.single()["result"])
            f.coordinator.cancelRoundScan(f.id, alias) {}; f.scheduler.drain()
            assertTrue(f.coordinator.redisplayRound(f.id).isSuccess)
            assertEquals(1, f.protected.reads)
            assertEquals(0, f.native.terminals)
        }
    }

    @Test fun rejectedReviewErasesTheActualHandleBorrowedByNative() {
        for (reason in listOf("truncated review", "native failure", "wrong operation")) {
            val f = Fixture()
            if (reason == "wrong operation") {
                f.response()
                f.native.nativeId = "fe".repeat(32)
            }
            val alias = f.capture()
            when (reason) {
                "truncated review" -> f.native.shortReviewPacket = true
                "native failure" -> f.native.reviewDelay = { throw VaultFailure(VaultFailureCode.NATIVE) }
            }
            var reply: Result<Map<String, Any?>>? = null
            f.coordinator.acknowledgeRoundHidden(f.id, alias) { reply = it }
            f.scheduler.drain()
            assertEquals(reason, VaultFailureCode.NATIVE, (reply!!.exceptionOrNull() as VaultFailure).code)
            assertTrue(reason, f.native.hiddenPacket!!.all { it == 0.toByte() })
            assertTrue(reason, f.native.reviewHandle!!.all { it == 0.toByte() })
        }
    }

    @Test fun roundObservationReadsOnlyTheBoundReviewAndErasesBorrowedCopies() {
        val f = Fixture()
        assertNull(f.coordinator.roundObservationForTest())
        f.reviewed()
        assertTrue(checkNotNull(f.coordinator.roundObservationForTest()).reviewPresent)
        assertEquals(f.native.nativeId, f.coordinator.roundReviewForTest(f.native)["operation_id"])
        assertArrayEquals(f.native.review, f.native.reviewArguments.last())
        assertTrue(f.native.reviewHandle!!.all { it == 0.toByte() })

        f.native.reviewPacketOverride = ByteBuffer.allocate(69).putInt(0)
            .put(f.native.review).put(ByteArray(32)).put(1.toByte()).array()
        assertThrows(IllegalStateException::class.java) { f.coordinator.roundReviewForTest(f.native) }
        assertTrue(f.native.reviewHandle!!.all { it == 0.toByte() })
        assertTrue(f.native.returnedReviewPacket!!.all { it == 0.toByte() })
    }

    @Test fun transferredHandlesLiveUntilTheirRespectiveOwnersRetire() {
        val f = Fixture()
        val review = f.reviewed()
        // The prepared snapshot borrowed only a candidate. Committed review
        // authority is a separate token returned by commit, used below.
        assertTrue(f.native.reviewHandle!!.all { it == 0.toByte() })
        f.finish(f.id, review["reviewId"] as String, review["binding"] as String) { it.getOrThrow() }
        assertArrayEquals(f.native.review, f.native.approvalArguments.single().first)
        assertTrue(f.native.reviewHandle!!.all { it == 0.toByte() })
        assertTrue(f.protected.observedLease!!.all { it == 0.toByte() })
        assertTrue(f.protected.returnedPair!!.all { it == 0.toByte() })
        f.coordinator.terminateRound(f.id) {}
        f.scheduler.drain()
        assertFalse(f.coordinator.hasOwner)
    }

    @Test fun replayMismatchErasesThePacketAndKeepsTheRetainedResponse() {
        val f = Fixture()
        f.response()
        f.native.outcome = 2
        val alias = f.capture()
        val original = f.native.pair[63]
        f.native.pair[63] = 9
        var reply: Result<Map<String, Any?>>? = null
        f.coordinator.acknowledgeRoundHidden(f.id, alias) { reply = it }
        f.scheduler.drain()
        assertEquals(VaultFailureCode.NATIVE, (reply!!.exceptionOrNull() as VaultFailure).code)
        assertTrue(f.native.hiddenPacket!!.all { it == 0.toByte() })
        f.native.pair[63] = original
        assertTrue(f.coordinator.redisplayRound(f.id).isSuccess)
        assertEquals(1, f.protected.reads)
    }

    @Test fun eachHalfOfTheResponsePairRequiresANonzeroByte() {
        for (missing in listOf(0, 1, null)) {
            val f = Fixture()
            val review = f.reviewed()
            f.native.pair.fill(0)
            if (missing != 0) f.native.pair[31] = 1
            if (missing != 1) f.native.pair[32] = 1
            var reply: Result<Map<String, Any?>>? = null
            f.finish(f.id, review["reviewId"] as String, review["binding"] as String) { reply = it }
            f.scheduler.drain()
            if (missing == null) assertTrue(reply!!.isSuccess)
            else assertEquals(VaultFailureCode.NATIVE, (reply!!.exceptionOrNull() as VaultFailure).code)
            assertTrue(f.protected.observedLease!!.all { it == 0.toByte() })
        }
    }

    @Test fun `physical stop and hidden result precede keyless review`() {
        val f = Fixture()
        val alias = f.coordinator.startRound(f.id).getOrThrow().handle
        var result: Result<Map<String, Any?>>? = null
        f.coordinator.acknowledgeRoundHidden(f.id, alias) { result = it }
        assertTrue(result!!.isFailure)
        assertEquals(0, f.protected.reads)
    }

    @Test fun `metadata finish is lazy and permits the maximum response cycle`() {
        val f = Fixture()
        f.native.responseCount = ResponseLimits.maximumFrames
        f.native.responseRepair = 279
        f.native.memberCount = ResponseLimits.maximumMembers
        f.native.responseSide = 117
        val response = f.response()
        assertEquals(ResponseLimits.maximumFrames, response["frameCount"])
        assertFalse(response.containsKey("frames"))
        assertEquals(0, f.native.frameCalls)
        val display = response["displayId"] as String
        // Slots 219 to 497 are the primary playback's repair tail.
        for (index in listOf(0, 15, 218, 219, 497)) {
            val modules = f.frame(display, index)!!
            assertEquals(117 * 117, modules.size)
            assertEquals(0x31.toByte(), modules[0])
            assertTrue(f.native.lastPacket!!.all { it == 0.toByte() })
        }
        assertEquals(5, f.native.frameCalls)
        assertEquals(1, f.protected.reads)
    }

    @Test fun `round-only frame edges preserve one approval and exact display ownership`() {
        // The primary playback's repair tail follows the cycles; one frame has none.
        for ((count, repair) in listOf(1 to 0, 12 to 500, 13 to 498, 96 to 406)) {
            val f = Fixture()
            f.native.responseCount = count
            f.native.responseRepair = repair
            val response = f.response()
            val display = response["displayId"] as String
            val coarseCount = (response["coarserFrameCounts"] as List<*>).sumOf { it as Int }
            assertEquals(repair, response["repairFrameCount"])
            assertNotNull(f.frame(display, count - 1))
            if (repair > 0) assertNotNull(f.frame(display, count + coarseCount + repair - 1))
            val calls = if (repair > 0) 2 else 1
            assertEquals(calls, f.native.frameCalls)
            assertTrue(f.conceal(display))
            val redisplay = f.coordinator.redisplayRound(f.id).getOrThrow()["displayId"] as String
            assertNotEquals(display, redisplay)
            assertNull(f.frame(display, 0))
            assertNotNull(f.frame(redisplay, count - 1))
            assertEquals(calls + 1, f.native.frameCalls)
            assertEquals(1, f.protected.reads)
            assertEquals(1, f.native.approvals)
        }
    }

    @Test fun `final metadata must match review`() {
        for ((changedCount, changedMembers) in listOf(31 to 40, 33 to 40, 32 to 39, 32 to 41)) {
            val f = Fixture()
            f.native.memberCount = 40
            f.native.responseCount = 32
            val review = f.reviewed()
            f.native.responseCount = changedCount
            f.native.memberCount = changedMembers
            var result: Result<Map<String, Any?>>? = null
            f.finish(f.id, review["reviewId"] as String, review["binding"] as String) { result = it }
            f.scheduler.drain()
            assertEquals(VaultFailureCode.NATIVE, (result!!.exceptionOrNull() as VaultFailure).code)
            assertEquals(0, f.native.frameCalls)
        }
    }

    @Test fun `frame packet corruption never delivers modules and exact native arguments are retained`() {
        for (fault in listOf("valid", "truncated", "oversized")) {
            val f = Fixture()
            f.native.responseSide = 117
            val packet = ByteBuffer.allocate(16 + 117 * 117).putInt(0).putInt(0).putInt(1).putInt(117)
                .put(ByteArray(117 * 117) { 0x31 }).array()
            f.native.responsePacketOverride = when (fault) {
                "truncated" -> packet.copyOf(packet.size - 1)
                "oversized" -> packet + byteArrayOf(0x31)
                else -> packet
            }
            val display = f.response()["displayId"] as String
            var delivered: ByteArray? = null
            var successes = 0
            val failures = mutableListOf<String>()
            f.requestFrame(display, 0) { reply ->
                deliverRoundResponseFrame(f.id, display, reply, object : io.flutter.plugin.common.MethodChannel.Result {
                    override fun success(result: Any?) {
                        successes++
                        val value = result as Map<*, *>
                        assertEquals(setOf("version", "id", "displayId", "index", "count", "size", "modules"), value.keys)
                        assertEquals(f.id, value["id"]); assertEquals(display, value["displayId"])
                        assertEquals(0, value["index"]); assertEquals(1, value["count"])
                        assertEquals(117, value["size"])
                        delivered = value["modules"] as ByteArray
                        assertTrue(delivered!!.all { it == 0x31.toByte() })
                    }
                    override fun error(code: String, message: String?, details: Any?) { failures += code }
                    override fun notImplemented() = fail("Unexpected frame method")
                })
            }
            f.scheduler.drain()
            assertEquals(fault, if (fault == "valid") 1 else 0, successes)
            assertEquals(fault, if (fault == "valid") emptyList<String>() else listOf("vault_native"), failures)
            assertTrue(f.native.lastPacket!!.all { it == 0.toByte() })
            if (fault == "valid") assertTrue(delivered!!.all { it == 0.toByte() }) else assertNull(delivered)
            val (nativeDisplay, acknowledgement, index) = f.native.responseFrameArguments.single()
            assertArrayEquals(f.native.pair.copyOfRange(0, 32), nativeDisplay)
            assertArrayEquals(f.native.pair.copyOfRange(32, 64), acknowledgement)
            assertEquals(0, index)
            assertEquals(1, f.native.approvals); assertEquals(1, f.protected.reads)
            f.coordinator.terminateRound(f.id) {}; f.scheduler.drain()
            assertArrayEquals(f.native.terminal, f.native.cancelledRounds.single())
            assertTrue(f.native.cancelledScans.isEmpty())
            assertFalse(f.coordinator.hasOwner); assertFalse(f.coordinator.hasCleanupFault)
        }
    }

    @Test fun `thirty two frame packets settle without leaking a child`() {
        val f = Fixture()
        f.native.memberCount = 40
        f.native.responseCount = 32
        f.native.responseSide = 117
        val display = f.response()["displayId"] as String
        assertNotNull(f.frame(display, 31))
        f.owner.close()
        assertFalse(f.gate.hasForeignOwner(null))
        f.gate.reserveOwner().close()
    }

    @Test fun `metadata must agree with projected bytes count and request digest`() {
        for (mismatch in listOf("bytes", "count", "requestDigest")) {
            val f = Fixture()
            val review = f.reviewed()
            when (mismatch) {
                "bytes" -> f.native.canonicalBytes++
                "count" -> f.native.responseCount++
                "requestDigest" -> f.native.responseRequestDigest = "55".repeat(32)
            }
            var response: Result<Map<String, Any?>>? = null
            f.finish(f.id, review["reviewId"] as String, review["binding"] as String) { response = it }
            f.scheduler.drain()
            assertEquals(VaultFailureCode.NATIVE, (response!!.exceptionOrNull() as VaultFailure).code)
            assertEquals(0, f.native.frameCalls)
        }
    }

    @Test fun `pin cancellation restores exact canonical review for same binding retry`() {
        val f = Fixture()
        val review = f.reviewed()
        f.protected.failure = VaultFailureCode.CANCELLED
        var cancelled: Result<Map<String, Any?>>? = null

        f.finish(f.id, review["reviewId"] as String, review["binding"] as String) {
            cancelled = it
        }
        f.scheduler.drain()

        assertEquals(VaultFailureCode.CANCELLED, (cancelled!!.exceptionOrNull() as VaultFailure).code)
        assertTrue(f.coordinator.hasOwner)
        assertEquals(0, f.native.terminals)
        assertEquals(1, f.native.rollbacks)

        f.protected.failure = null
        var retried: Result<Map<String, Any?>>? = null
        f.finish(f.id, review["reviewId"] as String, review["binding"] as String) {
            retried = it
        }

        assertTrue(retried!!.isSuccess)
        assertEquals(2, f.native.approvals)
        assertEquals(2, f.protected.reads)
        assertEquals(0, f.native.terminals)
        assertEquals(1, f.native.rollbacks)
    }

    @Test fun `real background during pin cancellation still retires canonical round`() {
        val f = Fixture()
        val review = f.reviewed()
        f.protected.failure = VaultFailureCode.CANCELLED
        f.foreground = false
        f.coordinator.interrupt()
        f.scheduler.drain()
        var cancelled: Result<Map<String, Any?>>? = null

        f.finish(f.id, review["reviewId"] as String, review["binding"] as String) {
            cancelled = it
        }
        f.scheduler.drain()

        assertEquals(VaultFailureCode.CANCELLED, (cancelled!!.exceptionOrNull() as VaultFailure).code)
        assertFalse(f.coordinator.hasOwner)
        assertEquals(1, f.native.terminals)
        assertEquals(0, f.native.rollbacks)
    }

    @Test fun `frame work remains serialized until actual Main delivery and erasure`() {
        val f = Fixture()
        val display = f.response()["displayId"] as String
        val observed = checkNotNull(f.coordinator.roundObservationForTest())
        assertEquals(f.id, observed.id)
        assertEquals(display, observed.displayId)
        assertEquals(f.native.responseCount, observed.frameCount)
        assertFalse(observed.frameRunning)
        var borrowed: ByteArray? = null
        var hidden: Boolean? = null
        f.requestFrame(display, 0) { reply ->
            assertTrue(checkNotNull(f.coordinator.roundObservationForTest()).frameRunning)
            borrowed = reply.getOrThrow().modules
            assertTrue(borrowed!!.any { it != 0.toByte() })
            f.coordinator.concealRound(f.id, display) { hidden = it.getOrThrow() }
            assertTrue(f.coordinator.redisplayRound(f.id).isFailure)
        }
        var second: Result<RoundResponseFrame>? = null
        f.requestFrame(display, 0) { second = it }
        assertEquals(VaultFailureCode.BUSY, (second!!.exceptionOrNull() as VaultFailure).code)
        assertEquals(0, f.native.frameCalls)
        f.scheduler.workers.removeFirst()()
        assertEquals(1, f.native.frameCalls)
        assertNull(borrowed)
        assertTrue(f.native.lastPacket!!.any { it != 0.toByte() })
        f.scheduler.mains.removeFirst()()
        assertEquals(true, hidden)
        val concealed = checkNotNull(f.coordinator.roundObservationForTest())
        assertFalse(concealed.frameRunning)
        assertNull(concealed.displayId)
        assertTrue(borrowed!!.all { it == 0.toByte() })
        assertTrue(f.native.lastPacket!!.all { it == 0.toByte() })
        assertTrue(f.coordinator.redisplayRound(f.id).isSuccess)
    }

    @Test fun `a close requested during a replacement ends the whole round`() {
        val f = Fixture(); f.response(); f.native.outcome = 3
        f.native.nativeId = "99".repeat(32)
        val alias = f.capture()
        var next: Result<Map<String, Any?>>? = null; var closed: Boolean? = null
        f.coordinator.acknowledgeRoundHidden(f.id, alias) { next = it }
        f.coordinator.terminateRound(f.id) { closed = it.getOrThrow() }
        f.scheduler.drain()
        assertTrue(closed!!)
        assertEquals(VaultFailureCode.CANCELLED, (next!!.exceptionOrNull() as VaultFailure).code)
        assertFalse(f.coordinator.hasOwner)
        assertEquals(1, f.native.terminals)
        assertEquals(1, f.native.approvals); assertEquals(1, f.protected.reads)
    }

    @Test fun `a hide whose cleanup failed reports storage and still shows nothing`() {
        val f = Fixture()
        val display = f.response()["displayId"] as String
        f.native.holdHide = true
        var hidden: Result<Boolean>? = null
        f.coordinator.concealRound(f.id, display) { hidden = it }
        f.native.releaseHide(LifecycleReply.STORAGE)
        assertEquals(VaultFailureCode.STORAGE, (hidden!!.exceptionOrNull() as VaultFailure).code)
        assertNull(f.frame(display, 0))
    }

    @Test fun `a hide is answered only when Rust answers and its delay is only a notice`() {
        val f = Fixture()
        val display = f.response()["displayId"] as String
        f.native.holdHide = true
        var hidden: Boolean? = null
        f.coordinator.concealRound(f.id, display) { hidden = it.getOrThrow() }
        assertNull(f.frame(display, 0))
        assertNull(hidden)
        f.events.clear()
        f.coordinator.reportDelayedCleanup()
        assertEquals(mapOf("version" to 1, "kind" to "sharedSpend", "id" to f.id, "phase" to "cleanupDelayed",
            "result" to emptyMap<String, Any?>()), f.events.single())
        assertNull(hidden)
        assertTrue(f.coordinator.hasOwner); assertFalse(f.coordinator.hasCleanupFault)
        f.native.releaseHide()
        assertEquals(true, hidden)
        assertTrue(f.coordinator.redisplayRound(f.id).isSuccess)
    }

    @Test fun `a close that Rust keeps pending blocks every new scan until it settles`() {
        val f = Fixture()
        f.response(); f.events.clear()
        f.native.terminalStatus = 4
        val closed = mutableListOf<Result<Boolean>>()
        repeat(2) { f.coordinator.terminateRound(f.id) { closed += it } }
        f.scheduler.drain(); f.scheduler.advance(120_000)
        assertTrue(closed.isEmpty()); assertTrue(f.events.isEmpty())
        assertTrue(f.coordinator.hasOwner); assertFalse(f.coordinator.hasCleanupFault)
        assertEquals(VaultFailureCode.BUSY, (f.coordinator.startRound("cd".repeat(32)).exceptionOrNull() as VaultFailure).code)
        assertTrue(f.coordinator.redisplayRound(f.id).isFailure)
        f.native.terminalStatus = 0
        f.scheduler.advance(20)
        assertEquals(listOf(true, true), closed.map { it.getOrThrow() })
        assertEquals("revoked", f.events.single()["phase"])
        assertTrue(f.coordinator.startRound("cd".repeat(32)).isSuccess)
    }

    @Test fun `background and explicit retirement reject late frame delivery`() {
        for (background in listOf(true, false)) {
            val f = Fixture()
            val display = f.response()["displayId"] as String
            var frame: Result<RoundResponseFrame>? = null
            f.requestFrame(display, 0) { frame = it }
            f.scheduler.workers.removeFirst()()
            if (background) { f.foreground = false; f.coordinator.interrupt() } else f.coordinator.terminateRound(f.id) {}
            f.scheduler.mains.removeFirst()()
            assertTrue(frame!!.isFailure)
            assertTrue(f.native.lastPacket!!.all { it == 0.toByte() })
        }
    }

    @Test fun `destroyed original gate owner stays held through frame error and native cleanup`() {
        for (abandon in listOf(false, true)) {
            val f = Fixture()
            f.native.responseCount = 32
            f.native.memberCount = 40
            val display = f.response()["displayId"] as String
            f.native.terminalStatus = 4
            var errors = 0
            f.requestFrame(display, 31) { outcome ->
                deliverRoundResponseFrame(f.id, display, outcome, object : io.flutter.plugin.common.MethodChannel.Result {
                    override fun success(result: Any?) = fail("destroyed owner published a frame")
                    override fun error(code: String, message: String?, details: Any?) {
                        errors++
                        assertEquals("vault_cancelled", code)
                        assertTrue(f.gate.hasForeignOwner(null))
                        assertTrue(f.native.lastPacket!!.all { it == 0.toByte() })
                        assertEquals(0, f.native.terminals)
                    }
                    override fun notImplemented() = fail("unexpected fallback")
                })
            }
            f.coordinator.interrupt()
            if (abandon) f.owner.abandon() else f.owner.close()
            val blockedCode = if (abandon) VaultFailureCode.STORAGE else VaultFailureCode.BUSY
            fun blocked() {
                val failure = runCatching { f.gate.reserveOwner() }.exceptionOrNull() as VaultFailure
                assertEquals(blockedCode, failure.code)
            }
            assertTrue(f.gate.hasForeignOwner(null))
            blocked()
            f.scheduler.workers.removeFirst()()
            assertEquals(0, errors)
            assertTrue(f.gate.hasForeignOwner(null))
            f.scheduler.mains.removeFirst()()
            assertEquals(0, errors)
            f.scheduler.mains.removeFirst()()
            assertEquals(1, errors)
            assertTrue(f.gate.hasForeignOwner(null))
            assertTrue(f.coordinator.hasOwner)
            blocked()
            f.native.terminalStatus = 0
            f.scheduler.advance(20)
            assertFalse(f.gate.hasForeignOwner(null))
            assertFalse(f.coordinator.hasOwner)
            if (abandon) blocked() else f.gate.reserveOwner().close()
        }
    }

    @Test fun `teardown inside codec success cannot release child before matrix and cleanup drain`() {
        val f = Fixture()
        f.native.responseCount = 32
        f.native.memberCount = 40
        val display = f.response()["displayId"] as String
        f.native.terminalStatus = 4
        var borrowed: ByteArray? = null
        f.requestFrame(display, 31) { outcome ->
            deliverRoundResponseFrame(f.id, display, outcome, object : io.flutter.plugin.common.MethodChannel.Result {
                override fun success(result: Any?) {
                    borrowed = (result as Map<*, *>)["modules"] as ByteArray
                    f.coordinator.interrupt()
                    f.owner.close()
                    assertTrue(borrowed!!.any { it != 0.toByte() })
                    assertTrue(f.gate.hasForeignOwner(null))
                    assertEquals(0, f.native.terminals)
                }
                override fun error(code: String, message: String?, details: Any?) = fail(code)
                override fun notImplemented() = fail("unexpected fallback")
            })
        }
        f.scheduler.workers.removeFirst()()
        f.scheduler.mains.removeFirst()()
        assertTrue(borrowed!!.all { it == 0.toByte() })
        assertTrue(f.native.lastPacket!!.all { it == 0.toByte() })
        assertTrue(f.gate.hasForeignOwner(null))
        val failure = runCatching { f.gate.reserveOwner() }.exceptionOrNull() as VaultFailure
        assertEquals(VaultFailureCode.BUSY, failure.code)
        f.native.terminalStatus = 0
        f.scheduler.advance(20)
        assertFalse(f.gate.hasForeignOwner(null))
        f.gate.reserveOwner().close()
    }

    @Test fun `stale owner and wrong operation reject without native frame work or child leaks`() {
        for (staleOwner in listOf(false, true)) {
            val f = Fixture()
            val display = f.response()["displayId"] as String
            val use = f.owner.acquireUse()
            if (staleOwner) f.owner.close()
            var outcome: Result<RoundResponseFrame>? = null
            f.coordinator.roundResponseFrame(if (staleOwner) f.id else "cd".repeat(32), display, 0,
                use, { f.owner.isCurrent }) {
                assertTrue(f.gate.hasForeignOwner(null))
                outcome = it
            }
            assertEquals(VaultFailureCode.CANCELLED, (outcome!!.exceptionOrNull() as VaultFailure).code)
            assertEquals(0, f.native.frameCalls)
            f.owner.close()
            assertFalse(f.gate.hasForeignOwner(null))
            f.gate.reserveOwner().close()
        }
    }


    @Test fun `expanded round receive progress remains distinct from generic scans`() {
        for ((unique, expected) in listOf(512 to 180, 512 to 256)) {
            val f = Fixture()
            f.native.frameState = 1
            f.native.uniqueOverride = unique
            f.native.expectedOverride = expected
            val alias = f.coordinator.startRound(f.id).getOrThrow().handle
            assertTrue(f.coordinator.scanFrame(alias, byteArrayOf(1)).isSuccess)
        }
    }

    @Test fun `one approval reads once and Done retains response without native retirement`() {
        val f = Fixture(); val response = f.response()
        assertEquals(1, f.protected.reads)
        assertEquals(1, f.native.approvals)
        val display = response["displayId"] as String
        assertNotNull(f.frame(display, 0))
        assertTrue(f.conceal(display))
        assertNull(f.frame(display, 0))
        assertTrue(f.coordinator.hasOwner)
        assertEquals(0, f.native.terminals)
        val redisplay = f.coordinator.redisplayRound(f.id).getOrThrow()
        assertNotEquals(display, redisplay["displayId"])
        assertEquals(1, f.protected.reads)
    }

    @Test fun `untimed multipart scan stays awake until its rendered hidden handoff`() {
        val f = Fixture()
        f.native.frameState = 1
        val alias = f.coordinator.startRound(f.id).getOrThrow().handle
        f.scheduler.advance(121_000)
        assertTrue(f.awake)
        assertFalse(f.coordinator.scanFrame(alias, byteArrayOf(1)).getOrThrow().complete)
        f.native.frameState = 3
        assertTrue(f.coordinator.scanFrame(alias, byteArrayOf(1)).getOrThrow().complete)
        assertTrue(f.coordinator.cameraStopped(alias))
        assertTrue(f.awake)
        f.coordinator.acknowledgeRoundHidden(f.id, alias) { assertTrue(it.isSuccess) }
        assertFalse(f.awake)
        f.scheduler.drain()
        assertFalse(f.awake)
    }

    @Test fun `scan cancellation and background release keep awake before native drain`() {
        for (background in listOf(false, true)) {
            val f = Fixture()
            val alias = f.coordinator.startRound(f.id).getOrThrow().handle
            f.scheduler.advance(121_000); assertTrue(f.awake)
            if (background) { f.foreground = false; f.coordinator.interrupt() }
            else f.coordinator.cancelRoundScan(f.id, alias) {}
            f.scheduler.mains.removeFirst()()
            assertFalse(f.awake)
            f.scheduler.drain()
        }
    }

    @Test fun `redisplay rejects another request digest or operation without another approval`() {
        for (wrongRound in listOf(true, false)) {
            val f = Fixture(); val old = f.response()
            f.conceal(old["displayId"] as String)
            if (wrongRound) f.native.responseRequestDigest = "34".repeat(32) else f.native.nativeId = "22".repeat(32)
            assertTrue(f.coordinator.redisplayRound(f.id).isFailure)
            assertEquals(1, f.protected.reads)
            assertNull(f.frame(old["displayId"] as String, 0))
        }
    }

    private fun assertInitialApprovalArguments(f: Fixture, review: ByteArray) {
        val approval = f.native.approvalArguments.single()
        assertArrayEquals(review, approval.first)
        assertArrayEquals(f.native.binding, approval.second)
        val protected = f.protected.arguments.single()
        assertEquals(f.id, protected.id)
        assertArrayEquals(ByteArray(32) { 8 }, protected.lease)
    }

    private fun assertTwoIntakes(f: Fixture, original: ByteArray) {
        assertEquals(2, f.native.begins)
        assertEquals(2, f.native.intakeArguments.size)
        assertArrayEquals(original, f.native.intakeArguments[0].first)
        assertArrayEquals(f.native.scan, f.native.intakeArguments[1].first)
        f.native.intakeArguments.forEach { assertArrayEquals(byteArrayOf(1), it.second) }
        for (arguments in listOf(f.native.stoppedArguments, f.native.hiddenArguments)) {
            assertEquals(2, arguments.size)
            assertArrayEquals(original, arguments[0])
            assertArrayEquals(f.native.scan, arguments[1])
        }
    }

    @Test fun `same request replay restores response without approval or protected read`() {
        val f = Fixture(); val old = f.response()
        val originalScan = f.native.scan.copyOf()
        val originalReview = f.native.review.copyOf()
        val originalTerminal = f.native.terminal.copyOf()
        val originalPair = f.native.pair.copyOf()
        f.conceal(old["displayId"] as String)
        f.native.scan.fill(10)
        f.native.outcome = 2
        val adoption = f.coordinator.startRound(f.id).getOrThrow()
        assertTrue(adoption.replacementCandidate)
        assertTrue(f.coordinator.scanFrame(adoption.handle, byteArrayOf(1)).getOrThrow().complete)
        assertTrue(f.coordinator.cameraStopped(adoption.handle))
        var replayResult: Result<Map<String, Any?>>? = null
        f.coordinator.acknowledgeRoundHidden(f.id, adoption.handle) { replayResult = it }
        f.scheduler.drain()
        val replay = replayResult!!.getOrThrow()
        assertEquals("replay", replay["outcome"])
        assertEquals(f.id, replay["ownerId"])

        assertEquals(1, f.protected.reads); assertEquals(1, f.native.approvals)
        assertTwoIntakes(f, originalScan)
        assertArrayEquals(f.native.candidate, f.native.reviewArguments.single())
        assertInitialApprovalArguments(f, originalReview)
        assertEquals(2, f.native.displays)
        assertEquals(2, f.native.redisplayArguments.size)
        f.native.redisplayArguments.forEach { (display, acknowledgement) ->
            assertArrayEquals(originalPair.copyOfRange(0, 32), display)
            assertArrayEquals(originalPair.copyOfRange(32, 64), acknowledgement)
        }
        assertNull(f.frame(old["displayId"] as String, 0))
        assertEquals(0, f.native.frameCalls)
        assertNotNull(f.frame(replay["displayId"] as String, 0))
        val requested = f.native.responseFrameArguments.single()
        assertArrayEquals(originalPair.copyOfRange(0, 32), requested.first)
        assertArrayEquals(originalPair.copyOfRange(32, 64), requested.second)
        assertEquals(0, requested.third)
        f.coordinator.terminateRound(f.id) {}
        f.scheduler.drain()
        assertArrayEquals(f.native.terminal, f.native.cancelledRounds.single())
        assertTrue(f.native.cancelledScans.isEmpty())
    }

    @Test fun `wrong successor and cancelled partial scan preserve original response`() {
        val f = Fixture(); f.response()
        f.scheduler.clock += 5_000
        f.native.hiddenStatus = 3
        val alias = f.capture()
        var failed: Result<Map<String, Any?>>? = null
        f.coordinator.acknowledgeRoundHidden(f.id, alias) { failed = it }; f.scheduler.drain()
        assertTrue(failed!!.isFailure)
        val recovered = f.coordinator.redisplayRound(f.id).getOrThrow()

        val partial = f.coordinator.startRound(f.id).getOrThrow().handle
        f.coordinator.cancelRoundScan(f.id, partial) {}; f.scheduler.drain()
        assertTrue(f.coordinator.redisplayRound(f.id).isSuccess)
        assertEquals(1, f.protected.reads); assertEquals(0, f.native.terminals)
    }

    @Test fun `independent request replaces display and fences old review callbacks`() {
        val f = Fixture(); val old = f.response()
        f.native.outcome = 3; f.native.nativeId = "99".repeat(32)
        val next = f.reviewed()
        assertNotEquals(f.id, next["ownerId"])
        assertNull(f.frame(old["displayId"] as String, 0))
        assertEquals(1, f.protected.reads)
    }

    @Test fun `independent replacement publishes a fresh logical owner`() {
        run {
            val f = Fixture()
            val old = f.response()
            f.conceal(old["displayId"] as String)
                val adoption = f.coordinator.startRound(f.id).getOrThrow()
            assertTrue(adoption.replacementCandidate)

            f.native.outcome = 3
            f.native.nativeId = "99".repeat(32)
            assertTrue(f.coordinator.scanFrame(adoption.handle, byteArrayOf(1)).getOrThrow().complete)
            assertTrue(f.coordinator.cameraStopped(adoption.handle))
            var result: Result<Map<String, Any?>>? = null
            f.coordinator.acknowledgeRoundHidden(f.id, adoption.handle) { result = it }
            f.scheduler.drain()

            val replaced = result!!.getOrThrow()
            assertEquals("replaced", replaced["outcome"])
            assertNotEquals(f.id, replaced["ownerId"])
            assertEquals(1, (replaced["review"] as Map<*, *>)["member_count"])
            assertFalse((replaced["review"] as Map<*, *>).containsKey("round_index"))
        }
    }

    @org.junit.runner.RunWith(org.robolectric.RobolectricTestRunner::class)
    @org.robolectric.annotation.Config(manifest = org.robolectric.annotation.Config.NONE, sdk = [35])
    class ProducerSchemaRefusalTest {
        @Test fun `producer schema refusal preserves the original replacement owner and response`() {
            val f = Fixture()
            val old = f.response()
            f.conceal(old["displayId"] as String)
            val originalNativeId = f.native.nativeId
            val originalBinding = f.native.binding.copyOf()
            val source = IndependentAdapterCaptures.review("ordinary-send")
            val binding = source["review_binding"] as String
            assertNotNull(signingRoundReviewFacts(source))
            val malformed = IndependentAdapterCaptures.review("ordinary-send", id = "wrong_member_schema")
            // Keep c0's schema99 counterexample. The real Rust proof is
            // producer_row_05_payment_schema_booleans; model its prepare refusal here.
            f.native.reviewProjectionOverride = malformed
            f.native.hiddenStatus = 8
            val precedingReads = f.native.reviewArguments.size
            val precedingCommits = f.native.commits
            binding.chunked(2).map { it.toInt(16).toByte() }.toByteArray().copyInto(f.native.binding)
            f.native.nativeId = source["operation_id"] as String
            assertNotEquals(originalNativeId, f.native.nativeId)
                f.native.outcome = 3
            f.native.scan.fill(10)
            f.native.review.fill(12)
            f.native.terminal = ByteArray(32) { 9 }
            val alias = f.capture()
            var result: Result<Map<String, Any?>>? = null
            f.coordinator.acknowledgeRoundHidden(f.id, alias) { result = it }
            f.scheduler.drain()
            assertEquals(precedingReads, f.native.reviewArguments.size)
            assertEquals(precedingCommits, f.native.commits)
            assertEquals(8L, (result!!.exceptionOrNull() as VaultFailure).nativeStatus)
            val forwarded = result!!.getOrNull()
            if (forwarded != null) {
                // SharedRequestController still owns the original id and scan alias
                // when SharedRoundReviewReady decoding fails.
                f.coordinator.cancelRoundScan(f.id, alias) {}
                f.scheduler.drain()
            }
            f.native.nativeId = originalNativeId
            // The fake has one metadata backing store, unlike Rust's distinct
            // candidate and retained-response owners. Restore both original facts.
            originalBinding.copyInto(f.native.binding)
            originalBinding.fill(0)
            val originalOwner = f.coordinator.ownsRound(f.id)
            val originalReplay = f.coordinator.redisplayRound(f.id).isSuccess
            println("review-rejection forwarded=${forwarded != null} originalOwner=$originalOwner originalReplay=$originalReplay hasOwner=${f.coordinator.hasOwner} reads=${f.protected.reads}")
            try {
                assertNull("A native rejection must not forward a replacement review", forwarded)
                assertTrue("A rejected replacement must preserve the caller's original owner", originalOwner)
                assertTrue("A rejected replacement must preserve the exact prior response", originalReplay)
                assertFalse(f.coordinator.hasCleanupFault)
                assertEquals(1, f.protected.reads)
                assertEquals(1, f.native.approvals)
            } finally {
                forwarded?.let {
                    f.coordinator.terminateRound(it["ownerId"] as String) {}
                    f.scheduler.drain()
                }
            }
        }
    }

    @Test fun `native replacement candidate role requires a retained response`() {
        val f = Fixture(); f.native.beginState = 4
        assertTrue(f.coordinator.startRound(f.id).isFailure)
        f.scheduler.drain()
        assertEquals(1, f.native.cancellations)
        assertFalse(f.coordinator.hasOwner)

        val retained = Fixture(); retained.response()
        val adoption = retained.coordinator.startRound(retained.id).getOrThrow()
        assertTrue(adoption.replacementCandidate)
    }

    @Test fun `replacement candidate survives elapsed presentation time after native admission`() {
        val f = Fixture()
        val old = f.response()
        f.conceal(old["displayId"] as String)

        f.native.outcome = 3
        f.native.nativeId = "99".repeat(32)
        f.native.beginDelay = { f.scheduler.clock += 120_001 }
        val alias = f.capture()
        assertTrue(f.scheduler.clock > 120_000)

        var result: Result<Map<String, Any?>>? = null
        f.coordinator.acknowledgeRoundHidden(f.id, alias) { result = it }
        f.scheduler.drain()
        assertEquals("replaced", result!!.getOrThrow()["outcome"])
        assertEquals(0, f.native.terminals)
    }

    @Test fun `cancelled replacement candidate restores the exact retained predecessor after elapsed time`() {
        val f = Fixture()
        val old = f.response()
        f.conceal(old["displayId"] as String)

        f.native.beginDelay = { f.scheduler.clock += 120_001 }
        val adoption = f.coordinator.startRound(f.id).getOrThrow()
        var cancelled = false
        f.coordinator.cancelRoundScan(f.id, adoption.handle) { cancelled = true }
        f.scheduler.drain()

        assertTrue(cancelled)
        assertTrue(f.coordinator.hasOwner)
        assertEquals(0, f.native.terminals)
        assertTrue(f.coordinator.redisplayRound(f.id).isSuccess)
    }

    @Test fun `committed review cancellation closes the new owner without predecessor rollback`() {
        val f = Fixture(); val old = f.response(); f.native.outcome = 3; f.native.nativeId = "99".repeat(32)
        val next = f.reviewed()
        var retained: Boolean? = null
        f.coordinator.cancelRoundReview(next["ownerId"] as String, next["reviewId"] as String) { retained = it.getOrThrow() }
        f.scheduler.drain()
        assertFalse(retained!!)
        assertFalse(f.coordinator.hasOwner)
        assertNull(f.frame(old["displayId"] as String, 0))
        assertTrue(f.coordinator.redisplayRound(f.id).isFailure)
        assertEquals(1, f.protected.reads); assertEquals(1, f.native.terminals)
        f.native.outcome = 1
        assertTrue(f.coordinator.startRound(f.id).isSuccess)
    }

    @Test fun `staging closes old presentation aliases while keeping the native response recoverable`() {
        val f = Fixture(); val old = f.response()
        val alias = f.coordinator.startRound(f.id).getOrThrow().handle
        assertNull(f.frame(old["displayId"] as String, 0))
        assertTrue(f.coordinator.redisplayRound(f.id).isFailure)
        f.coordinator.cancelRoundScan(f.id, alias) {}; f.scheduler.drain()
        assertTrue(f.coordinator.redisplayRound(f.id).isSuccess)
        assertEquals(1, f.protected.reads)
    }

    @Test fun `old hidden acknowledgement cannot promote another stage with the same owner`() {
        val f = Fixture(); val stale = f.capture()
        f.coordinator.cancelRoundScan(f.id, stale) {}; f.scheduler.drain()
        val current = f.capture()
        var rejected: Result<Map<String, Any?>>? = null
        f.coordinator.acknowledgeRoundHidden(f.id, stale) { rejected = it }
        assertTrue(rejected!!.isFailure)
        var accepted: Result<Map<String, Any?>>? = null
        f.coordinator.acknowledgeRoundHidden(f.id, current) { accepted = it }; f.scheduler.drain()
        assertTrue(accepted!!.isSuccess)
        assertEquals(0, f.protected.reads)
    }



    @Test fun `real background drains a preparing successor and all retained authority`() {
        val f = Fixture(); f.response(); f.native.outcome = 3; f.native.nativeId = "99".repeat(32); val alias = f.capture()
        var hidden: Result<Map<String, Any?>>? = null
        f.coordinator.acknowledgeRoundHidden(f.id, alias) { hidden = it }
        f.coordinator.interrupt()
        f.scheduler.drain(); f.scheduler.advance(20)
        assertTrue(hidden!!.isFailure)
        assertFalse(f.coordinator.hasOwner)
        assertTrue(f.native.terminals > 0)
        assertEquals(1, f.protected.reads)
    }
    @Test fun nativeApprovalCannotStartWhileAnInertPreviewStillOwnsPixels() {
        val f = Fixture(); val review = f.reviewed()
        f.presentationClear = false
        var result: Result<Map<String, Any?>>? = null
        f.finish(f.id, review["reviewId"] as String, review["binding"] as String) { result = it }
        assertEquals(VaultFailureCode.BUSY, (result!!.exceptionOrNull() as VaultFailure).code)
        assertEquals(0, f.native.approvals); assertEquals(0, f.protected.reads)
        f.presentationClear = true
        f.finish(f.id, review["reviewId"] as String, review["binding"] as String) { result = it }
        assertTrue(result!!.isSuccess); assertEquals(1, f.native.approvals)
    }

}
