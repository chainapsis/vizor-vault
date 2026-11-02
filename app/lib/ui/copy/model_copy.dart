import 'dart:convert';

import 'app_copy.dart';
import 'app_messages.dart';

import '../../data/account_avatar.dart';
import '../../data/app_appearance.dart';

import '../../data/account_display_name.dart';
import '../../data/app_version_service.dart';
import '../../data/capability.dart';
import '../../data/connection_state_service.dart';
import '../../data/recovery_service.dart';
import '../../data/review.dart'
    show IndependentBatchItemReview, TransactionReview, escapeControls;
import '../../data/review_memo.dart';
import '../../data/signer_network.dart';
import '../../data/vault_service.dart';
import '../vault_problem.dart';

/// User-visible copy derived from typed Dart models.
///
/// Models retain validation, wire values, and diagnostic codes. This catalog
/// turns their typed presentation state into text at the UI boundary.
abstract final class ModelCopy {
  static String accountAvatarLabel(AccountAvatar avatar) =>
      'Profile ${avatar.id}';
  static String appAppearanceLabel(AppAppearance appearance) =>
      switch (appearance) {
        AppAppearance.system => 'System',
        AppAppearance.light => 'Light',
        AppAppearance.dark => 'Dark',
      };

  static const account0 = 'Account 0';

  static String accountLabel(AccountDisplayName name) =>
      name.customLabel ?? account0;

  static String appVersion(AppVersionMetadata version) =>
      '${version.name} (${version.build})';

  static String capabilityProfileName(String id) => switch (id) {
    'android-strongbox' => 'Android StrongBox',
    'android-tee' => 'Android trusted environment',
    'ios-keychain-device-passcode' => 'iOS device-only Keychain',
    _ => 'Unknown protection profile',
  };

  static String capabilityStatus(CapabilityStatus status) => switch (status) {
    CapabilityStatus.available => 'Available',
    CapabilityStatus.unsupported => 'Unavailable',
    CapabilityStatus.unverified => 'Unverified',
    CapabilityStatus.malformed => 'Invalid observation',
  };

  static String capabilityPlatform(CapabilityPlatform platform) =>
      switch (platform) {
        CapabilityPlatform.android => 'Android',
        CapabilityPlatform.ios => 'iOS',
        CapabilityPlatform.unknown => 'Unknown platform',
      };

  static String capabilityNotice(CapabilityAssessmentNotice notice) =>
      switch (notice) {
        CapabilityAssessmentNotice.invalidObservation =>
          'The native capability observation was missing or invalid.',
        CapabilityAssessmentNotice.inspectionUnavailable =>
          'Native capability inspection is unavailable.',
      };

  static String? connectionWarning(ConnectionObservation observation) {
    final causes = observation.warningCauses;
    if (causes.isEmpty) return null;
    return [
      if (causes.contains(ConnectionWarningCause.airplaneModeOff))
        'Airplane Mode is off.',
      if (causes.contains(ConnectionWarningCause.wifiOn)) 'Wi-Fi is on.',
      if (causes.contains(ConnectionWarningCause.bluetoothOn))
        'Bluetooth is on.',
      if (causes.contains(ConnectionWarningCause.usbDebuggingOn))
        'USB debugging is on.',
      if (causes.contains(ConnectionWarningCause.settingsUnknown))
        'Some connection settings could not be checked.',
    ].join(' ');
  }

  static String recoveryProfile(RecoveryProfile profile) => switch (profile) {
    RecoveryProfile.androidStrongBox => 'StrongBox',
    RecoveryProfile.androidTee => 'Trusted environment',
    RecoveryProfile.iosKeychain => 'Device-only Keychain',
  };

  static String reviewMemo(ReviewMemoKind kind, String? decodedText) =>
      switch (kind) {
        ReviewMemoKind.empty => 'Empty memo',
        ReviewMemoKind.text => decodedText!,
        ReviewMemoKind.arbitrary => 'Binary memo',
      };

  static String reviewOutputMemo(Map<String, dynamic> output) {
    if (output['memo_kind'] == 'empty') return 'Empty memo';
    if (output['memo_kind'] != 'text') return 'Binary memo';
    final bytes = (output['memo'] as List<dynamic>).cast<int>().toList();
    while (bytes.isNotEmpty && bytes.last == 0) {
      bytes.removeLast();
    }
    return escapeControls(utf8.decode(bytes));
  }

  static String signerNetworkLabel(RuntimeNetworkState state) =>
      state.network == 1 ? 'Zcash mainnet' : 'Zcash testnet';

  static String vaultProblemTitle(
    VaultProblem problem,
  ) => switch (problem.kind) {
    VaultProblemKind.networkMismatch => 'Signing network mismatch',
    VaultProblemKind.authenticationRequired => 'Wallet locked',
    VaultProblemKind.unavailable => 'Storage could not be checked',
    VaultProblemKind.missing => 'Protected storage is missing',
    VaultProblemKind.corrupt => "Your wallet data didn't pass its check",
    VaultProblemKind.inconsistent
        when problem.inspectionCode == VaultInspectionCode.iosMarkerMissing =>
      'Wallet data from a previous installation remains',
    VaultProblemKind.inconsistent => 'Wallet records do not match',
    VaultProblemKind.profileChanged => 'Wallet protection changed',
    VaultProblemKind.setupUnverified => 'Wallet setup could not be confirmed',
    VaultProblemKind.cleanupUncertain => 'This step could not be closed safely',
  };

  static String vaultProblemDescription(
    VaultProblem problem,
  ) => switch (problem.kind) {
    VaultProblemKind.networkMismatch => 'The selected network could not be verified. Close and reopen the app, then choose your network in Settings.',
    VaultProblemKind.authenticationRequired => switch ((
      problem.inspectionCode,
      problem.entryInspectionCode,
    )) {
      (VaultInspectionCode.authenticationFailed, _) ||
      (
        _,
        'vault_authentication_failed',
      ) => AppCopy.message(AppMessage.authenticationFailed),
      (VaultInspectionCode.authenticationLocked, _) ||
      (
        _,
        'vault_authentication_locked',
      ) => AppCopy.message(AppMessage.authenticationLocked),
      (VaultInspectionCode.authenticationTimeout, _) ||
      (
        _,
        'vault_authentication_timeout',
      ) => AppCopy.message(AppMessage.authenticationTimeout),
      (VaultInspectionCode.authenticationUnavailable, _) ||
      (
        _,
        'vault_authentication_unavailable',
      ) => AppCopy.message(AppMessage.authenticationUnavailable),
      _ => 'Use your phone’s screen lock to open your wallet.',
    },
    VaultProblemKind.unavailable when problem.requiresRestart =>
      'Close this app completely, then reopen it to check your wallet.',
    VaultProblemKind.unavailable =>
      'Return to this app and check wallet access again.',
    VaultProblemKind.missing => 'Your wallet data could not be found. Keep your recovery words and review recovery steps before making changes.',
    VaultProblemKind.corrupt => 'Keep your recovery backup before continuing.',
    VaultProblemKind.inconsistent
        when problem.inspectionCode == VaultInspectionCode.iosMarkerMissing =>
      'This phone still has wallet data from a previous installation. If you have your recovery words, remove the wallet from this phone and start again.',
    VaultProblemKind.inconsistent => 'Your wallet data didn’t pass its check. Keep your recovery backup before continuing.',
    VaultProblemKind.profileChanged => 'This phone’s protection changed. Keep your recovery words and review recovery steps before using this wallet.',
    VaultProblemKind.setupUnverified => 'The app could not confirm your wallet after setup. Keep your recovery words and check again.',
    VaultProblemKind.cleanupUncertain => 'Close and reopen this app before another protected action. If this keeps happening, review recovery on another offline phone.',
  };
}

extension AccountDisplayNameCopy on AccountDisplayName {
  String get homeLabel => ModelCopy.accountLabel(this);
  String get signingLabel => ModelCopy.accountLabel(this);
}

extension AccountDisplayNameControllerCopy on AccountDisplayNameController {
  String get homeLabel => value.homeLabel;
  String get signingLabel => value.signingLabel;
}

extension AppVersionMetadataCopy on AppVersionMetadata {
  String get label => ModelCopy.appVersion(this);
}

extension CapabilityProfileCopy on CapabilityProfile {
  String get name => ModelCopy.capabilityProfileName(id);
  String get statusLabel => ModelCopy.capabilityStatus(status);
}

extension CapabilityAssessmentCopy on CapabilityAssessment {
  String get platformLabel => ModelCopy.capabilityPlatform(platform);

  Iterable<String> get presentationDetails sync* {
    if (notice case final value?) yield ModelCopy.capabilityNotice(value);
    yield* details;
  }
}

extension ConnectionObservationCopy on ConnectionObservation {
  String? get warning => ModelCopy.connectionWarning(this);
}

extension RecoveryProfileCopy on RecoveryProfile {
  String get label => ModelCopy.recoveryProfile(this);
}

extension ReviewMemoCopy on ReviewMemo {
  String get displayText => ModelCopy.reviewMemo(kind, decodedText);
}

extension TransactionReviewCopy on TransactionReview {
  String get memoText => ModelCopy.reviewOutputMemo(external);

  String recipientMemoText(int index) =>
      ModelCopy.reviewOutputMemo(recipients[index]);
}

extension IndependentBatchItemReviewCopy on IndependentBatchItemReview {
  String get memoText => ModelCopy.reviewOutputMemo(external);
}

extension RuntimeNetworkStateCopy on RuntimeNetworkState {
  String get signerNetworkLabel => ModelCopy.signerNetworkLabel(this);
}

extension VaultProblemCopy on VaultProblem {
  String get title => ModelCopy.vaultProblemTitle(this);
  String get description => ModelCopy.vaultProblemDescription(this);
}
