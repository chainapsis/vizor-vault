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
    "CameraHostDeviceTests": 8,
    "ConnectionPathMonitorTests": 14,
    "HomePresentationEffectsTests": 3,
    "LifecycleDriverTests": 4,
    "MultiWalletTests": 48,
    "NativeWorkTests": 4,
    "PassphraseTests": 3,
    "PresentationPreferencesTests": 11,
    "PrivacyCoverAppearanceTests": 10,
    "PrivateWorkEffectsTests": 5,
    "PrivateWorkRootDrainTests": 7,
    "ProtectionCallbackTests": 2,
    "QrCameraTeardownTests": 6,
    "RecoveryTests": 38,
    "RunnerTests": 21,
    "ScanPreviewPresentationTests": 6,
    "ScreenshotShieldTests": 13,
    "SecurityLogTests": 13,
    "SelectedScanStateTests": 1,
    "SetupFlowTests": 13,
    "SharedSpendTests": 53,
    "UnifiedScanTests": 14,
    # Dismiss rendering/lifecycle now belongs to the shared Flutter dock suite.
    "VaultKeyboardToolbarHandlerTests": 10,
    "VaultStorageGateTests": 13,
    "VaultTests": 212,
    "WalletPresentationChannelTests": 6,
    "RustCredentialDeleteTests": 9,
    "RustCredentialUnlockTests": 21,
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
    "SetupFlowTests/testQuizHandoffRequiresObservedSettledWordsAndAnswersPublishOnlyThroughAdvance()",
    "SetupFlowTests/testQuizTerminalKeepsSpecificCauseAndActualUncertainCleanupBeforeParentReply()",
    "VaultTests/testExplicitLockConsumesDeferredForegroundResumeBeforeFreshProtectedOperations()",
    "VaultTests/testEngineReplacementRetainsAcceptedWorkerUntilDrainForLiveAndDetachedRoots()",
    "VaultTests/testBridgePhraseAuthorizationRequiresObservedOneUseConsumeWithoutNativeRenderer()",
    "AppPrivacyCoverTests/testUnsafeReadyCannotReleaseAndSafeResumeRepublishesANewTuple()",
    "AppPrivacyCoverTests/testSelectionRetirementFencesOldOpenFrameAndFaultGuidanceNeverChangesCustody()",
    "AppPrivacyCoverTests/testDuplicateProtectionCoalescesAndDetachedReadyCannotRelease()",
    "MultiWalletTests/testShortKeychainRootPreservesEmptyDocumentDuringObservation()",
    "MultiWalletTests/testLostDocumentWithRootAndCounterIsMissingAndRefusesSetupWithoutMutation()",
    "VaultTests/testGlobalPrivacyRetirementRejectsOldOpenReadyBeforeNativeLockDrain()",
    "VaultTests/testVaultInspectV2UnlockHasNoSetupEntryAndOnlyReportsAnOpenedOrCancelledResult()",
    "VaultTests/testGlobalFaultGuidanceCanReleaseVisualCoverWithoutClearingNativeFence()",
    "VaultTests/testVaultInspectV2LocksStaleSelectionBeforeFreshUnlockRestoresViewing()",
    "AppPrivacyCoverTests/testFreshNativeFaultCannotBeReleasedByAnEarlierLockedReady()",
    "VaultTests/testMissingSelectedReauthorizationReturnsUnavailableWithoutAdmissionDeadlock()",
]

SIGNING_TESTS = [
    "VaultTests/testAdmissionConstantsAndDecisionsMatchTheSharedRustContract()",
    "SharedSpendTests/testResponseMetadataMatchesRust()",
    "SharedSpendTests/testLiveOrdinarySendAdapterMutations()",
    "SharedSpendTests/testActualIndependentBatchAdapterMutations()",
    "SharedSpendTests/testActualSingleAndMultiVotingAdapterMutations()",
    "SharedSpendTests/testIndependentNativeReviewBundleMatchesPinnedManifest()",
    "SharedSpendTests/testIndependentNativePaymentsOnSelectedMainnet()",
    "VaultTests/testIndependentNativePaymentsOnSelectedTestnet()",
    "SharedSpendTests/testIndependentCancellationJoinsAutonomousInflightDrain()",
    "SharedSpendTests/testPreparationFailureKeepsThePreviousOwnerAndResponse()",
    "VaultTests/testInactiveRevokesQrAndHeldRoundReplayReopensOnlyAfterResume()",
    "SharedSpendTests/testPaymentRoundFeeWarningExtractsBooleansWithoutRecomputingRustPolicy()",
    "SharedSpendTests/testPaymentRoundOpaqueZeroCountsBelongToThePreparedProducer()",
    "SharedSpendTests/testPaymentRoundForwardsTerminalAndCandidateFlagsWithoutCandidateInference()",
    "SharedSpendTests/testRustCoinRoundForwardsBothTexMembers()",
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
    "SharedSpendTests/testSigningRoundIndexedCFrameCopiesTheRustMatrixAndDisposesOnce()",
    "SharedSpendTests/testSigningRoundInternalStatusBlocksCustodyAtBeginAndDuringScan()",
    "SharedSpendTests/testSigningRoundMetadataMatchesOnlyItsReview()",
    "SharedSpendTests/testPreparedReviewAndCommitWaitForResumeWithoutResubmission()",
    "SharedSpendTests/testSigningRoundPreservesOnlyCanonicalTypedRequestRefusals()",
    "SharedSpendTests/testSigningRoundRejectedReplacementStagesRetainSignedPredecessorWithoutAnotherApproval()",
    "SharedSpendTests/testSigningRoundRequestParsersRequireExactDisplayOwnershipShapes()",
    "SharedSpendTests/testSigningRoundReviewAcceptsVotingPerBundleFloorAndPublicIdentity()",
    "SharedSpendTests/testIndependentReviewRequiresCorrelationFacts()",
    "SharedSpendTests/testSigningRoundScanningTerminationDrainsBeforeClosingOwner()",
    "SharedSpendTests/testSigningRoundScanningTerminationPreservesDrainFailure()",
    "SharedSpendTests/testProtectedActionBudgetRemainsFinitePositiveAndBounded()",
]

SCAN_TESTS = [
    "QrCameraTeardownTests/testDeferredOldChannelRetirementPreservesSuccessor()",
    "QrCameraTeardownTests/testMainFinalReleaseRetiresInline()",
    "QrCameraTeardownTests/testMetadataAutoreleaseFinalReleaseRetiresRealChannelOnMain()",
    "QrCameraTeardownTests/testRepeatedExplicitStopThenWorkerFinalReleaseJoinsExistingShutdown()",
    "QrCameraTeardownTests/testSessionAutoreleaseFinalReleaseRetiresRealChannelOnMain()",
    "QrCameraTeardownTests/testVideoAutoreleaseFinalReleaseRetiresRealChannelOnMain()",
    "ScanPreviewPresentationTests/testFirstVideoFrameDropsQueuedOffMainObservationAfterConceal()",
    "ScanPreviewPresentationTests/testFirstVideoFrameObservesRealLayerPropertyAndConcealRetiresObservation()",
    "ScanPreviewPresentationTests/testPresentationCommandHasExactIdentityAndNoPixelPayload()",
    "ScanPreviewPresentationTests/testPreviewUsesOneSessionAndConcealsBeforeDetach()",
    "ScanPreviewPresentationTests/testPrivacyCoverReinstallRestoresOpacityAndTopmostWithoutAnimation()",
    "ScanPreviewPresentationTests/testPrivacyCoverUsesDynamicGroundAndIsImmediatelyOpaque()",
    "SelectedScanStateTests/testCommandsAreExactLocalObservationMaps()",
    "UnifiedScanTests/testOnlyStartUsesVersionTwoWithRequiredClosedPurpose()",
    "UnifiedScanTests/testScanFlowFixtureMatchesNativeRelayContract()",
    "UnifiedScanTests/testUnifiedCommandsUseExactClosedMapsAndStrictPositiveGeneration()",
    "UnifiedScanTests/testUnifiedMultiPartRequestThroughBridgeReachesCameraStop()",
    "UnifiedScanTests/testUnifiedSinglePartRequestThroughBridgeReachesCameraStop()",
    "VaultTests/testCustodyAdmissionTicketIncludesTransitionAndRejectsStaleScanAdoption()",
    "VaultTests/testNativeAccountPrivacyEventCarriesExactPurposeAndIdentity()",
    "VaultTests/testViewingScanUsesInstalledIdentityWithoutProtectedKeychainReadOrReset()",
]

ADDRESS_TESTS = [
    "RunnerTests/testAddressAcceptanceReleasesFrameAndWaitsForActualStopBeforeDelivery()",
    "RunnerTests/testAddressStopCompletionAfterLifecycleInvalidationCannotDeliverAcceptance()",
    "VaultTests/testAddressInterruptedDuringVerificationDrainsBeforeHiddenAckAndNeverPublishes()",
    "VaultTests/testAddressDeadlineRejectsAResultThatArrivesAfterIt()",
    "VaultTests/testAddressRegistrationEndFailureReachesExactHiddenCleanupReceipt()",
]

PQ_DISCLOSURE_TESTS = [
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
    "VaultTests/testShieldedAccountQrIsUnchangedAndReadsRootOnceForPINCheckNeverSeedAlongsideQuantumStorage()",
    "VaultTests/testBridgeQuantumSafeAddressNeedsNoCredentialAndSharesThePreparedDisplay()",
    "VaultTests/testBridgeQuantumSafeAddressMainnetNeedsNoPINOrProtectedRead()",
    "VaultTests/testBridgeQuantumSafeAddressRefusalPublishesNoDisplay()",
    "VaultTests/testBridgeQuantumSafeAccountAsksTheAccountCredentialAndSharesTheAccountDisplay()",
    "VaultTests/testBridgeQuantumSafeAccountPINBackReadsNoSeedAndLeavesNoDisplay()",
    "VaultTests/testBridgeQuantumSafeAccountRefusalPublishesNoDisplay()",
]

PHRASE_TESTS = [
    "VaultTests/testBridgePhraseAuthorizationRequiresObservedOneUseConsumeWithoutNativeRenderer()",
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
    "VaultTests/testPhraseRootFailureRetiresExactOwnerWithoutReadingWordsOrReset()",
    "VaultTests/testProtectedPhraseReadUsesFreshContextsExactOwnerAndOnlyIndividualIndices()",
    "VaultTests/testStalePhraseCloseDoesNotCancelOrJoinReplacementOrAccountOwner()",
]

STORAGE_TESTS = [
    "VaultTests/testCustodyWireCodesAreDistinctFromDraftAndOperationFailures()",
    "VaultTests/testMissingFreshCustodyInvalidatesProcessView()",
    "VaultTests/testNativeAddressStatusOneDoesNotClassifyValidCustodyAsCorrupt()",
    "VaultTests/testProtectedRootReadMapsAuthenticationFailureToTerminalCorruption()",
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
    "VaultTests/testSigningRoundReviewHonorsExactStorageOwnerAndExclusiveAdmission()",
]

NATIVE_WORK_TESTS = [
    "NativeWorkTests/testDetachedCameraStopRetainsExclusionThroughActualQueueDrain()",
    "NativeWorkTests/testPublicPackageVersionMetadata()",
    "NativeWorkTests/testSupportedUpgradeMetadataCopiesBoundedPublicBytesAndAlwaysFrees()",
    "NativeWorkTests/testUnconfirmedCameraStopPoisonsCustodyBeforeCompletion()",
    "VaultTests/testInactiveCameraPermissionQueryIsNotReportedAsPermissionDenial()",
    "VaultTests/testNativeCameraPermissionAlertPairBeforeCallbackStillWaitsForOs()",
    "VaultTests/testNativeCameraPermissionPromptsDirectlyAndKeepsAlertPairWaiting()",
    "VaultTests/testNativeCameraPermissionBackgroundAnswersInactiveUntilLateCallback()",
    "VaultTests/testNativeCameraPermissionDeniedStatusDoesNotPrompt()",
    "VaultTests/testMetadataObservationHoldsExclusionThroughReplyAndDropsStaleResult()",
    "VaultTests/testPrivateAccountRootOutlivesProtectedReadUntilExactHiddenClosure()",
    "VaultTests/testPrivateHiddenAckWaitersRetainExclusionUntilReplyReturns()",
    "VaultTests/testRecoveryPreflightRetainsRootThroughRefusedPresentationReply()",
    "VaultTests/testViewingAccountRevealExportsSingleAccountMapAndReadsRootOnceForPINCheckNeverSeed()",
]

RETIREMENT_FLOW_TESTS = [
    "MultiWalletTests/testActualBackgroundInvokesMultiWalletLockToClearSelection()",
    "VaultTests/testRetirementCredentialBackReturnsExactCancelledReceiptWithoutRemovingVault()",
    "MultiWalletTests/testForegroundCannotAdmitMultiWalletWorkUntilBackgroundLockDrains()",
    "MultiWalletTests/testOutcomeMappingNeverTreatsAStorageOrPendingStateAsPINMismatch()",
    "VaultTests/testGlobalFaultGuidanceCanReleaseVisualCoverWithoutClearingNativeFence()",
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
    "AppPrivacyCoverTests/testExpandedMalformedAndBooleanEpochPacketsNeverRelease()",
    "VaultTests/testRecoveryPreflightRetainsRootThroughRefusedPresentationReply()",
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
    "RecoveryTests/testMalformedIndexSubmissionNeverReachesNativeRestore()",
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
    "AppThemePreferencesTests/testThemeFileUsesCompleteProtectionAndBackupExclusion()",
    "WalletPresentationChannelTests/testAvatarOnlyAndNameOnlyKeepSeparateReplies()",
    "WalletPresentationChannelTests/testBaseDefaultsKeepTheirSessionAndUnavailableContextFails()",
    "WalletPresentationChannelTests/testDisplayAndSummaryRequireActiveContextAndExactSession()",
    "WalletPresentationChannelTests/testHiddenReadsAndAvatarWriteDoNotAccessBase()",
    "WalletPresentationChannelTests/testProfileWaitsForStoredValuesAndPreservesCombinedAvatarEncoding()",
    "WalletPresentationChannelTests/testSelectionVersionAndUnclaimedMethods()",
]

PRIVATE_WORK_TESTS = [
    "PrivateWorkEffectsTests/testReentrantCleanupCannotDeliverToAnEndedOwner()",
    "PrivateWorkEffectsTests/testRetirementRetainsExactDebtUntilResourceCleanup()",
    "PrivateWorkEffectsTests/testTransferRebindsOnlyTheExactLiveTicket()",
    "PrivateWorkEffectsTests/testUnconfirmedCleanupAndUnknownReceiptsKeepFaultSticky()",
    "PrivateWorkEffectsTests/testUnconfirmedPhaseFaultsAndConcealsBeforeAnyPublication()",
    "PrivateWorkRootDrainTests/testAbandonmentKeepsChildDebtAndReportsAnUncertainDrain()",
    "PrivateWorkRootDrainTests/testAcceptedChildCloseAfterDrainDeliversTheSameTerminalReceipt()",
    "PrivateWorkRootDrainTests/testDrainCallbackCanReenterTheGateAndNeverReleasesItsSuccessor()",
    "PrivateWorkRootDrainTests/testRetirementKeepsEveryTicketUntilItsReceiptAndActualRootChildDrain()",
    "PrivateWorkRootDrainTests/testRustRetirementCannotEndWorkBeforeTheResourceRootDrains()",
    "PrivateWorkRootDrainTests/testTerminalReceiptWaitsForEveryChildAndRemainsExactAfterReplacement()",
    "PrivateWorkRootDrainTests/testTerminalReplyKeepsExclusionAfterExactPrivateChildDrainWithoutGrantingStorageUse()",
]

REQUIRED_TESTS = sorted(set(
    SELECTED_PIN_TESTS + SIGNING_TESTS + SCAN_TESTS + ADDRESS_TESTS + PQ_DISCLOSURE_TESTS
    + PHRASE_TESTS + STORAGE_TESTS + GATE_TESTS + CUSTODY_GATE_TESTS + NATIVE_WORK_TESTS
    + RETIREMENT_FLOW_TESTS + SETUP_FLOW_TESTS + RECOVERY_TESTS + PREFERENCE_CHANNEL_TESTS
    + PRIVATE_WORK_TESTS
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
    parser.add_argument("second_xcresult", nargs="?", type=Path)
    return parser.parse_args(arguments)


CAPTURE_ONLY_TEST = "RecoveryTests/testBackupConfirmationFailureCatalog()"
CAPTURE_ONLY_SKIP_REASON = "Test skipped - Excluded public native capture harness is not enabled"
DEVICE_FAILED_CLOSE_TEST = "CameraHostDeviceTests/testCameraFailedCloseWithoutRecursion()"
DEVICE_FAILED_CLOSE_SKIP_REASON = (
    "Test skipped - Run in its own fresh process through scripts/camera-ui-ios.py"
)
ALLOWED_SKIPS = (
    (CAPTURE_ONLY_TEST, CAPTURE_ONLY_SKIP_REASON),
    (DEVICE_FAILED_CLOSE_TEST, DEVICE_FAILED_CLOSE_SKIP_REASON),
)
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


def verify_skip_policy(summary: dict, bundle: Path, cases=None) -> list[str]:
    """Admit exactly the capture-only and fresh-process device skips, never another."""
    skipped = summary["skippedTests"]
    assert type(skipped) is int and skipped >= 0, "invalid skipped-test count"
    if skipped == 0:
        return []
    assert skipped <= len(ALLOWED_SKIPS), "only the two intentional skips are allowed"
    allowed: list[str] = []
    for test_id, reason in ALLOWED_SKIPS:
        if cases is not None and test_id not in cases:
            continue
        details = json.loads(subprocess.check_output([
            "xcrun", "xcresulttool", "get", "test-results", "test-details", "--path", str(bundle),
            "--test-id", test_id, "--compact",
        ], text=True))
        assert details["testIdentifier"] == test_id
        if details["testResult"] == "Passed":
            assert details.get("testRuns") and all(
                run["result"] == "Passed" for run in details["testRuns"]
            )
            continue
        assert details["testResult"] == "Skipped"
        runs = details.get("testRuns")
        assert runs and all(run["result"] == "Skipped" for run in runs)
        pending = list(runs)
        reasons = []
        while pending:
            run = pending.pop()
            if run.get("nodeType") == "Test Case Run":
                assert run["result"] == "Skipped"
                reasons.append(run["name"])
            pending.extend(run.get("children", []))
        assert reasons == [reason], "unexpected intentional skip reason or run count"
        allowed.append(test_id)
    assert len(allowed) == skipped, "skipped-test count names another skip"
    return allowed


def source_identity():
    return {"commit": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip(),
            "tree": subprocess.check_output(["git", "rev-parse", "HEAD^{tree}"], cwd=ROOT, text=True).strip(),
            "dirty": subprocess.check_output(["git", "status", "--porcelain"], cwd=ROOT, text=True)}


def inventory_cases(summary, tree):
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
    assert skipped <= {test_id for test_id, _ in ALLOWED_SKIPS}
    return cases


def verify_test_inventory(summary, tree):
    cases = inventory_cases(summary, tree)
    passed = [name for name, status in cases.items() if status == "Passed"]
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
    bundles = [args.xcresult.resolve(strict=True)]
    if getattr(args, "second_xcresult", None):
        bundles.append(args.second_xcresult.resolve(strict=True))
    owners = {}
    trees = []
    devices = []
    allowed_capture_skips = []
    summary = {"passedTests": 0, "skippedTests": 0}
    for bundle in bundles:
        def results(kind):
            return json.loads(subprocess.check_output([
                "xcrun", "xcresulttool", "get", "test-results", kind, "--path", str(bundle),
                *(["--compact"] if kind == "tests" else []),
            ], text=True))
        shard = results("summary")
        assert shard["result"] == "Passed" and shard["failedTests"] == 0, shard["result"]
        assert shard["expectedFailures"] == 0
        configurations = shard["devicesAndConfigurations"]
        assert configurations and all(item["device"]["platform"] == "iOS Simulator" for item in configurations)
        devices.extend(configurations)
        tree = results("tests")
        cases = inventory_cases(shard, tree)
        assert cases and owners.keys().isdisjoint(cases), "empty or overlapping native shard"
        owners.update(dict.fromkeys(cases, bundle))
        allowed_capture_skips.extend(verify_skip_policy(shard, bundle, cases))
        trees.append(tree)
        for key in summary:
            summary[key] += shard[key]
    counts = verify_test_inventory(summary, trees)
    for test in REQUIRED_TESTS:
        bundle = owners[test]
        details = json.loads(subprocess.check_output([
            "xcrun", "xcresulttool", "get", "test-results", "test-details", "--path", str(bundle),
            "--test-id", test, "--compact",
        ], text=True))
        assert details["testIdentifier"] == test and details["testResult"] == "Passed"
        assert details["testRuns"] and all(run["result"] == "Passed" for run in details["testRuns"])
    recovery_design_attachment_count = (
        verify_no_recovery_design_attachments(owners[CAPTURE_ONLY_TEST])
        if args.expect_no_recovery_design_attachments else None
    )
    assert source_identity() == before, "source changed during native verification"
    common = {
        "schema": "vault.ios-native-round-verification.v1",
        "result": "passed", "source": before, "xcresult": str(bundles[0]), "xcresults": list(map(str, bundles)), "network": args.network,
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
