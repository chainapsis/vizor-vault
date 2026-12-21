import '../../core/native/custody_fault.dart';
import '../../core/native/native_support_diagnostic.dart';
import '../../core/native/retirement_diagnostic.dart';
import '../../features/wallet/native/vault_client.dart';

enum VaultProblemKind {
  networkMismatch,
  unavailable,
  missing,
  corrupt,
  inconsistent,
  profileChanged,
  setupUnverified,
  cleanupUncertain,
}

/// Public explanation and allowed next action, not authority to use a key.
class VaultProblem {
  const VaultProblem.observation(
    this.kind, {
    this.inspectionCode,
    this.entryInspectionCode,
    this.entryInspectionDiagnostic,
    this.primaryPhraseCode,
    this.primaryPhraseDiagnostic,
    this.inventoryDiagnostic,
    this.retirementDiagnostic,
  }) : custodyFault = null,
       canInspect = true;
  const VaultProblem.custody(
    CustodyFaultKind fault, {
    this.inspectionCode,
    this.entryInspectionCode,
    this.entryInspectionDiagnostic,
    this.primaryPhraseCode,
    this.primaryPhraseDiagnostic,
    this.inventoryDiagnostic,
    this.retirementDiagnostic,
    this.custodyFault,
  }) : kind = fault == CustodyFaultKind.missing
           ? VaultProblemKind.missing
           : VaultProblemKind.corrupt,
       canInspect = false;
  const VaultProblem.cleanup({
    this.inspectionCode,
    this.entryInspectionCode,
    this.entryInspectionDiagnostic,
    this.primaryPhraseCode,
    this.primaryPhraseDiagnostic,
    this.inventoryDiagnostic,
    this.retirementDiagnostic,
    this.custodyFault,
  }) : kind = VaultProblemKind.cleanupUncertain,
       canInspect = false;
  final VaultProblemKind kind;
  final bool canInspect;
  final VaultInspectionCode? inspectionCode;
  final String? entryInspectionCode;
  final NativeSupportDiagnostic? entryInspectionDiagnostic;
  final String? primaryPhraseCode;
  final NativeSupportDiagnostic? primaryPhraseDiagnostic;
  final NativeSupportDiagnostic? inventoryDiagnostic;
  final RetirementDiagnostic? retirementDiagnostic;
  final CustodyFault? custodyFault;

  bool get isPasscodeCaptureRefusal =>
      kind == VaultProblemKind.unavailable &&
      inspectionCode == null &&
      entryInspectionCode == 'vault_screen_capture_active';

  bool get isPasscodeScreenshotRefusal =>
      kind == VaultProblemKind.unavailable &&
      inspectionCode == null &&
      entryInspectionCode == 'vault_screenshot_taken';

  bool get isEntryExpired =>
      kind == VaultProblemKind.unavailable &&
      (inspectionCode == VaultInspectionCode.inspectionExpired ||
          (inspectionCode == null && entryInspectionCode == 'vault_expired'));

  bool get isEntryCancelled =>
      kind == VaultProblemKind.unavailable &&
      (inspectionCode == VaultInspectionCode.inspectionCancelled ||
          (inspectionCode == null && entryInspectionCode == 'vault_cancelled'));

  bool get isPasscodeInactiveRefusal =>
      kind == VaultProblemKind.unavailable &&
      inspectionCode == null &&
      entryInspectionCode == 'vault_inactive' &&
      entryInspectionDiagnostic?.phase == 'inventory' &&
      entryInspectionDiagnostic?.reason == 'inactive';

  bool get requiresRestart =>
      kind == VaultProblemKind.unavailable &&
      (inspectionCode == VaultInspectionCode.channelStorage ||
          entryInspectionCode == 'vault_storage');
}

enum RecoveryTopic { deviceFault, phraseExposure }
