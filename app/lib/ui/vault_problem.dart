import '../data/custody_fault.dart';
import '../data/native_support_diagnostic.dart';
import '../data/retirement_diagnostic.dart';
import '../data/vault_service.dart';

enum VaultProblemKind {
  authenticationRequired,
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
  }) : canInspect = true;
  const VaultProblem.custody(
    CustodyFaultKind fault, {
    this.inspectionCode,
    this.entryInspectionCode,
    this.entryInspectionDiagnostic,
    this.primaryPhraseCode,
    this.primaryPhraseDiagnostic,
    this.inventoryDiagnostic,
    this.retirementDiagnostic,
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

  bool get requiresRestart =>
      kind == VaultProblemKind.unavailable &&
      (inspectionCode == VaultInspectionCode.channelStorage ||
          entryInspectionCode == 'vault_storage');

  String get title => switch (kind) {
    VaultProblemKind.networkMismatch => 'Signing network mismatch',
    VaultProblemKind.authenticationRequired => 'Wallet locked',
    VaultProblemKind.unavailable => 'Storage could not be checked',
    VaultProblemKind.missing => 'Protected storage is missing',
    VaultProblemKind.corrupt => "Your wallet data didn't pass its check",
    VaultProblemKind.inconsistent
        when inspectionCode == VaultInspectionCode.iosMarkerMissing =>
      'Wallet data from a previous installation remains',
    VaultProblemKind.inconsistent => 'Wallet records do not match',
    VaultProblemKind.profileChanged => 'Wallet protection changed',
    VaultProblemKind.setupUnverified => 'Wallet setup could not be confirmed',
    VaultProblemKind.cleanupUncertain => 'This step could not be closed safely',
  };

  String get description => switch (kind) {
    VaultProblemKind.networkMismatch => 'The selected network could not be verified. Close and reopen the app, then choose your network in Settings.',
    VaultProblemKind.authenticationRequired =>
      'Use your phone’s screen lock to open your wallet.',
    VaultProblemKind.unavailable
        when inspectionCode == VaultInspectionCode.channelStorage ||
            entryInspectionCode == 'vault_storage' =>
      'Close this app completely, then reopen it to check your wallet.',
    VaultProblemKind.unavailable => 'Return to this app and check wallet access again. This check does not access recovery words or sign a transaction.',
    VaultProblemKind.missing => 'Your wallet data could not be found. Keep your recovery words and review recovery steps before making changes.',
    VaultProblemKind.corrupt => 'Keep your recovery backup before continuing.',
    VaultProblemKind.inconsistent
        when inspectionCode == VaultInspectionCode.iosMarkerMissing =>
      'This phone still has wallet data from a previous installation. If you have your recovery words, remove the wallet from this phone and start again.',
    VaultProblemKind.inconsistent => 'Your wallet data didn’t pass its check. Keep your recovery backup before continuing.',
    VaultProblemKind.profileChanged => 'This phone’s protection changed. Keep your recovery words and review recovery steps before using this wallet.',
    VaultProblemKind.setupUnverified => 'The app could not confirm your wallet after setup. Keep your recovery words and check again.',
    VaultProblemKind.cleanupUncertain => 'Close and reopen this app before another protected action. If this keeps happening, review recovery on another offline phone.',
  };
}

enum RecoveryTopic { deviceFault, phraseExposure, unlockHelp }
