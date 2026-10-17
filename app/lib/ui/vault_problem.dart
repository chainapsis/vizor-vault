import '../data/custody_fault.dart';
import '../data/vault_service.dart';

enum VaultProblemKind {
  authenticationRequired,
  networkMismatch,
  storedNetworkMismatch,
  legacyProtection,
  adoptionRequired,
  adoptionIncomplete,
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
  const VaultProblem.observation(this.kind, {this.inspectionCode})
    : canInspect = true;
  const VaultProblem.custody(CustodyFaultKind fault)
    : kind = fault == CustodyFaultKind.missing
          ? VaultProblemKind.missing
          : VaultProblemKind.corrupt,
      canInspect = false,
      inspectionCode = null;
  const VaultProblem.cleanup()
    : kind = VaultProblemKind.cleanupUncertain,
      canInspect = false,
      inspectionCode = null;
  const VaultProblem.legacyProtection()
    : kind = VaultProblemKind.legacyProtection,
      canInspect = false,
      inspectionCode = VaultInspectionCode.iosLegacyProtection;

  final VaultProblemKind kind;
  final bool canInspect;
  final VaultInspectionCode? inspectionCode;

  String get title => switch (kind) {
    VaultProblemKind.networkMismatch => 'Signing network mismatch',
    VaultProblemKind.storedNetworkMismatch => 'Vault network differs',
    VaultProblemKind.legacyProtection => 'Wallet setup needs attention',
    VaultProblemKind.adoptionRequired => 'Vault update available',
    VaultProblemKind.adoptionIncomplete => 'Vault update incomplete',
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
    VaultProblemKind.legacyProtection => 'This wallet uses an earlier phone-lock policy and cannot be opened by this version. Keep your existing recovery backup. Review recovery steps before removing this wallet or setting up this phone again.',
    VaultProblemKind.adoptionRequired => 'This legacy vault can be updated for Zcash Mainnet after confirmation on this phone. No update happens automatically.',
    VaultProblemKind.adoptionIncomplete => 'A previous vault update did not finish cleanup. Continue the native update to verify the stored record and complete it before signing.',
    VaultProblemKind.authenticationRequired =>
      'Use your phone’s screen lock to open your vault.',
    VaultProblemKind.unavailable
        when inspectionCode == VaultInspectionCode.channelStorage =>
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
