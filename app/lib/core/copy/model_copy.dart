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
import '../l10n/vault_l10n.dart';

/// User-visible copy derived from typed Dart models.
///
/// Models retain validation, wire values, and diagnostic codes. This catalog
/// turns their typed presentation state into text at the UI boundary.
abstract final class ModelCopy {
  static String get passcodeScreenCaptureActive =>
      l10n.passcodeScreenCaptureActive;
  static String get passcodeScreenshotTaken => l10n.passcodeScreenshotTaken;

  static String accountAvatarLabel(AccountAvatar avatar) =>
      l10n.profileAvatar(avatar.id);

  static String get account0 => l10n.account0;

  static String accountLabel(AccountDisplayName name) =>
      name.customLabel ?? account0;

  static String appVersion(AppVersionMetadata version) =>
      '${version.name} (${version.build})';

  static String capabilityProfileName(String id) => switch (id) {
    'android-strongbox' => 'Android StrongBox',
    'android-tee' => l10n.androidTrustedEnvironment,
    'ios-keychain-device-passcode' => l10n.iosDeviceOnlyKeychain,
    _ => l10n.unknownProtectionProfile,
  };

  static String capabilityStatus(CapabilityStatus status) => switch (status) {
    CapabilityStatus.available => l10n.available,
    CapabilityStatus.unsupported => l10n.unavailable,
    CapabilityStatus.unverified => l10n.unverified,
    CapabilityStatus.malformed => l10n.invalidObservation,
  };

  static String capabilityPlatform(CapabilityPlatform platform) =>
      switch (platform) {
        CapabilityPlatform.android => 'Android',
        CapabilityPlatform.ios => 'iOS',
        CapabilityPlatform.unknown => l10n.unknownPlatform,
      };

  static String capabilityNotice(CapabilityAssessmentNotice notice) =>
      switch (notice) {
        CapabilityAssessmentNotice.invalidObservation =>
          l10n.theNativeCapabilityObservationWasMissing,
        CapabilityAssessmentNotice.inspectionUnavailable =>
          l10n.nativeCapabilityInspectionIsUnavailable,
      };

  static String? connectionPath(ConnectionObservation observation) {
    if (observation.networkStatus == NetworkConnectionStatus.unknown) {
      return null;
    }
    if (observation.networkStatus == NetworkConnectionStatus.notDetected) {
      return l10n.noWiFiCellularOrWired;
    }
    final messages = {
      ConnectionInterface.wifi: l10n.wiFiConnectionDetected,
      ConnectionInterface.cellular: l10n.cellularConnectionDetected,
      ConnectionInterface.wired: l10n.wiredConnectionDetected,
      ConnectionInterface.other: l10n.networkConnectionDetected,
    };
    if (observation.interfaces.isEmpty) {
      return messages[ConnectionInterface.other];
    }
    return messages.entries
        .where((entry) => observation.interfaces.contains(entry.key))
        .map((entry) => entry.value)
        .join(vaultLanguage.sentenceGap);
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
        l10n.airplaneModeIsOff(l10nOs),
      if (causes.contains(ConnectionWarningCause.wifiOn)) l10n.wiFiIsOn,
      if (causes.contains(ConnectionWarningCause.bluetoothOn))
        l10n.bluetoothIsOn,
      if (causes.contains(ConnectionWarningCause.locationServicesOn))
        l10n.locationServicesIsOn,
      if (causes.contains(ConnectionWarningCause.usbDebuggingOn))
        l10n.usbDebuggingIsOn,
      if (causes.contains(ConnectionWarningCause.settingsUnknown))
        l10n.someConnectionSettingsCouldNotBe,
    ].join(vaultLanguage.sentenceGap);
  }

  static String recoveryProfile(RecoveryProfile profile) => switch (profile) {
    RecoveryProfile.androidStrongBox => 'StrongBox',
    RecoveryProfile.androidTee => l10n.trustedEnvironment,
    RecoveryProfile.iosKeychain => l10n.deviceOnlyKeychain,
  };

  static String reviewMemo(ReviewMemoKind kind, String? decodedText) =>
      switch (kind) {
        ReviewMemoKind.empty => l10n.emptyMemo,
        ReviewMemoKind.text => decodedText!,
        ReviewMemoKind.arbitrary => l10n.binaryMemo,
      };

  static String signerNetworkLabel(RuntimeNetworkState state) =>
      state.network == 1 ? l10n.zcashMainnet : l10n.zcashTestnet;

  static String vaultProblemTitle(
    VaultProblem problem,
  ) => switch (problem.kind) {
    VaultProblemKind.networkMismatch => l10n.signingNetworkMismatch,
    VaultProblemKind.unavailable when problem.isPasscodeCaptureRefusal =>
      ScreenCopy.screenRecordingOrMirroringIsOn,
    VaultProblemKind.unavailable when problem.isPasscodeScreenshotRefusal =>
      ScreenCopy.screenshotTaken,
    VaultProblemKind.unavailable when problem.isPasscodeInactiveRefusal =>
      ScreenCopy.enterWalletPasscode,
    VaultProblemKind.unavailable when problem.isEntryExpired =>
      l10n.unlockTimedOut,
    VaultProblemKind.unavailable when problem.isEntryCancelled =>
      ScreenCopy.enterWalletPasscode,
    VaultProblemKind.unavailable => l10n.storageCouldNotBeChecked,
    VaultProblemKind.missing => l10n.protectedStorageIsMissing,
    VaultProblemKind.corrupt => l10n.yourWalletDataDidntPassIts,
    VaultProblemKind.inconsistent
        when problem.inspectionCode == VaultInspectionCode.iosMarkerMissing =>
      l10n.walletDataFromAPreviousInstallation,
    VaultProblemKind.inconsistent => l10n.walletRecordsDoNotMatch,
    VaultProblemKind.profileChanged => l10n.walletProtectionChanged,
    VaultProblemKind.setupUnverified => l10n.vaultSetupUnconfirmedTitle,
    VaultProblemKind.cleanupUncertain => l10n.thisStepCouldNotBeClosedSafely,
  };

  static String vaultProblemDescription(
    VaultProblem problem,
  ) => switch (problem.kind) {
    VaultProblemKind.networkMismatch => l10n.theSelectedNetworkCouldNotBe,
    VaultProblemKind.unavailable when problem.isPasscodeCaptureRefusal =>
      passcodeScreenCaptureActive,
    VaultProblemKind.unavailable when problem.isPasscodeScreenshotRefusal =>
      passcodeScreenshotTaken,
    VaultProblemKind.unavailable when problem.isEntryExpired =>
      l10n.enterYourPinOrPasswordAgain,
    VaultProblemKind.unavailable when problem.requiresRestart =>
      l10n.closeThisAppCompletelyThenReopen,
    VaultProblemKind.unavailable when problem.isEntryCancelled =>
      l10n.unlockWasCancelledTryAgainTo,
    VaultProblemKind.unavailable
        when problem.isPasscodeInactiveRefusal ||
            problem.inspectionCode == VaultInspectionCode.channelInactive ||
            problem.inspectionCode == VaultInspectionCode.channelBusy =>
      l10n.returnToThisAppAndCheck,
    VaultProblemKind.unavailable => l10n.vizorVaultCouldntVerifyYourWallet,
    VaultProblemKind.missing => l10n.yourWalletDataCouldNotBe,
    VaultProblemKind.corrupt => l10n.keepYourSecretPassphraseBeforeContinuing,
    VaultProblemKind.inconsistent
        when problem.inspectionCode == VaultInspectionCode.iosMarkerMissing =>
      l10n.thisPhoneStillHasWalletData,
    VaultProblemKind.inconsistent =>
      l10n.yourWalletDataDidntPassItsCheckKeepYour,
    VaultProblemKind.profileChanged => l10n.thisPhonesProtectionChangedKeepYour,
    VaultProblemKind.setupUnverified => l10n.theAppCouldNotConfirmYour,
    VaultProblemKind.cleanupUncertain => l10n.closeAndReopenThisAppBefore,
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
