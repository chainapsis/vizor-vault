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

/** Read-only preview metadata; never grants frame ingress, custody or a selection ACK. */
internal data class CapturePreviewPresentation(
    val consumerEpoch: Long,
    val ingressOpen: Boolean,
    val pausedBinding: SelectedScanBinding?,
)

/** Native closure authority whose lifetime is independent of the selected signing stage. */
internal class ScanCaptureRecord(
    val source: ScanCaptureSource,
    resources: ScanCaptureResources,
) : ScanCaptureCloseState {
    private enum class Phase { SOURCE_ACTIVE, FENCING, QUIESCENT, SELECTED_PAUSED, SELECTED_ACTIVE, CLOSING, CLOSED, RELEASING, RELEASED }
    private enum class Alias { ACTIVE, CANCEL_CONSUMED, RECONCILED }
    private val gate = Any()
    private var resources: ScanCaptureResources? = resources
    private var phase = Phase.SOURCE_ACTIVE
    private var alias = Alias.ACTIVE
    private var epoch = 1L
    private var selected: String? = null
    private var selection: String? = null
    private var binding: SelectedScanBinding? = null
    private var mailbox: SelectedScanMailbox? = null
    private val debts = IntArray(ScanCaptureDebt.entries.size)
    private val fences = mutableListOf<() -> Unit>()
    private val waiters = mutableListOf<(Result<Unit>) -> Unit>()
    private var stopRequested = false
    private var concealed = false
    private var endpointRetired = false
    private var unbound = false
    private var cameraClosed = false
    private var channelRetired = false
    private var captureUseClosed = false
    private var appDrainNotified = false
    private var appDrainDispatched = false
    private var cleanupFault = false
    private var firstFailure: VaultFailureCode? = null
    override val closedAndDrained get() = synchronized(gate) { !cleanupFault && phase in setOf(Phase.CLOSED, Phase.RELEASING, Phase.RELEASED) }
    override val presentationReleased get() = synchronized(gate) { !cleanupFault && phase == Phase.RELEASED }
    val hasCleanupFault get() = synchronized(gate) { cleanupFault }
    val failure get() = synchronized(gate) { firstFailure }
    val consumerEpoch get() = synchronized(gate) { epoch }
    val selectedBinding get() = synchronized(gate) { binding }
    val selectedMailbox get() = synchronized(gate) { mailbox }
    val selectedAddressHandle get() = synchronized(gate) { selected.takeIf { selection == "address" } }
    val ingressOpen get() = synchronized(gate) { authorized(epoch) }

    val previewPresentation: CapturePreviewPresentation? get() = synchronized(gate) {
        if (cleanupFault || phase !in setOf(Phase.SOURCE_ACTIVE, Phase.FENCING, Phase.QUIESCENT,
                Phase.SELECTED_PAUSED, Phase.SELECTED_ACTIVE)) null
        else CapturePreviewPresentation(epoch, authorized(epoch), binding.takeIf { phase == Phase.SELECTED_PAUSED })
    }

    fun rebindSelectedConsumer(expected: SelectedScanBinding): Boolean {
        val owner = synchronized(gate) {
            if (binding != expected || phase != Phase.SELECTED_PAUSED || cleanupFault) return false
            resources ?: return false
        }
        return try { owner.rebindConsumer(this, expected.consumerEpoch - 1, expected.consumerEpoch) }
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
                if (finished || record.cleanupFault || admittedEpoch != record.epoch || record.phase !in
                    setOf(Phase.SOURCE_ACTIVE, Phase.SELECTED_ACTIVE, Phase.FENCING)) null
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
        reference.get()?.takeIf { resources === it && phase != Phase.RELEASED }
    }
    private fun authorized(expectedEpoch: Long) = !cleanupFault && epoch == expectedEpoch &&
        phase in setOf(Phase.SOURCE_ACTIVE, Phase.SELECTED_ACTIVE)
    private fun acquire(kind: ScanCaptureDebt, admittedEpoch: Long): Debt {
        if (debts[kind.ordinal] == Int.MAX_VALUE) throw VaultFailure(VaultFailureCode.STORAGE)
        debts[kind.ordinal]++
        return Debt(this, kind, admittedEpoch)
    }

    fun fence(completion: () -> Unit) {
        synchronized(gate) {
            if (cleanupFault || phase !in setOf(Phase.SOURCE_ACTIVE, Phase.FENCING, Phase.QUIESCENT)) throw VaultFailure(VaultFailureCode.CANCELLED)
            if (fences.size >= MAX_JOINERS) throw VaultFailure(VaultFailureCode.BUSY)
            if (phase == Phase.SOURCE_ACTIVE) phase = Phase.FENCING
            fences.add(completion)
        }
        progress()
    }

    fun selectRequest(expected: ScanCaptureSource, selectedHandle: String, unique: Int, total: Int,
        lifetime: AndroidQrLifetime, bounds: SelectedScanTransportBounds): SelectedScanBinding = synchronized(gate) {
        checkSource(expected)
        if (phase != Phase.QUIESCENT || alias != Alias.ACTIVE || selected != null || unifiedIdentity(selectedHandle) == null || selectedHandle == source.handle || epoch == Long.MAX_VALUE) {
            throw VaultFailure(VaultFailureCode.CANCELLED)
        }
        val key = SelectedScanBinding(source.rootGeneration, source.id, selectedHandle, source.admission.generation, epoch + 1,
            source.admission.token, source.admission.viewId, CameraPurpose.SHARED_SPEND, bounds)
        val state = SelectedScanMailbox(key, unique, total, lifetime, this, bounds)
        selected = selectedHandle; selection = "request"; epoch++
        binding = key; mailbox = state
        phase = Phase.SELECTED_PAUSED
        key
    }

    fun selectAddress(expected: ScanCaptureSource, selectedHandle: String): Boolean = synchronized(gate) {
        if (expected != source || cleanupFault || phase != Phase.CLOSED || alias != Alias.ACTIVE || selected != null ||
            unifiedIdentity(selectedHandle) == null || selectedHandle == source.handle) return@synchronized false
        selected = selectedHandle; selection = "address"
        true
    }

    /** CAS and selected activation are the same registry decision, never evidence of Dart commit. */
    fun acknowledgeSelection(expected: ScanCaptureSource, selectedHandle: String, kind: String = "request"): Boolean = synchronized(gate) {
        if (expected != source || cleanupFault || selected != selectedHandle || selection != kind ||
            firstFailure != null || alias == Alias.CANCEL_CONSUMED ||
            phase !in setOf(Phase.SELECTED_PAUSED, Phase.SELECTED_ACTIVE, Phase.CLOSED)) return@synchronized false
        alias = Alias.RECONCILED
        if (phase == Phase.SELECTED_PAUSED) phase = Phase.SELECTED_ACTIVE
        true
    }

    /** Lookup, alias CAS and waiter registration happen under one gate. */
    fun cancelSource(expected: ScanCaptureSource, completion: (Result<Unit>) -> Unit): Boolean {
        val stop: ScanCaptureResources?
        synchronized(gate) {
            if (expected != source || alias == Alias.RECONCILED) return false
            alias = Alias.CANCEL_CONSUMED
            stop = requestClose(completion)
        }
        revokePending()
        stop(stop)
        progress()
        return true
    }
    fun cancelSelected(expected: SelectedScanBinding, completion: (Result<Unit>) -> Unit) {
        val stop: ScanCaptureResources?
        synchronized(gate) {
            if (binding != expected) throw VaultFailure(VaultFailureCode.CANCELLED)
            if (alias == Alias.ACTIVE) alias = Alias.CANCEL_CONSUMED
            stop = requestClose(completion)
        }
        revokePending()
        stop(stop)
        progress()
    }
    fun cancelSelectedAddress(expected: ScanCaptureSource, handle: String, completion: (Result<Unit>) -> Unit) {
        val stop: ScanCaptureResources?
        synchronized(gate) {
            if (expected != source || selection != "address" || selected != handle) throw VaultFailure(VaultFailureCode.CANCELLED)
            if (alias == Alias.ACTIVE) alias = Alias.CANCEL_CONSUMED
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
        if (phase in setOf(Phase.CLOSED, Phase.RELEASING, Phase.RELEASED)) return null
        phase = Phase.CLOSING
        fences.clear()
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
    fun revokePending() {
        val key = selectedBinding ?: return
        val reason = failure ?: VaultFailureCode.CANCELLED
        selectedMailbox?.failureIfPending(key, if (reason == VaultFailureCode.CANCELLED) "revoked" else "error", reason)
    }
    fun failCleanup() {
        var notify: ScanCaptureResources? = null
        val owner = synchronized(gate) {
            if (!cleanupFault) notify = resources
            cleanupFault = true; phase = Phase.CLOSING; fences.clear()
            if (stopRequested) null else { stopRequested = true; resources }
        }
        val key = selectedBinding
        if (key != null) selectedMailbox?.failureIfPending(key, "error", VaultFailureCode.STORAGE)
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
            if (expected != source || phase != Phase.CLOSING) return
            update()
        }
        progress()
    }

    fun acknowledgeHidden(id: String, handle: String, kind: String): Boolean {
        val owner: ScanCaptureResources?
        synchronized(gate) {
            if (id != source.id || selected != handle || selection != kind || !closedAndDrained) return false
            if (phase == Phase.RELEASED) return true
            if (phase == Phase.RELEASING) return false
            phase = Phase.RELEASING
            owner = resources
        }
        try { owner?.releasePresentation(this) } catch (_: Exception) { failCleanup(); return false }
        synchronized(gate) {
            if (cleanupFault || phase != Phase.RELEASING) return false
            phase = Phase.RELEASED; resources = null
        }
        binding?.let { mailbox?.retire(it) }
        progress()
        return true
    }
    fun acknowledgeCancelledHidden(expected: ScanCaptureSource): Boolean {
        val owner: ScanCaptureResources?
        synchronized(gate) {
            if (expected != source || alias != Alias.CANCEL_CONSUMED || !closedAndDrained) return false
            if (phase == Phase.RELEASED) return true
            if (phase == Phase.RELEASING) return false
            phase = Phase.RELEASING
            owner = resources
        }
        try { owner?.releasePresentation(this) } catch (_: Exception) { failCleanup(); return false }
        synchronized(gate) {
            if (cleanupFault || phase != Phase.RELEASING) return false
            phase = Phase.RELEASED; resources = null
        }
        binding?.let { mailbox?.retire(it) }
        progress()
        return true
    }

    /** Existing direct scan routes carry their own exact hidden acknowledgement. */
    fun acknowledgeDirectHidden(expected: ScanCaptureSource): Boolean {
        synchronized(gate) {
            if (expected != source || source.admission.purpose == CameraPurpose.UNIFIED || selected != null || !closedAndDrained) return false
            if (alias == Alias.ACTIVE) alias = Alias.CANCEL_CONSUMED
        }
        return acknowledgeCancelledHidden(expected)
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
                if (phase in setOf(Phase.FENCING, Phase.QUIESCENT) && debts.all { it == 0 }) {
                    phase = Phase.QUIESCENT
                    fences.forEach { continuation -> actions.add {
                        try { continuation() } catch (_: Exception) { failCleanup() }
                    } }
                    fences.clear()
                }
                if (phase == Phase.CLOSING && debts.all { it == 0 } && concealed && endpointRetired && unbound && cameraClosed && !appDrainNotified) {
                    appDrainNotified = true
                    resources?.let { owner -> actions.add {
                        try {
                            owner.appWorkDrained(this)
                            synchronized(gate) { if (!cleanupFault) appDrainDispatched = true }
                            progress()
                        } catch (_: Exception) { failCleanup() }
                    } }
                }
                if (phase == Phase.CLOSING && debts.all { it == 0 } && concealed && endpointRetired && unbound &&
                    cameraClosed && channelRetired && captureUseClosed && appDrainDispatched) phase = Phase.CLOSED
                if (phase in setOf(Phase.CLOSED, Phase.RELEASED)) {
                    waiters.toList().forEach { callback -> actions.add { callback(Result.success(Unit)) } }
                    waiters.clear()
                }
            }
        }
        // A lost/throwing channel reply must not strand another exact close joiner.
        // The record remains closed and addressable until the real hidden ACK.
        actions.forEach { runCatching(it) }
    }
    private companion object { const val MAX_JOINERS = 16 }
}
