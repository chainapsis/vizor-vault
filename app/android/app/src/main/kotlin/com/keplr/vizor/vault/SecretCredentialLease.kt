package com.keplr.vizor.vault

/** Presentation fences only; native operation/authentication ownership is separate. */
internal class SecretCredentialLease(id: Long, generation: Long) {
    enum class Phase { ARMED, FRAME_READY, ACTIVATING, ACTIVE, SUBMITTED, CONCEALING, HIDDEN, RELEASING, RELEASED, RETIRED }
    var identity = SecretCredentialIdentity(id, generation, 1)
        private set
    var phase = Phase.ARMED
        private set
    private var nativeHandoffReady = false
    private var opaquePublicReady = false
    private var opaqueNativeSuccessor = false

    fun presented(reply: Any?, surface: String): Boolean {
        if (phase != Phase.ARMED || surface !in setOf("pin", "password") || !rendered(reply, surface)) return false
        phase = Phase.FRAME_READY
        return true
    }

    /** Caller must recheck the exact native window/owner/capture state first. */
    fun beginActivation(): Boolean {
        if (phase != Phase.FRAME_READY) return false
        phase = Phase.ACTIVATING
        return true
    }

    fun activated(reply: Any?): Boolean {
        val fields = reply as? Map<*, *> ?: return false
        if (phase != Phase.ACTIVATING || fields.keys != identity.fields().keys + "accepted" ||
            SecretCredentialProtocol.identity(fields) != identity || fields["accepted"] != true) return false
        phase = Phase.ACTIVE
        return true
    }

    /** Each armed revision accepts at most one submission or navigation action. */
    fun adopt(request: SecretCredentialIdentity): Boolean {
        if (request != identity || phase != Phase.ACTIVE) return false
        phase = Phase.SUBMITTED
        return true
    }

    /** Host admits only advertised cancellation on an acknowledged delayed frame. */
    fun adoptWaitingCancellation(request: SecretCredentialIdentity): Boolean {
        if (request != identity || phase != Phase.FRAME_READY) return false
        phase = Phase.SUBMITTED
        return true
    }

    /** Native installs its opaque cover before asking Dart to hide. */
    fun conceal(): SecretCredentialIdentity? {
        if (phase == Phase.RETIRED || phase == Phase.RELEASED) return null
        advance()
        opaquePublicReady = false
        opaqueNativeSuccessor = false
        phase = Phase.CONCEALING
        return identity
    }

    fun hidden(reply: Any?): Boolean {
        if (phase != Phase.CONCEALING || !rendered(reply, "hidden")) return false
        phase = Phase.HIDDEN
        return true
    }

    /** A native step/retry may replace only an already concealed empty frame. */
    fun presentNext(): SecretCredentialIdentity? {
        if (phase != Phase.HIDDEN) return null
        advance()
        nativeHandoffReady = false
        opaquePublicReady = false
        opaqueNativeSuccessor = false
        phase = Phase.ARMED
        return identity
    }

    fun nativeHandoffCompleted() { nativeHandoffReady = true }
    fun publicOpaqueFrameAccepted() { opaquePublicReady = true }
    fun nativeOpaqueSuccessorInstalled() { opaqueNativeSuccessor = true }

    fun beginRelease(): SecretCredentialIdentity? {
        if (phase != Phase.HIDDEN || !nativeHandoffReady ||
            !opaquePublicReady && !opaqueNativeSuccessor) return null
        phase = Phase.RELEASING
        return identity
    }

    fun released(reply: Any?): Boolean {
        if (phase != Phase.RELEASING || !rendered(reply, "released")) return false
        phase = Phase.RELEASED
        return true
    }

    fun retire() { phase = Phase.RETIRED }

    private fun advance() {
        identity = identity.copy(revision = Math.addExact(identity.revision, 1))
    }

    private fun rendered(reply: Any?, surface: String): Boolean {
        val fields = reply as? Map<*, *> ?: return false
        return fields.keys == identity.fields().keys + setOf("surface", "rendered") &&
            SecretCredentialProtocol.identity(fields) == identity &&
            fields["surface"] == surface && fields["rendered"] == true
    }
}
