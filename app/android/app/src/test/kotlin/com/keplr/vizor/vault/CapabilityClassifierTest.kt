package com.keplr.vizor.vault

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CapabilityClassifierTest {
    private fun matchingProbe(
        level: SecurityLevel,
        authenticationValiditySeconds: Int? = -1,
    ) =
        RawKeyProbe(
            securityLevel = level,
            hardwareAuthentication = false,
            userAuthenticationRequired = false,
            authenticationTypesMatch = true,
            authenticationValiditySeconds = authenticationValiditySeconds,
        )

    @Test
    fun `api 30 leaves both profiles unverified`() {
        val (status, profiles) =
            CapabilityClassifier.classify(
                apiLevel = 30,
                hasStrongBoxFeature = true,
                strongBoxProbe = matchingProbe(SecurityLevel.STRONGBOX),
                teeProbe = matchingProbe(SecurityLevel.TRUSTED_ENVIRONMENT),
            )

        assertEquals(ProbeStatus.UNVERIFIED, status)
        assertEquals(listOf(ProbeStatus.UNVERIFIED, ProbeStatus.UNVERIFIED), profiles.map { it.status })
        assertTrue(profiles.all { it.securityLevel == SecurityLevel.UNVERIFIED })
    }

    @Test
    fun `strongbox and tee are classified independently at their exact levels`() {
        val (status, profiles) =
            CapabilityClassifier.classify(
                apiLevel = 31,
                hasStrongBoxFeature = true,
                strongBoxProbe = matchingProbe(SecurityLevel.STRONGBOX),
                teeProbe = matchingProbe(SecurityLevel.TRUSTED_ENVIRONMENT),
            )

        assertEquals(ProbeStatus.AVAILABLE, status)
        assertEquals(
            listOf("android-strongbox", "android-tee"),
            profiles.map { it.id },
        )
        assertTrue(profiles.all { it.status == ProbeStatus.AVAILABLE })
        assertEquals(SecurityLevel.STRONGBOX, profiles[0].securityLevel)
        assertEquals(SecurityLevel.TRUSTED_ENVIRONMENT, profiles[1].securityLevel)
        assertFalse(profiles.any { it.hardwareAuthentication })
    }

    @Test
    fun `authentication validity metadata does not gate no-auth hardware keys`() {
        listOf(-1, 0).forEach { validitySeconds ->
            val (status, profiles) =
                CapabilityClassifier.classify(
                    apiLevel = 35,
                    hasStrongBoxFeature = true,
                    strongBoxProbe =
                        matchingProbe(SecurityLevel.STRONGBOX, validitySeconds),
                    teeProbe =
                        matchingProbe(SecurityLevel.TRUSTED_ENVIRONMENT, validitySeconds),
                )

            assertEquals(ProbeStatus.AVAILABLE, status)
            assertTrue(profiles.all { it.status == ProbeStatus.AVAILABLE })
        }
    }

    @Test
    fun `unknown and timed authentication validity do not gate no-auth hardware keys`() {
        listOf<Int?>(null, -2, 1, 30).forEach { validitySeconds ->
            val (status, profiles) =
                CapabilityClassifier.classify(
                    apiLevel = 35,
                    hasStrongBoxFeature = true,
                    strongBoxProbe =
                        matchingProbe(SecurityLevel.STRONGBOX, validitySeconds),
                    teeProbe =
                        matchingProbe(SecurityLevel.TRUSTED_ENVIRONMENT, validitySeconds),
                )

            assertEquals(ProbeStatus.AVAILABLE, status)
            assertTrue(profiles.all { it.status == ProbeStatus.AVAILABLE })
        }
    }

    @Test
    fun `observation details retain measured validity for rejected profiles`() {
        val details =
            capabilityObservationDetails(
                apiLevel = 35,
                hasStrongBox = true,
                strongBoxProbe = matchingProbe(SecurityLevel.STRONGBOX, 0),
                teeProbe = matchingProbe(SecurityLevel.TRUSTED_ENVIRONMENT, 30),
            )

        assertTrue(details.contains("StrongBox measured authentication validity seconds: 0"))
        assertTrue(details.contains("TEE measured authentication validity seconds: 30"))
    }

    @Test
    fun `strongbox request never falls back to tee`() {
        val (_, profiles) =
            CapabilityClassifier.classify(
                apiLevel = 31,
                hasStrongBoxFeature = true,
                strongBoxProbe = matchingProbe(SecurityLevel.TRUSTED_ENVIRONMENT),
                teeProbe = matchingProbe(SecurityLevel.TRUSTED_ENVIRONMENT),
            )

        assertEquals(ProbeStatus.UNSUPPORTED, profiles[0].status)
        assertEquals(SecurityLevel.TRUSTED_ENVIRONMENT, profiles[0].securityLevel)
        assertEquals(ProbeStatus.AVAILABLE, profiles[1].status)
    }

    @Test
    fun `user authentication is not part of the hardware storage profile`() {
        val (_, profiles) =
            CapabilityClassifier.classify(
                apiLevel = 31,
                hasStrongBoxFeature = true,
                strongBoxProbe =
                    matchingProbe(SecurityLevel.STRONGBOX),
                teeProbe =
                    matchingProbe(SecurityLevel.TRUSTED_ENVIRONMENT),
            )

        assertTrue(profiles.all { it.status == ProbeStatus.AVAILABLE })
        assertTrue(profiles.none { it.hardwareAuthentication })
    }

    @Test
    fun `software keys are unsupported for both profiles`() {
        val (status, profiles) =
            CapabilityClassifier.classify(
                apiLevel = 31,
                hasStrongBoxFeature = true,
                strongBoxProbe = matchingProbe(SecurityLevel.SOFTWARE),
                teeProbe = matchingProbe(SecurityLevel.SOFTWARE),
            )

        assertEquals(ProbeStatus.UNSUPPORTED, status)
        assertTrue(profiles.all { it.status == ProbeStatus.UNSUPPORTED })
        assertTrue(profiles.all { it.securityLevel == SecurityLevel.SOFTWARE })
    }

    @Test
    fun `unknown security levels are unsupported for both profiles`() {
        val (status, profiles) =
            CapabilityClassifier.classify(
                apiLevel = 35,
                hasStrongBoxFeature = true,
                strongBoxProbe = matchingProbe(SecurityLevel.UNKNOWN),
                teeProbe = matchingProbe(SecurityLevel.UNKNOWN_SECURE),
            )

        assertEquals(ProbeStatus.UNSUPPORTED, status)
        assertTrue(profiles.all { it.status == ProbeStatus.UNSUPPORTED })
    }

    @Test
    fun `probe failures remain unverified`() {
        val (status, profiles) =
            CapabilityClassifier.classify(
                apiLevel = 31,
                hasStrongBoxFeature = true,
                strongBoxProbe = RawKeyProbe(failure = ProbeFailure.KEY_GENERATION_FAILED),
                teeProbe = RawKeyProbe(failure = ProbeFailure.KEY_INSPECTION_FAILED),
            )

        assertEquals(ProbeStatus.UNVERIFIED, status)
        assertTrue(profiles.all { it.status == ProbeStatus.UNVERIFIED })
    }

    @Test
    fun `missing screen lock does not block measured hardware storage`() {
        val (status, profiles) =
            CapabilityClassifier.classify(
                apiLevel = 31,
                hasStrongBoxFeature = true,
                strongBoxProbe = matchingProbe(SecurityLevel.STRONGBOX),
                teeProbe = matchingProbe(SecurityLevel.TRUSTED_ENVIRONMENT),
            )

        assertEquals(ProbeStatus.AVAILABLE, status)
        assertTrue(profiles.all { it.status == ProbeStatus.AVAILABLE })
        assertFalse(profiles.any { it.hardwareAuthentication })
    }

    @Test
    fun `biometric availability is irrelevant to measured hardware storage`() {
        val (status, profiles) =
            CapabilityClassifier.classify(
                apiLevel = 31,
                hasStrongBoxFeature = true,
                strongBoxProbe = matchingProbe(SecurityLevel.STRONGBOX),
                teeProbe = matchingProbe(SecurityLevel.TRUSTED_ENVIRONMENT),
            )

        assertEquals(ProbeStatus.AVAILABLE, status)
        assertTrue(profiles.all { it.status == ProbeStatus.AVAILABLE })
    }

    @Test
    fun `missing strongbox feature does not suppress an available tee`() {
        val (status, profiles) =
            CapabilityClassifier.classify(
                apiLevel = 31,
                hasStrongBoxFeature = false,
                strongBoxProbe = null,
                teeProbe = matchingProbe(SecurityLevel.TRUSTED_ENVIRONMENT),
            )

        assertEquals(ProbeStatus.AVAILABLE, status)
        assertEquals(ProbeStatus.UNSUPPORTED, profiles[0].status)
        assertEquals(ProbeStatus.AVAILABLE, profiles[1].status)
    }

    @Test
    fun `key policy mismatches reject only the affected profile`() {
        val mismatches =
            listOf(
                matchingProbe(SecurityLevel.STRONGBOX).copy(userAuthenticationRequired = true),
                matchingProbe(SecurityLevel.STRONGBOX).copy(authenticationTypesMatch = false),
            )

        mismatches.forEach { mismatchedProbe ->
            val (status, profiles) =
                CapabilityClassifier.classify(
                    apiLevel = 31,
                    hasStrongBoxFeature = true,
                    strongBoxProbe = mismatchedProbe,
                    teeProbe = matchingProbe(SecurityLevel.TRUSTED_ENVIRONMENT),
                )

            assertEquals(ProbeStatus.AVAILABLE, status)
            assertEquals(ProbeStatus.UNSUPPORTED, profiles[0].status)
            assertEquals(ProbeStatus.AVAILABLE, profiles[1].status)
        }
    }

    @Test
    fun `cleanup failure is unverified without suppressing an independent profile`() {
        val (status, profiles) =
            CapabilityClassifier.classify(
                apiLevel = 31,
                hasStrongBoxFeature = true,
                strongBoxProbe = RawKeyProbe(failure = ProbeFailure.CLEANUP_FAILED),
                teeProbe = matchingProbe(SecurityLevel.TRUSTED_ENVIRONMENT),
            )

        assertEquals(ProbeStatus.AVAILABLE, status)
        assertEquals(ProbeStatus.UNVERIFIED, profiles[0].status)
        assertEquals(ProbeStatus.AVAILABLE, profiles[1].status)
    }
}
