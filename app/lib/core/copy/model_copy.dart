import '../../features/wallet/native/account_avatar_client.dart';

import '../../features/wallet/state/account_display_name_controller.dart';
import '../native/app_version_client.dart';
import '../native/capability.dart';
import '../../features/connectivity/native/connection_state_client.dart';
import '../../features/setup/native/recovery_client.dart';
import '../review/review_memo.dart';
import '../wallet/signer_network_client.dart';
import '../../features/wallet/native/vault_client.dart';
import '../../app/storage/vault_problem.dart';
import 'screen_copy.dart';

/// User-visible copy derived from typed Dart models.
///
/// Models retain validation, wire values, and diagnostic codes. This catalog
/// turns their typed presentation state into text at the UI boundary.
abstract final class ModelCopy {
  static const passcodeScreenCaptureActive =
      "The PIN or password screen didn’t open because screen recording or mirroring is active. Turn it off, then try again.";
  static const passcodeScreenshotTaken =
      'The PIN or password screen closed because a screenshot was taken. Delete the screenshot, then try again.';

  static String accountAvatarLabel(AccountAvatar avatar) =>
      'Profile ${avatar.id}';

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

  static String? connectionPathValue(ConnectionObservation observation) {
    switch (observation.networkStatus) {
      case NetworkConnectionStatus.unknown:
        return null;
      case NetworkConnectionStatus.notDetected:
        return 'Not detected';
      case NetworkConnectionStatus.detected:
        final names = [
          for (final type in ConnectionInterface.values)
            if (observation.interfaces.contains(type))
              switch (type) {
                ConnectionInterface.wifi => 'Wi-Fi',
                ConnectionInterface.cellular => 'Cellular',
                ConnectionInterface.wired => 'Wired',
                ConnectionInterface.other => 'Other',
              },
        ];
        return names.isEmpty ? 'Detected' : names.join(', ');
    }
  }

  static String? connectionPath(ConnectionObservation observation) {
    if (observation.networkStatus == NetworkConnectionStatus.unknown) {
      return null;
    }
    if (observation.networkStatus == NetworkConnectionStatus.notDetected) {
      return 'No Wi-Fi, cellular or wired connection detected.';
    }
    const messages = {
      ConnectionInterface.wifi: 'Wi-Fi connection detected.',
      ConnectionInterface.cellular: 'Cellular connection detected.',
      ConnectionInterface.wired: 'Wired connection detected.',
      ConnectionInterface.other: 'Network connection detected.',
    };
    if (observation.interfaces.isEmpty) {
      return messages[ConnectionInterface.other];
    }
    return messages.entries
        .where((entry) => observation.interfaces.contains(entry.key))
        .map((entry) => entry.value)
        .join(' ');
  }

  static String? connectionWarning(ConnectionObservation observation) {
    final causes = observation.warningCauses;
    if (observation.support == ConnectionSupport.staticOnly || causes.isEmpty) {
      return null;
    }
    return [
      if (causes.contains(ConnectionWarningCause.networkDetected))
        connectionPath(observation)!,
      if (causes.contains(ConnectionWarningCause.airplaneModeOff))
        'Airplane Mode is off.',
      if (causes.contains(ConnectionWarningCause.wifiOn)) 'Wi-Fi is on.',
      if (causes.contains(ConnectionWarningCause.bluetoothOn))
        'Bluetooth is on.',
      if (causes.contains(ConnectionWarningCause.locationServicesOn))
        'Location Services is on.',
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

  static String signerNetworkLabel(RuntimeNetworkState state) =>
      state.network == 1 ? 'Zcash mainnet' : 'Zcash testnet';

  static String vaultProblemTitle(
    VaultProblem problem,
  ) => switch (problem.kind) {
    VaultProblemKind.networkMismatch => 'Signing network mismatch',
    VaultProblemKind.unavailable when problem.isPasscodeCaptureRefusal =>
      ScreenCopy.screenRecordingOrMirroringIsOn,
    VaultProblemKind.unavailable when problem.isPasscodeScreenshotRefusal =>
      ScreenCopy.screenshotTaken,
    VaultProblemKind.unavailable when problem.isPasscodeInactiveRefusal =>
      ScreenCopy.enterWalletPasscode,
    VaultProblemKind.unavailable when problem.isEntryExpired =>
      'Unlock timed out',
    VaultProblemKind.unavailable when problem.isEntryCancelled =>
      ScreenCopy.enterWalletPasscode,
    VaultProblemKind.unavailable => 'Storage could not be checked',
    VaultProblemKind.missing => 'Protected storage is missing',
    VaultProblemKind.corrupt => "Your wallet data didn't pass its check",
    VaultProblemKind.inconsistent
        when problem.inspectionCode == VaultInspectionCode.iosMarkerMissing =>
      'Wallet data from a previous installation remains',
    VaultProblemKind.inconsistent => 'Wallet records do not match',
    VaultProblemKind.profileChanged => 'Wallet protection changed',
    VaultProblemKind.setupUnverified => 'Vault setup could not be confirmed',
    VaultProblemKind.cleanupUncertain => 'This step could not be closed safely',
  };

  static String vaultProblemDescription(
    VaultProblem problem,
  ) => switch (problem.kind) {
    VaultProblemKind.networkMismatch =>
      'The selected network could not be verified. Close and reopen the app.',
    VaultProblemKind.unavailable when problem.isPasscodeCaptureRefusal =>
      passcodeScreenCaptureActive,
    VaultProblemKind.unavailable when problem.isPasscodeScreenshotRefusal =>
      passcodeScreenshotTaken,
    VaultProblemKind.unavailable when problem.isEntryExpired =>
      'Enter your PIN or password again to unlock this vault.',
    VaultProblemKind.unavailable when problem.requiresRestart =>
      'Close this app completely, then reopen it to check your wallet.',
    VaultProblemKind.unavailable when problem.isEntryCancelled =>
      'Unlock was cancelled. Try again to open a vault.',
    VaultProblemKind.unavailable
        when problem.isPasscodeInactiveRefusal ||
            problem.inspectionCode == VaultInspectionCode.channelInactive ||
            problem.inspectionCode == VaultInspectionCode.channelBusy =>
      'Return to this app and check wallet access again.',
    VaultProblemKind.unavailable =>
      'Vizor Vault couldn’t verify your wallet data. Keep the app installed.',
    VaultProblemKind.missing => 'Your wallet data could not be found. Keep your secret passphrase and review recovery steps before making changes.',
    VaultProblemKind.corrupt =>
      'Keep your secret passphrase before continuing.',
    VaultProblemKind.inconsistent
        when problem.inspectionCode == VaultInspectionCode.iosMarkerMissing =>
      'This phone still has wallet data from a previous installation. If you have your secret passphrase, remove the wallet from this phone and start again.',
    VaultProblemKind.inconsistent => 'Your wallet data didn’t pass its check. Keep your secret passphrase before continuing.',
    VaultProblemKind.profileChanged => 'This phone’s protection changed. Keep your secret passphrase and review recovery steps before using this vault.',
    VaultProblemKind.setupUnverified => 'The app could not confirm your wallet after setup. Keep your secret passphrase and check again.',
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

extension RuntimeNetworkStateCopy on RuntimeNetworkState {
  String get signerNetworkLabel => ModelCopy.signerNetworkLabel(this);
}

extension VaultProblemCopy on VaultProblem {
  String get title => ModelCopy.vaultProblemTitle(this);
  String get description => ModelCopy.vaultProblemDescription(this);
}
