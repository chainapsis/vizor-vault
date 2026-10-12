package com.chainapsis.seal

internal enum class ProbeStatus(val wireValue: String) {
    AVAILABLE("available"),
    UNSUPPORTED("unsupported"),
    UNVERIFIED("unverified"),
}

internal enum class SecurityLevel(val wireValue: String) {
    STRONGBOX("strongbox"),
    TRUSTED_ENVIRONMENT("trusted_environment"),
    SOFTWARE("software"),
    UNKNOWN_SECURE("unknown_secure"),
    UNKNOWN("unknown"),
    UNVERIFIED("unverified"),
}

internal enum class ProbeFailure {
    STRONGBOX_UNAVAILABLE,
    KEY_GENERATION_FAILED,
    KEY_INSPECTION_FAILED,
    CLEANUP_FAILED,
}

internal data class AuthenticationAvailability(
    val strongBiometric: Boolean,
    val deviceCredential: Boolean,
    val combined: Boolean,
)

internal data class RawKeyProbe(
    val securityLevel: SecurityLevel? = null,
    val hardwareAuthentication: Boolean = false,
    val userAuthenticationRequired: Boolean = false,
    val authenticationTypesMatch: Boolean = false,
    val authenticationValiditySeconds: Int? = null,
    val failure: ProbeFailure? = null,
)

internal data class ProfileResult(
    val id: String,
    val status: ProbeStatus,
    val securityLevel: SecurityLevel,
    val hardwareAuthentication: Boolean,
    val reason: String,
) {
    fun toMap(): Map<String, Any> =
        linkedMapOf(
            "id" to id,
            "status" to status.wireValue,
            "securityLevel" to securityLevel.wireValue,
            "hardwareAuthentication" to hardwareAuthentication,
            "reason" to reason,
        )
}

internal object CapabilityClassifier {
    fun classify(
        apiLevel: Int,
        hasStrongBoxFeature: Boolean,
        authentication: AuthenticationAvailability,
        strongBoxProbe: RawKeyProbe?,
        teeProbe: RawKeyProbe?,
    ): Pair<ProbeStatus, List<ProfileResult>> {
        if (apiLevel < 31) {
            val reason = "Android 12 or newer is required to verify the Keystore security level."
            return ProbeStatus.UNVERIFIED to
                listOf(
                    unverifiedProfile("android-strongbox", reason),
                    unverifiedProfile("android-tee", reason),
                )
        }

        val strongBox =
            if (!hasStrongBoxFeature) {
                unsupportedProfile(
                    id = "android-strongbox",
                    reason = "StrongBox Keystore is unavailable.",
                )
            } else {
                classifyProbe(
                    id = "android-strongbox",
                    requiredLevel = SecurityLevel.STRONGBOX,
                    authentication = authentication,
                    probe = strongBoxProbe,
                )
            }
        val tee =
            classifyProbe(
                id = "android-tee",
                requiredLevel = SecurityLevel.TRUSTED_ENVIRONMENT,
                authentication = authentication,
                probe = teeProbe,
            )
        val overall =
            when {
                listOf(strongBox, tee).any { it.status == ProbeStatus.AVAILABLE } ->
                    ProbeStatus.AVAILABLE
                listOf(strongBox, tee).any { it.status == ProbeStatus.UNVERIFIED } ->
                    ProbeStatus.UNVERIFIED
                else -> ProbeStatus.UNSUPPORTED
            }
        return overall to listOf(strongBox, tee)
    }

    private fun classifyProbe(
        id: String,
        requiredLevel: SecurityLevel,
        authentication: AuthenticationAvailability,
        probe: RawKeyProbe?,
    ): ProfileResult {
        if (!authentication.combined) {
            return unsupportedProfile(
                id = id,
                reason = "Strong biometric or device credential authentication is unavailable.",
            )
        }
        if (probe == null) {
            return unverifiedProfile(id, "The disposable Keystore probe did not run.")
        }
        if (probe.failure != null) {
            return when (probe.failure) {
                ProbeFailure.STRONGBOX_UNAVAILABLE ->
                    unsupportedProfile(id, "StrongBox rejected the requested key profile.")
                ProbeFailure.KEY_GENERATION_FAILED,
                ProbeFailure.KEY_INSPECTION_FAILED,
                ProbeFailure.CLEANUP_FAILED,
                -> unverifiedProfile(id, "The disposable Keystore probe failed.")
            }
        }
        val actualLevel = probe.securityLevel ?: SecurityLevel.UNKNOWN
        if (actualLevel != requiredLevel) {
            return ProfileResult(
                id = id,
                status = ProbeStatus.UNSUPPORTED,
                securityLevel = actualLevel,
                hardwareAuthentication = probe.hardwareAuthentication,
                reason = "The generated key did not match the requested security level.",
            )
        }
        if (!probe.hardwareAuthentication) {
            return ProfileResult(
                id = id,
                status = ProbeStatus.UNSUPPORTED,
                securityLevel = actualLevel,
                hardwareAuthentication = false,
                reason = "User authentication was not enforced by secure hardware.",
            )
        }
        if (!probe.userAuthenticationRequired) {
            return ProfileResult(
                id = id,
                status = ProbeStatus.UNSUPPORTED,
                securityLevel = actualLevel,
                hardwareAuthentication = true,
                reason = "The generated key did not require user authentication.",
            )
        }
        if (!probe.authenticationTypesMatch) {
            return ProfileResult(
                id = id,
                status = ProbeStatus.UNSUPPORTED,
                securityLevel = actualLevel,
                hardwareAuthentication = true,
                reason = "The generated key did not preserve the requested authentication types.",
            )
        }
        if (probe.authenticationValiditySeconds != AUTH_PER_USE_VALIDITY_SECONDS) {
            return ProfileResult(
                id = id,
                status = ProbeStatus.UNSUPPORTED,
                securityLevel = actualLevel,
                hardwareAuthentication = true,
                reason = "The generated key was not configured for authentication per use.",
            )
        }
        return ProfileResult(
            id = id,
            status = ProbeStatus.AVAILABLE,
            securityLevel = actualLevel,
            hardwareAuthentication = true,
            reason = "The disposable key matched the requested prototype profile.",
        )
    }

    private fun unsupportedProfile(id: String, reason: String) =
        ProfileResult(
            id = id,
            status = ProbeStatus.UNSUPPORTED,
            securityLevel = SecurityLevel.UNVERIFIED,
            hardwareAuthentication = false,
            reason = reason,
        )

    private fun unverifiedProfile(id: String, reason: String) =
        ProfileResult(
            id = id,
            status = ProbeStatus.UNVERIFIED,
            securityLevel = SecurityLevel.UNVERIFIED,
            hardwareAuthentication = false,
            reason = reason,
        )

    private const val AUTH_PER_USE_VALIDITY_SECONDS = -1
}
