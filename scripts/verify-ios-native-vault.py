#!/usr/bin/env python3
"""Verify the complete current round-only native Simulator test gate."""

import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
# Current round-only native ownership/parser/store coverage. Original-PCZT
# signatures are independently verified by the eight signing-UI cases, which
# run ten exact UI invocations.
# Require all current MultiWalletTests and all non-catalog RecoveryTests.
# Credential rendering is shared; native cover tests retain opacity/ordering
# and exact opaque handoffs, while credential suites retain protocol and
# operation authority rather than the deleted UIKit renderer's geometry.
MINIMUM_SUITE_PASSES = {
    "AppPrivacyCoverTests": 9,
    "AppThemePreferencesTests": 15,
    "AutoLockTests": 15,
    "BiometricSettingsTests": 20,
    "CaptureAuthorityTests": 13,
    "ConnectionPathMonitorTests": 14,
    "CredentialBiometricLifecycleTests": 7,
    "CredentialChannelTests": 20,
    "HomePresentationEffectsTests": 3,
    "MultiWalletTests": 118,
    "NativeWorkTests": 13,
    "OneTimeAddressVerificationPreferenceTests": 14,
    "PassphraseTests": 5,
    "PresentationPreferencesTests": 11,
    "PrivacyCoverAppearanceTests": 10,
    "PrivateCredentialWorkTests": 5,
    "PrivateWorkEffectsTests": 6,
    "PrivateWorkRootDrainTests": 7,
    "QrBoundaryVectorTests": 3,
    "QrCameraTeardownTests": 6,
    "QuizDisplayTests": 3,
    "RecoveryTests": 38,
    "RunnerTests": 29,
    "ScanPreviewPresentationTests": 14,
    "ScreenshotShieldTests": 13,
    "SecurityLogTests": 12,
    "SelectedScanStateTests": 12,
    "SetupFlowTests": 13,
    "SharedSpendTests": 53,
    "UnifiedScanTests": 39,
    # Dismiss rendering/lifecycle now belongs to the shared Flutter dock suite.
    "VaultKeyboardToolbarHandlerTests": 10,
    "VaultStorageGateTests": 13,
    "VaultTests": 279,
    "WalletPresentationChannelTests": 6,
    "WalletSettingsChannelTests": 6,
    "WordDisplayTests": 8,
}

SELECTED_PIN_TESTS = [
    "PrivacyCoverAppearanceTests/testActualUIKitRemovalAnswersForHiddenReplacedAndUnsafeWindows()",
    "PrivacyCoverAppearanceTests/testCoverKeepsTheCenteredAppTileWithoutChangingProtection()",
    "PrivacyCoverAppearanceTests/testReduceMotionRemovesImmediatelyOnlyAfterSameSafeGate()",
    "PrivacyCoverAppearanceTests/testReinstallAtMultipleFadeFractionsCancelsAndDefeatsStaleCompletion()",
    "PrivacyCoverAppearanceTests/testRemovalAcknowledgesOnlyDetachmentAndCancelledFadeStaysCovered()",
    "PrivacyCoverAppearanceTests/testSafeRemovalFadesFor140MillisecondsAndOnlyCurrentCompletionRemoves()",
    "PrivacyCoverAppearanceTests/testUnsafeEventDuringFadeRestoresOpacityAndInvalidatesCompletionGeneration()",
    "PrivacyCoverAppearanceTests/testInstallUsesVaultGroundAndIsSynchronouslyOpaqueAndTopmost()",
    "PrivacyCoverAppearanceTests/testUnsafePredicatesNeverStartFadeAndRestoreOpaqueTopmostCover()",
    "PrivacyCoverAppearanceTests/testFreshUnsafeStateAtFadeCompletionRestoresOpaqueCover()",
    "VaultTests/testFlutterExtraWordRetriesUseFreshCapabilityAndRejectReplayBeforeRust()",
    "VaultTests/testFlutterExtraWordLongInputStartsRustOnlyOnSubmit()",
    "VaultTests/testFlutterExtraWordSubmittedWorkStillExpiresAndDrains()",
    "QuizDisplayTests/testClosedQuizAndWordsAdvanceSchemasRetainBoundedInt64Identity()",
    "QuizDisplayTests/testFiveChoicePacketCopiesBeforeFullWipeAndContainsOnlyExactPublicFrame()",
    "QuizDisplayTests/testAdvanceWaitsForActualReadDrainBeforeInstallingSuccessor()",
    "SetupFlowTests/testQuizHandoffRequiresObservedSettledWordsAndAnswersPublishOnlyThroughAdvance()",
    "SetupFlowTests/testQuizTerminalKeepsSpecificCauseAndActualUncertainCleanupBeforeParentReply()",
    "VaultTests/testQuizCoverInWordsReleaseGapCancelsExactParentWithoutNativeMount()",
    "VaultTests/testQuizTransientInactiveCoverCancelsOpenReadWithFlutterStalled()",
    "VaultTests/testQuizScreenshotExposureDuringFeedbackPreservesCauseThroughNativeDrain()",
    "VaultTests/testQuizReadUnavailablePreservesParentCauseThroughNativeDrain()",
    "VaultTests/testQuizReadNativeFailurePreservesParentCauseThroughNativeDrain()",
    "VaultTests/testCaptureRetiresPasscodeParentAfterConfirmBackBeforeItCanResume()",
    "VaultTests/testExplicitLockConsumesDeferredForegroundResumeBeforeFreshProtectedOperations()",
    "WordDisplayTests/testExactPurposeSchemaRejectsExtraFieldsWrongTypesAndOversizeBeforeDecode()",
    "WordDisplayTests/testIndependentTransportCopySurvivesFullOwnedAllocationWipe()",
    "WordDisplayTests/testPartialEncodeFailureWipesAll4096Bytes()",
    "WordDisplayTests/testChannelCopyOutlivesReplyCallbackAndDetachWipesLatePacket()",
    "WordDisplayTests/testObserverDoesNotReadOrBlockChannelAndConsumeIsOneUse()",
    "WordDisplayTests/testLateReadIsWipedAfterNativeInterruptionAndTerminalWaitsForDrain()",
    "WordDisplayTests/testDuplicateObserverAndProcessWideReplacementStayFencedUntilDrain()",
    "WordDisplayTests/testCleanupUncertaintyRetainsExposureCauseAndDoesNotAdmitReplacement()",
    "VaultTests/testGlobalCoverCaptureRetiresCreatedWordBorrowAndExactSetupParentWithoutQuiz()",
    "VaultTests/testEngineReplacementRetainsAcceptedWorkerUntilDrainForLiveAndDetachedRoots()",
    "VaultTests/testEngineReplacementRetiresPasscodeParentAfterConfirmBackWithoutActiveChild()",
    "VaultTests/testBridgePhraseAuthorizationRequiresObservedOneUseConsumeWithoutNativeRenderer()",
    "VaultTests/testPhraseAuthorizationWaitsForExistingGlobalReadyWithoutFreshCredentialOrRead()",
    "AppPrivacyCoverTests/testUnsafeReadyCannotReleaseAndSafeResumeRepublishesANewTuple()",
    "AppPrivacyCoverTests/testPendingCommitKeepsPrivacyResponsiveAndRevokesBeforeExactWorkerCleanup()",
    "AppPrivacyCoverTests/testSelectionRetirementFencesOldOpenFrameAndFaultGuidanceNeverChangesCustody()",
    "AppPrivacyCoverTests/testDuplicateProtectionCoalescesAndDetachedReadyCannotRelease()",
    "MultiWalletTests/testCurrentAttributesWithShortRootPreserveEmptyDocumentDuringObservation()",
    "MultiWalletTests/testOrphanObservationsAllowOnlySafeSetupConvergence()",
    "MultiWalletTests/testRestoredCredentialBackResumesAdmission()",
    "CredentialChannelTests/testOneTokenCannotCompareTwiceAndOldTokenCannotSubmitToSuccessor()",
    "CredentialChannelTests/testWrongOperationAndTokenDoNotCancelOrCompareTheCurrentOwner()",
    "VaultTests/testSetupCreateCredentialsReturnDetachedPublicIntroductionBeforeWordReveal()",
    "VaultTests/testGlobalPrivacyRetirementRejectsOldOpenReadyBeforeNativeLockDrain()",
    "CredentialChannelTests/testInactiveWorkerSuccessorWaitsForResumeWithoutRenewingNativeDelay()",
    "CredentialChannelTests/testStandaloneMethodChoiceDoesNotRenewTokenOrRequireANativeAction()",
    "VaultTests/testVaultInspectV2UnlockHasNoSetupEntryAndOnlyReportsAnOpenedOrCancelledResult()",
    "CredentialChannelTests/testEarlyRetryKeepsOriginalNativeDelayWithoutATimerOrRenewal()",
    "CredentialChannelTests/testCaptureRevokeFencesTokenImmediatelyAndWaitsForActualWorkerSettlement()",
    "VaultTests/testEngineReplacementRevokesUnusedCapabilityAndPermanentlyConcealsOldRoot()",
    "VaultTests/testGlobalFaultGuidanceCanReleaseVisualCoverWithoutClearingNativeFence()",
    "VaultTests/testVaultInspectV2LocksStaleSelectionBeforeFreshUnlockRestoresViewing()",
    "AppPrivacyCoverTests/testFreshNativeFaultCannotBeReleasedByAnEarlierLockedReady()",
    "MultiWalletTests/testSelectedAuthorizationCloseBeforeSixDigitsConsumesNoAttemptOrSign()",
    "MultiWalletTests/testSelectedReauthorizationMatchingGrantIsScopedAndOneUse()",
    "MultiWalletTests/testSelectedReauthorizationOtherWalletPINMismatchChargesAttempt()",
    "MultiWalletTests/testSelectedReauthorizationPersistsExactReservationBeforePINProbe()",
    "MultiWalletTests/testSelectedReauthorizationRejectsIncompletePINAndMissingGrantWithoutRead()",
    "VaultTests/testMissingSelectedReauthorizationReturnsUnavailableWithoutAdmissionDeadlock()",
]

SIGNING_TESTS = [
    "SharedSpendTests/testResponseMetadataMatchesRust()",
    "SharedSpendTests/testLiveOrdinarySendAdapterMutations()",
    "SharedSpendTests/testActualIndependentBatchAdapterMutations()",
    "SharedSpendTests/testActualSingleAndMultiVotingAdapterMutations()",
    "SharedSpendTests/testActualPqAdapterMutations()",
    "SharedSpendTests/testIndependentNativeReviewBundleMatchesPinnedManifest()",
    "SharedSpendTests/testIndependentNativePaymentsOnSelectedMainnet()",
    "VaultTests/testIndependentNativePaymentsOnSelectedTestnet()",
    "SharedSpendTests/testPaymentResponseFamilyByteAndFrameBoundaries()",
    "SharedSpendTests/testVotingResponseFamilyByteAndFrameBoundaries()",
    "SharedSpendTests/testSyntheticPqResponseFamilyByteAndFrameBoundaries()",
    "SharedSpendTests/testIndependentCancellationJoinsAutonomousInflightDrain()",
    "SharedSpendTests/testIndependentLatePreparedAbortReceiptControlsCancellation()",
    "SharedSpendTests/testIndependentBridgeRevalidatesRevokedAndAbsentAfterCameraDrain()",
    "SharedSpendTests/testIndependentBridgePreservesLiveRetentionAndNativeDrainFailure()",
    "VaultTests/testInactiveRevokesQrAndHeldRoundReplayReopensOnlyAfterResume()",
    "SharedSpendTests/testPaymentRoundFeeWarningExtractsBooleansWithoutRecomputingRustPolicy()",
    "SharedSpendTests/testPaymentRoundOpaqueZeroCountsExistOnlyInsideRawReview()",
    "SharedSpendTests/testPaymentRoundRequiresTypedTerminalEnvelopeAndCandidateFlagsWithoutCandidateInference()",
    "SharedSpendTests/testRoundMembersRequireVerifiedShieldedAddressSource()",
    "SharedSpendTests/testRustPqReviewsHaveOneClosedRoundAndUseTheBoundTotalForPIN()",
    "SharedSpendTests/testSigningRoundActualMixedSourceFixturePreservesAmountsAndBinding()",
    "SharedSpendTests/testSigningRoundActualSaplingReviewKeepsBoundFieldsAndInputSourceChecks()",
    "SharedSpendTests/testSigningRoundCancellationRetainsFrozenReviewForFreshRetry()",
    "SharedSpendTests/testExplicitSigningCredentialRevokeWaitsForDrainAndRetriesTheSameReview()",
    "SharedSpendTests/testNativeExpiredSigningCredentialRequiresNewApprovalForSameReview()",
    "SharedSpendTests/testCapturedSigningCredentialRevokeDrainsThenRetiresWithoutRetry()",
    "SharedSpendTests/testSigningRoundCancelledFinalCandidateRestoresRetainedPredecessor()",
    "SharedSpendTests/testSigningRoundCancellingInterruptRetainsScanThroughDrain()",
    "SharedSpendTests/testSigningRoundDeniedFinishRetainsOwnerWithoutOldResponse()",
    "SharedSpendTests/testSigningRoundFinalReplacementAdoptsFreshOwner()",
    "SharedSpendTests/testSigningRoundFramesAreSerializedTypedAndFencedAfterConceal()",
    "SharedSpendTests/testSigningRoundFramesParseAuthoritativeNativeCamelCaseOnly()",
    "SharedSpendTests/testSigningRoundHiddenAcknowledgementPreservesNetworkCauseAndCleanup()",
    "SharedSpendTests/testSigningRoundHiddenAcknowledgementRequiresCurrentStageAlias()",
    "SharedSpendTests/testSigningRoundIndexedCFrameChecksASCIIShapeAndDisposesOnce()",
    "SharedSpendTests/testSigningRoundIntegerTokenPreflightSkipsStringsAndChecksBoundaries()",
    "SharedSpendTests/testSigningRoundInternalStatusBlocksCustodyAtBeginAndDuringScan()",
    "SharedSpendTests/testSigningRoundMetadataRejectsOldFramesAndEveryMalformedGeometryField()",
    "SharedSpendTests/testSigningRoundPreparingCancellationWaitsForPendingDrainAndRetainsPredecessor()",
    "SharedSpendTests/testSigningRoundPreservesOnlyCanonicalTypedRequestRefusals()",
    "SharedSpendTests/testSigningRoundProgressAcceptsIndependentNativeBounds()",
    "SharedSpendTests/testSigningRoundRejectedReplacementStagesRetainSignedPredecessorWithoutAnotherApproval()",
    "SharedSpendTests/testSigningRoundRequestParsersRequireExactDisplayOwnershipShapes()",
    "SharedSpendTests/testSigningRoundReviewAcceptsVotingPerBundleFloorAndPublicIdentity()",
    "SharedSpendTests/testSigningRoundReviewEnforcesTheRustMemberLimit()",
    "SharedSpendTests/testIndependentReviewRequiresExactCountLocalOrderAndContext()",
    "SharedSpendTests/testIndependentProducerFixtureAndDerivedResponseBounds()",
    "SharedSpendTests/testSigningRoundScanningTerminationDrainsBeforeClosingOwner()",
    "SharedSpendTests/testSigningRoundScanningTerminationPreservesDrainFailure()",
    "SharedSpendTests/testSigningRoundUnifiedAdoptionUsesIndependentProgressBounds()",
    "SharedSpendTests/testSigningRoundVotingReviewBindsMemberIdentityAndNetwork()",
    "SharedSpendTests/testSigningRoundVotingReviewLeavesArithmeticToRustAndRejectsJSONTypeDrift()",
    "SharedSpendTests/testSigningRoundVotingReviewRequiresExactRootContentAndMemberKeys()",
    "SharedSpendTests/testProtectedActionBudgetRemainsFinitePositiveAndBounded()",
]

SCAN_TESTS = [
    "CaptureAuthorityTests/testCancelDuringActivationWinsAndDuplicateCallsJoinSameRecord()",
    "CaptureAuthorityTests/testCleanupFailureIsImmutableAndDrainsJoiners()",
    "CaptureAuthorityTests/testCloseIsOneShotAndRequiresAllPhysicalAndAppDrainFacts()",
    "CaptureAuthorityTests/testFailedTransactionalActivationLeavesSourceCancellationJoinable()",
    "CaptureAuthorityTests/testFenceWaitsForExactSourceTicketsAndConsumesFirstFragmentOnce()",
    "CaptureAuthorityTests/testOnlyUnifiedRequestCandidateSourceCanMintLiveTransfer()",
    "CaptureAuthorityTests/testReadyRequestTerminalBindingHasNoTransferOrActivationCapability()",
    "CaptureAuthorityTests/testReceiveAddressCannotBecomeALiveSelectedCameraConsumer()",
    "CaptureAuthorityTests/testRegistryHasOneCASWinnerAndRetiresOnlyAfterHidden()",
    "CaptureAuthorityTests/testSelectionAckWinsAgainstLateSourceCancellation()",
    "CaptureAuthorityTests/testTerminalAddressBindingPromotesSourceWithoutLiveIngressAndNeedsRootRelease()",
    "CaptureAuthorityTests/testTerminalBindingRejectsWrongRouteIdentity()",
    "CaptureAuthorityTests/testTransferPreservesCaptureAndActivatesSelectedMetadataOnlyAfterAck()",
    "QrCameraTeardownTests/testDeferredOldChannelRetirementPreservesSuccessor()",
    "QrCameraTeardownTests/testMainFinalReleaseRetiresInline()",
    "QrCameraTeardownTests/testMetadataAutoreleaseFinalReleaseRetiresRealChannelOnMain()",
    "QrCameraTeardownTests/testRepeatedExplicitStopThenWorkerFinalReleaseJoinsExistingShutdown()",
    "QrCameraTeardownTests/testSessionAutoreleaseFinalReleaseRetiresRealChannelOnMain()",
    "QrCameraTeardownTests/testVideoAutoreleaseFinalReleaseRetiresRealChannelOnMain()",
    "ScanPreviewPresentationTests/testFirstVideoFrameDropsQueuedOffMainObservationAfterConceal()",
    "ScanPreviewPresentationTests/testFirstVideoFrameObservesRealLayerPropertyAndConcealRetiresObservation()",
    "ScanPreviewPresentationTests/testImageBoundsAreAppliedBeforeAllocation()",
    "ScanPreviewPresentationTests/testLateCopyCannotOwnOrDrainAReusedLogicalId()",
    "ScanPreviewPresentationTests/testNoAssociationBeforeAnImageExistsOrAfterCancellation()",
    "ScanPreviewPresentationTests/testPendingImageWorkHoldsRootUntilCancellationHasDrained()",
    "ScanPreviewPresentationTests/testPresentationCommandHasExactIdentityAndNoPixelPayload()",
    "ScanPreviewPresentationTests/testPreviewUsesOneSessionAndConcealsBeforeDetach()",
    "ScanPreviewPresentationTests/testPrivacyCoverReinstallRestoresOpacityAndTopmostWithoutAnimation()",
    "ScanPreviewPresentationTests/testPrivacyCoverUsesDynamicGroundAndIsImmediatelyOpaque()",
    "ScanPreviewPresentationTests/testPublicImageUsesExactViewAndStaysBelowWindowPrivacyCover()",
    "ScanPreviewPresentationTests/testTerminalAbsenceJoinsTheExactCameraVideoDrain()",
    "ScanPreviewPresentationTests/testUnifiedMetadataPreviewRetainsDrainedSourceForExactSelectionAssociation()",
    "ScanPreviewPresentationTests/testUnifiedMetadataPreviewTransfersOneLiveCameraWorkIdentity()",
    "SelectedScanStateTests/testCommandsAreExactLocalObservationMaps()",
    "SelectedScanStateTests/testConsumedReadyRemainsStableUntilItsOwnerRetires()",
    "SelectedScanStateTests/testConsumedReadyRejectsConflictingFailureAsContractFault()",
    "SelectedScanStateTests/testDroppedHintsAndConsumeReplyRetainExactSnapshot()",
    "SelectedScanStateTests/testFirstFailureRemainsStable()",
    "SelectedScanStateTests/testProgressPublicationAdvancesOnlyForNewProgress()",
    "SelectedScanStateTests/testFirstFailureSupersedesUnconsumedReadyButCannotBeReplaced()",
    "SelectedScanStateTests/testNativeCapturedFamilyBoundsMailboxBeforePublication()",
    "SelectedScanStateTests/testProgressCountsUseIndependentPositiveCappedDomains()",
    "SelectedScanStateTests/testReadyRequiresActualClosedReceiptAndDuplicateIsIdempotent()",
    "SelectedScanStateTests/testRetiredMailboxRejectsLateProgress()",
    "SelectedScanStateTests/testSelectedObservationPreservesProgressAndExactBinding()",
    "UnifiedScanTests/testAddressPurposeCleanupFailureStaysBlockedInsteadOfReportingOrdinaryRefusal()",
    "UnifiedScanTests/testAddressPurposeRejectsEveryRequestFamilyBeforeAdoptionAndAllowsFreshScanAfterAck()",
    "UnifiedScanTests/testAddressPurposeStillVerifiesAnAddressThroughTheExistingAdoption()",
    "UnifiedScanTests/testAdoptionHasNoHiddenMeaningAndRejectsLegacyWireMethod()",
    "UnifiedScanTests/testCanonicalAdoptionResourceLimitRetiresNeutralBeforeSelectedPreparation()",
    "UnifiedScanTests/testCaptureLifecyclePauseAndResumeDoNotCloseTheSession()",
    "UnifiedScanTests/testClassifierCategoryMustMatchCandidateLength()",
    "UnifiedScanTests/testUntimedTransferWaitsForNativeCompletionWithoutDisplayExpiry()",
    "UnifiedScanTests/testFailedUnpublishedStartDoesNotLeaveAnOwner()",
    "UnifiedScanTests/testGuidanceReplacesOnlyDifferentConsecutiveKeysAndKeepsNetworkCause()",
    "UnifiedScanTests/testLostSelectionReplyCanStillBeInterruptedAndJoined()",
    "UnifiedScanTests/testMalformedNonzeroAdoptionResourceLimitKeepsExistingFailClosedPath()",
    "UnifiedScanTests/testMissingPreclassificationRecordFaultsOwnerWithoutReleasingAdmission()",
    "UnifiedScanTests/testNeutralRetirementJoinsCaptureDrainAndHiddenBeforeReleasingRoot()",
    "UnifiedScanTests/testOnlyStartUsesVersionTwoWithRequiredClosedPurpose()",
    "UnifiedScanTests/testPartialRequestFencesSourceAndTransfersExactCameraOnlyAtSelectionAck()",
    "UnifiedScanTests/testPassiveCleanupUsesExactRecordWithoutLegacyPresentationAssociation()",
    "UnifiedScanTests/testPaymentLinkGuidanceNeverSelectsAnAddressOrStartsSigning()",
    "UnifiedScanTests/testPresentationHiddenReleasesCaptureButNotLogicalAddressStorage()",
    "UnifiedScanTests/testQuarantinedAdmissionRequiresExactCaptureRootRelease()",
    "UnifiedScanTests/testRequestMailboxAndCaptureRootRemainUntilPresentationHiddenAck()",
    "UnifiedScanTests/testSelectedCleanupClosesPassiveWrapperWhenSelectionAckNeverArrived()",
    "UnifiedScanTests/testSelectedCleanupIsIdempotentAfterSelectionAckReplyWasLost()",
    "UnifiedScanTests/testSelectedMailboxPreservesOnlyKnownOneTimeRefusal()",
    "UnifiedScanTests/testSelectedRootReleaseFailureLatchesFaultAndRetainsCleanupAuthority()",
    "UnifiedScanTests/testUnifiedAdoptionRetainsExactOwnerUntilExplicitCleanup()",
    "UnifiedScanTests/testUnifiedScannerRetainsIntakeUntilExplicitCancellation()",
    "UnifiedScanTests/testTypedAccountResponsesAndUnknownUrNeverPrepareSigningReview()",
    "UnifiedScanTests/testTypedRequestRefusalAtFirstRoundFrameFailsBeforeSelectedCapture()",
    "UnifiedScanTests/testRetiredRequestHeadersUseUnsupportedQrForEveryAsciiCaseAndPurpose()",
    "UnifiedScanTests/testRetiredHeaderRecognitionKeepsNonUrPrefixesAsGuidance()",
    "UnifiedScanTests/testTypedSingleAndBatchAreRefusedBeforeSpendAdoption()",
    "UnifiedScanTests/testUncertainAdoptionReplyLatchesCleanupFault()",
    "UnifiedScanTests/testUnifiedCommandsUseExactClosedMapsAndStrictPositiveGeneration()",
    "UnifiedScanTests/testUnifiedPausedCameraResponseIsNonterminalAndExact()",
    "UnifiedScanTests/testUnifiedStoppedReceiptTransfersOnceToFreshSelectedHandle()",
    "UnifiedScanTests/testUnknownProtocolKindUsesUpdateGuidanceBeforePreparingReview()",
    "UnifiedScanTests/testUnsupportedResultIsPublishedOnceAndInactiveDoesNotRetireOwner()",
    "UnifiedScanTests/testUntimedUnifiedScanHasNoWallClockExpiryAcrossInactiveInterval()",
    "VaultTests/testCameraRegistryRejectsOccupiedScanAndStaleViewAfterReplacement()",
    "VaultTests/testCustodyAdmissionTicketIncludesTransitionAndRejectsStaleScanAdoption()",
    "VaultTests/testNativeAccountPrivacyEventCarriesExactPurposeAndIdentity()",
    "VaultTests/testViewingScanUsesInstalledIdentityWithoutProtectedKeychainReadOrReset()",
]

ADDRESS_TESTS = [
    "RunnerTests/testAddressAcceptanceReleasesFrameAndWaitsForActualStopBeforeDelivery()",
    "RunnerTests/testAddressStopCompletionAfterLifecycleInvalidationCannotDeliverAcceptance()",
    "VaultTests/testAddressBackgroundDuringViewingDerivationDrainsBeforeHiddenAckAndNeverPublishes()",
    "VaultTests/testAddressCheckUsesProcessViewAndVerifiesAllSixOriginalVaultCases()",
    "VaultTests/testAddressCompletionIsReservedBeforeReentryAndStopAcknowledgementCannotReviveCancellation()",
    "VaultTests/testAddressOriginalDeadlineRejectsAfterNativeDerivationBeforePublication()",
    "VaultTests/testAddressResignActiveCancelsViewingOperation()",
    "VaultTests/testAddressUnknownExactCleanupSuppressesResultAndLatchesCustodyFault()",
    "VaultTests/testNativeAddressChannelOwnsPurposeStopsBeforeReadAndRejectsRawCandidateArguments()",
    "VaultTests/testUnavailableViewingContextRejectsAddressWithoutProtectedReadOrReset()",
]

PQ_DISCLOSURE_TESTS = [
    "MultiWalletTests/testRetiredPurposeFiveRejectsBeforeAuthorizationOrRootRead()",
    "MultiWalletTests/testQuantumStorageAccountGrantFollowsSigningPolicyAndIsBoundToPurposeSix()",
    "VaultTests/testQuantumSafeAddressUsesViewingExportWithoutAnotherCredentialOrRead()",
    "VaultTests/testQuantumSafeAddressRefusalsKeepTheViewingExportContract()",
    "VaultTests/testQuantumSafeBaseAndHiddenKeepBothAccountChoicesAndTheirPreparedAddress()",
    "VaultTests/testQuantumSafeAddressCancelledDuringFinishCannotPublish()",
    "VaultTests/testActualQuantumSafeAddressShowsPreparedKeyZeroOnBothNetworks()",
    "VaultTests/testQuantumSafeRevealsHandOffOpaqueRustBuffersAndRejectMalformedResults()",
    "VaultTests/testQuantumSafeAccountAsksPurposeSixBoundToEachRevealIdAndReadsOnlyAfterIt()",
    "VaultTests/testQuantumSafeAccountCredentialCancelReadsNoSeed()",
    "VaultTests/testQuantumSafeAccountRefusalsKeepTheirCodesAndOnlyCustodySignalsEndViewing()",
    "VaultTests/testActualQuantumSafeAccountShowsKeysOnBothNetworks()",
    "VaultTests/testShieldedAccountQrIsUnchangedAndReadsNoSeedAlongsideQuantumStorage()",
    "VaultTests/testBridgeQuantumSafeAddressNeedsNoCredentialAndSharesThePreparedDisplay()",
    "VaultTests/testBridgeQuantumSafeAddressMainnetNeedsNoPINOrProtectedRead()",
    "VaultTests/testBridgeQuantumSafeAddressRefusalPublishesNoDisplay()",
    "VaultTests/testBridgeQuantumSafeAccountAsksTheAccountCredentialAndSharesTheAccountDisplay()",
    "VaultTests/testBridgeQuantumSafeAccountPINBackReadsNoSeedAndLeavesNoDisplay()",
    "VaultTests/testBridgeQuantumSafeAccountRefusalPublishesNoDisplay()",
]

PHRASE_TESTS = [
    "VaultTests/testBridgePhrasePINActualBackgroundClosesPresentationAndOwnerTogether()",
    "VaultTests/testBridgePhraseAuthorizationRequiresObservedOneUseConsumeWithoutNativeRenderer()",
    "VaultTests/testPhraseAuthorizationWaitsForExistingGlobalReadyWithoutFreshCredentialOrRead()",
    "WordDisplayTests/testObserverDoesNotReadOrBlockChannelAndConsumeIsOneUse()",
    "WordDisplayTests/testDuplicateObserverAndProcessWideReplacementStayFencedUntilDrain()",
    "VaultTests/testPhraseActionDeadlineDoesNotExpireTransferredDisplay()",
    "VaultTests/testPhraseActualBackgroundDuringRootReadCancelsOnceAndDrains()",
    "VaultTests/testPhraseAmbiguousBeginLatchesFaultWithoutGlobalResetOrKeyAccess()",
    "VaultTests/testPhraseBackgroundDuringAuthBlocksReplacementUntilWorkerDrainAndRejectsLateRead()",
    "VaultTests/testPhraseCancellationDuringNativeWriteErasesLateBufferBeforeDrain()",
    "VaultTests/testPhraseConcealPrecedesErasureAndExactCancellation()",
    "VaultTests/testPhraseInactiveDuringRootReadPreservesSelectedAuthorizationUntilReactivation()",
    "VaultTests/testPhraseKnownBeginRejectionDoesNotAccessKeychainOrResetAnotherOwner()",
    "VaultTests/testPhraseMalformedOutputAndUnknownCancellationBlockFurtherCustody()",
    "VaultTests/testPhraseNativeAllocationIsUntimedAndZeroedOnExplicitCloseOrMalformedWriter()",
    "VaultTests/testGlobalCoverInterruptsDeliveredWordsWithoutFlutterAndRepublishesSettlement()",
    "VaultTests/testGlobalCoverCaptureRetiresCreatedWordBorrowAndExactSetupParentWithoutQuiz()",
    "WordDisplayTests/testLateReadIsWipedAfterNativeInterruptionAndTerminalWaitsForDrain()",
    "VaultTests/testPhraseRootFailureRetiresExactOwnerWithoutReadingWordsOrReset()",
    "VaultTests/testProtectedPhraseReadUsesFreshContextsExactOwnerAndOnlyIndividualIndices()",
    "VaultTests/testStalePhraseCloseDoesNotCancelOrJoinReplacementOrAccountOwner()",
]

STORAGE_TESTS = [
    "VaultTests/testAcceptedRemovalWithoutExpectationRetiresAuthenticatedCustody()",
    "VaultTests/testBadOrDisappearingExpectationPreventsProtectedUseAndNeverRepairsIt()",
    "VaultTests/testConfirmedRemovalDrainsAcrossBackgroundAndRejectsReentrantUse()",
    "VaultTests/testCoordinatorRestartConvergesPreKeyWriteCutsWithoutCreatingCustody()",
    "VaultTests/testCreationJournalCodecBindsStateNetworkTransactionAndDigest()",
    "VaultTests/testCreationJournalReconciliationPreservesAmbiguousStates()",
    "VaultTests/testCreationJournalRestoresExactIdentityAsLockedPendingBootstrap()",
    "VaultTests/testCustodyWireCodesAreDistinctFromDraftAndOperationFailures()",
    "VaultTests/testExpectationCodecRejectsEveryExpandedOrAlteredField()",
    "VaultTests/testExpectationCommitFailureReconcilesOnlyTheAuthorizedCreation()",
    "VaultTests/testExpectationDistinguishesMissingCustodyAndNeverMasksProviderFailure()",
    "VaultTests/testExplicitRemovalCanFinishMissingCustodyOrMarkerWithoutRepair()",
    "VaultTests/testFileCreationJournalPreservesMalformedAndForeignTemporaryState()",
    "VaultTests/testFileCreationJournalPreservesPreKeyFileWhenParentMetadataFails()",
    "VaultTests/testFileCreationJournalPreservesUnsafeAndAmbiguousPreKeyFiles()",
    "VaultTests/testFileCreationJournalPreservesUnsafeOrUnboundMarkerTemporary()",
    "VaultTests/testFileCreationJournalPublishesTransitionsAndBlocksRemovalUntilDeleted()",
    "VaultTests/testFileCreationJournalRecoversExactInterruptedPublications()",
    "VaultTests/testFileCreationJournalRequiresExactPostSwapResidue()",
    "VaultTests/testFileCreationJournalRetiresBoundedMarkerWriteCutsOnlyForAuthorizedCreation()",
    "VaultTests/testFileCreationJournalRetiresBoundedPreKeyWriteCuts()",
    "VaultTests/testFileCreationJournalRetiresPartialAuthorizationBeforeSwap()",
    "VaultTests/testFileExpectationPersistsPrivatelyAndInspectionNeverCreatesOrReplacesIt()",
    "VaultTests/testFileRemovalDeletesOnlyTheValidFixedMarkerAndNeverCreatesStorage()",
    "VaultTests/testFileRemovalFailureCutsNeverClaimSuccessAndPreserveNeighbors()",
    "VaultTests/testFileRemovalRefusesCorruptRelaxedLinkedOrSpecialMarkers()",
    "VaultTests/testMarkerlessSelectedItemWithoutJournalIsNeverOpenedOrDeleted()",
    "VaultTests/testMissingFreshCustodyInvalidatesProcessView()",
    "VaultTests/testNativeAddressStatusOneDoesNotClassifyValidCustodyAsCorrupt()",
    "VaultTests/testOneCustodyIdentityIsIndependentOfTheSelectedTransactionNetwork()",
    "VaultTests/testPreparedFileRemovalCannotAcceptDirectoryReplacementAtFinalCheck()",
    "VaultTests/testPreparedFileRemovalCloseFailureCannotPublishSuccessOrRetryConsumedDescriptors()",
    "VaultTests/testPreparedFileRemovalHoldsReadOnlyIdentityUntilExplicitClose()",
    "VaultTests/testPreparedFileRemovalPreservesReplacementAfterKeychainDeletion()",
    "VaultTests/testPreparedFileRemovalRechecksIdentityAfterPathBasedAttributeLookup()",
    "VaultTests/testPreparedFileRemovalRefusesAlteredMarkerBeforeAnyKeychainMutation()",
    "VaultTests/testPreparedFileRemovalRefusesReplacementBeforeAnyKeychainMutation()",
    "VaultTests/testProductionFileExpectationNeverSubstitutesMissingSystemProtection()",
    "VaultTests/testProtectedRootReadMapsAuthenticationFailureToTerminalCorruption()",
    "VaultTests/testRemovalCannotReportSuccessAfterMarkerOrFinalAbsenceFailure()",
    "VaultTests/testRemovalFailureLatchesCoordinatorClosedEvenIfPublicStorageAppearsEmpty()",
    "VaultTests/testRemovalPreservesExpectationForEveryKeychainDeleteOrAbsenceFailure()",
    "VaultTests/testRemovalRefusesMalformedExpectationAndUnconfirmedDeletionWithoutReadingSecrets()",
    "VaultTests/testRemovalUsesExactNoninteractiveIdentityAndVerifiesCustodyBeforeMarker()",
]

GATE_TESTS = [
    "VaultStorageGateTests/testAbandonedOwnerFaultPersistsThroughOutstandingChildDrain()",
    "VaultStorageGateTests/testClosedObservationCannotAuthorizeWorkDuringCommittedRemoval()",
    "VaultStorageGateTests/testCommittedRemovalIgnoresLifecycleCloseUntilWorkerDrain()",
    "VaultStorageGateTests/testConcurrentAdmissionHasOnlyOneRootAndNoUncountedGap()",
    "VaultStorageGateTests/testExactOwnerDrainsEveryAcceptedChildBeforeRemoval()",
    "VaultStorageGateTests/testForgottenUnclosedUsesPoisonCustodyWithoutPretendingToDrain()",
    "VaultStorageGateTests/testObservationTicketCannotSurviveCancelledRemovalOrOwnerAba()",
    "VaultStorageGateTests/testQueuedObservationsExcludeCustodyAndRemovalUntilActualClose()",
    "VaultStorageGateTests/testRemovalCommitIsOneUseAndCallsOutsideGateLock()",
    "VaultStorageGateTests/testStaleOwnersUsesAndRemovalsCannotReleaseOrPoisonReplacement()",
    "VaultStorageGateTests/testUnknownRemovalFailurePermanentlyBlocksCustodyAfterClose()",
]

CUSTODY_GATE_TESTS = [
    "VaultTests/testAcceptedViewingExportRejectsPublicationAndDrainsBorrowedRootAfterCallerClosesIt()",
    "VaultTests/testCoordinatorBorrowedRootCancellationWaitsForActualViewingWorkerDrain()",
    "VaultTests/testCoordinatorBorrowedRootOutlivesResponseCleanupAndCannotBeJoinedImplicitly()",
    "VaultTests/testCoordinatorRemovalRetainsExclusionThroughTerminalReply()",
    "VaultTests/testSigningRoundReviewHonorsExactStorageOwnerAndExclusiveAdmission()",
]

NATIVE_WORK_TESTS = [
    "NativeWorkTests/testDetachedCameraStopRetainsExclusionThroughActualQueueDrain()",
    "NativeWorkTests/testFirstPermissionBackgroundAfterCallbackNeverPublishesGrant()",
    "NativeWorkTests/testFirstPermissionBackgroundBeforeCallbackRetainsExclusionUntilDrain()",
    "NativeWorkTests/testFirstPermissionCallbackBeforeInactivityWaitsForForegroundReturn()",
    "NativeWorkTests/testFirstPermissionCallbackDuringInactivityWaitsForActive()",
    "NativeWorkTests/testFirstPermissionForegroundReturnBeforeCallbackStillWaitsForOs()",
    "NativeWorkTests/testPermissionBackgroundRepliesOnceButKeepsExclusionUntilOsCallback()",
    "NativeWorkTests/testPermissionCannotInvokeOsDuringForeignCustodyOrRemoval()",
    "NativeWorkTests/testPermissionLateOldCallbackCannotReleaseReplacement()",
    "NativeWorkTests/testPermissionSynchronousAndDuplicateCallbackCannotReleaseDuringReply()",
    "NativeWorkTests/testPublicPackageVersionMetadata()",
    "NativeWorkTests/testSupportedUpgradeMetadataCopiesBoundedPublicBytesAndAlwaysFrees()",
    "NativeWorkTests/testUnconfirmedCameraStopPoisonsCustodyBeforeCompletion()",
    "VaultTests/testGenericBridgeInterruptedQueuedWorkCannotReopenBeforeDrain()",
    "VaultTests/testGenericBridgeMalformedMutatingReplyResetsOrPoisonsSharedGate()",
    "VaultTests/testGenericBridgeRejectsQueuedResetUntilResetReplyFinalizes()",
    "VaultTests/testMetadataObservationHoldsExclusionThroughReplyAndDropsStaleResult()",
    "VaultTests/testPrivateAccountRootOutlivesProtectedReadUntilExactHiddenClosure()",
    "VaultTests/testPrivateAddressRootExcludesRemovalBeforeReadAndUntilHiddenAck()",
    "VaultTests/testPrivateHiddenAckWaitersRetainExclusionUntilReplyReturns()",
    "VaultTests/testRecoveryPreflightRetainsRootThroughRefusedPresentationReply()",
    "VaultTests/testRetiredFlatBridgeCommandsCannotAcquireAResetOwner()",
    "VaultTests/testViewingAccountRevealExportsSingleAccountMapWithoutProtectedRead()",
]

RETIREMENT_FLOW_TESTS = [
    "MultiWalletTests/testActualBackgroundInvokesMultiWalletLockToClearSelection()",
    "MultiWalletTests/testActualCABIAndIOSWalletFilesPreserveOtherWalletAfterSelectedDeletion()",
    "VaultTests/testRetirementCredentialBackReturnsExactCancelledReceiptWithoutRemovingVault()",
    "CredentialChannelTests/testWrongOperationAndTokenDoNotCancelOrCompareTheCurrentOwner()",
    "MultiWalletTests/testDocumentCommitCancellationLatchesUncertaintyUntilAuthenticatedReread()",
    "MultiWalletTests/testForegroundCannotAdmitMultiWalletWorkUntilBackgroundLockDrains()",
    "MultiWalletTests/testNonRecoveryCommitTempFailuresMapToUnavailableAfterExactCleanup()",
    "MultiWalletTests/testOutcomeMappingNeverTreatsAStorageOrPendingStateAsPINMismatch()",
    "MultiWalletTests/testPINAttemptCancellationBeforeEntryNeverStartsWorker()",
    "MultiWalletTests/testPINAttemptCancellationPreservesDurableStorageFailure()",
    "MultiWalletTests/testPINAttemptCancellationReportsLateDurableMutationAsSuccess()",
    "MultiWalletTests/testTimedOutBackgroundLockKeepsLocalFenceAndRetriesOnForeground()",
    "MultiWalletTests/testUncertainPresentationCommitLocksSelectedPlaintextBeforeReturningStorage()",
    "VaultTests/testMultiWalletCancellationRequiresExactLaunchIdAndLockRequiresIdle()",
    "VaultTests/testRetirementCredentialBackgroundCancelsWithoutRemovingVault()",
    "VaultTests/testRetirementChannelRefusesLiveTypedReviewWithoutClearingIt()",
    "VaultTests/testRetirementChannelRejectsExpandedIntentAndReturnsAbsentWithoutPINAttempt()",
]

SETUP_FLOW_TESTS = [
    "SetupFlowTests/testAllSetupCommandsRejectExpandedMissingAndWrongTypedIdentityFields()",
    "SetupFlowTests/testSetBackRetainsEnabledBiometricsAndMethodAcrossFreshContinuation()",
    "SetupFlowTests/testUnavailableBiometricAndExpandedRequestCannotEnterNativeWork()",
    "SetupFlowTests/testNativeContinueNeedsExactParentRevisionAndRunsOnlyOnceWithoutPaintAck()",
    "AppPrivacyCoverTests/testAttachPublishesOneAppTupleAndOnlyMatchingReadyReleases()",
    "SetupFlowTests/testSetBackRetainsOwnerAndChoicesAndRejectsEarlierNativeReturn()",
    "SetupFlowTests/testAcceptedSaveCompletionAndCancellationWaitForActualNativeSettlement()",
    "SetupFlowTests/testBackgroundRetiresIdleParentOnlyAfterCleanupAndStorageFailureWins()",
    "AppPrivacyCoverTests/testFreshNativeFaultCannotBeReleasedByAnEarlierLockedReady()",
    "SetupFlowTests/testPublicBackupActionsRequireExactNativeCheckpointWithoutFrameTimers()",
    "SetupFlowTests/testRestoreCannotPublishOrContinueCreateBackup()",
    "SetupFlowTests/testAcceptedSaveMayCompleteBeforePublishingSaving()",
    "VaultTests/testSetupFlowSetBackRetainsAdmissionUntilExactCancellation()",
    "VaultTests/testSetupFlowActualBackgroundRetiresPublicOwner()",
    "VaultTests/testSetupCreateCredentialsReturnDetachedPublicIntroductionBeforeWordReveal()",
    "AppPrivacyCoverTests/testExpandedMalformedAndBooleanEpochPacketsNeverRelease()",
    "VaultTests/testEngineReplacementRevokesUnusedCapabilityAndPermanentlyConcealsOldRoot()",
    "AppPrivacyCoverTests/testPendingCommitKeepsPrivacyResponsiveAndRevokesBeforeExactWorkerCleanup()",
    "VaultTests/testRecoveryPreflightRetainsRootThroughRefusedPresentationReply()",
    "VaultTests/testSetupBiometricEvaluationSurvivesInactiveButActualBackgroundRetiresOwner()",
    "VaultTests/testSetupBiometricCancellationWaitsForLateSuccessBeforeReleasingOwner()",
    "VaultTests/testSetupBiometricFailureBeforeForegroundKeepsOwnerUntilBackground()",
    "VaultTests/testSetupBiometricStorageFailureNeverContinuesToWords()",
    "VaultTests/testSetupBiometricSuccessBeforeForegroundWaitsForTheSameScene()",
]

RECOVERY_TESTS = [
    "RecoveryTests/testDraftLeaseResultErasedOnSuccessAndFailure()",
    "RecoveryTests/testFlutterRestoreErasesIndicesOnEveryNonChecksumFailure()",
    "RecoveryTests/testBundledFlutterYoungSerifFontKeepsItsExpectedBytes()",
    "RecoveryTests/testFlutterRestoreScreenshotKeepsInputWithConfirmedShield()",
    "RecoveryTests/testFlutterRestoreSuspensionReleasesWakeUntilSafeLiveReturn()",
    "RecoveryTests/testRestoreInputUnknownWorkEndCannotReportSuccessfulCancellation()",
    "RecoveryTests/testTransientQuizResumeRefreshesGenerationWithoutReplayingAnswerOrRefundingTries()",
    "RecoveryTests/testAcceptedNativeCreateCompletionErasesWordsOnAcceptance()",
    "RecoveryTests/testAcceptedNativeRestoreCompletionTransfersDraftAndErasesWordsOnAcceptance()",
    "RecoveryTests/testAcceptedSubmissionAcknowledgesCancellationOnlyAfterOwnedCleanup()",
    "RecoveryTests/testBackupMismatchRetainsDraftAndOnlyAllNativeChoicesEnableOneSave()",
    "RecoveryTests/testCreateInputHasNoElapsedTimeExpiry()",
    "RecoveryTests/testExhaustedQuizClosePreservesReplacementDraft()",
    "RecoveryTests/testExhaustedQuizShowsTheSameWordsBeforeASeparateAcknowledgment()",
    "RecoveryTests/testFailedWordReadRetiresTheExactCreatedDraft()",
    "RecoveryTests/testFlutterRestoreChecksumFailureWipesNativeInputAndRequiresFreshCapability()",
    "RecoveryTests/testFlutterRestoreDelaysSessionUntilExistingForegroundSafetyReturns()",
    "RecoveryTests/testFlutterRestoreOwnerPublishesOnlyInputAndRetiresStaleCapabilities()",
    "RecoveryTests/testFlutterRestoreScreenshotInterruptsWithScreenshotCauseAndReleasesWake()",
    "RecoveryTests/testFlutterRestoreSubmitConsumesOnceAndCancellationWaitsForActualCleanup()",
    "RecoveryTests/testGeneratedDraftShowsOnlyBoundedIndividualWordsAndClosesOnce()",
    "RecoveryTests/testInputPrefixIsBoundedAndDeletionClearsSelectedWords()",
    "RecoveryTests/testInvalidChecksumRetainsWordsUntilStartOver()",
    "RecoveryTests/testLateCloseWithoutCurrentAdmissionCannotResetAReplacementDraft()",
    "RecoveryTests/testLateQuizResultCannotReviveClosedEditorOrResetReplacement()",
    "RecoveryTests/testNativeQuizKeepsVisibleSetupAwakeWithoutCountdownAndRestoresPriorPolicy()",
    "RecoveryTests/testOldEntryCanCreateAndCommitDraftAfterFormerInputDeadline()",
    "RecoveryTests/testQuizFailureClosesExactDraftRatherThanEnablingSave()",
    "RecoveryTests/testQuizOptionsAreRetiredWhenClosing()",
    "RecoveryTests/testQuizOptionsPacketUsesTheExactPublishedNativeLayout()",
    "RecoveryTests/testRecoveryLaunchRejectsExpansionWrongPlatformAndNonintegerVersion()",
    "RecoveryTests/testRecoveryLaunchStatusDoesNotConvertFaultsToCancellation()",
    "RecoveryTests/testRejectedNativeAdmissionRetainsExactDraftCleanupWithEditor()",
    "RecoveryTests/testRejectedSecondBeginPreservesTheExistingNativeDraft()",
    "RecoveryTests/testRestoreSkipsBackupChallengeAndRemainsUntimedUntilSubmit()",
    "RecoveryTests/testSynchronousRejectedSubmissionCannotCancelAnotherCustodyOperation()",
    "RecoveryTests/testUnconfirmedAbortRequiresResetAndKeepsCleanupFailureTerminal()",
    "RecoveryTests/testUnconfirmedMalformedSuccessImmediatelyErasesAndPermanentlyClosesRestoreInput()",
]

# Debug Simulator selectors. SetupBusyCaptureGateTests requires VAULT_APP_E2E.
PREFERENCE_CHANNEL_TESTS = [
    "AppThemePreferencesTests/testColdReadPastTheBudgetCannotRepaintTheSystemFallback()",
    "AppThemePreferencesTests/testCorruptStorageIsReportedWhileANewWindowUsesSystem()",
    "AppThemePreferencesTests/testDedicatedChannelValidatesOnlyThePublicEnum()",
    "AppThemePreferencesTests/testDelayedCommitLeavesMainResponsiveAndRetiredOwnerCannotRepaint()",
    "AppThemePreferencesTests/testFailedStorageWriteDoesNotChangeRegisteredWindows()",
    "AppThemePreferencesTests/testFailedWriteAfterRenameReconcilesTheCommittedValueBeforeReplying()",
    "AppThemePreferencesTests/testFreshInstallDefaultsHoldWhileOnlyOtherPreferencesExist()",
    "AppThemePreferencesTests/testNewSelectionSupersedesPendingReadAndSkipsDisconnectedWindows()",
    "AppThemePreferencesTests/testPasswordKeyboardDefaultsOnAndPersistsIndependentlyOfTheme()",
    "AppThemePreferencesTests/testPinShuffleDefaultsOnAndPersistsIndependentlyOfTheme()",
    "AppThemePreferencesTests/testPreferencePersistsOutsideVaultSelectionAndReachesEveryRegisteredWindow()",
    "AppThemePreferencesTests/testRegistrationUsesOnlyTheSnapshotUntilTheChannelRead()",
    "AppThemePreferencesTests/testSuccessfulChannelReadReconcilesWindowsAfterAnEarlierReadFailed()",
    "AppThemePreferencesTests/testSystemRemovesTheWindowOverrideAndTheExistingCoverInheritsIt()",
    "AppThemePreferencesTests/testThemeFileUsesTheAutoLockProtectionAndBackupExclusion()",
    "WalletPresentationChannelTests/testAvatarOnlyAndNameOnlyKeepSeparateReplies()",
    "WalletPresentationChannelTests/testBaseDefaultsKeepTheirSessionAndUnavailableContextFails()",
    "WalletPresentationChannelTests/testDisplayAndSummaryRequireActiveContextAndExactSession()",
    "WalletPresentationChannelTests/testHiddenReadsAndAvatarWriteDoNotAccessBase()",
    "WalletPresentationChannelTests/testProfileWaitsForStoredValuesAndPreservesCombinedAvatarEncoding()",
    "WalletPresentationChannelTests/testSelectionVersionAndUnclaimedMethods()",
    "WalletSettingsChannelTests/testBusyAndUnexpectedArgumentsStopBeforeSelection()",
    "WalletSettingsChannelTests/testFailedBindingAndSelectionBothDrainTheToggleOwner()",
    "WalletSettingsChannelTests/testMalformedChangeCannotBecomeAToggle()",
    "WalletSettingsChannelTests/testOnlyToggleAcquiresStorageAndStartsTheDeadlineBeforeSelection()",
    "WalletSettingsChannelTests/testSelectionChangesRefusePublicationWithOperationSpecificErrors()",
    "WalletSettingsChannelTests/testUnlockAndSigningKeepDifferentSelectionChecksAndReplyFields()",
]

PRIVATE_WORK_TESTS = [
    "PrivateCredentialWorkTests/testFailedRegistryEndCannotPublishAHealthyCompletion()",
    "PrivateCredentialWorkTests/testPromptSettlementReentryEndsOnlyTheOriginalCredentialTicket()",
    "PrivateCredentialWorkTests/testRustRefusalDoesNotAdmitACredentialParent()",
    "PrivateCredentialWorkTests/testRustRetirementWaitsForTheExactPurposeAndCannotRetireItsSuccessor()",
    "PrivateCredentialWorkTests/testUncertainPurposeCleanupPoisonsTheSharedRegistry()",
    "PrivateWorkEffectsTests/testExpiredJoinFaultsUndrainedWorkWithoutClaimingAnEndReceipt()",
    "PrivateWorkEffectsTests/testReentrantCleanupCannotDeliverToAnEndedOwner()",
    "PrivateWorkEffectsTests/testRetirementRetainsExactDebtUntilResourceCleanup()",
    "PrivateWorkEffectsTests/testTransferRebindsOnlyTheExactLiveTicket()",
    "PrivateWorkEffectsTests/testUnconfirmedCleanupAndUnknownReceiptsKeepFaultSticky()",
    "PrivateWorkEffectsTests/testUnconfirmedPhaseFaultsAndConcealsBeforeAnyPublication()",
    "PrivateWorkRootDrainTests/testAbandonmentKeepsChildDebtAndReportsAnUncertainDrain()",
    "PrivateWorkRootDrainTests/testAcceptedChildCloseAfterDrainDeliversTheSameTerminalReceipt()",
    "PrivateWorkRootDrainTests/testDrainCallbackCanReenterTheGateAndNeverReleasesItsSuccessor()",
    "PrivateWorkRootDrainTests/testRetirementJoinRequiresEveryNativeReceiptAndActualRootChildDrain()",
    "PrivateWorkRootDrainTests/testRustRetirementCannotEndWorkBeforeTheResourceRootDrains()",
    "PrivateWorkRootDrainTests/testTerminalReceiptWaitsForEveryChildAndRemainsExactAfterReplacement()",
    "PrivateWorkRootDrainTests/testTerminalReplyKeepsExclusionAfterExactPrivateChildDrainWithoutGrantingStorageUse()",
]

QR_BOUNDARY_TESTS = [
    "QrBoundaryVectorTests/testBothSinglePartDataBoundariesReachSubmitForEveryPurpose()",
    "QrBoundaryVectorTests/testMixedCaseBodyIsForwardedUnchangedForEveryPurpose()",
    "QrBoundaryVectorTests/testOversizeNonASCIIIsInvalidBeforePurposePolicyForEveryPurpose()",
]

REQUIRED_TESTS = sorted(set(
    SELECTED_PIN_TESTS + SIGNING_TESTS + SCAN_TESTS + ADDRESS_TESTS + PQ_DISCLOSURE_TESTS
    + PHRASE_TESTS + STORAGE_TESTS + GATE_TESTS + CUSTODY_GATE_TESTS + NATIVE_WORK_TESTS
    + RETIREMENT_FLOW_TESTS + SETUP_FLOW_TESTS + RECOVERY_TESTS + PREFERENCE_CHANNEL_TESTS
    + PRIVATE_WORK_TESTS + QR_BOUNDARY_TESTS
))


def attachment(bundle, test, pattern, maximum):
    with tempfile.TemporaryDirectory(prefix="vault-ios-vault-verification-") as temporary:
        destination = Path(temporary) / "attachments"
        subprocess.run([
            "xcrun", "xcresulttool", "export", "attachments", "--path", str(bundle),
            "--test-id", test, "--filter", pattern, "--output-path", str(destination),
        ], check=True, capture_output=True, text=True)
        manifest = json.loads((destination / "manifest.json").read_text())
        assert len(manifest) == 1 and manifest[0]["testIdentifier"] == test
        attachments = manifest[0]["attachments"]
        assert len(attachments) == 1 and not attachments[0]["isAssociatedWithFailure"]
        name = attachments[0]["exportedFileName"]
        assert name and Path(name).name == name
        source = (destination / name).resolve(strict=True)
        assert source.is_relative_to(destination.resolve()) and 0 < source.stat().st_size <= maximum
        return source.read_bytes()


def verify_response(response, artifact, network):
    subprocess.run([
        "python3", str(ROOT / "scripts/verify-native-vault-network-fixtures.py"),
    ], cwd=ROOT, check=True)
    artifact.parent.mkdir(parents=True, exist_ok=True)
    artifact.write_bytes(response)
    subprocess.run([
        "cargo", "run", "--locked", "-p", "vault-test-host", "--", "verify-vault-response",
        "--network", network, str(artifact),
    ], cwd=ROOT, check=True)


def parse_arguments(arguments=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--network", choices=("testnet", "mainnet"), default="mainnet",
                        help="fixture network (default: current cold-launch mainnet)")
    parser.add_argument("--expect-no-recovery-design-attachments", action="store_true",
                        help="require zero attachments from the mandatory recovery design test")
    parser.add_argument("xcresult", type=Path)
    return parser.parse_args(arguments)


CAPTURE_ONLY_TEST = "RecoveryTests/testBackupConfirmationFailureCatalog()"
CAPTURE_ONLY_SKIP_REASON = "Test skipped - Excluded public native capture harness is not enabled"
RECOVERY_DESIGN_TEST = "RecoveryTests/testFlutterRestoreOwnerPublishesOnlyInputAndRetiresStaleCapabilities()"


def verify_no_recovery_design_attachments(bundle: Path) -> int:
    with tempfile.TemporaryDirectory(prefix="vault-ios-recovery-attachments-") as temporary:
        destination = Path(temporary) / "attachments"
        subprocess.run([
            "xcrun", "xcresulttool", "export", "attachments", "--path", str(bundle),
            "--test-id", RECOVERY_DESIGN_TEST, "--output-path", str(destination),
        ], check=True, capture_output=True, text=True)
        manifest = json.loads((destination / "manifest.json").read_text())
        assert isinstance(manifest, list), "invalid recovery design attachment manifest"
        assert len(manifest) <= 1, "duplicate recovery design attachment entries"
        for entry in manifest:
            assert entry["testIdentifier"] == RECOVERY_DESIGN_TEST
            assert entry["attachments"] == [], "recovery design test retained attachments without capture enabled"
        return 0


def verify_skip_policy(summary: dict, bundle: Path) -> list[str]:
    """Admit exactly the intentionally disabled public capture catalog, never other skips."""
    skipped = summary["skippedTests"]
    assert type(skipped) is int and skipped >= 0, "invalid skipped-test count"
    if skipped == 0:
        return []
    assert skipped == 1, "only the one intentional capture-only skip is allowed"
    details = json.loads(subprocess.check_output([
        "xcrun", "xcresulttool", "get", "test-results", "test-details", "--path", str(bundle),
        "--test-id", CAPTURE_ONLY_TEST, "--compact",
    ], text=True))
    assert details["testIdentifier"] == CAPTURE_ONLY_TEST
    assert details["testResult"] == "Skipped"
    runs = details["testRuns"]
    assert runs and all(run["result"] == "Skipped" for run in runs)
    pending = list(runs)
    reasons = []
    while pending:
        run = pending.pop()
        if run.get("nodeType") == "Test Case Run":
            assert run["result"] == "Skipped"
            reasons.append(run["name"])
        pending.extend(run.get("children", []))
    assert reasons == [CAPTURE_ONLY_SKIP_REASON], "unexpected capture-catalog skip reason or run count"
    return [CAPTURE_ONLY_TEST]


def source_identity():
    return {"commit": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip(),
            "tree": subprocess.check_output(["git", "rev-parse", "HEAD^{tree}"], cwd=ROOT, text=True).strip(),
            "dirty": subprocess.check_output(["git", "status", "--porcelain"], cwd=ROOT, text=True)}


def verify_test_inventory(summary, tree):
    cases = {}
    def visit(value):
        if isinstance(value, list):
            for child in value:
                visit(child)
        elif isinstance(value, dict):
            if value.get("nodeType") == "Test Case":
                name = value.get("nodeIdentifier")
                assert isinstance(name, str) and name not in cases, "duplicate or missing native test ID"
                assert value.get("result") in ("Passed", "Skipped"), name
                cases[name] = value["result"]
            for key in ("children", "testNodes"):
                visit(value.get(key, []))
    visit(tree)
    passed = [name for name, status in cases.items() if status == "Passed"]
    skipped = {name for name, status in cases.items() if status == "Skipped"}
    assert type(summary["passedTests"]) is int and summary["passedTests"] == len(passed)
    assert type(summary["skippedTests"]) is int and summary["skippedTests"] == len(skipped)
    assert skipped == ({CAPTURE_ONLY_TEST} if summary["skippedTests"] else set())
    for test in REQUIRED_TESTS:
        assert cases.get(test) == "Passed", "missing or unpassed required native test: " + test
    counts = {}
    for name in passed:
        suite = name.split("/", 1)[0]
        counts[suite] = counts.get(suite, 0) + 1
    for suite, minimum in MINIMUM_SUITE_PASSES.items():
        assert counts.get(suite, 0) >= minimum, "partial native suite: " + suite
    return counts


def main():
    args = parse_arguments()
    reports = [ROOT / "artifacts/ios-native-vault-verification.json",
               ROOT / "artifacts/ios-native-recovery/report.json",
               ROOT / "artifacts/ios-native-scan-verification.json"]
    for report in reports:
        report.unlink(missing_ok=True)
    before = source_identity()
    assert not before["dirty"], "native gate requires a clean exact source"
    bundle = args.xcresult.resolve(strict=True)
    summary = json.loads(subprocess.check_output([
        "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(bundle),
    ], text=True))
    assert summary["result"] == "Passed" and summary["failedTests"] == 0, summary["result"]
    assert summary["expectedFailures"] == 0
    allowed_capture_skips = verify_skip_policy(summary, bundle)
    devices = summary["devicesAndConfigurations"]
    assert devices and all(item["device"]["platform"] == "iOS Simulator" for item in devices)
    tree = json.loads(subprocess.check_output([
        "xcrun", "xcresulttool", "get", "test-results", "tests", "--path", str(bundle), "--compact",
    ], text=True))
    counts = verify_test_inventory(summary, tree)
    for test in REQUIRED_TESTS:
        details = json.loads(subprocess.check_output([
            "xcrun", "xcresulttool", "get", "test-results", "test-details", "--path", str(bundle),
            "--test-id", test, "--compact",
        ], text=True))
        assert details["testIdentifier"] == test and details["testResult"] == "Passed"
        assert details["testRuns"] and all(run["result"] == "Passed" for run in details["testRuns"])
    recovery_design_attachment_count = (
        verify_no_recovery_design_attachments(bundle)
        if args.expect_no_recovery_design_attachments else None
    )
    assert source_identity() == before, "source changed during native verification"
    common = {
        "schema": "vault.ios-native-round-verification.v1",
        "result": "passed", "source": before, "xcresult": str(bundle), "network": args.network,
        "passed_tests": summary["passedTests"], "suite_pass_counts": counts,
        "allowed_capture_only_skips": allowed_capture_skips,
        "recovery_design_attachment_count": recovery_design_attachment_count,
        "devices": [item["device"] for item in devices],
        "original_pczt_verification": "separate mandatory signing-UI gate, ten exact executions",
        "test_substitutions": ["per-test synthetic Keychain and presentation adapters",
                               "Simulator file-protection observations where explicitly substituted"],
        "not_established": ["physical custody", "hardware camera acquisition", "device capture resistance"],
    }
    for destination, group, scope in (
        (reports[0], REQUIRED_TESTS, "complete native unit suite; current round, PIN, storage and cleanup contracts"),
        (reports[1], RECOVERY_TESTS, "native recovery ownership, one-use Flutter input and cancellation; actual-store whole-app restore is checked separately"),
        (reports[2], SCAN_TESTS, "neutral/selected round handoff, camera ownership, deadline and cleanup contracts"),
    ):
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_text(json.dumps({**common, "required_tests": group, "scope": scope}, indent=2) + "\n")
    print("iOS complete native round/PIN/storage suite passed; original-PCZT proof remains required by signing UI.")


if __name__ == "__main__":
    main()
