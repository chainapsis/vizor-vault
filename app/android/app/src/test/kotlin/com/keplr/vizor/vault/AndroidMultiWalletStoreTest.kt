package com.keplr.vizor.vault

import android.app.Activity
import android.os.Build
import android.security.keystore.KeyProperties
import java.lang.reflect.Proxy
import java.nio.ByteBuffer
import javax.crypto.Cipher
import javax.crypto.spec.SecretKeySpec
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class AndroidMultiWalletStoreTest {
    private lateinit var activityController: ActivityController<Activity>
    private lateinit var activity: Activity

    @Before
    fun setUp() {
        activityController = Robolectric.buildActivity(Activity::class.java).setup()
        activity = activityController.get()
    }

    @After
    fun tearDown() {
        activityController.pause().stop().destroy()
    }

        @Test
        fun publicCapacityReadDistinguishesEmptyPartialAndFullStores() {
            val fixture = fixture()
            assertFalse(fixture.capacityReached())
            fixture.installRootAndDocument()
    
            fixture.wallet.capacityFull = false
            assertFalse(fixture.capacityReached())
            fixture.wallet.capacityFull = true
            assertTrue(fixture.capacityReached())
    
            assertEquals(2, fixture.wallet.capacityHintCalls)
            fixture.close()
        }

        @Test
        fun capacityUsesTheCurrentOwnerOnlyUntilRetirement() {
            fixture().use { fixture ->
                fixture.installRootAndDocument()
                fixture.wallet.capacityFull = true
                expect(VaultFailureCode.BUSY) { fixture.publicCapacityOnSameGate() }
                assertTrue(fixture.ownedCapacity())
                fixture.retireOwner()
                expect(VaultFailureCode.CANCELLED) { fixture.ownedCapacity() }
                assertTrue(fixture.publicCapacityOnSameGate())
                assertEquals(2, fixture.wallet.capacityHintCalls)
                fixture.assertReplacementOwnerAvailable()
            }
        }

        @Test
        fun capacityFailsClosedForCorruptUnavailableUncertainAndMissingStates() {
            val failures = mapOf(
                WalletOrphanCode.CUSTODY_MISSING to VaultFailureCode.CUSTODY_MISSING,
                WalletOrphanCode.DOCUMENT_ONLY to VaultFailureCode.CUSTODY_MISSING,
                WalletOrphanCode.CORRUPT to VaultFailureCode.CORRUPT,
                WalletOrphanCode.INTERRUPTED_SETUP to VaultFailureCode.UNAVAILABLE,
                WalletOrphanCode.UNAVAILABLE to VaultFailureCode.UNAVAILABLE,
                WalletOrphanCode.UNCERTAIN to VaultFailureCode.UNAVAILABLE,
                99 to VaultFailureCode.CORRUPT,
            )
            for ((state, code) in failures) {
                fixture().use { f ->
                    f.installRootAndDocument()
                    f.wallet.observeState = state
                    f.wallet.observeFlags = 0
                    expect(code) { f.capacityReached() }
                    assertEquals(0, f.wallet.capacityHintCalls)
                }
            }
        }

        @Test
        fun additionTransferPollsItsDrainThenClaimIsSingleUse() {
            val fixture = fixture()
            fixture.wallet.additionBeginOutcomes.addAll(listOf(7, 0))
            fixture.wallet.beginAdditionTransfer(
                current = { true },
                now = { 1_000L },
                pause = {},
            )
    
            assertEquals(2, fixture.wallet.additionBeginCalls)
            fixture.wallet.claimAdditionRecovery()
            assertEquals(1, fixture.wallet.additionClaimCalls)
            expect(VaultFailureCode.CANCELLED) {
                fixture.wallet.claimAdditionRecovery()
            }
            assertEquals(2, fixture.wallet.additionClaimCalls)
            fixture.close()
        }

        @Test
        fun genericLockRevokesClaimedAdditionBeforeARecoveryRetry() {
            val fixture = fixture()
            fixture.wallet.beginAdditionTransfer(current = { true }, pause = {})
            fixture.wallet.claimAdditionRecovery()
    
            fixture.wallet.lockUntilSettled(current = { true }, pause = {})
    
            expect(VaultFailureCode.CANCELLED) {
                fixture.wallet.claimAdditionRecovery()
            }
            assertEquals(1, fixture.wallet.lockCount)
            fixture.close()
        }

        @Test fun successfulCredentialAuthorizationWithoutIdentityBlocksCustody() {
            val fixture = fixture()
            fixture.installRootAndDocument()
            fixture.wallet.credentialIdentity = ByteArray(0)
    
            fixture.expectActionFailure(VaultFailureCode.STORAGE, kind = 3)
    
            assertEquals(1, fixture.wallet.acknowledgeCalls)
            assertTrue(fixture.hasCleanupFault)
            assertTrue(fixture.wallet.lockCount > 0)
            fixture.close()
        }

        @Test fun successfulReadAuthorizationWithoutIdentityCannotReadOrSign() {
            val fixture = fixture()
            fixture.installRootAndDocument()
            fixture.wallet.credentialIdentity = ByteArray(0)
            val prepared = fixture.store.prepareRoundSigning(ByteArray(32) { 0x42 })
            val lifetime = activeLifetime()
            val ticket = lifetime.reserve()
            try {
                expect(VaultFailureCode.STORAGE) {
                    prepared.finishWithPasscode(PIN.copyOf(), lifetime, ticket)
                }
                assertTrue(fixture.hasCleanupFault)
                assertTrue(fixture.wallet.lockCount > 0)
                assertEquals(0, fixture.wallet.authorizedSelectedReads)
                assertEquals(0, fixture.native.roundFinishes)
            } finally {
                lifetime.cancel(ticket)
                prepared.close()
                fixture.close()
            }
        }

        @Test
        fun definitiveAckRemainsSuccessWhenLifecycleCancellationArrivesAfterTheAckCall() {
            val fixture = fixture()
            fixture.installRootAndDocument()
            fixture.wallet.changeDocument = true
            val lifetime = activeLifetime()
            fixture.wallet.afterAck = { lifetime.background() }
            val prepared = fixture.store.prepareWalletAction(5, PIN.copyOf(), ByteArray(0))
            val ticket = lifetime.reserve()
    
            val packet = try {
                prepared.finish(prepared.cipher, lifetime, ticket)
            } finally {
                prepared.close()
            }
    
            assertEquals(0, ByteBuffer.wrap(packet).int)
            assertEquals(0, fixture.wallet.lockCount)
            packet.fill(0)
            fixture.close()
        }

        @Test
        fun restoredWalletWritesExactSetupMetadataWithoutReissuingAdditionTicket() {
            val fixture = fixture()
            fixture.installRootAndDocument()
            fixture.wallet.beginAdditionTransfer(current = { true }, pause = {})
            fixture.wallet.claimAdditionRecovery()
            val creation = fixture.store.prepareCreation(AndroidVaultProfile.TEE, PIN.copyOf())
            val lifetime = activeLifetime()
            val ticket = lifetime.reserve()
    
            try {
                creation.completeRestoreAndPersist(
                    creation.cipher,
                    ByteArray(32) { 9 },
                    lifetime,
                    ticket,
                ).fill(0)
            } finally {
                creation.close()
            }
    
            assertEquals(1, fixture.wallet.additionBeginCalls)
            assertEquals(1, fixture.wallet.additionClaimCalls)
            assertArrayEquals(
                byteArrayOf(2) + VaultSetupMonth.local().toByteArray(),
                fixture.wallet.lastSetupMetadata,
            )
            fixture.close()
        }

        @Test
        fun creationClosePropagatesStagedBiometricCleanupFailureAndBlocksItsUse() {
            val fixture = fixture()
            fixture.installRootAndDocument()
            val pending = AndroidVaultBiometrics.PendingEnrollment(
                activity, WalletCredentialMethod.PASSWORD,
                ByteArray(16) { 21 }, ByteArray(12), ByteArray(48),
                cleanupMaterial = { _, _ -> throw java.io.IOException("injected staged cleanup failure") },
                blockCustody = { fixture.blockGate() },
            )
            val creation = fixture.store.prepareCreation(AndroidVaultProfile.TEE, PIN.copyOf())
            creation.attachSetupBiometric(pending)
    
            expect(VaultFailureCode.STORAGE) { creation.close() }
    
            assertTrue(fixture.hasCleanupFault)
            fixture.close()
        }

        @Test
        fun networkEntryForwardsOnlyItsExactTokenToTheSelectedWalletRead() {
            val fixture = fixture()
            fixture.installRootAndDocument()
            val networkToken = ByteArray(32) { 0x24 }
            fixture.native.networkPreparation = { token, payload ->
                assertArrayEquals(networkToken, token)
                assertArrayEquals(fixture.native.expected, payload)
                0
            }
    
            fixture.finishRead(fixture.store.prepareNetworkEntry(networkToken)).fill(0)
    
            assertEquals(1, fixture.wallet.selectedReadNetworkTokens.size)
            assertArrayEquals(networkToken, fixture.wallet.selectedReadNetworkTokens[0])
            fixture.close()
        }

        @Test fun phraseCredentialSettlementDefersTheProtectedReadAndCannotBeConsumedTwice() {
            val fixture = fixture()
            fixture.installRootAndDocument()
            val lifetime = activeLifetime(); val ticket = lifetime.reserve()
            val read = fixture.store.preparePhraseReveal(ByteArray(32) { 0x31 })
            try {
                read.prepareWithCredential(PIN.copyOf(), lifetime, ticket).use { attempt ->
                    assertTrue(attempt.commit(lifetime, ticket).isEmpty())
                }
                assertEquals(0, fixture.wallet.selectedReadCalls)
                assertTrue(fixture.native.phrasePackets.isEmpty())
                val packet = read.consumeWords(lifetime, ticket)
                try {
                    assertEquals(1, fixture.wallet.selectedReadCalls)
                    assertEquals(1, fixture.native.phrasePackets.size)
                    expect(VaultFailureCode.CANCELLED) { read.consumeWords(lifetime, ticket) }
                    assertEquals(1, fixture.wallet.selectedReadCalls)
                } finally { packet.fill(0) }
            } finally { read.close(); lifetime.cancel(ticket); fixture.close() }
        }

        @Test fun cancellingAnAuthorizedUnconsumedPhraseErasesAndRevokesItsUnusedReadGrant() {
            for (beforeRead in listOf(false, true)) {
                val fixture = fixture(); fixture.installRootAndDocument()
                val lifetime = activeLifetime(); val ticket = lifetime.reserve()
                val read = fixture.store.preparePhraseReveal(ByteArray(32) { 0x31 })
                try {
                    read.prepareWithCredential(PIN.copyOf(), lifetime, ticket).use { attempt ->
                        assertTrue(attempt.commit(lifetime, ticket).isEmpty())
                    }
                    val cancelled = fixture.wallet.cancelCount
                    if (beforeRead) {
                        lifetime.cancel(ticket)
                        expect(VaultFailureCode.CANCELLED) { read.consumeWords(lifetime, ticket) }
                    } else read.close()
                    assertEquals(cancelled + 1, fixture.wallet.cancelCount)
                    assertEquals(0, fixture.wallet.selectedReadCalls)
                    assertTrue(fixture.native.phrasePackets.isEmpty())
                } finally { read.close(); lifetime.cancel(ticket); fixture.close() }
            }
        }

        @Test
        fun phraseReadPreservesTheNativePacketForTheWordDecoderUntilClose() {
            val fixture = fixture()
            try {
                fixture.installRootAndDocument()
                val packet = fixture.authorizeAndConsumeWords(
                    fixture.store.preparePhraseReveal(ByteArray(32) { 0x31 }),
                )
                try {
                    assertEquals(52, packet.size)
                    assertTrue(packet === fixture.native.phrasePackets.single())
                    val words = AndroidPhraseWords(packet)
                    try {
                        assertEquals(0, words.wordIndex(0))
                        assertEquals(102, words.wordIndex(23))
                        assertFalse(packet.all { it == 0.toByte() })
                        assertTrue(fixture.native.secretReferences.all { value ->
                            value.all { it == 0.toByte() }
                        })
                    } finally {
                        words.close()
                    }
                    assertTrue(packet.all { it == 0.toByte() })
                    assertTrue(fixture.native.phrasePackets.single().all { it == 0.toByte() })
                } finally {
                    packet.fill(0)
                }
            } finally {
                fixture.close()
            }
        }

        @Test
        fun phraseReadRejectsMalformedWordPacketsAndErasesTheNativeBuffer() {
            val packets = listOf(
                ByteArray(48),
                ByteArray(51),
                ByteArray(53),
            )
            for (packet in packets) {
                val fixture = fixture()
                try {
                    fixture.installRootAndDocument()
                    fixture.native.phrasePacketOverride = packet
                    expect(VaultFailureCode.NATIVE) {
                        fixture.authorizeAndConsumeWords(
                            fixture.store.preparePhraseReveal(ByteArray(32) { 0x31 }),
                        ).fill(0)
                    }
                    assertTrue(fixture.native.phrasePackets.single().all { it == 0.toByte() })
                } finally {
                    fixture.close()
                }
            }
        }

        @Test
        fun phraseReadRetainsNativeExpiryAndCancellationFailuresAndErasesTheirPackets() {
            for ((status, code) in listOf(5 to VaultFailureCode.EXPIRED, 6 to VaultFailureCode.CANCELLED)) {
                val fixture = fixture()
                try {
                    fixture.installRootAndDocument()
                    fixture.native.phrasePacketOverride = ByteBuffer.allocate(52).putInt(status).array()
                    expect(code) {
                        fixture.authorizeAndConsumeWords(
                            fixture.store.preparePhraseReveal(ByteArray(32) { 0x31 }),
                        ).fill(0)
                    }
                    assertTrue(fixture.native.phrasePackets.single().all { it == 0.toByte() })
                } finally {
                    fixture.close()
                }
            }
        }

        @Test
        fun passphraseReadForwardsItsNativeIntentButOrdinarySelectedReadsDoNot() {
            val fixture = fixture()
            fixture.installRootAndDocument()
            val token = ByteArray(32) { 0x26 }
            fixture.finishRead(fixture.store.preparePassphraseOpen(token)).fill(0)
            val phrase = fixture.store.preparePhraseReveal(ByteArray(32) { 0x31 })
            val lifetime = activeLifetime()
            val ticket = lifetime.reserve()
            try {
                phrase.prepareWithCredential(PIN.copyOf(), lifetime, ticket).use { attempt ->
                    assertTrue(attempt.commit(lifetime, ticket).isEmpty())
                }
                phrase.consumeWords(lifetime, ticket).fill(0)
            } finally {
                lifetime.cancel(ticket)
                phrase.close()
            }
            assertEquals(2, fixture.wallet.selectedReadNetworkTokens.size)
            assertArrayEquals(token, fixture.wallet.selectedReadNetworkTokens[0])
            assertTrue(fixture.wallet.selectedReadNetworkTokens[1].isEmpty())
            fixture.close()
        }

        @Test
        fun publicInventoryUsesMetadataWithoutLoadingTheProtectedRootKey() {
            val fixture = fixture()
            fixture.installRootAndDocument()
            val reads = fixture.keys.protectedLoads
            val observed = fixture.cleanupInventory()
            assertEquals(VaultInventoryState.LOCKED, observed.state)
            assertEquals(reads, fixture.keys.protectedLoads)
            assertEquals(1, fixture.keys.metadataReads)
            fixture.close()
        }

        @Test fun missingDeviceCredentialDoesNotBlockHardwareRootRead() {
            val fixture = fixture()
            fixture.installRootAndDocument()
            val reads = fixture.keys.protectedLoads
            fixture.setDeviceSecure(false)
    
            fixture.finishAction(kind = 1).fill(0)
    
            assertEquals(reads + 1, fixture.keys.protectedLoads)
            fixture.close()
        }

        @Test fun rootReadDoesNotRequireAnAuthenticatedCryptoObject() {
            val fixture = fixture()
            fixture.installRootAndDocument()
            val prepared = fixture.store.prepareWalletAction(1, PIN.copyOf(), ByteArray(0))
            val lifetime = activeLifetime()
            val ticket = lifetime.reserve()
    
            val packet = try {
                prepared.finish(null, lifetime, ticket)
            } finally {
                lifetime.cancel(ticket)
                prepared.close()
            }
    
            assertEquals(0, ByteBuffer.wrap(packet).int)
            packet.fill(0)
            fixture.close()
        }

        @Test fun rejectedSelectedSessionReadReleasesTheStorageOwner() {
            fixture().use { fixture ->
                fixture.installRootAndDocument()
                fixture.wallet.selectionSessionOutcome = 6
                val reads = fixture.keys.protectedLoads
    
                expect(VaultFailureCode.CANCELLED) {
                    fixture.store.prepareRoundSigning(ByteArray(32) { 0x41 })
                }
    
                assertEquals(reads, fixture.keys.protectedLoads)
                assertEquals(0, fixture.wallet.selectedAuthorizationReservations)
                assertEquals(0, fixture.native.roundFinishes)
                fixture.retireOwner()
                fixture.assertReplacementOwnerAvailable()
            }
        }

        @Test fun roundSigningCannotBypassTheSelectedWalletPasscodePath() {
            val fixture = fixture()
            fixture.installRootAndDocument()
            val prepared = fixture.store.prepareRoundSigning(ByteArray(32) { 0x41 })
            val lifetime = activeLifetime()
            val ticket = lifetime.reserve()
            expect(VaultFailureCode.INVALID_INPUT) { prepared.finish(null, lifetime, ticket) }
            assertEquals(0, fixture.wallet.selectedAuthorizationReservations)
            assertEquals(0, fixture.native.roundFinishes)
            prepared.close()
            fixture.close()
        }

        @Test fun staleViewingAtRoundFinishIsUnavailableWithoutPublishing() {
            fixture().use { fixture ->
                fixture.installRootAndDocument()
                fixture.native.signingStatus = 15
                val lifetime = activeLifetime()
                val ticket = lifetime.reserve()
                fixture.store.prepareRoundSigning(ByteArray(32) { 0x42 }).use { prepared ->
                    expect(VaultFailureCode.UNAVAILABLE) {
                        prepared.finishWithPasscode(PIN.copyOf(), lifetime, ticket)
                    }
                }
                lifetime.cancel(ticket)
                assertEquals(1, fixture.native.roundFinishes)
                assertTrue(fixture.native.roundPackets.single().all { it == 0.toByte() })
            }
        }

        @Test fun roundFinishNetworkMismatchInvalidatesViewingBeforeReportingNumericRefusal() {
            for (status in listOf(32, 33, 11)) {
                fixture().use { fixture ->
                    fixture.installRootAndDocument()
                    fixture.native.viewingReady = true
                    fixture.native.signingStatus = status
                    val scheduler = RoundScheduler()
                    var submit: (() -> Unit)? = null
                    val presenter = object : WalletPasscodePresenter {
                        override fun present(
                            authorizationDetail: WalletPinAuthorizationDetail,
                            presentationOwner: WalletPasscodePresentationOwner,
                            attempt: (ByteArray, (Result<ByteArray?>) -> Unit) -> Unit,
                            completed: (Result<ByteArray?>) -> Unit,
                        ): WalletCredentialHandle {
                            assertEquals(WalletPinAuthorizationDetail.Sign, authorizationDetail)
                            submit = { attempt(PIN.copyOf(), completed) }
                            return object : WalletCredentialHandle {
                                override fun close() { submit = null }
                                override fun prepareBiometrics(ready: (Boolean) -> Unit) = ready(false)
                            }
                        }
                    }
                    val sessions = Proxy.newProxyInstance(
                        VaultNativeSessions::class.java.classLoader,
                        arrayOf(VaultNativeSessions::class.java),
                    ) { _, method, arguments ->
                        if (method.name in sessionMethods) testSessionReply(arguments)
                        else error("No native session command expected at refused round finish")
                    } as VaultNativeSessions
                    val coordinator = AndroidVaultCoordinator(
                        store = { exact -> check(exact === fixture.owner); fixture.store },
                        admission = AndroidRustAdmission(), scheduler = scheduler, sessions = sessions,
                        owner = { fixture.owner }, onCustodyAdmission = {}, nativeAccess = fixture.native,
                        passcodePresenter = presenter,
                        biometricPresenter = object : WalletBiometricPresenter {
                            override fun captureSigningAuthorization() =
                                WalletSigningAuthorization(null, WalletSigningPolicy.CREDENTIAL)
                            override fun isConfigured(binding: WalletCredentialBinding) = false
                            override fun present(binding: WalletCredentialBinding,
                                completed: (AndroidVaultBiometrics.Outcome) -> Unit): AutoCloseable =
                                error("Credential-only signing must not request biometrics")
                        },
                    )
                    coordinator.resume()
                    val results = mutableListOf<Result<ByteArray>>()
                    val invalidationsAtReply = mutableListOf<Int>()
                    coordinator.finishRound("ab".repeat(32), ByteArray(32) { 7 }) {
                        invalidationsAtReply += fixture.native.viewingInvalidates
                        results += it
                    }
                    scheduler.drain()
                    assertEquals(0, fixture.native.roundFinishes)
                    checkNotNull(submit).invoke()
                    scheduler.drain()
                    val failure = results.single().exceptionOrNull() as VaultFailure
                    assertEquals(VaultFailureCode.NATIVE, failure.code)
                    if (status == 32) {
                        // Unassigned statuses must not cross the typed refusal boundary.
                        assertNull(failure.nativeStatus)
                        assertEquals(mapOf("code" to "native"), failure.signingErrorResult())
                    } else {
                        assertEquals(status.toLong(), failure.nativeStatus)
                        assertEquals(mapOf("nativeStatus" to status.toLong()), failure.signingErrorResult())
                    }
                    val expectedInvalidations = if (status == 11) 1 else 0
                    assertEquals("status $status", listOf(expectedInvalidations), invalidationsAtReply)
                    assertEquals(expectedInvalidations, fixture.native.viewingInvalidates)
                    assertEquals(status != 11, fixture.native.viewingReady)
                    assertEquals(1, fixture.native.roundFinishes)
                    assertTrue(fixture.native.roundPackets.single().all { it == 0.toByte() })
                    assertFalse(coordinator.isBusy)
                    assertFalse(coordinator.hasCleanupFault)
                }
            }
        }

        @Test fun everyRequestRefusalKeepsItsCauseAtSigning() {
            // The round reports the cause to Flutter only if the finish keeps it.
            for (status in vaultRequestRefusalStatuses) {
                val fixture = fixture()
                fixture.installRootAndDocument()
                fixture.native.signingStatus = status
                val prepared = fixture.store.prepareRoundSigning(ByteArray(32) { 0x44 })
                val lifetime = activeLifetime()
                val ticket = lifetime.reserve()
                try {
                    prepared.finishWithPasscode(PIN.copyOf(), lifetime, ticket)
                    fail("Expected native refusal for status $status")
                } catch (failure: VaultFailure) {
                    assertEquals("status $status", status.toLong(), failure.nativeStatus)
                    assertEquals("status $status", VaultFailureCode.NATIVE, failure.code)
                    // Identity and network mismatches both end viewing at this fresh read.
                    assertEquals("status $status", status == 3 || status == 11, failure.invalidatesViewing)
                }
                assertEquals(1, fixture.native.roundFinishes)
                lifetime.cancel(ticket)
                prepared.close()
                fixture.close()
            }
            assertEquals("vault_pq_transparent_not_owned",
                androidVaultChannelCode(VaultFailureCode.PQ_TRANSPARENT_NOT_OWNED))
        }

        @Test fun accountVerificationUsesKindEightAndTheExactLeaseWithoutReadingSecretMaterial() {
            val fixture = fixture(); fixture.installRootAndDocument()
            val lease = ByteArray(32) { 0x43 }
            val rootLoads = fixture.keys.protectedLoads
            val lifetime = activeLifetime(); val ticket = lifetime.reserve()
            fixture.store.prepareAccountDisclosureAuthorization(lease).use { authorization ->
                assertEquals(rootLoads + 1, fixture.keys.protectedLoads)
                authorization.prepareWithCredential(PIN.copyOf(), lifetime, ticket).use { attempt ->
                    assertEquals(0, fixture.wallet.accountVerificationAcks)
                    assertEquals(0, fixture.wallet.selectedReadCalls)
                    assertTrue(attempt.commit(lifetime, ticket).isEmpty())
                }
            }
            assertEquals(rootLoads + 2, fixture.keys.protectedLoads)
            assertEquals(1, fixture.wallet.accountVerificationAcks)
            assertArrayEquals(lease, fixture.wallet.lastSelectedIntent)
            assertEquals(0, fixture.wallet.authorizedSelectedReads)
            assertEquals(0, fixture.wallet.selectedReadCalls)
            assertEquals(0, fixture.native.roundFinishes)
            // The shielded-only account QR never derives keys from the seed.
            assertEquals(0, fixture.native.pqAccountQrCalls)
            fixture.close()
        }

        @Test fun aSuccessfulCheckNotifiesClearedFailuresWithoutAnExtraByte() {
            val fixture = fixture(); fixture.installRootAndDocument()
            val lifetime = activeLifetime(); val ticket = lifetime.reserve()
            fixture.store.prepareAccountDisclosureAuthorization(ByteArray(32) { 0x45 }).use { authorization ->
                authorization.prepareWithCredential(PIN.copyOf(), lifetime, ticket).use { attempt ->
                    assertTrue(attempt.commit(lifetime, ticket).isEmpty())
                }
            }
            assertEquals(1, fixture.clearedFailureSignals)
            assertTrue(checkNotNull(fixture.wallet.ackReply).extra.isEmpty())
            fixture.close()
        }

        @Test fun accountVerificationRejectsAnUnexpectedGrantInsteadOfCallingProtectedRead() {
            val fixture = fixture(); fixture.installRootAndDocument()
            fixture.wallet.accountAckToken = ByteArray(32) { 0x31 }
            val lifetime = activeLifetime(); val ticket = lifetime.reserve()
            fixture.store.prepareAccountDisclosureAuthorization(ByteArray(32) { 0x44 }).use { authorization ->
                authorization.prepareWithCredential(PIN.copyOf(), lifetime, ticket).use { attempt ->
                    expect(VaultFailureCode.NATIVE) { attempt.commit(lifetime, ticket) }
                }
            }
            assertEquals(0, fixture.wallet.selectedReadCalls)
            assertEquals(0, fixture.native.roundFinishes)
            fixture.close()
        }

        @Test fun throwingFailureReportErasesTheUntransferredReadGrant() = fixture().use { fixture ->
            fixture.installRootAndDocument()
            fixture.wallet.ackExtra = byteArrayOf(1)
            fixture.onClearedFailures = { throw VaultFailure(VaultFailureCode.NATIVE) }
            val lifetime = activeLifetime()
            val ticket = lifetime.reserve()
            val read = fixture.store.preparePhraseReveal(ByteArray(32) { 1 })
            read.use {
                (read as VaultWordRead).prepareWithCredential(PIN.copyOf(), lifetime, ticket).use { attempt ->
                    expect(VaultFailureCode.NATIVE) { attempt.commit(lifetime, ticket) }
                }
            }
            val reply = checkNotNull(fixture.wallet.ackReply)
            assertTrue(reply.token.all { it == 0.toByte() })
            assertTrue(reply.extra.all { it == 0.toByte() })
            lifetime.cancel(ticket)
        }

        @Test fun throwingCancellationErasesBothPreparedAttemptsBeforeTheParentCloses() {
            for (selected in listOf(true, false)) fixture().use { fixture ->
                fixture.installRootAndDocument()
                val wallet = fixture.wallet
                val lifetime = activeLifetime()
                val ticket = lifetime.reserve()
                val read = if (selected) fixture.store.prepareAccountDisclosureAuthorization(ByteArray(32) { 1 })
                    else fixture.store.prepareWalletAction(1, PIN.copyOf(), ByteArray(0))
                read.use {
                    val attempt = if (selected) (read as VaultSelectedAuthorization)
                        .prepareWithCredential(PIN.copyOf(), lifetime, ticket)
                    else (read as VaultCredentialAction).prepareFirstFactor(null, lifetime, ticket)
                    val identity = checkNotNull(attempt.binding).walletId
                    assertTrue(identity.any { it != 0.toByte() })
                    wallet.failCancellation = true
                    expect(VaultFailureCode.NATIVE) { attempt.close() }
                    assertTrue(identity.all { it == 0.toByte() })
                    wallet.assertAttemptErased()
                    attempt.close()
                    assertEquals(1, wallet.cancelCount)
                }
                lifetime.cancel(ticket)
            }
        }

        @Test fun cancellingPreparedAccountVerificationCancelsOnlyItsWalletAttempt() {
            val fixture = fixture(); fixture.installRootAndDocument()
            val lifetime = activeLifetime(); val ticket = lifetime.reserve()
            fixture.store.prepareAccountDisclosureAuthorization(ByteArray(32) { 0x45 }).use { authorization ->
                authorization.prepareWithCredential(PIN.copyOf(), lifetime, ticket).close()
            }
            assertEquals(1, fixture.wallet.cancelCount)
            assertEquals(0, fixture.wallet.accountVerificationAcks)
            assertEquals(0, fixture.wallet.selectedReadCalls)
            fixture.close()
        }

        @Test fun quantumStorageAccountQrIsAPurposeSixReadBoundToTheRevealIdAndClearsTheRecord() {
            val fixture = fixture(); fixture.installRootAndDocument()
            val operation = ByteArray(32) { 0x48 }
            val lifetime = activeLifetime(); val ticket = lifetime.reserve()
            val prepared = fixture.store.preparePqAccountQr(operation)
            try {
                expect(VaultFailureCode.INVALID_INPUT) {
                    (prepared as VaultProtectedRead).finish(null, lifetime, ticket)
                }
                assertEquals(0, fixture.wallet.selectedAuthorizationReservations)
                prepared.prepareWithCredential(PIN.copyOf(), lifetime, ticket).use { attempt ->
                    assertEquals(0, fixture.wallet.selectedReadCalls)
                    assertEquals(0, fixture.native.pqAccountQrCalls)
                    val display = attempt.commit(lifetime, ticket)
                    assertArrayEquals(syntheticPqAccountQrDisplay(), display)
                    display.fill(0)
                }
            } finally { prepared.close(); lifetime.cancel(ticket) }
            assertArrayEquals(byteArrayOf(6) + operation, fixture.wallet.lastSelectedIntent)
            assertEquals(1, fixture.wallet.authorizedSelectedReads)
            assertEquals(1, fixture.native.pqAccountQrCalls)
            assertTrue("The record reached Rust only in a direct buffer", fixture.native.pqAccountQrRecordsMatched)
            assertTrue(fixture.native.pqAccountQrBuffers.single().isDirect)
            val cleared = ByteArray(fixture.native.pqAccountQrBuffers.single().capacity())
            fixture.native.pqAccountQrBuffers.single().duplicate().apply { clear() }.get(cleared)
            assertTrue(cleared.all { it == 0.toByte() })
            assertTrue(fixture.native.pqAccountQrPackets.single().all { it == 0.toByte() })
            assertEquals(0, fixture.native.roundFinishes)
            fixture.close()
        }

        @Test fun quantumStorageAccountQrRefusalsKeepTheirCauseAndEraseThePacket() {
            val cases = listOf(
                ByteBuffer.allocate(4).putInt(32).array() to VaultFailureCode.NATIVE,
                ByteBuffer.allocate(4).putInt(11).array() to VaultFailureCode.NETWORK_MISMATCH,
                ByteBuffer.allocate(4).putInt(3).array() to VaultFailureCode.BINDING_MISMATCH,
                ByteBuffer.allocate(4).putInt(15).array() to VaultFailureCode.UNAVAILABLE,
            )
            for ((packet, code) in cases) {
                val fixture = fixture(); fixture.installRootAndDocument()
                fixture.native.pqAccountQrPacketOverride = packet
                val lifetime = activeLifetime(); val ticket = lifetime.reserve()
                val prepared = fixture.store.preparePqAccountQr(ByteArray(32) { 0x49 })
                try {
                    prepared.prepareWithCredential(PIN.copyOf(), lifetime, ticket).use { attempt ->
                        expect(code) { attempt.commit(lifetime, ticket) }
                    }
                } finally { prepared.close(); lifetime.cancel(ticket) }
                assertEquals(1, fixture.native.pqAccountQrCalls)
                assertTrue(fixture.native.pqAccountQrPackets.single().all { it == 0.toByte() })
                fixture.close()
            }
        }

        @Test fun aQuantumSafeReadReleasesItsTokenAfterTheRevealSoNoUnusedGrantRemains() {
            for (refused in listOf(false, true)) {
                val fixture = fixture(); fixture.installRootAndDocument()
                if (refused) {
                    // The reveal fails without deriving, as when it is cancelled before.
                    val packet = ByteBuffer.allocate(4).putInt(15).array()
                    fixture.native.pqAccountQrPacketOverride = packet
                }
                val lifetime = activeLifetime(); val ticket = lifetime.reserve()
                val prepared = fixture.store.preparePqAccountQr(ByteArray(32) { 0x4b })
                try {
                    prepared.prepareWithCredential(PIN.copyOf(), lifetime, ticket).use { attempt ->
                        val cancelled = fixture.wallet.cancelCount
                        if (refused) expect(VaultFailureCode.UNAVAILABLE) { attempt.commit(lifetime, ticket) }
                        else attempt.commit(lifetime, ticket).fill(0)
                        // Rust withdraws a reveal grant when its read's token is released.
                        assertEquals(cancelled + 1, fixture.wallet.cancelCount)
                    }
                } finally { prepared.close(); lifetime.cancel(ticket) }
                fixture.close()
            }
        }

        @Test fun quantumStorageReadKeepsPurposeSixAndNeverUsesViewingExport() {
            val fixture = fixture(); fixture.installRootAndDocument()
            val operation = ByteArray(32) { 0x4a }
            val lifetime = activeLifetime(); val ticket = lifetime.reserve()
            fixture.store.preparePqAccountQr(operation).use { prepared ->
                prepared.prepareWithCredential(PIN.copyOf(), lifetime, ticket).use { attempt ->
                    attempt.commit(lifetime, ticket).fill(0)
                }
            }
            lifetime.cancel(ticket)
            assertArrayEquals(byteArrayOf(6) + operation, fixture.wallet.lastSelectedIntent)
            assertEquals(1, fixture.native.pqAccountQrCalls)
            fixture.close()
        }

        @Test fun closingSelectedPasscodeBeforeSubmitDoesNotReserveAnAttempt() {
            val fixture = fixture()
            fixture.installRootAndDocument()
            val operation = ByteArray(32) { 0x43 }
            fixture.store.prepareRoundSigning(operation).close()
    
            assertEquals(0, fixture.wallet.selectedAuthorizationReservations)
            assertEquals(0, fixture.wallet.authorizedSelectedReads)
            fixture.close()
        }

        @Test fun presentationRejectsAStaleSessionBeforeProtectedKeyRead() {
            val fixture = fixture()
            fixture.installRootAndDocument()
            val reads = fixture.keys.protectedLoads
            val stale = fixture.wallet.selectionSession.copyOf().also { it[0]++ }
    
            expect(VaultFailureCode.CANCELLED) {
                fixture.store.preparePresentation("Name".encodeToByteArray(), 3, stale)
            }
    
            assertEquals(reads, fixture.keys.protectedLoads)
            fixture.close()
        }

        @Test fun presentationBindsCommandTwelveAndDurableCommitToTheCapturedSession() {
            val fixture = fixture()
            fixture.installRootAndDocument()
            val session = fixture.wallet.selectionSession.copyOf()
            fixture.wallet.changeDocument = true
    
            fixture.finishRead(fixture.store.preparePresentation("Name".encodeToByteArray(), 3, session))
    
            assertArrayEquals(session, fixture.wallet.lastPresentationSession)
            fixture.close()
        }

        @Test fun lockAndSameSlotReopenEpochChangeRejectsPresentationBeforeDurableCommit() {
            val fixture = fixture()
            fixture.installRootAndDocument()
            val session = fixture.wallet.selectionSession.copyOf()
            fixture.wallet.changeDocument = true
            fixture.wallet.afterPresentationPrepare = { fixture.wallet.selectionSession[0]++ }
    
            expect(VaultFailureCode.CANCELLED) {
                fixture.finishRead(fixture.store.preparePresentation("Name".encodeToByteArray(), 3, session))
            }
    
            assertArrayEquals(session, fixture.wallet.lastPresentationSession)
            fixture.close()
        }

    @Test
    fun setupCommandsFollowRustOrderAndReleaseCheckedToken() {
        fixture().use { f ->
            val lifetime = activeLifetime()
            val ticket = lifetime.reserve()
            val draft = ByteArray(32) { 0x19 }
            lateinit var creation: VaultProtectedCreation
            val creationValue = f.store.prepareCreation(AndroidVaultProfile.TEE, PIN.copyOf())
            creation = creationValue
            assertEquals(listOf(34, 0), f.wallet.commandOrder.map { it.first })
            assertEquals(WalletRootFact.ABSENT.toByte(), f.wallet.commandOrder[0].second[7][0])
            assertEquals(WalletRootFact.ABSENT.toByte(), f.wallet.commandOrder[1].second[7][0])
            assertEquals(0, f.keys.deleteCalls)

            creation.confirmAndPersist(creation.cipher, draft, ByteArray(0), lifetime, ticket).fill(0)
            val commands = f.wallet.commandOrder.map { it.first }
            assertEquals(listOf(34, 0, 35, 34, 1, 8, 2, 3, 33, 4, 14, 33, 4), commands)

            val rootRecord = f.wallet.commandPackets.getValue(35).single()
            assertEquals(103, rootRecord[0].size)
            assertEquals(16, rootRecord[7].size)
            assertArrayEquals(f.wallet.root.copyOfRange(16, 32), rootRecord[7])
            val createDocument = f.wallet.commandPackets.getValue(1).single()
            assertArrayEquals(f.wallet.root, createDocument[0])
            assertTrue(createDocument.filterIndexed { i, _ -> i != 0 }.all { it.isEmpty() })

            val finishObserve = f.wallet.commandPackets.getValue(34).last()
            assertEquals(WalletRootFact.WRAPPED_KEY.toByte(), finishObserve[7][0])
            assertTrue(finishObserve.filterIndexed { i, _ -> i != 7 }.all { it.isEmpty() })

            val reserve = f.wallet.commandPackets.getValue(2).single()
            assertArrayEquals(f.wallet.root, reserve[0])
            assertTrue(reserve[1].isEmpty() && reserve[2].isEmpty() && reserve[3].isEmpty() && reserve[4].isEmpty())
            assertArrayEquals(CLOCK, reserve[5])
            assertTrue(reserve[6].isEmpty())
            assertArrayEquals(byteArrayOf(6), reserve[7])
            val probe = f.wallet.commandPackets.getValue(3).single()
            assertArrayEquals(f.wallet.root, probe[0])
            assertArrayEquals(PIN, probe[3])
            assertArrayEquals(CLOCK, probe[5])
            assertTrue(probe[1].isEmpty() && probe[2].isEmpty() && probe[4].isEmpty() && probe[7].isEmpty())
            assertEquals(2, f.wallet.commandPackets.getValue(33).size)
            for (commit in f.wallet.commandPackets.getValue(33)) {
                assertTrue(commit.filterIndexed { i, _ -> i != 6 }.all { it.isEmpty() })
            }
            val setup = f.wallet.commandPackets.getValue(14).single()
            assertArrayEquals(f.wallet.root, setup[0])
            assertTrue(setup[1].isEmpty() && setup[2].isEmpty())
            assertTrue(setup[3].isEmpty())
            assertArrayEquals(draft, setup[4])
            assertTrue(setup[5].isEmpty())
            assertEquals(32, setup[6].size)
            assertTrue(setup[6].any { it != 0.toByte() })
            assertEquals(1.toByte(), setup[7][0])
            assertEquals(VaultSetupMonth.local(), setup[7].copyOfRange(1, 8).decodeToString())

            assertEquals(1, f.wallet.releaseCount)
            assertEquals(0, f.wallet.cancelChangeCount)
            assertTrue(f.wallet.releasedTokens.single().contentEquals(setup[6]))
            assertTrue(f.wallet.acknowledgeCalls == 2)
            creation.close()
            assertTrue(f.keys.contains())
        }
    }

    @Test
    fun setupFailureWithCommittedByteRetainsBoundBiometricFactor() {
        fixture().use { f ->
            f.installRootAndDocument()
            val lifetime = activeLifetime()
            val ticket = lifetime.reserve()
            val authorization = f.store.prepareCreation(AndroidVaultProfile.TEE, PIN.copyOf()).use {
                it.authorizeSetupPIN(lifetime, ticket)
            }
            val acksBefore = f.wallet.acknowledgeCalls
            f.wallet.commitOutcome = 5
            f.wallet.commitResult = WalletSettlementResult.COMMITTED_CHANGED
            f.wallet.cancelChangeResult = WalletSettlementResult.COMMITTED_CHANGED
            var cleanupCalled = false
            val pending = AndroidVaultBiometrics.PendingEnrollment(
                activity, WalletCredentialMethod.PIN,
                ByteArray(16) { 22 }, ByteArray(12), ByteArray(48),
                cleanupMaterial = { _, _ -> cleanupCalled = true },
                writeBinding = { _, _, _, _ -> },
            )
            val creation = f.store.prepareAuthorizedCreation(authorization)
            authorization.fill(0)
            creation.attachSetupBiometric(pending)
            try {
                expect(VaultFailureCode.STORAGE) {
                    creation.confirmAndPersist(
                        creation.cipher, ByteArray(32) { 9 }, ByteArray(0), lifetime, ticket,
                    )
                }
            } finally {
                lifetime.cancel(ticket)
                creation.close()
            }
            assertFalse(cleanupCalled)
            assertEquals(acksBefore, f.wallet.acknowledgeCalls)
            assertTrue(f.wallet.lockCount > 0)
            assertTrue(f.hasCleanupFault)
        }
    }

    @Test
    fun setupFailureWithUnchangedByteAllowsBiometricCleanup() {
        fixture().use { f ->
            f.installRootAndDocument()
            val lifetime = activeLifetime()
            val ticket = lifetime.reserve()
            val authorization = f.store.prepareCreation(AndroidVaultProfile.TEE, PIN.copyOf()).use {
                it.authorizeSetupPIN(lifetime, ticket)
            }
            val acksBefore = f.wallet.acknowledgeCalls
            f.wallet.commitOutcome = 5
            f.wallet.commitResult = WalletSettlementResult.UNCHANGED
            var cleanupCalled = false
            val pending = AndroidVaultBiometrics.PendingEnrollment(
                activity, WalletCredentialMethod.PIN,
                ByteArray(16) { 23 }, ByteArray(12), ByteArray(48),
                cleanupMaterial = { _, _ -> cleanupCalled = true },
                writeBinding = { _, _, _, _ -> },
            )
            val creation = f.store.prepareAuthorizedCreation(authorization)
            authorization.fill(0)
            creation.attachSetupBiometric(pending)
            try {
                expect(VaultFailureCode.STORAGE) {
                    creation.confirmAndPersist(
                        creation.cipher, ByteArray(32) { 9 }, ByteArray(0), lifetime, ticket,
                    )
                }
            } finally {
                lifetime.cancel(ticket)
                creation.close()
            }
            assertTrue(cleanupCalled)
            assertEquals(acksBefore, f.wallet.acknowledgeCalls)
            assertEquals(1, f.wallet.cancelChangeCount)
        }
    }

    private inner class CoordinatorFixture : AutoCloseable {
        val fixture = fixture()
        val scheduler = RoundScheduler()
        val biometric = PromptBiometricPresenter()
        var result: Result<ByteArray?>? = null
        private val sessions = Proxy.newProxyInstance(
            VaultNativeSessions::class.java.classLoader,
            arrayOf(VaultNativeSessions::class.java),
        ) { _, method, arguments ->
            if (method.name in sessionMethods) testSessionReply(arguments, { body -> scheduler.main(body) })
            else if (method.name == "reset") true
            else error("No signing session command expected")
        } as VaultNativeSessions
        val coordinator: AndroidVaultCoordinator

        init {
            fixture.installRootAndDocument()
            coordinator = AndroidVaultCoordinator(
                store = { exact -> check(exact === fixture.owner); fixture.store },
                admission = AndroidRustAdmission(),
                scheduler = scheduler,
                sessions = sessions,
                owner = { fixture.owner },
                onCustodyAdmission = {},
                nativeAccess = fixture.native,
                walletAuthorizationCancel = { true },
                passcodePresenter = MissingWalletPasscodePresenter,
                biometricPresenter = biometric,
            )
            coordinator.resume()
        }

        fun start(kind: Int = 5) {
            val passcode = PIN.copyOf()
            assertTrue(coordinator.walletAction(
                kind, passcode,
                biometricPresented = { ready -> ready(true) },
            ) { result = it })
            passcode.fill(0)
            scheduler.drain()
        }
        override fun close() = fixture.close()
    }

    @Test
    fun cancelLockOrBackgroundWhileCommitIsHeldReportsStorageInsteadOfCancelled() {
        for (action in listOf("cancel", "lock", "background")) {
            val f = coordinatorFixture()
            try {
                val entered = java.util.concurrent.CountDownLatch(1)
                val release = java.util.concurrent.CountDownLatch(1)
                f.fixture.wallet.commitEntered = entered
                f.fixture.wallet.commitRelease = release
                f.start(5)
                f.biometric.complete(AndroidVaultBiometrics.Outcome.SUCCESS)
                val worker = f.scheduler.workers.removeFirst()
                val commitThread = Thread { worker() }.also { it.start() }
                assertTrue(entered.await(2, java.util.concurrent.TimeUnit.SECONDS))
                when (action) {
                    "cancel" -> f.coordinator.cancel()
                    "lock" -> { assertTrue(f.fixture.wallet.lock()); f.coordinator.cancel() }
                    "background" -> f.coordinator.stop()
                }
                release.countDown()
                commitThread.join(2000)
                assertFalse(commitThread.isAlive)
                f.scheduler.drain()
                val failure = checkNotNull(checkNotNull(f.result).exceptionOrNull()) as VaultFailure
                assertEquals(action, VaultFailureCode.STORAGE, failure.code)
                assertEquals(1, f.fixture.wallet.commitCalls)
                assertTrue(action, f.coordinator.hasCleanupFault)
            } finally { f.close() }
        }
    }

    @Test
    fun deleteInstallFailureRefusesWithoutGateFaultAndRetriesInSameOwner() {
        val f = coordinatorFixture()
        try {
            var calls = 0
            f.fixture.ensureSecurityLog = { calls++; calls > 1 }
            f.start(5)
            f.biometric.complete(AndroidVaultBiometrics.Outcome.SUCCESS)
            f.scheduler.drain()
            val failure = checkNotNull(checkNotNull(f.result).exceptionOrNull()) as VaultFailure
            assertEquals(VaultFailureCode.RETIREMENT_REFUSED, failure.code)
            assertEquals(1, calls)
            assertEquals(0, f.fixture.wallet.commitCalls)
            assertEquals(0, f.fixture.wallet.acknowledgeCalls)
            assertEquals(1, f.fixture.wallet.cancelChangeCount)
            assertEquals(0, f.fixture.wallet.lockCount)
            assertTrue(f.fixture.owner.isCurrent)
            assertFalse(f.coordinator.hasCleanupFault)
            assertTrue("Refused removal is a verified terminal result, never a gate fault",
                verifiedCustodyCleanup(checkNotNull(f.result), f.coordinator.hasCleanupFault))
            f.result = null
            f.start(5)
            f.biometric.complete(AndroidVaultBiometrics.Outcome.SUCCESS)
            f.scheduler.drain()
            val packet = checkNotNull(checkNotNull(f.result).getOrNull())
            assertEquals(2, calls)
            assertEquals(1, f.fixture.wallet.commitCalls)
            assertEquals(0, ByteBuffer.wrap(packet).int)
            packet.fill(0)
            assertTrue(f.fixture.owner.isCurrent)
            assertFalse(f.coordinator.hasCleanupFault)
        } finally { f.close() }
    }

    private fun coordinatorFixture(): CoordinatorFixture = CoordinatorFixture()

    private class PromptBiometricPresenter : WalletBiometricPresenter {
        var presented = 0
        var completed: ((AndroidVaultBiometrics.Outcome) -> Unit)? = null
        override fun captureSigningAuthorization(): WalletSigningAuthorization =
            WalletSigningAuthorization(null, WalletSigningPolicy.CREDENTIAL)
        override fun isConfigured(binding: WalletCredentialBinding) = true
        override fun present(
            binding: WalletCredentialBinding,
            completed: (AndroidVaultBiometrics.Outcome) -> Unit,
        ): AutoCloseable {
            presented++
            this.completed = completed
            return AutoCloseable { if (this.completed === completed) this.completed = null }
        }
        fun complete(outcome: AndroidVaultBiometrics.Outcome) { checkNotNull(completed)(outcome) }
    }

    @Test
    fun biometricPromptIsPresentedAfterProbeAndBeforeCommit() {
        val f = coordinatorFixture()
        try {
            f.start(5)
            assertEquals(1, f.biometric.presented)
            assertEquals(1, f.fixture.wallet.commandPackets.getValue(3).size)
            assertEquals(0, f.fixture.wallet.commitCalls)
            assertNull(f.result)
            f.biometric.complete(AndroidVaultBiometrics.Outcome.SUCCESS)
            f.scheduler.drain()
            val packet = checkNotNull(checkNotNull(f.result).getOrNull())
            assertEquals(0, ByteBuffer.wrap(packet).int)
            assertEquals(1, f.fixture.wallet.commitCalls)
            assertEquals(1, f.fixture.wallet.acknowledgeCalls)
            packet.fill(0)
        } finally { f.close() }
    }

    @Test
    fun cancelledOrFailedBiometricPromptCancelsExactPreparedHandleWithoutCommit() {
        val cases = listOf(
            AndroidVaultBiometrics.Outcome.CANCELLED to VaultFailureCode.CANCELLED,
            AndroidVaultBiometrics.Outcome.UNAVAILABLE to VaultFailureCode.UNAVAILABLE,
            AndroidVaultBiometrics.Outcome.STORAGE to VaultFailureCode.STORAGE,
        )
        for ((outcome, code) in cases) {
            val f = coordinatorFixture()
            try {
                f.start(5)
                assertEquals(1, f.biometric.presented)
                val handle = f.fixture.wallet.lastReservedToken.copyOf()
                assertTrue(handle.any { it != 0.toByte() })
                f.biometric.complete(outcome)
                f.scheduler.drain()
                val failure = checkNotNull(f.result).exceptionOrNull() as VaultFailure
                assertEquals(code, failure.code)
                assertEquals(0, f.fixture.wallet.commitCalls)
                assertEquals(0, f.fixture.wallet.acknowledgeCalls)
                assertEquals(1, f.fixture.wallet.cancelChangeCount)
                assertTrue(f.fixture.wallet.cancelChangeTokens.single().contentEquals(handle))
                handle.fill(0)
            } finally { f.close() }
        }
    }

    @Test
    fun lockDuringBiometricPromptCancelsExactHandleWithoutCommit() {
        val f = coordinatorFixture()
        try {
            f.start(5)
            assertEquals(1, f.biometric.presented)
            val handle = f.fixture.wallet.lastReservedToken.copyOf()
            assertTrue(f.fixture.wallet.lock())
            f.coordinator.cancel()
            f.scheduler.drain()
            val failure = checkNotNull(f.result).exceptionOrNull() as VaultFailure
            assertEquals(VaultFailureCode.CANCELLED, failure.code)
            assertEquals(0, f.fixture.wallet.commitCalls)
            assertEquals(0, f.fixture.wallet.acknowledgeCalls)
            assertEquals(1, f.fixture.wallet.cancelChangeCount)
            assertTrue(f.fixture.wallet.cancelChangeTokens.single().contentEquals(handle))
            assertEquals(1, f.fixture.wallet.lockCount)
            handle.fill(0)
        } finally { f.close() }
    }

    @Test
    fun acknowledgementPollsThroughPendingWithTheSameHandle() {
        fixture().use { f ->
            f.installRootAndDocument()
            f.wallet.ackPending = 2
            val packet = f.finishAction(kind = 1)
            assertEquals(0, ByteBuffer.wrap(packet).int)
            assertEquals(3, f.wallet.acknowledgeCalls)
            assertEquals(3, f.wallet.ackHandles.size)
            val expected = f.wallet.ackHandles[0]
            assertTrue(expected.any { it != 0.toByte() })
            assertTrue(f.wallet.ackHandles.all { it.contentEquals(expected) })
            assertArrayEquals(f.wallet.lastReservedToken, expected)
            packet.fill(0)
        }
    }

    @Test
    fun committedChangedAckRetiresOnlyAuthenticatedBiometricBeforeAcknowledgement() {
        fixture().use { f ->
            f.installRootAndDocument()
            f.wallet.changeDocument = true
            val expected = f.wallet.credentialIdentity.copyOf()
            var retired = false
            f.onRetireBiometricEnrollment = { binding ->
                assertEquals(WalletCredentialMethod.PIN, binding.method)
                assertArrayEquals(expected.copyOfRange(1, 17), binding.walletId)
                assertEquals(0, f.wallet.acknowledgeCalls)
                retired = true
            }
            f.wallet.afterAck = { assertTrue(retired) }
            val packet = f.finishAction(kind = 5)
            assertEquals(0, ByteBuffer.wrap(packet).int)
            assertTrue(retired)
            assertEquals(1, f.wallet.acknowledgeCalls)
            assertEquals(0, f.wallet.cancelChangeCount)
            packet.fill(0)
        }
    }

    @Test
    fun failedCommitCarriesRiskedWriteBeforeFailingAndNeverAcknowledges() {
        data class Case(
            val outcome: Int,
            val result: Int?,
            val omit: Boolean,
        )
        val cases = listOf(
            Case(5, WalletSettlementResult.UNCERTAIN, false),
            Case(5, WalletSettlementResult.UNKNOWN_HANDLE, false),
            Case(6, WalletSettlementResult.COMMITTED_CHANGED, false),
            Case(5, null, true),
        )
        for (case in cases) {
            fixture().use { f ->
                f.installRootAndDocument()
                f.wallet.commitOutcome = case.outcome
                f.wallet.commitResult = case.result
                f.wallet.omitCommitByte = case.omit
                val prepared = f.store.prepareWalletAction(1, PIN.copyOf(), ByteArray(0))
                val lifetime = activeLifetime()
                val ticket = lifetime.reserve()
                try {
                    expect(VaultFailureCode.STORAGE) {
                        prepared.finish(prepared.cipher, lifetime, ticket)
                    }
                    assertTrue(prepared.durableMutation)
                    assertEquals(0, f.wallet.acknowledgeCalls)
                    assertTrue(f.wallet.lockCount > 0)
                } finally {
                    lifetime.cancel(ticket)
                    prepared.close()
                }
            }
        }
    }

    @Test
    fun deleteInstallFailureRefusesBeforeCommitAndRetriesAfterInstall() {
        fixture().use { f ->
            f.installRootAndDocument()
            var calls = 0
            f.ensureSecurityLog = {
                calls++
                calls > 1
            }
            expect(VaultFailureCode.RETIREMENT_REFUSED) { f.finishAction(kind = 5) }
            assertEquals(1, calls)
            assertEquals(0, f.wallet.commitCalls)
            assertEquals(0, f.wallet.acknowledgeCalls)
            assertEquals(1, f.wallet.cancelChangeCount)
            assertEquals(0, f.wallet.lockCount)
            val packet = f.finishAction(kind = 5)
            assertEquals(2, calls)
            assertEquals(1, f.wallet.commitCalls)
            assertEquals(0, ByteBuffer.wrap(packet).int)
            packet.fill(0)
        }
    }

    @Test
    fun deleteUncertainCommitDoesNotRetireBiometricEnrollmentAndBlocksCustody() {
        data class Case(val result: Int?, val omit: Boolean)
        val cases = listOf(
            Case(WalletSettlementResult.UNCERTAIN, false),
            Case(WalletSettlementResult.UNKNOWN_HANDLE, false),
            Case(null, true),
        )
        for (case in cases) {
            fixture().use { f ->
                f.installRootAndDocument()
                f.wallet.commitOutcome = 5
                f.wallet.commitResult = case.result
                f.wallet.omitCommitByte = case.omit
                f.onRetireBiometricEnrollment = { fail("A failed delete must not retire biometrics") }
                expect(VaultFailureCode.STORAGE) { f.finishAction(kind = 5) }
                assertEquals(0, f.wallet.acknowledgeCalls)
                assertTrue(f.wallet.lockCount > 0)
            }
        }
    }

    @Test
    fun setupCommitCallFailureWithNonUnchangedSettlementRetainsBoundBiometricFactor() {
        val cases = listOf(
            WalletSettlementResult.COMMITTED_CHANGED,
            WalletSettlementResult.UNCERTAIN,
            WalletSettlementResult.UNKNOWN_HANDLE,
            null,
        )
        for (result in cases) {
            fixture().use { f ->
                f.installRootAndDocument()
                val lifetime = activeLifetime()
                val ticket = lifetime.reserve()
                val authorization = f.store.prepareCreation(AndroidVaultProfile.TEE, PIN.copyOf()).use {
                    it.authorizeSetupPIN(lifetime, ticket)
                }
                val acksBefore = f.wallet.acknowledgeCalls
                f.wallet.commitThrows = VaultFailure(VaultFailureCode.NATIVE)
                f.wallet.cancelChangeResult = result
                var cleanupCalled = false
                val pending = AndroidVaultBiometrics.PendingEnrollment(
                    activity, WalletCredentialMethod.PIN,
                    ByteArray(16) { 24 }, ByteArray(12), ByteArray(48),
                    cleanupMaterial = { _, _ -> cleanupCalled = true },
                    writeBinding = { _, _, _, _ -> },
                )
                val creation = f.store.prepareAuthorizedCreation(authorization)
                authorization.fill(0)
                creation.attachSetupBiometric(pending)
                try {
                    expect(VaultFailureCode.STORAGE) {
                        creation.confirmAndPersist(
                            creation.cipher, ByteArray(32) { 9 }, ByteArray(0), lifetime, ticket,
                        )
                    }
                    assertFalse(cleanupCalled)
                    assertEquals(acksBefore, f.wallet.acknowledgeCalls)
                    assertTrue(f.wallet.lockCount > 0)
                } finally {
                    lifetime.cancel(ticket)
                    creation.close()
                }
                assertFalse(cleanupCalled)
                assertEquals(acksBefore, f.wallet.acknowledgeCalls)
                assertTrue(f.wallet.lockCount > 0)
                assertTrue(f.hasCleanupFault)
            }
        }
    }

    @Test
    fun setupCommitCallFailureWithUnchangedSettlementAllowsBiometricCleanup() {
        fixture().use { f ->
            f.installRootAndDocument()
            val lifetime = activeLifetime()
            val ticket = lifetime.reserve()
            val authorization = f.store.prepareCreation(AndroidVaultProfile.TEE, PIN.copyOf()).use {
                it.authorizeSetupPIN(lifetime, ticket)
            }
            val acksBefore = f.wallet.acknowledgeCalls
            f.wallet.commitThrows = VaultFailure(VaultFailureCode.NATIVE)
            f.wallet.cancelChangeResult = WalletSettlementResult.UNCHANGED
            var cleanupCalled = false
            val pending = AndroidVaultBiometrics.PendingEnrollment(
                activity, WalletCredentialMethod.PIN,
                ByteArray(16) { 25 }, ByteArray(12), ByteArray(48),
                cleanupMaterial = { _, _ -> cleanupCalled = true },
                writeBinding = { _, _, _, _ -> },
            )
            val creation = f.store.prepareAuthorizedCreation(authorization)
            authorization.fill(0)
            creation.attachSetupBiometric(pending)
            try {
                expectAnyFailure {
                    creation.confirmAndPersist(
                        creation.cipher, ByteArray(32) { 9 }, ByteArray(0), lifetime, ticket,
                    )
                }
                assertEquals(acksBefore, f.wallet.acknowledgeCalls)
                assertEquals(1, f.wallet.cancelChangeCount)
            } finally {
                lifetime.cancel(ticket)
                creation.close()
            }
            assertTrue(cleanupCalled)
            assertEquals(acksBefore, f.wallet.acknowledgeCalls)
        }
    }

    @Test
    fun commitUnchangedFailureCancelsExactHandleWithoutLock() {
        fixture().use { f ->
            f.installRootAndDocument()
            f.wallet.commitOutcome = 5
            f.wallet.commitResult = WalletSettlementResult.UNCHANGED
            expect(VaultFailureCode.STORAGE) { f.finishAction(kind = 1) }
            assertEquals(0, f.wallet.acknowledgeCalls)
            assertEquals(0, f.wallet.lockCount)
            assertEquals(1, f.wallet.cancelChangeCount)
            assertTrue(f.wallet.cancelChangeTokens.single().contentEquals(f.wallet.lastReservedToken))
        }
    }

    @Test
    fun deleteWithWrongPinReportsMismatchWithoutRetiringEnrollment() {
        fixture().use { f ->
            f.installRootAndDocument()
            f.wallet.credentialIdentity = ByteArray(0)
            f.wallet.commitResult = WalletSettlementResult.UNCHANGED
            f.wallet.ackOutcome = 1
            f.onRetireBiometricEnrollment = { fail("A wrong PIN must not retire biometrics") }
            val packet = f.finishAction(kind = 5)
            assertEquals(1, ByteBuffer.wrap(packet).int)
            assertEquals(1, f.wallet.acknowledgeCalls)
            assertEquals(0, f.wallet.lockCount)
            assertEquals(0, f.wallet.cancelChangeCount)
            packet.fill(0)
        }
    }

    @Test
    fun onlyInterruptedSetupDeletesPendingSetupKeyAndEveryOtherAnswerKeepsIt() {
        val failures = mapOf(
            WalletOrphanCode.ABSENT to VaultFailureCode.STORAGE,
            WalletOrphanCode.PREPARE_ONLY to VaultFailureCode.STORAGE,
            WalletOrphanCode.CUSTODY_MISSING to VaultFailureCode.CUSTODY_MISSING,
            WalletOrphanCode.DOCUMENT_ONLY to VaultFailureCode.CUSTODY_MISSING,
            WalletOrphanCode.CORRUPT to VaultFailureCode.CUSTODY_CORRUPT,
            WalletOrphanCode.UNAVAILABLE to VaultFailureCode.UNAVAILABLE,
            WalletOrphanCode.UNCERTAIN to VaultFailureCode.UNAVAILABLE,
            99 to VaultFailureCode.UNAVAILABLE,
        )
        for ((state, code) in failures) {
            fixture().use { f ->
                f.keys.install()
                f.wallet.observeState = state
                f.wallet.observeFlags = WalletObserveFlag.JOURNAL_PENDING
                expect(code) { f.store.prepareCreation(AndroidVaultProfile.TEE, PIN.copyOf()).close() }
                assertTrue("state $state must keep the key", f.keys.contains())
                assertEquals(0, f.keys.deleteCalls)
            }
        }
        // A rooted store resumes without touching its key or root.bin.
        for (state in listOf(WalletOrphanCode.ROOT_ONLY, WalletOrphanCode.BOTH)) {
            fixture().use { f ->
                f.installRootAndDocument()
                f.wallet.observeState = state
                f.wallet.observeFlags = WalletObserveFlag.ROOT_RECORD
                f.wallet.startupOccupied = state == WalletOrphanCode.BOTH
                val creation = f.store.prepareCreation(AndroidVaultProfile.TEE, PIN.copyOf())
                assertTrue(f.keys.contains())
                assertEquals(0, f.keys.deleteCalls)
                creation.close()
                assertTrue(f.keys.contains())
                assertEquals(0, f.keys.deleteCalls)
            }
        }
        fixture().use { f ->
            f.keys.install()
            f.keys.useUnknownUnusablePolicy = true
            f.wallet.observeState = WalletOrphanCode.INTERRUPTED_SETUP
            f.wallet.observeFlags = WalletObserveFlag.JOURNAL_PENDING
            expect(VaultFailureCode.UNAVAILABLE) {
                f.store.prepareCreation(AndroidVaultProfile.TEE, PIN.copyOf()).close()
            }
            assertTrue(f.keys.contains())
            assertEquals(0, f.keys.deleteCalls)
        }
        fixture().use { f ->
            f.keys.install()
            f.wallet.observeState = WalletOrphanCode.INTERRUPTED_SETUP
            f.wallet.observeFlags = WalletObserveFlag.JOURNAL_PENDING
            val creation = f.store.prepareCreation(AndroidVaultProfile.TEE, PIN.copyOf())
            assertEquals(1, f.keys.deleteCalls)
            assertEquals(listOf(34, 0), f.wallet.commandOrder.map { it.first })
            creation.close()
            assertFalse(f.keys.contains())
        }
    }

    @Test
    fun lostDocumentWithRootAndCounterStaysMissingAndRefusesCreationWithoutDeletingKey() {
        fixture().use { f ->
            f.keys.install()
            f.wallet.observeState = WalletOrphanCode.CUSTODY_MISSING
            f.wallet.observeFlags = WalletObserveFlag.ROOT_RECORD or WalletObserveFlag.COUNTER
            assertEquals(VaultInventoryState.MISSING, f.cleanupInventory().state)
            expect(VaultFailureCode.CUSTODY_MISSING) {
                f.store.prepareCreation(AndroidVaultProfile.TEE, PIN.copyOf()).close()
            }
            assertTrue(f.keys.contains())
            assertEquals(0, f.keys.deleteCalls)
            assertEquals(
                WalletObserveFlag.ROOT_RECORD or WalletObserveFlag.COUNTER,
                f.wallet.observeFlags
            )
        }
    }

    @Test
    fun inventoryCallsHintForADocumentAndMapsEveryCustodyAnswer() {
        fixture().use { f ->
            f.installRootAndDocument()
            f.wallet.startupOccupied = false
            val empty = f.cleanupInventory()
            assertEquals(VaultInventoryState.EMPTY, empty.state)
            assertEquals(mapOf("version" to 1, "state" to "empty", "recoveryEligible" to false), empty.wire())
            assertEquals(1, f.wallet.startupHintCalls)
            val hint = f.wallet.commandPackets.getValue(7).single()
            assertTrue(hint.all { it.isEmpty() })

            f.wallet.startupOccupied = true
            val locked = f.cleanupInventory()
            assertEquals(VaultInventoryState.LOCKED, locked.state)
            assertEquals(AndroidVaultProfile.TEE, locked.profile)
            assertTrue(locked.recoveryEligible)
            assertEquals(2, f.wallet.startupHintCalls)

            f.wallet.hintExtra = byteArrayOf(2)
            assertEquals(VaultInventoryState.CORRUPT, f.cleanupInventory().state)
            f.wallet.hintExtra = ByteArray(0)
            assertEquals(VaultInventoryState.CORRUPT, f.cleanupInventory().state)
            f.wallet.hintExtra = null
            f.wallet.hintOutcome = 5
            assertEquals(VaultInventoryState.UNAVAILABLE, f.cleanupInventory().state)
            f.wallet.hintOutcome = 0
        }
        val expected = mapOf(
            WalletOrphanCode.ABSENT to VaultInventoryState.EMPTY,
            WalletOrphanCode.PREPARE_ONLY to VaultInventoryState.EMPTY,
            WalletOrphanCode.CUSTODY_MISSING to VaultInventoryState.MISSING,
            WalletOrphanCode.DOCUMENT_ONLY to VaultInventoryState.MISSING,
            WalletOrphanCode.CORRUPT to VaultInventoryState.CORRUPT,
            WalletOrphanCode.UNAVAILABLE to VaultInventoryState.UNAVAILABLE,
            WalletOrphanCode.UNCERTAIN to VaultInventoryState.UNAVAILABLE,
            99 to VaultInventoryState.UNAVAILABLE,
        )
        for ((state, wire) in expected) {
            fixture().use { f ->
                f.wallet.observeState = state
                assertEquals("state $state", wire, f.cleanupInventory().state)
            }
        }
        for (state in listOf(WalletOrphanCode.ABSENT, WalletOrphanCode.PREPARE_ONLY)) {
            fixture().use { f ->
                f.keys.install()
                f.wallet.observeState = state
                assertEquals(VaultInventoryState.UNAVAILABLE, f.cleanupInventory().state)
                assertTrue(f.keys.contains())
            }
        }
        fixture().use { f ->
            f.installRootOnly()
            assertEquals(VaultInventoryState.EMPTY, f.cleanupInventory().state)
            assertTrue(f.keys.contains())
            f.keys.removeWithoutObservation()
            assertEquals(VaultInventoryState.MISSING, f.cleanupInventory().state)
            f.keys.install()
            f.keys.useUnknownUnusablePolicy = true
            assertEquals(VaultInventoryState.UNAVAILABLE, f.cleanupInventory().state)
            f.keys.useUnknownUnusablePolicy = false
            f.wallet.rootRecordOutcome = 5
            assertEquals(VaultInventoryState.CORRUPT, f.cleanupInventory().state)
        }
        fixture().use { f ->
            f.keys.install()
            f.wallet.observeState = WalletOrphanCode.INTERRUPTED_SETUP
            f.wallet.observeFlags = WalletObserveFlag.JOURNAL_PENDING
            assertEquals(VaultInventoryState.EMPTY, f.cleanupInventory().state)
            f.keys.useUnknownUnusablePolicy = true
            assertEquals(VaultInventoryState.UNAVAILABLE, f.cleanupInventory().state)
            assertTrue(f.keys.contains())
        }
        fixture().use { f ->
            assertFalse(f.capacityReached())
            assertEquals(0, f.wallet.capacityHintCalls)
        }
    }

    @Test
    fun presentationReleasesFinishedTokenAfterAck() {
        fixture().use { f ->
            f.installRootAndDocument()
            val session = f.wallet.selectionSession.copyOf()
            f.wallet.changeDocument = true
            f.finishRead(f.store.preparePresentation("Name".encodeToByteArray(), 3, session))
            val commit = f.wallet.commandPackets.getValue(33).single()
            assertTrue(commit.filterIndexed { i, _ -> i != 6 }.all { it.isEmpty() })
            assertEquals(1, f.wallet.releaseCount)
            assertEquals(0, f.wallet.cancelChangeCount)
            assertTrue(f.wallet.releasedTokens.single().contentEquals(commit[6]))
        }
    }

    @Test
    fun renewAdditionRecoveryPlacesAttemptAtFieldSix() {
        fixture().use { f ->
            val attempt = ByteArray(8) { (it + 1).toByte() }
            f.renewAddition(attempt)
            val packet = f.wallet.commandPackets.getValue(26).single()
            assertArrayEquals(attempt, packet[6])
            assertTrue(packet.filterIndexed { i, _ -> i != 6 }.all { it.isEmpty() })
        }
    }

    @Test
    fun badGcmTagOnRootRecordThroughProductRootReadReportsCustodyCorrupt() {
        fixture().use { f ->
            f.installRootAndDocument()
            val root = f.wallet.rootRecord
            root[root.lastIndex] = (root[root.lastIndex].toInt() xor 1).toByte()
            expect(VaultFailureCode.CUSTODY_CORRUPT) {
                f.finishRead(f.store.prepareNetworkEntry(ByteArray(32) { 0x24 }))
            }
            assertTrue(f.keys.contains())
            assertEquals(0, f.keys.deleteCalls)
        }
    }

    @Test
    fun walletPacketsMatchRustDecoderFieldPositions() {
        val root = ByteArray(64) { 1 }
        val clock = ByteArray(24) { 2 }
        val intent = ByteArray(33) { 3 }
        val session = ByteArray(8) { 4 }
        val credential = ByteArray(6) { 5 }
        val handle = ByteArray(32) { 6 }
        val grant = ByteArray(32) { 7 }
        val name = "name".encodeToByteArray()
        val draft = ByteArray(32) { 8 }
        val metadata = ByteArray(8) { 9 }
        fun check(packet: Array<ByteArray>, nonEmpty: Set<Int>, label: String) {
            assertEquals(label, 8, packet.size)
            for (i in 0 until 8) {
                assertEquals("$label field $i empty", i in nonEmpty, packet[i].isNotEmpty())
            }
        }
        check(WalletPackets.generate(WalletRootFact.ABSENT.toByte()), setOf(7), "0")
        assertEquals(1, WalletPackets.generate(0)[7].size)
        check(WalletPackets.finishRoot(root), setOf(0), "1")
        check(WalletPackets.reserveAction(root, clock, handle, byteArrayOf(6, 1)), setOf(0, 5, 6, 7), "2 action")
        check(WalletPackets.reserveRead(root, intent, clock, session, 8), setOf(0, 4, 5, 6, 7), "2 read")
        check(WalletPackets.probe(root, credential, clock, handle), setOf(0, 3, 5, 6), "3")
        check(WalletPackets.acknowledge(handle), setOf(6), "4")
        check(WalletPackets.commit(handle), setOf(6), "33")
        check(WalletPackets.cancel(handle), setOf(6), "10")
        check(WalletPackets.selectedRead(root, handle), setOf(0, 6), "5 network")
        check(WalletPackets.authorizedRead(root, intent, grant), setOf(0, 4, 7), "5 authorized")
        check(WalletPackets.hint(), emptySet(), "7")
        check(WalletPackets.validateRoot(root, clock), setOf(0, 5), "8")
        check(WalletPackets.presentation(root, name, clock, session, 3), setOf(0, 4, 5, 6, 7), "12")
        check(WalletPackets.setupDraft(root, ByteArray(0), draft, handle, metadata), setOf(0, 4, 6, 7), "14")
        check(WalletPackets.session(), emptySet(), "15")
        check(WalletPackets.capacity(), emptySet(), "16")
        check(WalletPackets.presentationRead(), emptySet(), "11")
        check(WalletPackets.credentialBinding(), emptySet(), "22")
        check(WalletPackets.selectedSummary(session), setOf(6), "21")
        check(WalletPackets.selectedDisplayIdentity(session, ByteArray(8)), setOf(6, 7), "27")
        check(WalletPackets.networkBinding(grant), setOf(6), "13")
        check(WalletPackets.additionBegin(), emptySet(), "17")
        check(WalletPackets.additionClaim(), emptySet(), "18")
        check(WalletPackets.renewAddition(ByteArray(8)), setOf(6), "26")
        check(WalletPackets.observe(2), setOf(7), "34")
        check(WalletPackets.rootRecord(ByteArray(103), ByteArray(16)), setOf(0, 7), "35")
        check(WalletPackets.readRootRecord(), emptySet(), "36")
        check(WalletPackets.lock(), emptySet(), "6")
    }

    private fun activeLifetime(): AndroidVaultLifetime = AndroidVaultLifetime { 1_000 }.also {
        it.resume()
    }

    private fun fixture(): Fixture = Fixture()

    private inner class Fixture : AutoCloseable {
        val keys = SoftwareRootKeys()
        val native = SyntheticVaultNative()
        val wallet = ScriptedWalletNative(native.expected)
        private val gate = AndroidVaultStorageGate()
        val owner = gate.reserveOwner()
        var onRetireBiometricEnrollment: (WalletCredentialBinding) -> Unit = {}
        val clearedFailures = mutableListOf<Int>()
        var clearedFailureSignals = 0
        var onClearedFailures: () -> Unit = { clearedFailureSignals++ }
        var ensureSecurityLog: () -> Boolean = { true }
        var store = createStore()
            private set

        init {
            wallet.observeState = WalletOrphanCode.ABSENT
            wallet.observeFlags = 0
        }

        fun setDeviceSecure(value: Boolean) {
            store = createStore()
        }

        fun ordinaryInventory(): AndroidVaultInventory = MultiWalletInventory.read(
            gate,
            keys,
            wallet,
        )

        fun cleanupInventory(): AndroidVaultInventory = MultiWalletInventory.read(
            AndroidVaultStorageGate(),
            keys,
            wallet,
        )

        fun capacityReached(): Boolean = MultiWalletInventory.capacityReached(
            AndroidVaultStorageGate(),
            keys,
            wallet,
        )

        fun publicCapacityOnSameGate() = MultiWalletInventory.capacityReached(gate, keys, wallet)

        fun ownedCapacity() = MultiWalletInventory.capacityReachedForOwner(owner, keys, wallet)

        fun ownedInventory(): AndroidVaultInventory = MultiWalletInventory.readForOwner(
            owner,
            keys,
            wallet,
        )

        fun installRootOnly() {
            if (wallet.rootRecord.isNotEmpty()) return
            val key = keys.install()
            val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply {
                init(Cipher.ENCRYPT_MODE, key.key)
                updateAAD(WalletRootEnvelope.aad(AndroidVaultProfile.TEE))
            }
            val ciphertext = cipher.doFinal(wallet.root)
            val record = WalletRootEnvelope(
                AndroidVaultProfile.TEE,
                cipher.iv.copyOf(),
                ciphertext,
            ).use { it.encode() }
            try {
                wallet.rootRecord = record.copyOf()
                wallet.observeState = WalletOrphanCode.ROOT_ONLY
                wallet.observeFlags = WalletObserveFlag.ROOT_RECORD
            } finally {
                record.fill(0)
            }
        }

        fun installRootAndDocument() {
            if (wallet.rootRecord.isEmpty()) installRootOnly()
            wallet.observeState = WalletOrphanCode.BOTH
            wallet.observeFlags = WalletObserveFlag.ROOT_RECORD or WalletObserveFlag.DOCUMENT
            wallet.startupOccupied = true
        }

        fun finishAction(kind: Int): ByteArray {
            val prepared = store.prepareWalletAction(kind, PIN.copyOf(), ByteArray(0))
            val lifetime = activeLifetime()
            val ticket = lifetime.reserve()
            return try {
                prepared.finish(prepared.cipher, lifetime, ticket)
            } finally {
                lifetime.cancel(ticket)
                prepared.close()
            }
        }

        fun finishRead(prepared: VaultProtectedRead): ByteArray {
            val lifetime = activeLifetime()
            val ticket = lifetime.reserve()
            return try {
                prepared.finish(prepared.cipher, lifetime, ticket)
            } finally {
                lifetime.cancel(ticket)
                prepared.close()
            }
        }

        fun authorizeAndConsumeWords(prepared: VaultWordRead): ByteArray {
            val lifetime = activeLifetime()
            val ticket = lifetime.reserve()
            return try {
                val before = wallet.selectedReadCalls
                prepared.prepareWithCredential(PIN.copyOf(), lifetime, ticket).use { attempt ->
                    assertTrue(attempt.commit(lifetime, ticket).isEmpty())
                }
                assertEquals(before, wallet.selectedReadCalls)
                prepared.consumeWords(lifetime, ticket)
            } finally {
                lifetime.cancel(ticket)
                prepared.close()
            }
        }

        fun expectActionFailure(code: VaultFailureCode, kind: Int) {
            expect(code) { finishAction(kind) }
        }

        fun renewAddition(attempt: ByteArray) =
            MultiWalletInventory.renewAdditionRecovery(owner, wallet, attempt)

        fun retireOwner() {
            owner.close()
        }

        fun blockGate() = gate.block()
        val hasCleanupFault get() = gate.hasCleanupFault

        fun assertReplacementOwnerAvailable() {
            gate.reserveOwner().close()
        }

        private fun createStore() = AndroidMultiWalletStore(
            activity,
            owner,
            keys,
            native,
            wallet = wallet,
            clock = { CLOCK.copyOf() },
            ensureStorage = { true },
            selectionAdmission = TestSessionDriver().selection(),
            retireBiometricEnrollment = { onRetireBiometricEnrollment(it) },
            onClearedFailures = { onClearedFailures() },
            ensureSecurityLog = { ensureSecurityLog() },
        )

        override fun close() {
            owner.close()
        }
    }

    private class SoftwareRootKeys : MultiWalletRootKeys {
        private var value: VaultWrappingKey? = null
        var protectedLoads = 0
        var metadataReads = 0
        var inventoryFailures = 0
        var inventoryFailureCode = VaultFailureCode.STORAGE
        var deleteCalls = 0
        var useUnknownUnusablePolicy = false

        fun install(): VaultWrappingKey = value ?: wrappingKey().also { value = it }

        fun removeWithoutObservation() { value = null }

        override fun contains(): Boolean = value != null

        override fun generate(profile: AndroidVaultProfile): VaultWrappingKey {
            if (value != null) throw VaultFailure(VaultFailureCode.ALREADY_EXISTS)
            return wrappingKey(profile).also { value = it }
        }

        override fun load(): VaultWrappingKey {
            protectedLoads += 1
            return value ?: throw VaultFailure(VaultFailureCode.MISSING)
        }

        override fun observationForInventory(form: AndroidVaultStorageForm): VaultKeyObservation {
            metadataReads += 1
            if (inventoryFailures > 0) {
                inventoryFailures -= 1
                throw VaultFailure(inventoryFailureCode)
            }
            val observation = value?.observation ?: throw VaultFailure(VaultFailureCode.MISSING)
            return when {
                useUnknownUnusablePolicy -> observation.copy(securityLevel = KeyProperties.SECURITY_LEVEL_UNKNOWN)
                else -> observation
            }
        }

        override fun load(form: AndroidVaultStorageForm): VaultWrappingKey = load()

        override fun deleteCreated(key: VaultWrappingKey) {
            if (value === key) value = null
        }

        override fun deleteFixed() {
            deleteCalls += 1
            value = null
        }

        override fun requireAbsent() {
            if (value != null) throw VaultFailure(VaultFailureCode.STORAGE)
        }

        private fun wrappingKey(
            profile: AndroidVaultProfile = AndroidVaultProfile.TEE,
        ): VaultWrappingKey = VaultWrappingKey(
            SecretKeySpec(ByteArray(32) { 0x5A }, "AES"),
            VaultKeyObservation(
                apiLevel = Build.VERSION_CODES.S,
                securityLevel = profile.keyLevel,
                keySize = 256,
                purposes = AndroidVaultPolicy.PURPOSES,
                blockModes = setOf(KeyProperties.BLOCK_MODE_GCM),
                encryptionPaddings = setOf(KeyProperties.ENCRYPTION_PADDING_NONE),
                generated = true,
                nonExportable = true,
                authenticationRequired = false,
                authenticationTypes = 0,
                authenticationValiditySeconds = -1,
                hardwareAuthentication = false,
                onBodyReuse = false,
            ),
        )
    }

    private class ScriptedWalletNative(private val selectedPayload: ByteArray) : WalletNativeClient {
        val root = ByteArray(64) { index -> (index + 1).toByte() }
        var rootRecord = ByteArray(0)
        val nextCounter = ByteArray(128) { 0x31 }
        var nextReserveOutcome = 0
        var nextWaitMs = 0L
        var validationOutcome = 0
        var validationCalls = 0
        var lastValidationClock: ByteArray? = null
        var ackOutcome = 0
        var ackPending = 0
        var ackExtra = ByteArray(0)
        var changeDocument = false
        var credentialIdentity = byteArrayOf(1) + ByteArray(16) { 0x41 }
        var acknowledgeCalls = 0
        var afterAck: (() -> Unit)? = null
        var busy = false
        var cancelCount = 0
        var releaseCount = 0
        var cancelChangeCount = 0
        var failCancellation = false
        var preparedReply: WalletReply? = null
        private var borrowedRoot = ByteArray(0)
        private var borrowedCredential = ByteArray(0)
        private var cancellationToken = ByteArray(0)
        var lockCount = 0
        var lastPresentationSession: ByteArray? = null
        var lastPresentationClock: ByteArray? = null
        var lastSetupMetadata: ByteArray? = null
        var selectionSessionOutcome = 0
        val selectionSession = byteArrayOf(1, 2, 3, 4, 5, 6, 7, 8)
        var afterPresentationPrepare: (() -> Unit)? = null
        var presentationRefusal: Int? = null
        val selectedReadNetworkTokens = mutableListOf<ByteArray>()
        var selectedAuthorizationReservations = 0
        var authorizedSelectedReads = 0
        var lastSelectedIntent: ByteArray? = null
        var startupOccupied = true
        var startupHintCalls = 0
        var capacityFull = false
        var capacityHintCalls = 0
        val additionBeginOutcomes = java.util.ArrayDeque<Int>()
        var additionBeginCalls = 0
        var additionClaimCalls = 0
        private var additionPending = false
        private var additionActive = false
        private var selectedAuthorization = false
        private var accountVerification = false
        var accountVerificationAcks = 0
        var accountAckToken = ByteArray(32)
        var ackReply: WalletReply? = null
        var selectedReadCalls = 0
        private var selectedAuthorizationMismatch = false
        private var selectedGrant = ByteArray(0)
        private var generation = 0
        var currentKind: ByteArray = ByteArray(0)
        private var currentChangesDocument = false
        var commitOutcome = 0
        var commitResult: Int? = null
        var commitThrows: Throwable? = null
        var omitCommitByte = false
        var commitCalls = 0
        var commitEntered: java.util.concurrent.CountDownLatch? = null
        var commitRelease: java.util.concurrent.CountDownLatch? = null
        val ackHandles = mutableListOf<ByteArray>()
        var lastReservedToken = ByteArray(0)
        val commandOrder = mutableListOf<Pair<Int, List<ByteArray>>>()
        var observeOutcome = 0
        var observeExtra: ByteArray? = null
        var hintOutcome = 0
        var hintExtra: ByteArray? = null
        var rootRecordOutcome = 0
        var observeState = WalletOrphanCode.BOTH
        var observeFlags = WalletObserveFlag.ROOT_RECORD or WalletObserveFlag.DOCUMENT
        var observeCalls = 0
        var generateCalls = 0
        var lastGenerateFact: Byte? = null
        var rootRecordCalls = 0
        var finishRootCalls = 0
        var releasedTokens = mutableListOf<ByteArray>()
        var cancelChangeTokens = mutableListOf<ByteArray>()
        var releaseResult = true
        var cancelChangeResult: Int? = WalletSettlementResult.UNCHANGED
        val commandPackets = mutableMapOf<Int, MutableList<List<ByteArray>>>()

        fun assertAttemptErased() {
            val prepared = checkNotNull(preparedReply)
            for (bytes in listOf(borrowedRoot, borrowedCredential, cancellationToken,
                    prepared.token, prepared.document, prepared.counter, prepared.extra)) {
                assertTrue(bytes.isNotEmpty() && bytes.all { it == 0.toByte() })
            }
        }

        private fun record(command: Int, supplied: Array<out ByteArray>) {
            val fields = List(8) { supplied.getOrNull(it)?.copyOf() ?: ByteArray(0) }
            commandPackets.getOrPut(command) { mutableListOf() }.add(fields)
            commandOrder.add(command to fields)
        }

        override fun call(command: Int, vararg supplied: ByteArray): WalletReply {
            record(command, supplied)
            fun field(i: Int): ByteArray = supplied.getOrNull(i) ?: ByteArray(0)
            return when (command) {
                0 -> {
                    generateCalls++
                    val fact = field(7)
                    lastGenerateFact = fact.firstOrNull()
                    if (nextReserveOutcome != 0) reply(outcome = nextReserveOutcome, waitMs = nextWaitMs)
                    else reply(extra = root.copyOf())
                }
                1 -> {
                    finishRootCalls++
                    observeState = WalletOrphanCode.BOTH
                    observeFlags = WalletObserveFlag.ROOT_RECORD or WalletObserveFlag.DOCUMENT
                    reply()
                }
                2 -> {
                    currentKind = field(7).copyOf()
                    currentChangesDocument = currentKind.contentEquals(byteArrayOf(4)) ||
                        currentKind.contentEquals(byteArrayOf(5)) ||
                        currentKind.contentEquals(byteArrayOf(6)) ||
                        currentKind.contentEquals(byteArrayOf(6, 1))
                    accountVerification = currentKind.contentEquals(byteArrayOf(8))
                    selectedAuthorization = accountVerification || currentKind.contentEquals(byteArrayOf(7)) ||
                        currentKind.contentEquals(byteArrayOf(9))
                    selectedAuthorizationMismatch = false
                    if (selectedAuthorization) {
                        selectedAuthorizationReservations++
                        lastSelectedIntent?.fill(0)
                        lastSelectedIntent = field(4).copyOf()
                        selectedGrant.fill(0)
                        selectedGrant = ByteArray(0)
                        if (!field(6).contentEquals(selectionSession)) return reply(outcome = 6)
                    }
                    if (nextReserveOutcome != 0) {
                        val outcome = nextReserveOutcome.also { nextReserveOutcome = 0 }
                        return reply(outcome = outcome, waitMs = nextWaitMs, counter = nextCounter.copyOf())
                    }
                    reserve()
                }
                3 -> {
                    selectedAuthorizationMismatch = selectedAuthorization && !field(3).contentEquals(PIN)
                    borrowedRoot = field(0)
                    borrowedCredential = field(3)
                    prepare().also { preparedReply = it }
                }
                4 -> acknowledge(field(6))
                5 -> {
                    selectedReadCalls++
                    selectedReadNetworkTokens.add(field(6).copyOf())
                    if (field(4).isNotEmpty()) {
                        if (!field(4).contentEquals(lastSelectedIntent) ||
                            selectedGrant.isEmpty() ||
                            !field(7).contentEquals(selectedGrant)) reply(outcome = 6)
                        else {
                            authorizedSelectedReads++
                            selectedGrant.fill(0)
                            selectedGrant = ByteArray(0)
                            reply(extra = selectedPayload.copyOf())
                        }
                    } else reply(extra = selectedPayload.copyOf())
                }
                7 -> {
                    startupHintCalls++
                    if (hintOutcome != 0) reply(outcome = hintOutcome)
                    else reply(extra = hintExtra?.copyOf() ?: byteArrayOf(if (startupOccupied) 1 else 0))
                }
                8 -> {
                    validationCalls++
                    lastValidationClock?.fill(0)
                    lastValidationClock = field(5).copyOf()
                    reply(outcome = validationOutcome)
                }
                10 -> throw AssertionError("WalletNativeClient uses release/cancelChange")
                12 -> {
                    currentChangesDocument = true
                    lastReservedToken = token(++generation)
                    lastPresentationSession?.fill(0)
                    lastPresentationSession = field(6).copyOf()
                    lastPresentationClock?.fill(0)
                    lastPresentationClock = field(5).copyOf()
                    if (!field(6).contentEquals(selectionSession)) reply(outcome = 6)
                    else if (presentationRefusal != null) reply(outcome = presentationRefusal!!)
                    else {
                        busy = true
                        generation++
                        prepare().also { afterPresentationPrepare?.invoke() }
                    }
                }
                14 -> {
                    currentChangesDocument = true
                    lastReservedToken = token(++generation)
                    lastSetupMetadata?.fill(0)
                    lastSetupMetadata = field(7).copyOf()
                    busy = true
                    generation++
                    prepare()
                }
                15 -> if (selectionSessionOutcome == 0) {
                    reply(extra = selectionSession.copyOf())
                } else reply(outcome = selectionSessionOutcome)
                16 -> {
                    capacityHintCalls++
                    reply(extra = byteArrayOf(if (capacityFull) 1 else 0))
                }
                17 -> {
                    additionBeginCalls++
                    val outcome = additionBeginOutcomes.pollFirst() ?: 0
                    if (outcome == 0) additionPending = true
                    reply(outcome = outcome)
                }
                18 -> {
                    additionClaimCalls++
                    if (!additionPending || additionActive) reply(outcome = 6)
                    else {
                        additionPending = false
                        additionActive = true
                        reply(extra = ByteArray(8) { additionClaimCalls.toByte() })
                    }
                }
                33 -> {
                    commitCalls++
                    commitEntered?.countDown()
                    commitRelease?.await(2, java.util.concurrent.TimeUnit.SECONDS)
                    commitThrows?.let { throw it }
                    val result = commitResult ?: if (changeDocument || currentChangesDocument)
                        WalletSettlementResult.COMMITTED_CHANGED else WalletSettlementResult.UNCHANGED
                    reply(outcome = commitOutcome,
                        extra = if (omitCommitByte) ByteArray(0) else byteArrayOf(result.toByte()))
                }
                34 -> {
                    observeCalls++
                    if (observeOutcome != 0) reply(outcome = observeOutcome)
                    else reply(extra = observeExtra?.copyOf() ?: byteArrayOf(observeState.toByte(), observeFlags.toByte()))
                }
                35 -> {
                    rootRecordCalls++
                    rootRecord = field(0).copyOf()
                    observeState = if ((observeFlags and WalletObserveFlag.DOCUMENT) != 0)
                        WalletOrphanCode.BOTH else WalletOrphanCode.ROOT_ONLY
                    observeFlags = observeFlags or WalletObserveFlag.ROOT_RECORD
                    reply()
                }
                26 -> reply()
                36 -> if (rootRecordOutcome != 0) reply(outcome = rootRecordOutcome)
                    else if (rootRecord.isEmpty()) reply(outcome = 5) else reply(extra = rootRecord.copyOf())
                else -> throw AssertionError("Unexpected wallet command $command")
            }
        }

        override fun clock(context: android.content.Context): ByteArray = CLOCK.copyOf()

        override fun release(token: ByteArray): Boolean {
            cancelCount++
            releaseCount++
            releasedTokens.add(token.copyOf())
            if (failCancellation) {
                assertTrue(token.any { it != 0.toByte() })
                cancellationToken = token
                throw VaultFailure(VaultFailureCode.NATIVE)
            }
            busy = false
            additionPending = false
            additionActive = false
            return releaseResult
        }

        override fun cancelChange(token: ByteArray): Int? {
            cancelCount++
            cancelChangeCount++
            cancelChangeTokens.add(token.copyOf())
            if (failCancellation) {
                assertTrue(token.any { it != 0.toByte() })
                cancellationToken = token
                throw VaultFailure(VaultFailureCode.NATIVE)
            }
            busy = false
            return cancelChangeResult
        }

        override fun lock(): Boolean {
            lockCount++
            busy = false
            additionPending = false
            additionActive = false
            return true
        }

        private fun reserve(): WalletReply {
            if (busy) return reply(outcome = 7)
            busy = true
            generation++
            lastReservedToken = token(generation)
            return reply(token = lastReservedToken.copyOf(), counter = nextCounter.copyOf())
        }

        private fun prepare(): WalletReply {
            if (!busy) return reply(outcome = 7)
            return reply(
                outcome = 7,
                token = lastReservedToken.copyOf(),
                counter = nextCounter.copyOf(),
                document = ByteArray(1652) { 0x52 },
                extra = if (selectedAuthorizationMismatch) ByteArray(0) else credentialIdentity.copyOf(),
            )
        }

        private fun acknowledge(handle: ByteArray): WalletReply {
            acknowledgeCalls++
            ackHandles.add(handle.copyOf())
            if (ackPending > 0) {
                ackPending--
                return reply(outcome = 7)
            }
            if (selectedAuthorizationMismatch) {
                selectedAuthorizationMismatch = false
                selectedAuthorization = false
                busy = false
                return reply(outcome = 1, counter = nextCounter.copyOf())
            }
            val outcome = ackOutcome
            if (outcome != 7) busy = false
            afterAck?.also { afterAck = null }?.invoke()
            val result = if (outcome == 0 && selectedAuthorization) {
                selectedAuthorization = false
                selectedGrant.fill(0)
                if (accountVerification) {
                    accountVerification = false
                    accountVerificationAcks++
                    selectedGrant = ByteArray(0)
                    reply(outcome = outcome, token = accountAckToken.copyOf(), extra = ackExtra.copyOf())
                } else {
                    selectedGrant = token(generation + 200)
                    reply(outcome = outcome, token = selectedGrant.copyOf(), extra = ackExtra.copyOf())
                }
            } else if (outcome == 0 && currentChangesDocument && currentKind.contentEquals(byteArrayOf(6))) {
                reply(outcome = outcome, token = token(generation + 250), extra = ackExtra.copyOf())
            } else if (outcome == 0 && currentKind.contentEquals(byteArrayOf(3))) {
                reply(outcome = outcome, token = token(generation + 240), extra = ackExtra.copyOf())
            } else reply(outcome = outcome, extra = if (outcome == 0) ackExtra.copyOf() else ByteArray(0))
            if (result.counter.isEmpty()) ackReply = result else ackReply = result
            // Store the raw reply for tests without transferring extra ownership.
            return result
        }

        private fun token(value: Int) = ByteArray(32).also { it[31] = value.toByte() }

        private fun reply(
            outcome: Int = 0,
            waitMs: Long = 0,
            token: ByteArray = ByteArray(32),
            counter: ByteArray = ByteArray(0),
            document: ByteArray = ByteArray(0),
            extra: ByteArray = ByteArray(0),
        ) = WalletReply(outcome, waitMs, token, counter, document, extra)
    }

    private fun expect(code: VaultFailureCode, action: () -> Unit) {
        try {
            action()
            fail("Expected $code")
        } catch (failure: VaultFailure) {
            assertEquals(code, failure.code)
        }
    }

    private fun expectAnyFailure(action: () -> Unit) {
        try {
            action()
            fail("Expected a bounded failure")
        } catch (_: Exception) {
        }
    }

    companion object {
        private val PIN = byteArrayOf(48, 49, 50, 51, 52, 53)
        private val CLOCK = ByteArray(24) { 1 }
    }
}
