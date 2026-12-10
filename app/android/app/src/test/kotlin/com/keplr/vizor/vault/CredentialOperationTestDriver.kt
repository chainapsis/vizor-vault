package com.keplr.vizor.vault

/** Public synthetic inputs through the operation protocol; no route, frame or ACK emulation. */
internal class CredentialOperationTestDriver(val operation: String = "7".repeat(64)) {
    val steps = mutableListOf<CredentialOperationStep>()
    var current = true
    var cancelParent: () -> Unit = {}
    var protect: () -> Unit = {}
    val revocations = mutableListOf<String>()
    var pending = false
        private set
    private var method: WalletCredentialMethod? = null
    val owner = CredentialOperationOwner(PrivateWorkEffects { TestPrivateWork() }, operation, ::receive, { current }, { true },
        { protect() }, { _, reason -> revocations += reason }, { cancelParent() })
    val challenge get() = steps.last { it is CredentialOperationStep.Need } as CredentialOperationStep.Need
    val fields get() = challenge.fields()

    fun choose(method: WalletCredentialMethod) { check(!pending); this.method = method }

    fun submit(primary: ByteArray? = null): CredentialOperationFailure? {
        val need = challenge
        val selected = method ?: need.method
        val input = primary ?: if (selected == WalletCredentialMethod.PIN)
            byteArrayOf(49, 50, 51, 52, 53, 54) else "PublicFixture1!".toByteArray()
        var refusal: CredentialOperationFailure? = null
        pending = true
        owner.submit(CredentialOperationCommand.Submit(operation, fields["token"] as ByteArray,
            selected, input, if (selected == WalletCredentialMethod.PASSWORD && need.purpose in setOf("set", "confirm")) input.copyOf() else null,
            need.purpose in setOf("set", "confirm"))) {
            if (it is CredentialOperationStep.Failed) refusal = it.code else receive(it)
        }
        return refusal
    }

    private fun receive(step: CredentialOperationStep) {
        pending = false
        steps += step
        if (step is CredentialOperationStep.Need) method = null
    }

    fun complete(outcome: Result<Unit>) {
        val code = (outcome.exceptionOrNull() as? VaultFailure)?.code
        if (outcome.isSuccess) owner.completed("completed")
        else if (code == VaultFailureCode.CANCELLED) owner.completed("cancelled")
        else owner.settledFailure(if (code == VaultFailureCode.EXPIRED)
            CredentialOperationFailure.EXPIRED else CredentialOperationFailure.UNAVAILABLE)
    }
}
