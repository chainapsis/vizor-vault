package com.keplr.vizor.vault

import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import java.lang.ref.WeakReference
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.Executor
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ThreadFactory
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/**
 * The live capture owner. Implementations may create MAIN children from [workerDebt] before
 * returning, but the endpoint retains ownership of closing [image].
 */
internal fun interface CaptureFrameActor {
    fun onFrame(image: ImageProxy, workerDebt: ScanCaptureRecord.Debt)
}

/** Revalidates capture admission and retries acquisition after an old delegate terminates. */
internal fun interface CaptureWorkerWaiter {
    fun onWorkerAvailable()
}

/**
 * Process-scoped owner of one bounded serial callback delegate.
 *
 * This manager deliberately has no Activity, platform view, decoder, capture record, or native
 * capability fields. A released lease never permits another delegate until the old executor's
 * actual executor termination has been delivered outside its internal locks.
 */
internal class CallbackDispatchManager(
    private val waiterExecutor: Executor,
    private val threadFactory: ThreadFactory,
) {
    private val gate = Any()
    private var delegate: Delegate? = null
    private var activeLease = false
    private var pendingWaiter: WeakReference<CaptureWorkerWaiter>? = null
    private var admissionFault = false
    private var creations = 0

    val hasWorker get() = synchronized(gate) { delegate != null }
    val hasAdmissionFault get() = synchronized(gate) { admissionFault }
    val workerCreations get() = synchronized(gate) { creations }

    /**
     * Returns a lease synchronously when no delegate is active. If the previous delegate is still
     * retiring, at most the first weak waiter is retained and notified asynchronously.
     */
    fun acquire(waiter: CaptureWorkerWaiter? = null): Lease? = synchronized(gate) {
        if (admissionFault) return@synchronized null
        val current = delegate
        if (current == null) {
            val exitFactory = ExitThreadFactory(this, threadFactory)
            val replacement = Delegate(exitFactory)
            exitFactory.pool = replacement
            delegate = replacement
            activeLease = true
            creations++
            return@synchronized Lease(replacement)
        }
        if (!activeLease && waiter != null && pendingWaiter?.get() == null) {
            pendingWaiter = WeakReference(waiter)
        }
        null
    }

    /** Removes only the exact pending start waiter; a stale capture cannot withdraw its successor. */
    fun withdrawWaiter(waiter: CaptureWorkerWaiter): Boolean = synchronized(gate) {
        if (pendingWaiter?.get() !== waiter) return@synchronized false
        pendingWaiter = null
        true
    }

    internal inner class Lease internal constructor(
        private val ownedDelegate: Delegate,
    ) {
        private var retired = false

        internal fun dispatch(command: Runnable): Boolean = synchronized(gate) {
            if (retired || admissionFault || delegate !== ownedDelegate || !activeLease) {
                return@synchronized false
            }
            ownedDelegate.tasks++
            try {
                ownedDelegate.execute {
                    try {
                        command.run()
                    } finally {
                        taskFinished(ownedDelegate)
                    }
                }
                true
            } catch (_: RejectedExecutionException) {
                check(ownedDelegate.tasks > 0)
                ownedDelegate.tasks--
                false
            }
        }

        fun retire() {
            val shutdown = synchronized(gate) {
                if (retired) return
                retired = true
                if (delegate !== ownedDelegate) return
                activeLease = false
                shutdownIfDrained(ownedDelegate)
            }
            shutdown?.let(::shutdownOutsideGate)
        }

        internal fun fault() = latchFault()
    }

    private fun taskFinished(finished: Delegate) {
        val shutdown = synchronized(gate) {
            check(delegate === finished)
            check(finished.tasks > 0)
            finished.tasks--
            shutdownIfDrained(finished)
        }
        shutdown?.let(::shutdownOutsideGate)
    }

    /** Reserves exact retirement under gate; never calls the executor there. */
    private fun shutdownIfDrained(current: Delegate): Delegate? {
        if (activeLease || current.tasks != 0 || current.shutdownRequested) return null
        current.shutdownRequested = true
        return current
    }

    private fun shutdownOutsideGate(current: Delegate) {
        current.shutdown()
        // An unused executor has no worker exit to deliver its termination.
        // shutdown() has released its own lock before this exact-pool check.
        if (current.isTerminated) terminated(current)
    }

    private fun latchFault() {
        synchronized(gate) {
            admissionFault = true
            pendingWaiter = null
        }
    }

    private fun terminated(terminated: Delegate) {
        val waiterReference = synchronized(gate) {
            if (delegate !== terminated) return
            check(!activeLease && terminated.tasks == 0)
            delegate = null
            pendingWaiter.also { pendingWaiter = null }
        }
        if (waiterReference != null && !hasAdmissionFault) {
            waiterExecutor.execute { waiterReference.get()?.onWorkerAvailable() }
        }
    }

    /** Delivers only after Worker.run has returned, outside executor locks. */
    private class ExitThreadFactory(
        private val owner: CallbackDispatchManager,
        private val factory: ThreadFactory,
    ) : ThreadFactory {
        lateinit var pool: Delegate
        override fun newThread(command: Runnable): Thread? {
            val exact = pool
            return factory.newThread {
                try {
                    command.run()
                } finally {
                    // An abrupt worker exit may leave a live replacement in
                    // this same executor; it must not release the delegate.
                    if (exact.isTerminated) owner.terminated(exact)
                }
            }
        }
    }

    internal class Delegate(
        threadFactory: ThreadFactory,
    ) : ThreadPoolExecutor(
        1,
        1,
        0L,
        TimeUnit.MILLISECONDS,
        ArrayBlockingQueue<Runnable>(QUEUE_CAPACITY),
        threadFactory,
        ThreadPoolExecutor.AbortPolicy(),
    ) {
        var tasks = 0
        var shutdownRequested = false
    }

    private companion object {
        const val QUEUE_CAPACITY = 2
    }
}

/**
 * CameraX analyzer/executor facade for one immutable physical capture generation.
 *
 * Only primitive identity and weak application owners survive in this endpoint. After [retire],
 * CameraX may still invoke [execute], but those opaque commands run on the caller under a retired
 * context where [analyze] can only close its image.
 */
internal class CaptureCallbackEndpoint(
    private val captureSerial: Long,
    initialConsumerEpoch: Long,
    record: ScanCaptureRecord,
    actor: CaptureFrameActor,
    private val workerLease: CallbackDispatchManager.Lease,
) : ImageAnalysis.Analyzer, Executor, AutoCloseable {
    init {
        require(captureSerial > 0 && initialConsumerEpoch > 0)
    }

    private val gate = Any()
    private var consumerEpoch = initialConsumerEpoch
    private var recordRef: WeakReference<ScanCaptureRecord>? = WeakReference(record)
    private var actorRef: WeakReference<CaptureFrameActor>? = WeakReference(actor)
    private var retired = false

    override fun execute(command: Runnable) {
        val stamped = synchronized(gate) {
            if (retired) null else {
                val epoch = consumerEpoch
                recordRef?.get()?.admit(ScanCaptureDebt.WORKER, epoch)?.let { epoch to it }
            }
        }
        if (stamped == null) {
            runRetired(command)
            return
        }
        val (submittedEpoch, admission) = stamped

        val accepted = workerLease.dispatch {
            try {
                if (admission.canRun && !isRetired()) {
                    withInvocation(Invocation.Active(this, captureSerial, submittedEpoch, admission)) {
                        command.run()
                    }
                } else {
                    withInvocation(Invocation.Retired) { command.run() }
                }
            } catch (failure: Throwable) {
                admission.failCapture()
                faultAndRetire()
                throw failure
            } finally {
                admission.close()
            }
        }
        if (!accepted) {
            admission.failCapture()
            faultAndRetire()
            admission.close()
            runRetired(command)
        }
    }

    /**
     * Advances this same physical endpoint from the neutral source consumer to its selected
     * consumer. The record is the native authority for the next epoch; queued old-epoch work keeps
     * its original stamp and can therefore execute only the retired close-only path.
     */
    fun rebindConsumerEpoch(expectedEpoch: Long, nextEpoch: Long): Boolean = synchronized(gate) {
        if (retired || expectedEpoch <= 0 || expectedEpoch == Long.MAX_VALUE ||
            consumerEpoch != expectedEpoch || nextEpoch != expectedEpoch + 1
        ) return@synchronized false
        val record = recordRef?.get() ?: return@synchronized false
        if (record.consumerEpoch != nextEpoch) return@synchronized false
        consumerEpoch = nextEpoch
        true
    }

    override fun analyze(image: ImageProxy) {
        val invocation = invocationContext.get()
        if (invocation !is Invocation.Active || invocation.endpoint !== this ||
            invocation.captureSerial != captureSerial
        ) {
            image.close()
            return
        }

        val resolution = synchronized(gate) {
            if (retired || consumerEpoch != invocation.consumerEpoch) FrameResolution.CloseOnly else {
                val actorReference = actorRef
                val promoted = actorReference?.let { invocation.workerDebt.promoteImageActor(it) }
                when {
                    promoted == null && !invocation.workerDebt.canRun -> FrameResolution.CloseOnly
                    promoted == null -> FrameResolution.BrokenOwner()
                    recordRef?.get() == null -> FrameResolution.BrokenOwner(promoted.second)
                    else -> FrameResolution.Ready(promoted.first, promoted.second)
                }
            }
        }
        when (resolution) {
            FrameResolution.CloseOnly -> {
                image.close()
                return
            }
            is FrameResolution.BrokenOwner -> {
                try {
                    image.close()
                } finally {
                    try {
                        resolution.imageDebt?.close()
                    } finally {
                        faultBrokenOwner(invocation.workerDebt)
                    }
                }
                return
            }
            is FrameResolution.Ready -> Unit
        }

        var failure: Throwable? = null
        try {
            resolution.actor.onFrame(image, invocation.workerDebt)
        } catch (caught: Throwable) {
            failure = caught
            faultAndRetire()
            throw caught
        } finally {
            try {
                image.close()
            } catch (closeFailure: Throwable) {
                invocation.workerDebt.failCapture()
                workerLease.fault()
                if (failure != null) failure.addSuppressed(closeFailure) else throw closeFailure
            } finally {
                resolution.imageDebt.close()
            }
        }
    }

    /** Irrevocably removes application owners before relinquishing the worker lease. */
    fun retire() {
        val changed = synchronized(gate) {
            if (retired) false else {
                retired = true
                actorRef?.clear()
                recordRef?.clear()
                actorRef = null
                recordRef = null
                true
            }
        }
        if (changed) workerLease.retire()
    }

    override fun close() = retire()

    private fun isRetired() = synchronized(gate) { retired }

    private fun faultAndRetire() {
        val record = synchronized(gate) { if (retired) null else recordRef?.get() }
        faultBrokenOwner(record)
    }

    private fun faultBrokenOwner(record: ScanCaptureRecord?) {
        record?.failCleanup()
        workerLease.fault()
        retire()
    }

    private fun faultBrokenOwner(workerDebt: ScanCaptureRecord.Debt) {
        workerDebt.failCapture()
        workerLease.fault()
        retire()
    }

    private fun runRetired(command: Runnable) {
        try {
            withInvocation(Invocation.Retired) { command.run() }
        } catch (failure: Throwable) {
            if (isRetired()) workerLease.fault() else faultAndRetire()
            throw failure
        }
    }

    private sealed interface FrameResolution {
        data object CloseOnly : FrameResolution
        data class BrokenOwner(val imageDebt: ScanCaptureRecord.Debt? = null) : FrameResolution
        data class Ready(
            val actor: CaptureFrameActor,
            val imageDebt: ScanCaptureRecord.Debt,
        ) : FrameResolution
    }

    private sealed interface Invocation {
        data class Active(
            val endpoint: CaptureCallbackEndpoint,
            val captureSerial: Long,
            val consumerEpoch: Long,
            val workerDebt: ScanCaptureRecord.Debt,
        ) : Invocation

        data object Retired : Invocation
    }

    private companion object {
        val invocationContext = ThreadLocal<Invocation?>()

        inline fun <T> withInvocation(invocation: Invocation, block: () -> T): T {
            val previous = invocationContext.get()
            invocationContext.set(invocation)
            return try {
                block()
            } finally {
                if (previous == null) invocationContext.remove() else invocationContext.set(previous)
            }
        }
    }
}
