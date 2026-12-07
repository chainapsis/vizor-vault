package com.keplr.vizor.vault

internal enum class CredentialFlow(val wire: String) {
    UNLOCK("unlock"), CREATE("setupCreate"), RESTORE("setupRestore"), CHANGE("change"),
    SIGNING("signing"), PHRASE("phrase"), ACCOUNT("account"), REMOVAL("removal"),
    BIOMETRIC_REMOVAL("biometricRemoval"), SIGNING_POLICY("signingPolicy"),
}

internal enum class CredentialPurpose(val wire: String) {
    UNLOCK("unlock"), CURRENT("current"), SET("set"), CONFIRM("confirm"), DELETE("delete"), AUTHORIZE("authorize"),
}

internal enum class CredentialFeedback(val wire: String) {
    NONE("none"), MISMATCH("mismatch"), CONFIRMATION_MISMATCH("confirmationMismatch"),
    DUPLICATE("duplicate"), DELAYED("delayed"),
}

internal enum class CredentialAction(val wire: String) {
    BACK("back"), CANCEL("cancel"), SWITCH_PIN("switchToPin"), SWITCH_PASSWORD("switchToPassword"),
}

internal enum class CredentialConcealReason(val wire: String) {
    COMPLETED("completed"), BACK("back"), CANCELLED("cancelled"), BIOMETRIC("biometric"),
    BACKGROUND("background"), CAPTURE("capture"), EXPIRED("expired"), REPLACED("replaced"), UNAVAILABLE("unavailable"),
}

internal class CredentialVaultLabel(private val name: String, private val number: Int) {
    init { require(number in 1..5 && name.toByteArray(Charsets.UTF_8).size <= 128 && name.none(Char::isISOControl)) }
    fun fields(): Map<String, Any> = mapOf("name" to name, "number" to number)
}

internal sealed interface CredentialSigningHeader {
    fun fields(): Map<String, String>
    class Amount(private val display: String, fixtureTestnet: Boolean = false) : CredentialSigningHeader {
        init {
            require(display.length <= 32 && display.all { it.code in 32..126 } &&
                Regex("[0-9]+(?:\\.[0-9]{1,8})? (?:ZEC|TAZ)").matches(display))
            require(fixtureTestnet || display.endsWith(" ZEC"))
        }
        override fun fields() = mapOf("kind" to "amount", "display" to display)
    }
    data object Vote : CredentialSigningHeader {
        override fun fields() = mapOf("kind" to "vote")
    }
    data object Request : CredentialSigningHeader {
        override fun fields() = mapOf("kind" to "request")
    }
}

/** Public-only native metadata. No constructor or field can carry credential bytes. */
internal class SecretCredentialFrame(
    val flow: CredentialFlow,
    val purpose: CredentialPurpose,
    val method: WalletCredentialMethod,
    actions: Set<CredentialAction>,
    val feedback: CredentialFeedback = CredentialFeedback.NONE,
    val remainingMs: Long = 0,
    private val vault: CredentialVaultLabel? = null,
    private val signing: CredentialSigningHeader? = null,
) {
    val actions = actions.toSet()

    init {
        require(actions.size <= 3 && !(CredentialAction.SWITCH_PIN in actions && CredentialAction.SWITCH_PASSWORD in actions))
        require(remainingMs in 0..3_600_000 && (feedback == CredentialFeedback.DELAYED || remainingMs == 0L))
        require((flow == CredentialFlow.SIGNING) == (signing != null))
        require(flow !in setOf(CredentialFlow.UNLOCK, CredentialFlow.CREATE, CredentialFlow.RESTORE, CredentialFlow.SIGNING) || vault == null)
        require(actions.none { it == CredentialAction.SWITCH_PIN || it == CredentialAction.SWITCH_PASSWORD } || flow == CredentialFlow.UNLOCK)
        require(purpose != CredentialPurpose.CONFIRM || method == WalletCredentialMethod.PIN)
        require(when (flow) {
            CredentialFlow.UNLOCK -> purpose == CredentialPurpose.UNLOCK
            CredentialFlow.CREATE, CredentialFlow.RESTORE -> purpose in setOf(CredentialPurpose.SET, CredentialPurpose.CONFIRM)
            CredentialFlow.CHANGE -> purpose in setOf(CredentialPurpose.CURRENT, CredentialPurpose.SET, CredentialPurpose.CONFIRM)
            CredentialFlow.REMOVAL -> purpose == CredentialPurpose.DELETE
            else -> purpose == CredentialPurpose.AUTHORIZE
        })
    }

    fun fields(identity: SecretCredentialIdentity): Map<String, Any?> = identity.fields() + mapOf(
        "flow" to flow.wire, "purpose" to purpose.wire,
        "method" to if (method == WalletCredentialMethod.PIN) "pin" else "password",
        "actions" to actions.map { it.wire }, "feedback" to feedback.wire,
        "remainingMs" to remainingMs, "vault" to vault?.fields(), "signing" to signing?.fields(),
    )
}
