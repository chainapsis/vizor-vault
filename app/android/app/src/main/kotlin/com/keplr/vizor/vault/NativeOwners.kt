package com.keplr.vizor.vault
import java.nio.ByteBuffer
import java.nio.ByteOrder
internal data class NativeSetupSnapshot( val ticket: Long, val phase: Int, val action: Int, val revision: Int, val outcome: Int, val mode: Int, val method: Int, val feedback: Int, val round: Int, val triesLeft: Int, val quizEnd: Int, val cleanup: Int, val refusal: Int, val flags: Int, val savingRevision: Int, val retryDelayMs: Long,
    val publicPhase: Int = phase, val publicRevision: Int = revision, val permittedActions: Int = 0, ) { companion object { fun decode(packet: ByteArray?): NativeSetupSnapshot {
            val b = SetupSnapshotPacket.decode(packet) ?: throw VaultFailure(VaultFailureCode.NATIVE)
            return NativeSetupSnapshot(
                ticket = b.ticket,
                phase = b.phase,
                action = b.action,
                revision = b.revision,
                outcome = b.outcome,
                mode = b.mode,
                method = b.method,
                feedback = b.feedback,
                round = b.round,
                triesLeft = b.triesLeft,
                quizEnd = b.quizEnd,
                cleanup = b.cleanup,
                refusal = b.refusal,
                flags = b.flags,
                savingRevision = b.savingRevision,
                publicPhase = b.publicPhase, publicRevision = b.publicRevision, permittedActions = b.permittedActions,
                retryDelayMs = b.retryDelayMs,
            )
        } } }
internal class NativeSetupWork( val status: Int, val work: Int, val revision: Int, val reserved: Int, val bytes: ByteArray, ) : AutoCloseable { override fun close() = bytes.fill(0) }
internal data class NativeExtraWordSnapshot( val ticket: Long, val phase: Int, val action: Int, val revision: Int, val outcome: Int, val feedback: Int, val flags: Int, val closeTicket: Long, val retryDelayMs: Long, ) { companion object { fun decode(packet: ByteArray?): NativeExtraWordSnapshot {
            val b = ExtraWordSnapshotPacket.decode(packet) ?: throw VaultFailure(VaultFailureCode.NATIVE)
            return NativeExtraWordSnapshot(
                ticket = b.ticket,
                phase = b.phase,
                action = b.action,
                revision = b.revision,
                outcome = b.outcome,
                feedback = b.feedback,
                flags = b.flags,
                closeTicket = b.closeTicket,
                retryDelayMs = b.retryDelayMs,
            )
        } } }
internal data class NativeAdditionSnapshot( val ticket: Long, val phase: Int, val action: Int, val revision: Int, val outcome: Int, val flags: Int, val retryDelayMs: Long, ) { companion object { fun decode(packet: ByteArray?): NativeAdditionSnapshot {
            val b = AdditionSnapshotPacket.decode(packet) ?: throw VaultFailure(VaultFailureCode.NATIVE)
            return NativeAdditionSnapshot(
                ticket = b.ticket,
                phase = b.phase,
                action = b.action,
                revision = b.revision,
                outcome = b.outcome,
                flags = b.flags,
                retryDelayMs = b.retryDelayMs,
            )
        } } }
internal fun decodeSnapshotWork(packet: ByteArray?, limit: Int = 128): Pair<ByteArray, ByteBuffer>? { if (packet == null) return null
    return try { if (packet.size < 20) return null
        val packetCopy = packet.copyOf()
        val source = ByteBuffer.wrap(packetCopy).order(ByteOrder.BIG_ENDIAN)
        val header = source.int; val work = source.int; val revision = source.int
        val reserved = source.int; val length = source.int
        if (length < 0 || length > limit || length != source.remaining()) return null
        val bytes = ByteArray(length).also(source::get)
        val headerPacket = ByteBuffer.allocate(20).order(ByteOrder.BIG_ENDIAN) .putInt(header).putInt(work).putInt(revision).putInt(reserved).putInt(length).array()
        headerPacket to ByteBuffer.wrap(bytes)
    } finally { packet.fill(0) } }
internal interface SetupOwnerBackend { fun snapshot(ticket: Long): NativeSetupSnapshot
    fun begin(ticket: Long, mode: Int, nowMs: Long, facts: Int): LifecycleResult
    fun action(ticket: Long, action: Int, revision: Int, value: Long, nowMs: Long, facts: Int): LifecycleResult
    fun ack(ticket: Long, revision: Int): LifecycleResult
    fun effectsDone(ticket: Long, facts: Int, nowMs: Long): LifecycleResult
    fun token(ticket: Long): Pair<Int, ByteArray>
    fun submit(ticket: Long, token: ByteArray, indices: ByteBuffer, nowMs: Long): LifecycleResult
    fun work(ticket: Long): NativeSetupWork
    fun workDone(ticket: Long, work: Int, status: Int, revision: Int, bytes: ByteArray, nowMs: Long): LifecycleResult
    fun erased(ticket: Long, revision: Int, cause: Int, clean: Int, nowMs: Long): LifecycleResult }
internal interface ExtraWordOwnerBackend { fun snapshot(ticket: Long): NativeExtraWordSnapshot
    fun begin(ticket: Long, nowMs: Long, facts: Int): LifecycleResult
    fun token(ticket: Long): Pair<Int, ByteArray>
    fun submit(ticket: Long, token: ByteArray, first: ByteBuffer, firstLen: Int, confirmation: ByteBuffer, confirmationLen: Int, nowMs: Long, facts: Int): LifecycleResult
    fun selectedPayload(ticket: Long, root: ByteArray): Pair<Int, ByteArray>
    fun prepare(ticket: Long, revision: Int, payload: ByteBuffer, payloadLen: Int, nowMs: Long): LifecycleResult
    fun commit(ticket: Long, revision: Int, nowMs: Long): LifecycleResult
    fun fail(ticket: Long, revision: Int, outcome: Int, nowMs: Long): LifecycleResult
    fun cancel(ticket: Long, nowMs: Long): LifecycleResult
    fun close(ticket: Long, nowMs: Long): LifecycleResult
    fun ack(ticket: Long, revision: Int, nowMs: Long): LifecycleResult
    fun effectsDone(ticket: Long, revision: Int, facts: Int, nowMs: Long): LifecycleResult }
internal interface AdditionOwnerBackend { fun snapshot(ticket: Long): NativeAdditionSnapshot
    fun begin(ticket: Long, painted: Int, nowMs: Long, facts: Int): LifecycleResult
    fun step(ticket: Long, revision: Int, nowMs: Long): LifecycleResult
    fun cancel(ticket: Long, nowMs: Long): LifecycleResult
    fun ack(ticket: Long, revision: Int, nowMs: Long): LifecycleResult
    fun effectsDone(ticket: Long, revision: Int, facts: Int, nowMs: Long): LifecycleResult }
internal interface CredentialChildBackend { fun begin(ticket: Long, kind: Int, purpose: Int, parent: Long, method: Int, intent: ByteArray, session: ByteArray, nowMs: Long, facts: Int, expectedPolicy: Int, clock: ByteArray): LifecycleResult
    fun snapshot(ticket: Long): NativeCredentialSnapshot
    fun prompt(ticket: Long): NativeCredentialPrompt
    fun token(ticket: Long): Pair<Int, ByteArray>
    fun submit(ticket: Long, token: ByteArray, nowMs: Long): LifecycleResult
    fun probe(ticket: Long, credential: ByteBuffer, credentialLen: Int, candidate: ByteBuffer, candidateLen: Int, nowMs: Long): LifecycleResult
    fun work(ticket: Long): NativeCredentialWork
    fun workDone(ticket: Long, work: Int, status: Int, revision: Int, bytes: ByteArray, nowMs: Long): LifecycleResult
    fun promptDone(ticket: Long, reason: Int, nowMs: Long): LifecycleResult
    fun step(ticket: Long, nowMs: Long): LifecycleResult
    fun ackAction(ticket: Long, revision: Int, nowMs: Long): LifecycleResult
    fun cancel(ticket: Long, reason: Int, nowMs: Long): LifecycleResult }
internal fun decodeLifecycle(packet: ByteArray?): LifecycleResult { try { return LifecycleResult.decode(packet)
    } finally { packet?.fill(0) } }
internal fun decodeSelectedPayload(packet: ByteArray?): Pair<Int, ByteArray> { if (packet == null || packet.size < 4) return VaultStatusCode.INTERNAL to ByteArray(0)
    try { val source = ByteBuffer.wrap(packet).order(ByteOrder.BIG_ENDIAN)
        val status = source.int
        val bytes = ByteArray(source.remaining()).also(source::get)
        if (status != VaultStatusCode.OK) { bytes.fill(0); return status to ByteArray(0) }
        return status to bytes
    } finally { packet.fill(0) } }
internal fun decodeTokenPacket(packet: ByteArray?): Pair<Int, ByteArray> { if (packet == null || packet.size != 36) return VaultStatusCode.INTERNAL to ByteArray(0)
    try { val source = ByteBuffer.wrap(packet).order(ByteOrder.BIG_ENDIAN)
        val status = source.int
        val token = ByteArray(32).also(source::get)
        if (status != VaultStatusCode.OK) { token.fill(0)
            return status to ByteArray(0) }
        return status to token
    } finally { packet.fill(0) } }
internal class RustSetupOwnerBackend( private val apply: (LifecycleResult) -> LifecycleResult, ) : SetupOwnerBackend { override fun snapshot(ticket: Long): NativeSetupSnapshot = NativeSetupSnapshot.decode(NativeBridge.setupSnapshot(ticket)?.also { })
    override fun begin(ticket: Long, mode: Int, nowMs: Long, facts: Int): LifecycleResult = apply(decodeLifecycle(NativeBridge.setupBegin(ticket, mode, nowMs, facts)))
    override fun action(ticket: Long, action: Int, revision: Int, value: Long, nowMs: Long, facts: Int): LifecycleResult = apply(decodeLifecycle(NativeBridge.setupAction(ticket, action, revision, value, nowMs, facts)))
    override fun ack(ticket: Long, revision: Int): LifecycleResult = apply(decodeLifecycle(NativeBridge.setupAck(ticket, revision)))
    override fun effectsDone(ticket: Long, facts: Int, nowMs: Long): LifecycleResult = apply(decodeLifecycle(NativeBridge.setupEffectsDone(ticket, facts, nowMs)))
    override fun token(ticket: Long): Pair<Int, ByteArray> = decodeTokenPacket(NativeBridge.setupToken(ticket))
    override fun submit(ticket: Long, token: ByteArray, indices: ByteBuffer, nowMs: Long): LifecycleResult = apply(decodeLifecycle(NativeBridge.setupSubmit(ticket, token, indices, indices.capacity(), nowMs)))
    override fun work(ticket: Long): NativeSetupWork { val packet = NativeBridge.setupWork(ticket) ?: throw VaultFailure(VaultFailureCode.NATIVE)
        try { if (packet.size < 20) throw VaultFailure(VaultFailureCode.NATIVE)
            val source = ByteBuffer.wrap(packet).order(ByteOrder.BIG_ENDIAN)
            val status = source.int; val work = source.int; val revision = source.int
            val reserved = source.int; val length = source.int
            if (length < 0 || length > 128 || length != source.remaining())
                throw VaultFailure(VaultFailureCode.NATIVE)
            val bytes = ByteArray(length).also(source::get)
            return NativeSetupWork(status, work, revision, reserved, bytes)
        } finally { packet.fill(0) } }
    override fun workDone(ticket: Long, work: Int, status: Int, revision: Int, bytes: ByteArray, nowMs: Long): LifecycleResult { try { return apply(decodeLifecycle(NativeBridge.setupWorkDone(ticket, work, status, revision, bytes, nowMs)))
        } finally { bytes.fill(0) } }
    override fun erased(ticket: Long, revision: Int, cause: Int, clean: Int, nowMs: Long): LifecycleResult = apply(decodeLifecycle(NativeBridge.setupErased(ticket, revision, cause, clean, nowMs))) }
internal class RustExtraWordOwnerBackend( private val apply: (LifecycleResult) -> LifecycleResult, ) : ExtraWordOwnerBackend { override fun snapshot(ticket: Long): NativeExtraWordSnapshot = NativeExtraWordSnapshot.decode(NativeBridge.extraWordSnapshot(ticket))
    override fun begin(ticket: Long, nowMs: Long, facts: Int): LifecycleResult = apply(decodeLifecycle(NativeBridge.extraWordBegin(ticket, nowMs, facts)))
    override fun token(ticket: Long): Pair<Int, ByteArray> = decodeTokenPacket(NativeBridge.extraWordToken(ticket))
    override fun submit(ticket: Long, token: ByteArray, first: ByteBuffer, firstLen: Int, confirmation: ByteBuffer, confirmationLen: Int, nowMs: Long, facts: Int): LifecycleResult = apply(decodeLifecycle(NativeBridge.extraWordSubmit(ticket, token, first, firstLen, confirmation, confirmationLen, nowMs, facts)))
    override fun selectedPayload(ticket: Long, root: ByteArray): Pair<Int, ByteArray> = decodeSelectedPayload(NativeBridge.extraWordSelectedPayload(ticket, root))
    override fun prepare(ticket: Long, revision: Int, payload: ByteBuffer, payloadLen: Int, nowMs: Long): LifecycleResult = apply(decodeLifecycle(NativeBridge.extraWordPrepare(ticket, revision, payload, payloadLen, nowMs)))
    override fun commit(ticket: Long, revision: Int, nowMs: Long): LifecycleResult = apply(decodeLifecycle(NativeBridge.extraWordCommit(ticket, revision, nowMs)))
    override fun fail(ticket: Long, revision: Int, outcome: Int, nowMs: Long): LifecycleResult = apply(decodeLifecycle(NativeBridge.extraWordFail(ticket, revision, outcome, nowMs)))
    override fun cancel(ticket: Long, nowMs: Long): LifecycleResult = apply(decodeLifecycle(NativeBridge.extraWordCancel(ticket, nowMs)))
    override fun close(ticket: Long, nowMs: Long): LifecycleResult = apply(decodeLifecycle(NativeBridge.extraWordClose(ticket, nowMs)))
    override fun ack(ticket: Long, revision: Int, nowMs: Long): LifecycleResult = apply(decodeLifecycle(NativeBridge.extraWordAck(ticket, revision, nowMs)))
    override fun effectsDone(ticket: Long, revision: Int, facts: Int, nowMs: Long): LifecycleResult = apply(decodeLifecycle(NativeBridge.extraWordEffectsDone(ticket, revision, facts, nowMs))) }
internal class RustAdditionOwnerBackend( private val apply: (LifecycleResult) -> LifecycleResult, ) : AdditionOwnerBackend { override fun snapshot(ticket: Long): NativeAdditionSnapshot = NativeAdditionSnapshot.decode(NativeBridge.additionSnapshot(ticket))
    override fun begin(ticket: Long, painted: Int, nowMs: Long, facts: Int): LifecycleResult = apply(decodeLifecycle(NativeBridge.additionBegin(ticket, painted, nowMs, facts)))
    override fun step(ticket: Long, revision: Int, nowMs: Long): LifecycleResult = apply(decodeLifecycle(NativeBridge.additionStep(ticket, revision, nowMs)))
    override fun cancel(ticket: Long, nowMs: Long): LifecycleResult = apply(decodeLifecycle(NativeBridge.additionCancel(ticket, nowMs)))
    override fun ack(ticket: Long, revision: Int, nowMs: Long): LifecycleResult = apply(decodeLifecycle(NativeBridge.additionAck(ticket, revision, nowMs)))
    override fun effectsDone(ticket: Long, revision: Int, facts: Int, nowMs: Long): LifecycleResult = apply(decodeLifecycle(NativeBridge.additionEffectsDone(ticket, revision, facts, nowMs))) }
internal class RustCredentialChildBackend( private val apply: (LifecycleResult) -> LifecycleResult, ) : CredentialChildBackend { override fun begin(ticket: Long, kind: Int, purpose: Int, parent: Long, method: Int, intent: ByteArray, session: ByteArray, nowMs: Long, facts: Int, expectedPolicy: Int, clock: ByteArray): LifecycleResult = apply(decodeLifecycle(NativeBridge.credentialBegin(ticket, kind, purpose, parent, method, intent, session, nowMs, facts, expectedPolicy, clock)))
    override fun snapshot(ticket: Long): NativeCredentialSnapshot = NativeCredentialSnapshot.decode(NativeBridge.credentialSnapshot(ticket))
    override fun prompt(ticket: Long): NativeCredentialPrompt = NativeCredentialPrompt.decode(NativeBridge.credentialPrompt(ticket))
    override fun token(ticket: Long): Pair<Int, ByteArray> = decodeTokenPacket(NativeBridge.credentialToken(ticket))
    override fun submit(ticket: Long, token: ByteArray, nowMs: Long): LifecycleResult = apply(decodeLifecycle(NativeBridge.credentialSubmit(ticket, token, nowMs)))
    override fun probe(ticket: Long, credential: ByteBuffer, credentialLen: Int, candidate: ByteBuffer, candidateLen: Int, nowMs: Long): LifecycleResult = apply(decodeLifecycle(NativeBridge.credentialProbe(ticket, credential, credentialLen, candidate, candidateLen, nowMs)))
    override fun work(ticket: Long): NativeCredentialWork { val packet = NativeBridge.credentialWork(ticket) ?: throw VaultFailure(VaultFailureCode.NATIVE)
        try { if (packet.size < 20) throw VaultFailure(VaultFailureCode.NATIVE)
            val source = ByteBuffer.wrap(packet).order(ByteOrder.BIG_ENDIAN)
            val status = source.int; val work = source.int; val revision = source.int
            val reserved = source.int; val length = source.int
            if (length < 0 || length > 128 || length != source.remaining())
                throw VaultFailure(VaultFailureCode.NATIVE)
            val bytes = ByteArray(length).also(source::get)
            return NativeCredentialWork(status, work, revision, reserved, bytes)
        } finally { packet.fill(0) } }
    override fun workDone(ticket: Long, work: Int, status: Int, revision: Int, bytes: ByteArray, nowMs: Long): LifecycleResult = apply(decodeLifecycle(NativeBridge.credentialWorkDone(ticket, work, status, revision, bytes, nowMs)))
    override fun promptDone(ticket: Long, reason: Int, nowMs: Long): LifecycleResult = apply(decodeLifecycle(NativeBridge.credentialPromptDone(ticket, reason, nowMs)))
    override fun step(ticket: Long, nowMs: Long): LifecycleResult = apply(decodeLifecycle(NativeBridge.credentialStep(ticket, nowMs)))
    override fun ackAction(ticket: Long, revision: Int, nowMs: Long): LifecycleResult = apply(decodeLifecycle(NativeBridge.credentialAckAction(ticket, revision, nowMs)))
    override fun cancel(ticket: Long, reason: Int, nowMs: Long): LifecycleResult = apply(decodeLifecycle(NativeBridge.credentialCancel(ticket, reason, nowMs))) }
