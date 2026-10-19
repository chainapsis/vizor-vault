import '../data/custody_fault.dart';
import '../data/native_support_diagnostic.dart';
import '../data/vault_service.dart';

enum VaultProblemKind {
  authenticationRequired,
  networkMismatch,
  storedNetworkMismatch,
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
  }) : canInspect = true;
  const VaultProblem.custody(
    CustodyFaultKind fault, {
    this.inspectionCode,
    this.entryInspectionCode,
    this.entryInspectionDiagnostic,
    this.primaryPhraseCode,
    this.primaryPhraseDiagnostic,
    this.inventoryDiagnostic,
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

  String get title => switch (kind) {
    VaultProblemKind.networkMismatch => 'Signing network mismatch',
    VaultProblemKind.storedNetworkMismatch => 'Vault network differs',
    VaultProblemKind.authenticationRequired => 'Vault locked',
    VaultProblemKind.unavailable => 'Storage could not be checked',
    VaultProblemKind.missing => 'Protected storage is missing',
    VaultProblemKind.corrupt => 'Vault data could not be validated',
    VaultProblemKind.inconsistent => 'Vault records do not match',
    VaultProblemKind.profileChanged => 'Protection profile changed',
    VaultProblemKind.setupUnverified => 'Vault setup is unverified',
    VaultProblemKind.cleanupUncertain => 'Private cleanup is unconfirmed',
  };

  String get description => switch (kind) {
    VaultProblemKind.networkMismatch => 'This app and its native signing library use different networks. Install a matching build before continuing.',
    VaultProblemKind.storedNetworkMismatch => 'This protected vault belongs to another network. Signing stays blocked, but you can authenticate to view the original recovery words or remove the wallet.',
    VaultProblemKind.authenticationRequired =>
      'Use your phone’s screen lock to open your vault.',
    VaultProblemKind.unavailable
        when inspectionCode == VaultInspectionCode.channelStorage ||
            entryInspectionCode == 'vault_storage' =>
      'Close this app completely, then reopen it to check storage again. This check does not access recovery words or sign a transaction.',
    VaultProblemKind.unavailable => 'Return to this app and inspect storage again. This check does not access recovery words or sign a transaction.',
    VaultProblemKind.missing => 'The protected vault needed by this app could not be found. Keep your recovery backup. Do not overwrite storage or reinstall the app to repair it.',
    VaultProblemKind.corrupt =>
      canInspect
          ? 'The stored vault or its protection metadata failed validation. Keep your recovery backup before taking recovery steps.'
          : 'Protected vault data failed validation. Signing and key viewing are blocked. A public storage check cannot validate or repair protected data.',
    VaultProblemKind.inconsistent => 'The vault and its protection metadata do not match. Keep your recovery backup and inspect this device before continuing.',
    VaultProblemKind.profileChanged => 'The vault no longer matches the protection profile this app first observed. Signing and key viewing are blocked.',
    VaultProblemKind.setupUnverified => 'The app could not confirm the expected vault after setup. Keep your recovery backup and inspect storage again.',
    VaultProblemKind.cleanupUncertain => 'Close and reopen this app before another protected action. If this keeps happening, review recovery on another prepared offline signer.',
  };
}

enum RecoveryTopic { deviceFault, phraseExposure, unlockHelp }
