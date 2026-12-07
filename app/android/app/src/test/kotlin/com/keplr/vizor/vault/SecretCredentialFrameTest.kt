package com.keplr.vizor.vault

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.StandardMethodCodec
import org.junit.Assert.*
import org.junit.Test

class SecretCredentialFrameTest {
    private val identity = SecretCredentialIdentity(Long.MAX_VALUE, Long.MAX_VALUE, Long.MAX_VALUE)
    private fun refuses(block: () -> Unit) {
        try { block(); fail("Invalid native metadata must fail closed") }
        catch (_: IllegalArgumentException) { }
    }

    @Test fun legalMaximaEncodeBelowTheRawEnvelopeCap() {
        val frame = SecretCredentialFrame(CredentialFlow.CHANGE, CredentialPurpose.SET,
            WalletCredentialMethod.PASSWORD, setOf(CredentialAction.BACK, CredentialAction.CANCEL),
            CredentialFeedback.DELAYED, 3_600_000, CredentialVaultLabel("é".repeat(64), 5))
        val encoded = StandardMethodCodec.INSTANCE.encodeMethodCall(MethodCall("presentCredential", frame.fields(identity)))
        assertTrue(encoded.position() < SecretCredentialProtocol.maxEnvelopeBytes)
        val signing = SecretCredentialFrame(CredentialFlow.SIGNING, CredentialPurpose.AUTHORIZE,
            WalletCredentialMethod.PIN, setOf(CredentialAction.CANCEL),
            signing = CredentialSigningHeader.Amount("1".repeat(19) + ".12345678 ZEC"))
        assertTrue(StandardMethodCodec.INSTANCE.encodeMethodCall(MethodCall("presentCredential", signing.fields(identity)))
            .position() < SecretCredentialProtocol.maxEnvelopeBytes)
        val input = identity.fields() + mapOf("primary" to ByteArray(64) { 65 }, "confirmation" to ByteArray(64) { 65 })
        val packet = StandardMethodCodec.INSTANCE.encodeMethodCall(MethodCall("submitCredential", input)).apply { flip() }
        assertTrue(SecretCredentialCodecBounds.methodCall(packet))
        assertNotNull(SecretCredentialProtocol.parse("submitCredential", input))
    }

    @Test fun vaultLabelUsesUtf8BytesAndRejectsControlsAndOutOfRangeNumbers() {
        CredentialVaultLabel("é".repeat(64), 1)
        refuses { CredentialVaultLabel("é".repeat(64) + "x", 1) }
        refuses { CredentialVaultLabel("public\nfixture", 1) }
        refuses { CredentialVaultLabel("public", 0) }
        refuses { CredentialVaultLabel("public", 6) }
    }

    @Test fun signingOnlyAcceptsBoundedNativeDecimalAndExplicitFixtureNetwork() {
        CredentialSigningHeader.Amount("0.00000001 ZEC")
        CredentialSigningHeader.Amount("1 TAZ", fixtureTestnet = true)
        for (display in listOf("1 TAZ", "-1 ZEC", "1e8 ZEC", "1.000000001 ZEC", "1 BTC", "1 ZEC\n",
                "1".repeat(20) + ".12345678 ZEC")) refuses { CredentialSigningHeader.Amount(display) }
    }

    @Test fun invalidFlowPurposeAndActionCombinationsHaveNoWireRepresentation() {
        refuses { SecretCredentialFrame(CredentialFlow.ACCOUNT, CredentialPurpose.SET,
            WalletCredentialMethod.PIN, emptySet()) }
        refuses { SecretCredentialFrame(CredentialFlow.CREATE, CredentialPurpose.CONFIRM,
            WalletCredentialMethod.PASSWORD, emptySet()) }
        refuses { SecretCredentialFrame(CredentialFlow.SIGNING, CredentialPurpose.AUTHORIZE,
            WalletCredentialMethod.PIN, emptySet()) }
        refuses { SecretCredentialFrame(CredentialFlow.ACCOUNT, CredentialPurpose.AUTHORIZE,
            WalletCredentialMethod.PIN, setOf(CredentialAction.SWITCH_PASSWORD)) }
        refuses { SecretCredentialFrame(CredentialFlow.UNLOCK, CredentialPurpose.UNLOCK,
            WalletCredentialMethod.PIN, setOf(CredentialAction.SWITCH_PASSWORD, CredentialAction.SWITCH_PIN)) }
        refuses { SecretCredentialFrame(CredentialFlow.UNLOCK, CredentialPurpose.UNLOCK,
            WalletCredentialMethod.PIN, emptySet(), vault = CredentialVaultLabel("public", 1)) }
        refuses { SecretCredentialFrame(CredentialFlow.UNLOCK, CredentialPurpose.UNLOCK,
            WalletCredentialMethod.PIN, emptySet(), remainingMs = 1) }
    }
}
