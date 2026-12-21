package com.keplr.vizor.vault

import io.flutter.plugin.common.MethodChannel
import org.robolectric.util.ReflectionHelpers

/** Runs actual admitted operations; unwraps purpose values only for purpose-bound assertions. */
internal class CredentialActivityTestClient(private val activity: MainActivity) {
    var need: Map<String, Any?>? = null
        private set
    var admission: CredentialOperationAdmission? = null
        private set
    private var result: MethodChannel.Result? = null
    private var sequence = 0
    val work = TestActivityPrivateWork(activity)
    val registry = CredentialOperationRegistry(work.effects, { true }, {}, { _, _ -> },
        { it(CredentialOperationReply.Attached) },
        { CredentialOperationReply.Privacy(AppPrivacyReadyStatus.RELEASED) })

    init { ReflectionHelpers.setField(activity, "credentialOperations", registry) }

    fun start(result: MethodChannel.Result): CredentialOperationAdmission {
        this.result = result
        need = null
        val operation = (++sequence).toString(16).padStart(64, '0')
        return CredentialOperationAdmission(operation, registry, object : MethodChannel.Result {
            override fun success(value: Any?) = receive(value as Map<*, *>)
            override fun error(code: String, message: String?, details: Any?) = result.error(code, message, details)
            override fun notImplemented() = result.notImplemented()
        }).also { admission = it }
    }

    fun submit(primary: ByteArray? = null): CredentialOperationFailure? {
        val fields = checkNotNull(need)
        need = null
        val method = if (fields["method"] == "pin") WalletCredentialMethod.PIN else WalletCredentialMethod.PASSWORD
        val bytes = primary ?: if (method == WalletCredentialMethod.PIN) byteArrayOf(49, 50, 51, 52, 53, 54)
            else "PublicFixture1!".toByteArray()
        var failed: CredentialOperationFailure? = null
        registry.receive(CredentialOperationCommand.Submit(checkNotNull(admission).operation,
            (fields["token"] as ByteArray).copyOf(), method, bytes, null, false)) {
            val step = (it as CredentialOperationReply.Step).step
            if (step is CredentialOperationStep.Failed) failed = step.code
            receive(step.fields())
        }
        return failed
    }

    fun revoke() {
        registry.receive(CredentialOperationCommand.Revoke(checkNotNull(admission).operation)) {
            receive((it as CredentialOperationReply.Step).step.fields())
        }
    }

    private fun receive(fields: Map<*, *>) {
        when (fields["next"]) {
            "needCredential" -> need = fields.entries.associate { (key, value) ->
                key as String to if (value is ByteArray) value.copyOf() else value
            }
            "done" -> { need = null; result?.success((fields["result"] as Map<*, *>)["value"]) }
            "failed" -> {
                need = null
                val code = when (fields["code"]) {
                    "cleanupUncertain" -> "vault_storage"
                    "invalidRequest" -> "invalid_argument"
                    else -> "vault_" + fields["code"]
                }
                result?.error(code, null, null)
            }
            else -> error("Expected an operation step")
        }
    }
}
