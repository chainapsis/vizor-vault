#!/usr/bin/env python3
"""Independently verify the actual native response attached by simulator tests."""

import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
TEST = "VaultTests/testActualNativeSigningRetainsResponseUntilExplicitDiscard()"
RECOVERY_TEST = "VaultTests/testNativeRecoveryControlsRestoreExportAndSignTheOriginalRequest()"
RECOVERY_CAPTURE_STAGES = ("restore",)
SIGNING_TESTS = [f"VaultTests/{name}()" for name in (
    "testWrongSigningHandlePreservesCurrentReviewWithoutReadOrReset",
    "testInvalidSigningDeadlinesCannotBeginOrRetrieve",
    "testSigningOriginalDeadlineExpiresDuringProtectedReadWithoutUiTimer",
    "testKnownBeginRejectionsNeverResetButUnknownStatusBlocksCustody",
    "testMalformedBeginStatusTokenPairsBlockBeforeProtectedRetrieval",
    "testCompletedReviewBindingIsExactImmutableAndClosedWithItsOwner",
    "testMalformedCompletedReviewBindingCannotReachReview",
    "testCompletedReviewOwnsBindingAndRejectsReentrantHandoffUntilRetirement",
    "testNativeOnlyResponseConversionRetainsOneDisplayAndNeverReSigns",
    "testCancellationDuringConversionAndAfterNativeCommitWithholdsLateDisplay",
    "testOriginalDeadlineDuringResponseConversionWithholdsOutputWithoutUiTimer",
    "testConversionFailureUsesExactAbsentLeaseProofAndNeverGlobalReset",
    "testResponsePublicationCanReentrantlyCancelWithoutRetainingDisplay",
    "testEmptyOrOversizedNativeSigningResponseCannotPublishReadiness",
    "testMalformedNativeDisplayAllocationCannotPublishOrRetainLease",
    "testApprovalParserRejectsNoncanonicalVersionIdentityAndBindings",
    "testStaleApprovalPreservesReviewAndEveryCurrentBindingMismatchPreventsRead",
    "testNativeApprovalUsesSelectedAndPayloadReadsOneResponseAndDistinctHiddenAck",
    "testApprovalInactiveDuringRootReadAlwaysRetiresAndDrainsOwner",
    "testApprovalOriginalDeadlineBoundsAuthenticationAndResponseConversion",
)]
# Fresh selected-wallet authorization is required independently of the native
# signature/response fixtures. A passing old OS-authentication test cannot stand
# in for these durable PIN/grant and cancellation boundaries.
SELECTED_PIN_TESTS = [f"MultiWalletTests/{name}()" for name in (
    "testSelectedReauthorizationRejectsIncompletePINAndMissingGrantWithoutRead",
    "testSelectedReauthorizationOtherWalletPINMismatchChargesAttempt",
    "testSelectedReauthorizationPersistsExactReservationBeforePINProbe",
    "testSelectedReauthorizationMatchingGrantIsScopedAndOneUse",
    "testSelectedAuthorizationCloseBeforeSixDigitsConsumesNoAttemptOrSign",
)] + [f"VaultTests/{name}()" for name in (
    "testSelectedAuthorizationCancellationReturnsTheCurrentReviewForRetry",
    "testReviewApprovalPinCloseRestoresTheSameReviewBeforeRetry",
    "testMissingSelectedReauthorizationReturnsUnavailableWithoutAdmissionDeadlock",
    "testSelectedReauthorizationDocumentCorruptionKeepsCustodyClassificationAndInvalidatesViewing",
)]

SCAN_TESTS = [f"VaultTests/{name}()" for name in (
    "testSelectedNetworkEnforcesTheRealExpandedReviewProfilePolicy",
    "testCustodyAdmissionTicketIncludesTransitionAndRejectsStaleScanAdoption",
    "testViewingScanReturnsOnlyNativeHandleAndPreservesOriginalLifetime",
    "testProtectedScanTransfersExactOwnershipWithoutGlobalReset",
    "testViewingScanUsesInstalledIdentityWithoutProtectedKeychainReadOrReset",
    "testBackgroundBeforeScanAdoptionRejectsLateViewingResultUntilDrain",
    "testBackgroundAfterNativeScanAdoptionCancelsExactHandleBeforeReplacement",
    "testScanLifetimeBeforeOrAfterNativeAdoptionDoesNotWaitForTimer",
    "testDeliveredScanCannotTransferAfterOriginalLifetime",
    "testUnconfirmedScanCleanupLatchesFaultWithoutResetFallback",
    "testInvalidScanResultsNeverResolveCleanupUncertainty",
    "testCameraRegistryRejectsOccupiedScanAndStaleViewAfterReplacement",
    "testReviewOwnerRequiresRevocationThenExactHiddenAcknowledgement",
    "testReviewOwnerLifecycleCancelsExactRequestWithoutIdleReset",
    "testReviewOwnerInactivityCancelsViewingScan",
    "testReviewOwnerTransferDrainCancellationSuppressesPublicationAndWaitsForCleanup",
    "testReviewOwnerFinalCameraCommitRechecksDeadlineAndReentrantRevocation",
    "testReviewOwnerOccupiedCameraRejectsBeforeKeychainAndCleanupFaultNeverResets",
    "testNativeReviewChannelRequiresPermissionAndSeparateHiddenAck",
    "testNativeReviewCameraRejectsMalformedRequestAndRetainsCoverUntilAck",
    "testNativeAccountPrivacyEventCarriesExactPurposeAndIdentity",
)]
ADDRESS_TESTS = [f"VaultTests/{name}()" for name in (
    "testAddressCheckUsesProcessViewAndVerifiesAllSixOriginalVaultCases",
    "testUnavailableViewingContextRejectsAddressWithoutProtectedReadOrReset",
    "testAddressOriginalDeadlineRejectsAfterNativeDerivationBeforePublication",
    "testAddressBackgroundDuringViewingDerivationDrainsBeforeHiddenAckAndNeverPublishes",
    "testAddressResignActiveCancelsViewingOperation",
    "testAddressUnknownExactCleanupSuppressesResultAndLatchesCustodyFault",
    "testAddressCompletionIsReservedBeforeReentryAndStopAcknowledgementCannotReviveCancellation",
    "testNativeAddressChannelOwnsPurposeStopsBeforeReadAndRejectsRawCandidateArguments",
)] + [f"RunnerTests/{name}()" for name in (
    "testAddressAcceptanceReleasesFrameAndWaitsForActualStopBeforeDelivery",
    "testAddressStopCompletionAfterLifecycleInvalidationCannotDeliverAcceptance",
)]

PHRASE_TESTS = [f"VaultTests/{name}()" for name in (
    "testProtectedPhraseReadUsesFreshContextsExactOwnerAndOnlyIndividualIndices",
    "testPhraseRootFailureRetiresExactOwnerWithoutReadingWordsOrReset",
    "testPhraseConcealPrecedesErasureAndExactCancellation",
    "testPhraseInactiveDuringRootReadPreservesSelectedAuthorizationUntilReactivation",
    "testPhraseActualBackgroundDuringRootReadCancelsOnceAndDrains",
    "testBridgePhrasePINSurvivesTransientInactiveAndRevealsPublicFixture",
    "testBridgePhrasePINActualBackgroundClosesPresentationAndOwnerTogether",
    "testPhraseBackgroundDuringAuthBlocksReplacementUntilWorkerDrainAndRejectsLateRead",
    "testPhraseCancellationDuringNativeWriteErasesLateBufferBeforeDrain",
    "testPhraseActionDeadlineDoesNotExpireTransferredDisplay",
    "testPhraseKnownBeginRejectionDoesNotAccessKeychainOrResetAnotherOwner",
    "testPhraseAmbiguousBeginLatchesFaultWithoutGlobalResetOrKeyAccess",
    "testPhraseMalformedOutputAndUnknownCancellationBlockFurtherCustody",
    "testStalePhraseCloseDoesNotCancelOrJoinReplacementOrAccountOwner",
    "testPhraseNativeAllocationIsUntimedAndZeroedOnExplicitCloseOrMalformedWriter",
    "testPhrasePublicationRechecksCaptureAfterRenderingBeforeUnshielding",
    "testNativePhraseChannelUsesExactIdsBlocksResetAndRepliesAfterDismissal",
)]


STORAGE_TESTS = [f"VaultTests/{name}()" for name in (
    "testOneCustodyIdentityIsIndependentOfTheSelectedTransactionNetwork",
    "testExpectationDistinguishesMissingCustodyAndNeverMasksProviderFailure",
    "testExpectationCommitFailureReconcilesOnlyTheAuthorizedCreation",
    "testCreationJournalReconciliationPreservesAmbiguousStates",
    "testCreationJournalRestoresExactIdentityAsLockedPendingBootstrap",
    "testMarkerlessSelectedItemWithoutJournalIsNeverOpenedOrDeleted",
    "testCreationJournalCodecBindsStateNetworkTransactionAndDigest",
    "testFileCreationJournalPublishesTransitionsAndBlocksRemovalUntilDeleted",
    "testFileCreationJournalPreservesMalformedAndForeignTemporaryState",
    "testFileCreationJournalRecoversExactInterruptedPublications",
    "testFileCreationJournalRetiresBoundedPreKeyWriteCuts",
    "testFileCreationJournalRetiresPartialAuthorizationBeforeSwap",
    "testCoordinatorRestartConvergesPreKeyWriteCutsWithoutCreatingCustody",
    "testFileCreationJournalRequiresExactPostSwapResidue",
    "testFileCreationJournalPreservesUnsafeAndAmbiguousPreKeyFiles",
    "testFileCreationJournalPreservesPreKeyFileWhenParentMetadataFails",
    "testFileCreationJournalRetiresBoundedMarkerWriteCutsOnlyForAuthorizedCreation",
    "testFileCreationJournalPreservesUnsafeOrUnboundMarkerTemporary",
    "testBadOrDisappearingExpectationPreventsProtectedUseAndNeverRepairsIt",
    "testExpectationCodecRejectsEveryExpandedOrAlteredField",
    "testProductionFileExpectationNeverSubstitutesMissingSystemProtection",
    "testFileExpectationPersistsPrivatelyAndInspectionNeverCreatesOrReplacesIt",
    "testCustodyWireCodesAreDistinctFromDraftAndOperationFailures",
    "testPersistentRecordCorruptionInvalidatesProcessViewBeforeSigning",
    "testGenericNativeRejectionAfterValidProtectedReadIsNeverCustodyCorruption",
    "testNativeAddressStatusOneDoesNotClassifyValidCustodyAsCorrupt",
    "testRemovalUsesExactNoninteractiveIdentityAndVerifiesCustodyBeforeMarker",
    "testRemovalPreservesExpectationForEveryKeychainDeleteOrAbsenceFailure",
    "testRemovalRefusesMalformedExpectationAndUnconfirmedDeletionWithoutReadingSecrets",
    "testExplicitRemovalCanFinishMissingCustodyOrMarkerWithoutRepair",
    "testRemovalCannotReportSuccessAfterMarkerOrFinalAbsenceFailure",
    "testFileRemovalDeletesOnlyTheValidFixedMarkerAndNeverCreatesStorage",
    "testFileRemovalFailureCutsNeverClaimSuccessAndPreserveNeighbors",
    "testFileRemovalRefusesCorruptRelaxedLinkedOrSpecialMarkers",
    "testConfirmedRemovalDrainsAcrossBackgroundAndRejectsReentrantUse",
    "testRemovalFailureLatchesCoordinatorClosedEvenIfPublicStorageAppearsEmpty",
    "testAcceptedRemovalWithoutExpectationRetiresAuthenticatedCustody",
    "testPreparedFileRemovalHoldsReadOnlyIdentityUntilExplicitClose",
    "testPreparedFileRemovalRefusesReplacementBeforeAnyKeychainMutation",
    "testPreparedFileRemovalRefusesAlteredMarkerBeforeAnyKeychainMutation",
    "testPreparedFileRemovalRechecksIdentityAfterPathBasedAttributeLookup",
    "testPreparedFileRemovalPreservesReplacementAfterKeychainDeletion",
    "testPreparedFileRemovalCannotAcceptDirectoryReplacementAtFinalCheck",
    "testPreparedFileRemovalCloseFailureCannotPublishSuccessOrRetryConsumedDescriptors",
)]

GATE_TESTS = [f"VaultStorageGateTests/{name}()" for name in (
    "testExactOwnerDrainsEveryAcceptedChildBeforeRemoval",
    "testStaleOwnersUsesAndRemovalsCannotReleaseOrPoisonReplacement",
    "testQueuedObservationsExcludeCustodyAndRemovalUntilActualClose",
    "testObservationTicketCannotSurviveCancelledRemovalOrOwnerAba",
    "testClosedObservationCannotAuthorizeWorkDuringCommittedRemoval",
    "testRemovalCommitIsOneUseAndCallsOutsideGateLock",
    "testCommittedRemovalIgnoresLifecycleCloseUntilWorkerDrain",
    "testUnknownRemovalFailurePermanentlyBlocksCustodyAfterClose",
    "testAbandonedOwnerFaultPersistsThroughOutstandingChildDrain",
    "testForgottenUnclosedUsesPoisonCustodyWithoutPretendingToDrain",
    "testConcurrentAdmissionHasOnlyOneRootAndNoUncountedGap",
)]

CUSTODY_GATE_TESTS = [f"VaultTests/{name}()" for name in (
    "testCoordinatorRejectsForeignAndClosedRootsBeforeNativeBegin",
    "testCoordinatorExclusiveAdmissionPrecedesEveryNativeBeginAndIdleReset",
    "testCoordinatorBorrowedRootCancellationWaitsForActualViewingWorkerDrain",
    "testCoordinatorBorrowedRootOutlivesResponseCleanupAndCannotBeJoinedImplicitly",
    "testCoordinatorUnknownBeginPoisonsSharedGateBeforeAnyOtherCustody",
    "testCoordinatorAmbiguousBeginBlocksExactRootReentryBeforeFailureCallback",
    "testAcceptedViewingExportRejectsPublicationAndDrainsBorrowedRootAfterCallerClosesIt",
    "testCoordinatorRemovalRetainsExclusionThroughTerminalReply",
    "testCoordinatorBorrowedRootTransfersScanWithoutAStorageAdmissionGap",
)]

NATIVE_WORK_TESTS = [f"NativeWorkTests/{name}()" for name in (
    "testGenericSerializationIncludesPublicReplyAndRetainsSessionRoot",
    "testGenericInterruptedCallRetainsAcceptedWorkUntilMainFinalization",
    "testGenericUnknownCleanupBlocksBeforeTerminalReply",
    "testGenericLifecycleReentryDuringReplyCannotRetainResetSession",
    "testGenericDuplicateFinishCannotReleaseOwnerInsideOriginalReply",
    "testPermissionBackgroundRepliesOnceButKeepsExclusionUntilOsCallback",
    "testPermissionLateOldCallbackCannotReleaseReplacement",
    "testPermissionSynchronousAndDuplicateCallbackCannotReleaseDuringReply",
    "testPermissionCannotInvokeOsDuringForeignCustodyOrRemoval",
    "testDetachedCameraStopRetainsExclusionThroughActualQueueDrain",
    "testUnconfirmedCameraStopPoisonsCustodyBeforeCompletion",
)] + [f"VaultTests/{name}()" for name in (
    "testViewingAccountRevealExportsSingleAccountMapWithoutProtectedRead",
    "testPrivateHiddenAckWaitersRetainExclusionUntilReplyReturns",
    "testGenericBridgeRejectsQueuedResetUntilResetReplyFinalizes",
    "testGenericBridgeInterruptedQueuedWorkCannotReopenBeforeDrain",
    "testGenericBridgeMalformedMutatingReplyResetsOrPoisonsSharedGate",
    "testMetadataObservationHoldsExclusionThroughReplyAndDropsStaleResult",
    "testRecoveryPreflightRetainsRootThroughRefusedPresentationReply",
    "testPrivateReviewAndDetachedCameraUseOutliveHiddenAcknowledgement",
    "testPrivateAddressRootExcludesRemovalBeforeReadAndUntilHiddenAck",
    "testPrivateAccountRootOutlivesProtectedReadUntilExactHiddenClosure",
)]


# Selected-wallet deletion is now the native PIN attempt flow, not the removed
# single-record OS-authentication registry. Require its real store mutation,
# late-success/failure reporting, exact cancellation and lifecycle drain tests.
RETIREMENT_FLOW_TESTS = [f"VaultTests/{name}()" for name in (
    "testNativeRetirementPresentationDoesNotCancelDuringInitialAttachment",
    "testRetirementChannelRejectsExpandedIntentAndReturnsAbsentWithoutPINAttempt",
    "testMultiWalletCancellationRequiresExactLaunchIdAndLockRequiresIdle",
    "testRetirementChannelRefusesLiveTypedReviewWithoutClearingIt",
)] + [f"MultiWalletTests/{name}()" for name in (
    "testDeletePINUsesSelectedWalletNameAndApprovedHierarchy",
    "testPINAttemptCancellationBeforeEntryNeverStartsWorker",
    "testPINAttemptCancellationReportsLateDurableMutationAsSuccess",
    "testPINAttemptCancellationPreservesDurableStorageFailure",
    "testOutcomeMappingNeverTreatsAStorageOrPendingStateAsPINMismatch",
    "testActualCABIAndIOSWalletFilesPreserveOtherWalletAfterSelectedDeletion",
    "testDocumentCommitCancellationLatchesUncertaintyUntilAuthenticatedReread",
    "testUncertainPresentationCommitLocksSelectedPlaintextBeforeReturningStorage",
    "testNonRecoveryCommitTempFailuresMapToUnavailableAfterExactCleanup",
    "testActualBackgroundInvokesMultiWalletLockToClearSelection",
    "testForegroundCannotAdmitMultiWalletWorkUntilBackgroundLockDrains",
    "testTimedOutBackgroundLockKeepsLocalFenceAndRetriesOnForeground",
)]


def attachment(bundle, test, pattern, maximum):
    with tempfile.TemporaryDirectory(prefix="seal-ios-vault-verification-") as temporary:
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
    parser.add_argument("xcresult", type=Path)
    return parser.parse_args(arguments)


CAPTURE_ONLY_TEST = "RecoveryTests/testBackupConfirmationFailureCatalog()"
CAPTURE_ONLY_SKIP_REASON = "Test skipped - Excluded public native capture harness is not enabled"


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


def main():
    args = parse_arguments()
    reports = [ROOT / "artifacts/ios-native-vault-verification.json",
               ROOT / "artifacts/ios-native-recovery/report.json",
               ROOT / "artifacts/ios-native-scan-verification.json"]
    for report in reports:
        report.unlink(missing_ok=True)
    bundle = args.xcresult.resolve(strict=True)
    summary = json.loads(subprocess.check_output([
        "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(bundle),
    ], text=True))
    assert summary["result"] == "Passed" and summary["failedTests"] == 0, summary["result"]
    assert summary["expectedFailures"] == 0
    allowed_capture_skips = verify_skip_policy(summary, bundle)
    devices = summary["devicesAndConfigurations"]
    assert devices and all(item["device"]["platform"] == "iOS Simulator" for item in devices)
    for test in SELECTED_PIN_TESTS + SIGNING_TESTS + SCAN_TESTS + ADDRESS_TESTS + PHRASE_TESTS + STORAGE_TESTS + GATE_TESTS + CUSTODY_GATE_TESTS + NATIVE_WORK_TESTS + RETIREMENT_FLOW_TESTS:
        details = json.loads(subprocess.check_output([
            "xcrun", "xcresulttool", "get", "test-results", "test-details", "--path", str(bundle),
            "--test-id", test, "--compact",
        ], text=True))
        assert details["testIdentifier"] == test and details["testResult"] == "Passed"
        assert details["testRuns"] and all(run["result"] == "Passed" for run in details["testRuns"])

    response = attachment(bundle, TEST, "*native-vault-signing-response*", 70 * 1024)
    approved = attachment(bundle, "VaultTests/testNativeApprovalUsesSelectedAndPayloadReadsOneResponseAndDistinctHiddenAck()",
                          "*native-approved-signing-response*", 1536)
    verify_response(approved, ROOT / "artifacts/ios-native-approved-response.cbor", args.network)
    artifact = ROOT / "artifacts/ios-native-vault-response.cbor"
    verify_response(response, artifact, args.network)
    native_report = {
        "result": "passed", "xcresult": str(bundle), "test": TEST, "network": args.network,
        "passed_tests": summary["passedTests"], "allowed_capture_only_skips": allowed_capture_skips,
        "required_selected_pin_tests": SELECTED_PIN_TESTS,
        "required_signing_tests": SIGNING_TESTS,
        "required_address_tests": ADDRESS_TESTS, "required_phrase_tests": PHRASE_TESTS, "required_storage_tests": STORAGE_TESTS,
        "required_gate_tests": GATE_TESTS,
        "required_custody_gate_tests": CUSTODY_GATE_TESTS,
        "required_native_work_tests": NATIVE_WORK_TESTS,
        "required_retirement_flow_tests": RETIREMENT_FLOW_TESTS,
        "devices": [item["device"] for item in devices],
        "response_sha256": hashlib.sha256(response).hexdigest(),
        "synthetic_file_protection_observations": True,
        "scope": "actual Swift/native BIP39 recovery and signing with a test-target-only synthetic Keychain; independent original-PCZT verification; no OS authentication, whole-app E2E or physical custody claim",
    }
    recovery = ROOT / "artifacts/ios-native-recovery"
    recovered_response = attachment(bundle, RECOVERY_TEST, "*native-recovery-signing-response*", 70 * 1024)
    verify_response(recovered_response, recovery / "response.cbor", args.network)
    captures = {}
    for stage in RECOVERY_CAPTURE_STAGES:
        pixels = attachment(bundle, RECOVERY_TEST, f"*native-recovery-{stage}*", 16 * 1024 * 1024)
        assert pixels.startswith(b"\x89PNG\r\n\x1a\n")
        (recovery / f"{stage}.png").write_bytes(pixels)
        captures[stage] = hashlib.sha256(pixels).hexdigest()
    reports[0].write_text(json.dumps(native_report, indent=2) + "\n")
    (recovery / "report.json").write_text(json.dumps({
        "result": "passed", "xcresult": str(bundle), "test": RECOVERY_TEST, "network": args.network,
        "passed_tests": summary["passedTests"],
        "devices": [item["device"] for item in devices],
        "response_sha256": hashlib.sha256(recovered_response).hexdigest(),
        "capture_sha256": captures,
        "scope": "actual UIKit restore controls, native vault persistence, explicit account export and one-use signing with a test-target-only synthetic Keychain; independent original-PCZT verification; no OS authentication, whole-app E2E, real capture behavior or physical custody claim",
    }, indent=2) + "\n")
    reports[2].write_text(json.dumps({
        "result": "passed", "xcresult": str(bundle), "network": args.network, "required_tests": SCAN_TESTS,
        "passed_tests": summary["passedTests"], "devices": [item["device"] for item in devices],
        "scope": "protected native scan adoption and exact transfer, process-wide camera identities, original-deadline/lifecycle/drain races, separate revoke and hidden ACK, sticky cleanup faults, real native MethodChannel codecs/handlers and malformed camera request dispatch; actual C owner with a test-only synthetic Keychain and messenger",
        "not_established": ["AVFoundation camera operation and successful camera-to-review composition", "Flutter hidden-frame ACK rendering", "whole-app signing E2E",
                            "OS authentication", "capture/privacy on physical devices", "offline distribution"],
    }, indent=2) + "\n")
    print("iOS native vault/recovery and protected scan transfer passed; simulator responses independently verified against the original PCZT.")


if __name__ == "__main__":
    main()
