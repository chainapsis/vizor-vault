package com.keplr.vizor.vault

import java.lang.ref.WeakReference

/** Public source identity plus exact native physical admission, never a Dart capability. */
internal data class ScanCaptureSource(
    val rootGeneration: Long, val id: String, val handle: String, val generation: Long,
    val admission: CameraAdmission,
) {
    init {
        require(rootGeneration > 0 && generation > 0 && admission.generation > 0 && admission.token > 0 && admission.viewId >= 0)
        require(unifiedIdentity(id) != null && unifiedIdentity(handle) != null && admission.handle == handle)
    }
}

internal enum class ScanCaptureDebt { STARTUP, WORKER, NATIVE, MAIN, IMAGE }
internal interface ScanCaptureResources {
    fun stop(record: ScanCaptureRecord)
    fun cleanupFailed(record: ScanCaptureRecord) {}
    fun rebindConsumer(record: ScanCaptureRecord, previous: Long, next: Long): Boolean = false
    /** One finalizer after real camera closure and all admitted app work; never a timeout. */
    fun appWorkDrained(record: ScanCaptureRecord) {}
    /** Capture/view/use only; implementations must not close the selected custody owner. */
    fun releasePresentation(record: ScanCaptureRecord)
    /** Transient inactivity turns a lit torch off without publishing its state. */
    fun pauseTorch() {}
    /** Reports the actual torch state once the preview may be presented again. */
    fun republishTorch() {}
}

/**
 * Thin relay between one Rust camera id and the OS resources it admitted.
 * Rust owns close, hidden, purpose and epoch; this record only counts app work
 * debts and stores the receipts native received from Rust/effects. It never
 * decides whether a capture is closed, selected or cancellable.
 */
internal class ScanCaptureRecord(
    val source: ScanCaptureSource,
    resources: ScanCaptureResources,
) : ScanCaptureCloseState {
    private val gate = Any()
    private var resources: ScanCaptureResources? = resources
    private val cameraId get() = source.admission.token
    private val debts = IntArray(ScanCaptureDebt.entries.size)
    private val waiters = mutableListOf<(Result<Unit>) -> Unit>()
    private var stopRequested = false
    private var cleanupFault = false
    private var firstFailure: VaultFailureCode? = null
    private var concealed = false
    private var endpointRetired = false
    private var unbound = false
    private var cameraClosed = false
    private var channelRetired = false
    private var captureUseClosed = false
    private var appDrainNotified = false
    private var appDrainDispatched = false
    private var presentationReleasedReceipt = false
    private var selectedHandle: String? = null
    private var selectionKind: String? = null
    private var selectedEpochValue: Long? = null

    override val closedAndDrained get() = synchronized(gate) { isClosedLocked() }
    override val presentationReleased get() = synchronized(gate) { !cleanupFault && presentationReleasedReceipt }
    val hasCleanupFault get() = synchronized(gate) { cleanupFault }
    val failure get() = synchronized(gate) { firstFailure }
    /** Rust snapshot purpose for this camera id, never the frozen source descriptor. */
    val purpose get() = RustCameraAdapter.leaseFor(cameraId)?.purpose ?: source.admission.purpose
    val currentHandle get() = RustCameraAdapter.leaseFor(cameraId)?.handle
        ?: synchronized(gate) { selectedHandle } ?: source.handle
    val consumerEpoch get() = RustCameraAdapter.leaseFor(cameraId)?.consumerEpoch
        ?: synchronized(gate) { selectedEpochValue ?: source.admission.generation }
    val selectedBinding get() = synchronized(gate) {
        val handle = selectedHandle
        if (handle == null || selectionKind != "request" || cleanupFault) null
        else SelectedScanBinding(
            source.rootGeneration, source.id, handle, source.generation, consumerEpoch,
            cameraId, source.admission.viewId, CameraPurpose.REQUEST_REVIEW,
        )
    }
    val selectedAddressHandle get() = synchronized(gate) {
        selectedHandle.takeIf { selectionKind == "address" }
    }
    val ingressOpen get() = synchronized(gate) { !cleanupFault && !cameraClosed }
    private fun isClosedLocked() = !cleanupFault && cameraClosed && concealed && endpointRetired && unbound &&
        channelRetired && captureUseClosed && appDrainDispatched && debts.all { it == 0 }

    fun rebindSelectedConsumer(expected: SelectedScanBinding): Boolean {
        val owner = synchronized(gate) {
            if (cleanupFault) return false
            if (selectedHandle != expected.handle || selectionKind != "request") return false
            resources
        }
        RustCameraAdapter.selectConsumer(cameraId, expected.handle, expected.consumerEpoch)
        return try { owner?.rebindConsumer(this, expected.consumerEpoch - 1, expected.consumerEpoch) ?: false }
        catch (_: Exception) { failCleanup(); false }
    }

    /** Queued stamps do not retain a capture actor, Activity or custody root. */
    class Debt internal constructor(record: ScanCaptureRecord, private val kind: ScanCaptureDebt,
        private val admittedEpoch: Long) : AutoCloseable {
        private val recordRef = WeakReference(record)
        private var finished = false
        val canRun get(): Boolean {
            val record = recordRef.get() ?: return false
            return synchronized(record.gate) { !finished && record.authorized(admittedEpoch) }
        }
        fun child(kind: ScanCaptureDebt): Debt? {
            val record = recordRef.get() ?: throw VaultFailure(VaultFailureCode.STORAGE)
            return synchronized(record.gate) {
                if (finished || record.cleanupFault || admittedEpoch != record.consumerEpoch) null
                else record.acquire(kind, admittedEpoch)
            }
        }
        /** Promotion and IMAGE admission share the epoch-revocation gate. */
        fun <T : Any> promoteImageActor(reference: WeakReference<T>): Pair<T, Debt>? {
            val record = recordRef.get() ?: return null
            return synchronized(record.gate) {
                if (finished || !record.authorized(admittedEpoch)) return@synchronized null
                val actor = reference.get() ?: return@synchronized null
                actor to record.acquire(ScanCaptureDebt.IMAGE, admittedEpoch)
            }
        }
        fun <T : Any> promoteActor(reference: WeakReference<T>): T? {
            val record = recordRef.get() ?: return null
            return synchronized(record.gate) {
                if (finished || !record.authorized(admittedEpoch)) null else reference.get()
            }
        }
        /** Resolve only the weak exact record, never a current root or successor. */
        fun failCapture() {
            val record = recordRef.get() ?: return
            val live = synchronized(record.gate) { !finished }
            if (live) record.failCleanup()
        }
        override fun close() {
            val record = recordRef.get() ?: throw VaultFailure(VaultFailureCode.STORAGE)
            synchronized(record.gate) {
                if (finished) return
                finished = true
                check(record.debts[kind.ordinal] > 0)
                record.debts[kind.ordinal]--
            }
            record.progress()
        }
    }

    fun admit(kind: ScanCaptureDebt, expectedEpoch: Long): Debt? = synchronized(gate) {
        if (!authorized(expectedEpoch)) null else acquire(kind, expectedEpoch)
    }

    /** Cleanup/startup callbacks can promote only this record's retained resource owner. */
    fun <T : ScanCaptureResources> promoteResources(reference: WeakReference<T>): T? = synchronized(gate) {
        reference.get()?.takeIf { resources === it && !cleanupFault && !presentationReleasedReceipt }
    }
    private fun authorized(expectedEpoch: Long) = !cleanupFault && !cameraClosed &&
        expectedEpoch == (RustCameraAdapter.leaseFor(cameraId)?.consumerEpoch
            ?: selectedEpochValue ?: source.admission.generation)
    private fun acquire(kind: ScanCaptureDebt, admittedEpoch: Long): Debt {
        if (debts[kind.ordinal] == Int.MAX_VALUE) throw VaultFailure(VaultFailureCode.STORAGE)
        debts[kind.ordinal]++
        return Debt(this, kind, admittedEpoch)
    }

    fun fence(completion: () -> Unit) { completion() }

    fun selectRequest(expected: ScanCaptureSource, selectedHandle: String,
        unique: Int = 0, total: Int = 0): SelectedScanBinding = synchronized(gate) {
        check(unique >= 0 && total >= 0)
        checkSource(expected)
        if (selectedHandle == source.handle || unifiedIdentity(selectedHandle) == null ||
            this.selectedHandle != null || cleanupFault) {
            throw VaultFailure(VaultFailureCode.CANCELLED)
        }
        val lease = RustCameraAdapter.leaseFor(cameraId)
        val nextEpoch = (lease?.consumerEpoch ?: source.admission.generation).let {
            if (it == Long.MAX_VALUE) throw VaultFailure(VaultFailureCode.CANCELLED) else it + 1
        }
        this.selectedHandle = selectedHandle; selectionKind = "request"; selectedEpochValue = nextEpoch
        SelectedScanBinding(source.rootGeneration, source.id, selectedHandle, source.generation,
            nextEpoch, cameraId, source.admission.viewId, CameraPurpose.REQUEST_REVIEW)
    }

    fun selectAddress(expected: ScanCaptureSource, selectedHandle: String): Boolean = synchronized(gate) {
        if (expected != source || cleanupFault || !isClosedLocked() || this.selectedHandle != null ||
            unifiedIdentity(selectedHandle) == null || selectedHandle == source.handle) return@synchronized false
        this.selectedHandle = selectedHandle; selectionKind = "address"
        true
    }

    fun acknowledgeSelection(expected: ScanCaptureSource, selectedHandle: String, kind: String = "request"): Boolean = synchronized(gate) {
        if (expected != source || cleanupFault || firstFailure != null || this.selectedHandle != selectedHandle ||
            selectionKind != kind) return@synchronized false
        true
    }

    fun cancelSource(expected: ScanCaptureSource, completion: (Result<Unit>) -> Unit): Boolean {
        val stop: ScanCaptureResources?
        synchronized(gate) {
            if (expected != source || cleanupFault) return false
            stop = requestClose(completion)
        }
        stop(stop)
        progress()
        return true
    }
    fun cancelSelected(expected: SelectedScanBinding, completion: (Result<Unit>) -> Unit) {
        val stop: ScanCaptureResources?
        synchronized(gate) {
            if (cleanupFault || selectedHandle != expected.handle || selectionKind != "request") {
                throw VaultFailure(VaultFailureCode.CANCELLED)
            }
            stop = requestClose(completion)
        }
        stop(stop)
        progress()
    }
    fun cancelSelectedAddress(expected: ScanCaptureSource, handle: String, completion: (Result<Unit>) -> Unit) {
        val stop: ScanCaptureResources?
        synchronized(gate) {
            if (expected != source || cleanupFault || selectionKind != "address" || selectedHandle != handle) {
                throw VaultFailure(VaultFailureCode.CANCELLED)
            }
            stop = requestClose(completion)
        }
        stop(stop)
        progress()
    }
    fun close(completion: (Result<Unit>) -> Unit) {
        val stop = synchronized(gate) { requestClose(completion) }
        stop(stop)
        progress()
    }
    private fun requestClose(completion: (Result<Unit>) -> Unit): ScanCaptureResources? {
        if (waiters.size >= MAX_JOINERS) throw VaultFailure(VaultFailureCode.BUSY)
        waiters.add(completion)
        if (cleanupFault || isClosedLocked()) return null
        if (stopRequested) return null
        stopRequested = true
        return resources
    }
    private fun stop(owner: ScanCaptureResources?) {
        if (owner != null) try { owner.stop(this) } catch (_: Exception) { failCleanup() }
    }

    /** Torch metadata only; never admits frames, custody or a selection. */
    fun pauseTorch() = synchronized(gate) { resources }?.pauseTorch()
    fun republishTorch() = synchronized(gate) { resources }?.republishTorch()

    fun noteFailure(code: VaultFailureCode) = synchronized(gate) { if (firstFailure == null) firstFailure = code }
    fun failCleanup() {
        var notify: ScanCaptureResources? = null
        val owner = synchronized(gate) {
            if (!cleanupFault) notify = resources
            cleanupFault = true
            if (stopRequested) null else { stopRequested = true; resources }
        }
        runCatching { notify?.cleanupFailed(this) }
        stop(owner)
        progress()
    }

    fun observeConcealed(expected: ScanCaptureSource) = observe(expected) { concealed = true }
    fun observeEndpointRetired(expected: ScanCaptureSource) = observe(expected) { endpointRetired = true }
    fun observeUnbound(expected: ScanCaptureSource) = observe(expected) { unbound = true }
    fun observeCameraClosed(expected: ScanCaptureSource) = observe(expected) { cameraClosed = true }
    fun observeChannelRetired(expected: ScanCaptureSource) = observe(expected) { channelRetired = true }
    fun observeCaptureUseClosed(expected: ScanCaptureSource) = observe(expected) { captureUseClosed = true }
    private fun observe(expected: ScanCaptureSource, update: () -> Unit) {
        synchronized(gate) {
            if (expected != source) return
            update()
        }
        progress()
    }

    fun acknowledgeHidden(id: String, handle: String, kind: String): Boolean = synchronized(gate) {
        if (id != source.id || selectedHandle != handle || selectionKind != kind || cleanupFault || !isClosedLocked()) return false
        if (!presentationReleasedReceipt) {
            val owner = resources ?: return false
            try { owner.releasePresentation(this) } catch (_: Exception) { failCleanup(); return false }
            presentationReleasedReceipt = true
            resources = null
        }
        true
    }
    fun acknowledgeCancelledHidden(expected: ScanCaptureSource): Boolean = synchronized(gate) {
        if (expected != source || cleanupFault || !isClosedLocked()) return false
        if (!presentationReleasedReceipt) {
            val owner = resources ?: return false
            try { owner.releasePresentation(this) } catch (_: Exception) { failCleanup(); return false }
            presentationReleasedReceipt = true
            resources = null
        }
        true
    }

    /** Existing direct scan routes carry their own exact hidden acknowledgement. */
    fun acknowledgeDirectHidden(expected: ScanCaptureSource): Boolean = synchronized(gate) {
        val purpose = RustCameraAdapter.leaseFor(cameraId)?.purpose ?: source.admission.purpose
        if (expected != source || purpose == CameraPurpose.UNIFIED || selectedHandle != null ||
            cleanupFault || !isClosedLocked()) return false
        if (!presentationReleasedReceipt) {
            val owner = resources ?: return false
            try { owner.releasePresentation(this) } catch (_: Exception) { failCleanup(); return false }
            presentationReleasedReceipt = true
            resources = null
        }
        true
    }
    private fun checkSource(expected: ScanCaptureSource) {
        if (expected != source || cleanupFault) throw VaultFailure(VaultFailureCode.CANCELLED)
    }
    private fun progress() {
        val actions = mutableListOf<() -> Unit>()
        synchronized(gate) {
            if (cleanupFault) {
                val result = Result.failure<Unit>(VaultFailure(VaultFailureCode.STORAGE))
                waiters.toList().forEach { callback -> actions.add { callback(result) } }
                waiters.clear()
            } else {
                if (cameraClosed && concealed && endpointRetired && unbound && debts.all { it == 0 } && !appDrainNotified) {
                    appDrainNotified = true
                    val owner = resources ?: return@synchronized
                    actions.add {
                        try {
                            owner.appWorkDrained(this)
                            synchronized(gate) { if (!cleanupFault) appDrainDispatched = true }
                            progress()
                        } catch (_: Exception) { failCleanup() }
                    }
                }
                if (isClosedLocked()) {
                    waiters.toList().forEach { callback -> actions.add { callback(Result.success(Unit)) } }
                    waiters.clear()
                }
            }
        }
        actions.forEach { runCatching(it) }
    }
    private companion object { const val MAX_JOINERS = 16 }
}
