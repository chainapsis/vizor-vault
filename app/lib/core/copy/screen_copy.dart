import '../review/review_format.dart' show reviewAmountUnit;
import '../distribution/android_distribution.dart';
import '../l10n/vault_l10n.dart';

typedef VaultUpdateCopy = ({
  String source,
  String summary,
  List<({String title, String detail})> steps,
  String refusalDetail,
});

/// User-visible copy shared by Vault's Dart screens and components.
///
/// Keep protocol identifiers, diagnostic codes, asset paths, and internal
/// bindings at their point of use; this catalog owns display copy only.
abstract final class ScreenCopy {
  static String get showFullscreen => l10n.showFullscreen;
  static String get scanNotWorking => l10n.scanNotWorking;
  // Approved Figma-first display copy; existing semantic action IDs stay stable.
  static String get offlineSignerForVizorWallet =>
      l10n.offlineSignerForVizorWallet;
  static String get showMyAddress => l10n.showMyAddress;
  static String get myAddress => l10n.myAddress;
  static String get addressQr => l10n.addressQr;
  static String get rotateAddress => l10n.rotateAddress;
  static String get checkAnAddress => l10n.checkAnAddress;
  static String shieldedReceiveWallet(String wallet) =>
      l10n.shieldedReceiveWallet(wallet);
  static String postQuantumReceiveWallet(String wallet) =>
      l10n.postQuantumReceiveWallet(wallet);
  static String get shieldedAddressKind => l10n.shieldedAddressKind;
  static String get postQuantumAddressKind => l10n.postQuantumAddressKind;
  static String get postQuantumKeys => l10n.postQuantumKeys;
  static String get postQuantumPublic => l10n.postQuantumPublic;
  static String get showQr => l10n.showQr;
  static String get shieldedOnly => l10n.shieldedOnly;
  static String get addKeysLater => l10n.addKeysLater;
  static String get chooseAccountQr => l10n.chooseAccountQr;
  static String get carriesShielded => l10n.shieldedAddressKind;
  static String get carriesPostQuantumKeys => l10n.carriesPostQuantumKeys;
  static String get networkLabel => l10n.networkLabel;
  static String get verificationSetting => l10n.verificationSetting;
  static String get postQuantumAddress => l10n.postQuantumAddress;
  static String get moveToPostQuantumFunds => l10n.moveToPostQuantumFunds;
  static String get withdrawFromPostQuantumFunds =>
      l10n.withdrawFromPostQuantumFunds;
  static String get sendFromPostQuantumFunds => l10n.sendFromPostQuantumFunds;
  static String get sendFromTransparentFunds => l10n.sendFromTransparentFunds;
  static String get sendFromMixedFunds => l10n.sendFromMixedFunds;
  static String get withdrawFromMixedFunds => l10n.withdrawFromMixedFunds;
  static String get mixed => l10n.mixed;
  static String get paymentToOwnAddress => l10n.paymentToOwnAddress;
  static String get toOwnAddress => l10n.toOwnAddress;
  static String get postQuantumOwnPaymentCheckedAtSigning =>
      l10n.postQuantumOwnPaymentCheckedAtSigning;
  static String get postQuantumAddressNotOwnedTitle =>
      l10n.postQuantumAddressNotOwnedTitle;
  static String get postQuantumFundsMoveInNote =>
      l10n.postQuantumFundsMoveInNote;
  static String get postQuantumFundsShieldNote =>
      l10n.postQuantumFundsShieldNote;
  static String get postQuantumFundsMoveOutNote =>
      l10n.postQuantumFundsMoveOutNote;
  static String get postQuantumFundsPaymentNote =>
      l10n.postQuantumFundsPaymentNote;
  static String get shieldedYours => l10n.shieldedYours;
  static String get transparentYours => l10n.transparentYours;
  static String get settingOff => l10n.settingOff;
  static String get openControlCenterAdvice => l10n.openControlCenterAdvice;
  static String get bluetooth => l10n.bluetooth;
  static String get wifi => l10n.wifi;
  static String get airplaneMode => l10n.airplaneMode(l10nOs);
  static String get homeTurnOnAirplaneMode =>
      l10n.homeTurnOnAirplaneMode(l10nOs);
  static String get homeTurnOffLocationServices =>
      l10n.homeTurnOffLocationServices;
  static String get homeCheckingConnection => l10n.homeCheckingConnection;
  static String get networkConnection => l10n.networkConnection;
  static String get connectedToNetwork => l10n.connectedToNetwork;
  static String get online => l10n.online;
  static String get ignored => l10n.ignored;
  static String get onlineIgnored => l10n.onlineIgnored;
  static String get locationSettingsAdvice => l10n.locationSettingsAdvice;
  static String get ignoreAndProceed => l10n.ignoreAndProceed;
  static String get locationServices => l10n.locationServices;
  static String get checkAgain => l10n.checkAgain;
  static String get vaultQrCode => l10n.vaultQrCode;
  static String get walletLabel => l10n.walletLabel;
  static String get connectionQrAccessCaution => l10n.connectionQrAccessCaution;
  static String get walletNameVisibility => l10n.walletNameVisibility;
  static String get later => l10n.later;
  static String get vizorShowsAndSends => l10n.vizorShowsAndSends;
  static String get thisPhoneHoldsKeys => l10n.thisPhoneHoldsKeys;
  static String get linkedByQrOnly => l10n.linkedByQrOnly;
  static String get turnOffWifi => l10n.turnOffWifi;
  static String get turnOffBluetooth => l10n.turnOffBluetooth;
  static String get amountUnit => reviewAmountUnit;
  static String amountWithUnit(String amount, {String? unit}) =>
      '$amount ${unit ?? amountUnit}';
  static String approvingAmount(String action, String amount, {String? unit}) =>
      l10n.approvingAction(action, amountWithUnit(amount, unit: unit));
  static String approvingPayment(
    String amount,
    int recipients, {
    String? unit,
  }) => l10n.approvingPayment(recipients, amountWithUnit(amount, unit: unit));
  static String approvingTransactions(int count) =>
      l10n.approvingTransactions(count);
  static String get retryWalletPasscode => l10n.retryWalletPasscode;
  static String get enterWalletPasscode => l10n.enterWalletPasscode;
  static String get offlineUpdate => l10n.offlineUpdate;

  /// The refusal screen and the update guide read the same entry, so they name
  /// the same source within one build.
  static VaultUpdateCopy updateCopy({
    required bool ios,
    AndroidDistribution android = buildAndroidDistribution,
  }) => ios
      ? appStoreUpdate
      : switch (android) {
          AndroidDistribution.googlePlay => googlePlayUpdate,
          AndroidDistribution.apk => apkUpdate,
        };
  static VaultUpdateCopy get appStoreUpdate => (
    source: l10n.iosAppStore,
    summary: l10n.thisPhoneGoesOnlineOnlyFor,
    steps: [
      (title: l10n.checkYourBackup, detail: l10n.makeSureYour24WordSecret),
      (
        title: l10n.updateFromTheAppStore,
        detail: l10n.connectForAMomentAndUpdate,
      ),
      (
        title: l10n.goOfflineAgain,
        detail: l10n.turnAirplaneModeBackOnTurn(l10nOs),
      ),
    ],
    refusalDetail: l10n.thisVersionCannotCheckThisRequest,
  );
  static VaultUpdateCopy get googlePlayUpdate => (
    source: l10n.androidGooglePlay,
    summary: l10n.thisPhoneGoesOnlineOnlyFor,
    steps: [
      (title: l10n.checkYourBackup, detail: l10n.makeSureYour24WordSecret),
      (
        title: l10n.updateFromGooglePlay,
        detail: l10n.connectForAMomentAndUpdate,
      ),
      (
        title: l10n.goOfflineAgain,
        detail: l10n.turnAirplaneModeBackOnTurn(l10nOs),
      ),
    ],
    refusalDetail: l10n.thisVersionCannotCheckThisRequestFormatCheckGoogle,
  );
  static VaultUpdateCopy get apkUpdate => (
    source: l10n.androidOfflineApk,
    summary: l10n.thisPhoneStaysOfflineTheWhole,
    steps: [
      (title: l10n.checkYourBackup, detail: l10n.makeSureYour24WordSecret),
      (
        title: l10n.downloadOnAnotherDevice,
        detail: l10n.getTheNewVizorVaultApk,
      ),
      (title: l10n.copyTheApk, detail: l10n.putItOnAUsbDrive),
      (
        title: l10n.installItOnThisPhone,
        detail: l10n.installTheApkWhileThisPhone,
      ),
    ],
    refusalDetail: l10n.thisVersionCannotCheckThisRequestFormatInstallThe,
  );
  static String get delegationRecipientLabel => l10n.delegationRecipientLabel;
  static String get accountLabel => l10n.accountLabel;
  // Approved shared signing presentation.
  static String get youSend => l10n.youSend;
  static String get youShield => l10n.youShield;
  static String get youMove => l10n.youMove;
  static String get youDelegate => l10n.youDelegate;
  static String get scanKeepCameraGuidance => l10n.scanKeepCameraGuidance;
  static String get wrongNetworkCause => l10n.wrongNetworkCause;
  static String get scanResponse => l10n.scanResponse;
  static String get saplingResponseWarning => l10n.saplingResponseWarning;
  static String get responseInstruction => l10n.responseInstruction;
  static String get intentNone => l10n.intentNone;

  /// What a transaction makes public. Each combination is one whole sentence:
  /// Korean and Chinese cannot be assembled from the English parts.
  static String? reviewDisclosure({
    required int publicCount,
    required bool multipleRecipients,
    required bool transparentFunds,
    required bool movesBetweenPools,
  }) {
    final moves = movesBetweenPools ? 'yes' : 'no';
    if (transparentFunds) return l10n.transparentDisclosure(publicCount, moves);
    if (publicCount == 0) {
      return movesBetweenPools ? l10n.crossPoolDisclosure : null;
    }
    return l10n.recipientDisclosure(
      publicCount,
      multipleRecipients ? 'some' : 'only',
      moves,
    );
  }

  static String get privateIntent => l10n.privateIntent;
  static String get verifiedThisAccount => l10n.verifiedThisAccount;
  static String get votingRoundLabel => l10n.votingRoundLabel;
  static String get memoDataDetails => l10n.memoDataDetails;
  static String get saplingAddress => l10n.saplingAddress;
  static String intentTo(String type) => l10n.intentTo(type);
  static String intentMemo(int index) => l10n.intentMemo(index);
  static String toRecipientCount(int count) => l10n.toRecipientCount(count);

  static String get replaceUnavailableProfileMetadata =>
      l10n.replaceUnavailableProfileMetadata;
  static String get profileImageReadFailed => l10n.profileImageReadFailed;
  // Theme and local profile presentation.
  static String get accountNameTitle => l10n.accountNameTitle;
  static String get profileImage => l10n.profileImage;
  static String get profileImageSaveFailed => l10n.profileImageSaveFailed;

  // Common actions and labels.
  static String get back => l10n.back;
  static String get cancel => l10n.cancel;
  static String get close => l10n.close;
  static String get continueAction => l10n.continueAction;
  static String get details => l10n.details;
  static String get wordsExposed => l10n.wordsExposed;
  static String get removeThisVault => l10n.removeThisVault;
  static String get detailsForSupport => l10n.detailsForSupport;
  static String get settings => l10n.settings;
  static String get experimentalFeatureIsOff => l10n.experimentalFeatureIsOff;

  // Account naming.
  static String accountNumberNonBreaking(String number) =>
      l10n.accountNumber(number).replaceAll(' ', '\u00a0');

  // Account connection.
  static String get connectionQr => l10n.connectionQr;

  // Receive-address verification.
  static String get addressHidden => l10n.addressHidden;
  static String get checkReceiveAddress => l10n.checkReceiveAddress;
  static String get closeAddressCheck => l10n.closeAddressCheck;
  static String get checkingAddress => l10n.checkingAddress;
  static String get verifyingReceiveAddress => l10n.verifyingReceiveAddress;
  static String get addressCheckUnavailable => l10n.addressCheckUnavailable;
  static String get scanAddressAgain => l10n.scanAddressAgain;
  static String get scanReceiveAddressInVizor => l10n.scanReceiveAddressInVizor;
  static String get addressQrOnly => l10n.addressQrOnly;
  static String get addressResultType => l10n.addressResultType;
  static String get addressResultShielded => l10n.shieldedAddressKind;
  static String get addressResultWallet => l10n.walletLabel;
  static String get changeAddress => l10n.changeAddress;
  static String get checkReceivingAddress => l10n.checkReceivingAddress;
  static String get addressNotFromVault => l10n.addressNotFromVault;
  static String get doNotReceiveAtForeignAddress =>
      l10n.doNotReceiveAtForeignAddress;
  static String get addressNotConfirmed => l10n.addressNotConfirmed;
  static String addressShieldedOwnershipUnconfirmedBody(String account) =>
      l10n.addressShieldedOwnershipUnconfirmedBody(account);
  static String get addressPartlyChecked => l10n.addressPartlyChecked;
  static String get addressDoesNotFullyMatch => l10n.addressDoesNotFullyMatch;
  static String get addressTypeUnsupported => l10n.addressTypeUnsupported;
  static String get differentNetwork => l10n.differentNetwork;
  static String get networkUnsupported => l10n.networkUnsupported;
  static String get addressOwnedMixedBody => l10n.addressOwnedMixedBody;
  static String get useReceivingAddressInstead =>
      l10n.useReceivingAddressInstead;
  static String get addressInconclusiveWithUnsupportedBody =>
      l10n.addressInconclusiveWithUnsupportedBody;
  static String get addressInconclusiveBody => l10n.addressInconclusiveBody;
  static String get addressPartialBody => l10n.addressPartialBody;
  static String get addressUnsupportedBody => l10n.addressUnsupportedBody;
  static String get addressRegtestBody => l10n.addressRegtestBody;
  static String addressMixedMismatchBody(String account) =>
      l10n.addressMixedMismatchBody(account);
  static String get wrongAddressNetworkBody => l10n.wrongAddressNetworkBody;
  static String get matchesThisAccount => l10n.matchesThisAccount;
  static String get changeAddressComponent => l10n.changeAddressComponent;
  static String get notConfirmed => l10n.notConfirmed;
  static String get notChecked => l10n.notChecked;
  static String shieldedOption(String state) => l10n.shieldedOption(state);
  static String publicOption(String state) => l10n.publicOption(state);
  static String get otherOptionsNotChecked => l10n.otherOptionsNotChecked;
  static String get unifiedAddress => l10n.unifiedAddress;
  static String get shieldedAddress => l10n.shieldedAddress;
  static String get noTransparentMemo => l10n.noTransparentMemo;
  static String get checkedAddress => l10n.checkedAddress;

  // Storage and address outcome family.
  static String get screenRecordingOrMirroringIsOn =>
      l10n.screenRecordingOrMirroringIsOn;
  static String get screenshotTaken => l10n.screenshotTaken;
  static String get addressCannotBeShown => l10n.addressCannotBeShown;

  // Recovery-word viewing and recovery guidance.
  static String get recoveryWords => l10n.recoveryWords;
  static String get viewingStopped => l10n.viewingStopped;
  static String get securityLogCouldNotBeLoaded =>
      l10n.securityLogCouldNotBeLoaded;
  static String get retryWhileAppActive => l10n.retryWhileAppActive;
  static String get recovery => l10n.recovery;
  static String get reopenBeforeProtectedAction =>
      l10n.reopenBeforeProtectedAction;
  static String get closeCheckFailed => l10n.thisStepCouldNotBeClosedSafely;
  static String get retryCloseCheck => l10n.retryCloseCheck;
  static String get checkingAgain => l10n.checkingAgain;
  static String get waitBeforeContinuing => l10n.waitBeforeContinuing;
  static String get checkingAgainAction => l10n.homeCheckingConnection;
  static String get reopenApp => l10n.reopenApp;
  static String get closeCheckStillFailed => l10n.closeCheckStillFailed;
  static String get restoredWordsRemainExposed =>
      l10n.restoredWordsRemainExposed;
  static String get keepUntilRestoredVerified => l10n.keepUntilRestoredVerified;
  static String numberedStep(int number, String title) => '$number. $title';
  static String get keepRecoveryWordsOffline => l10n.keepRecoveryWordsOffline;
  static String get reviewPhoneProblem => l10n.reviewPhoneProblem;
  static String get recoveryWordsMayBeExposed => l10n.recoveryWordsMayBeExposed;
  static String get danger => l10n.danger;
  static String get removeWalletFromPhone => l10n.removeWalletFromPhone;
  static String get backToWalletCheck => l10n.backToWalletCheck;
  static String get freshWalletStep => l10n.freshWalletStep;
  static String get freshWalletStepDetail => l10n.freshWalletStepDetail;
  static String get connectFreshAccountStep => l10n.connectFreshAccountStep;
  static String get connectFreshAccountStepDetail =>
      l10n.connectFreshAccountStepDetail;
  static String get moveFundsStep => l10n.moveFundsStep;
  static String get moveFundsStepDetail => l10n.moveFundsStepDetail;
  static String get retireOldSignerStep => l10n.retireOldSignerStep;
  static String get retireOldSignerStepDetail => l10n.retireOldSignerStepDetail;
  static String get keepRecoveryBackupStep => l10n.keepRecoveryBackupStep;
  static String get keepRecoveryBackupStepDetail =>
      l10n.keepRecoveryBackupStepDetail;
  static String get restoreOfflineStep => l10n.restoreOfflineStep;
  static String get restoreOfflineStepDetail => l10n.restoreOfflineStepDetail;
  static String get verifyRecoveryStep => l10n.verifyRecoveryStep;
  static String get verifyRecoveryStepDetail => l10n.verifyRecoveryStepDetail;

  // Wallet retirement.
  static String get removingWallet => l10n.removingWallet;
  static String get checkWalletRemoval => l10n.checkWalletRemoval;
  static String get removeThisWallet => l10n.removeThisWallet;
  static String get removalUnconfirmed => l10n.vaultRemovalCouldNotBeConfirmed;
  static String removeWalletDescription(String account) =>
      l10n.removeWalletDescription(account);
  static String get removeWallet => l10n.removeWallet;
  static String get confirmRecoveryWordsFirst => l10n.confirmRecoveryWordsFirst;
  static String get exposedWordsMoveFunds => l10n.exposedWordsMoveFunds;
  static String get removalNeedsAttention => l10n.removalNeedsAttention;
  static String get checkRemovalAgain => l10n.checkRemovalAgain;
  static String get slideToRemove => l10n.slideToRemove;
  static String get keepWallet => l10n.keepWallet;

  // Shared scanning.
  static String get scanRequest => l10n.scanRequest;
  static String scanSemantics(String context, String message) =>
      '$context${vaultLanguage.sentenceEnd}$message';

  // QR presentation and scanning.
  static String get enlargeQr => l10n.enlargeQr;
  static String get closeFullscreenQr => l10n.closeFullscreenQr;
  static String get preparingQr => l10n.preparingQr;
  static String qrFrameSemantics(String label, int index, int count) =>
      l10n.qrFrameSemantics(label, index, count);
  static String qrPart(int index, int count) => l10n.qrPart(index, count);
  static String get pause => l10n.pause;
  static String get play => l10n.play;
  static String get pauseQr => l10n.pauseQr;
  static String get playQr => l10n.playQr;
  static String get next => l10n.next;
  static String get nextFrame => l10n.nextFrame;
  static String get flashlight => l10n.flashlight;
  static String get scanFlashlightHint => l10n.scanFlashlightHint;
  static String get scanFlashlightHintOn => l10n.scanFlashlightHintOn;
  static String get qrCameraPreview => l10n.qrCameraPreview;
  static String get qrCameraHint => l10n.qrCameraHint;
  static String get cameraRequiresMobile => l10n.cameraRequiresMobile;
  static String get scanHidden => l10n.scanHidden;
  static String get openingRequest => l10n.openingRequest;

  // Welcome and global presentation.
  static String get walletReady => l10n.walletReady;
  static const productName = 'Vizor Vault';

  // Approval controls.
  static String get slideToSign => l10n.slideToSign;
  static String get cancelRequest => l10n.cancelRequest;
  static String get slideApprovalHint => l10n.slideApprovalHint;

  // Transaction review labels.
  static String get expiresAtBlock => l10n.expiresAtBlock;
  static String get expiry => l10n.expiry;
  static String get noExpiry => l10n.noExpiry;
  static String batchNoExpiry(int count) => l10n.batchNoExpiry(count);
  static String expiryLabel(int height) =>
      height == 0 ? expiry : expiresAtBlock;
  static String get ironwood => l10n.ironwood;
  static String get transparent => l10n.transparent;
  static String get sapling => l10n.sapling;
  static String get orchard => l10n.orchard;
  static String get signingWith => l10n.signingWith;
  static String get zcashMainnet => l10n.zcashMainnet;
  static String get zcashTestnet => l10n.zcashTestnet;
  static String get shield => l10n.shield;
  static String get send => l10n.send;
  static String get shieldingTransaction => l10n.shieldingTransaction;
  static String get shieldedOutput => l10n.shieldedOutput;
  static String get move => l10n.move;
  static String get staysInWallet => l10n.staysInWallet;
  static String get movedWithinWallet => l10n.movedWithinWallet;
  static String get shieldedRecipient => l10n.shieldedRecipient;
  static String get transparentAmountsDetail => l10n.transparentAmountsDetail;
  static String get shieldedRecipientPublicSourceDetail =>
      l10n.shieldedRecipientPublicSourceDetail;
  static String get shieldedRecipientPublicOwnOutputDetail =>
      l10n.shieldedRecipientPublicOwnOutputDetail;
  static String get recipient => l10n.recipient;
  static String recipients(int count) => l10n.recipientsCount(count);
  static String get texAddress => l10n.texAddress;
  static String get sameRecipient => l10n.sameRecipient;
  static String get texPaymentNote => l10n.texPaymentNote;
  static String get temporaryAddress => l10n.temporaryAddress;
  static String get paymentRoute => l10n.paymentRoute;
  static String get combinedFee => l10n.combinedFee;
  static String get texFundingFee => l10n.texFundingFee;
  static String get texPaymentFee => l10n.texPaymentFee;
  static String get shieldedPayment => l10n.shieldedPayment;
  static String get toRecipient => l10n.toRecipient;
  static String get networkFee => l10n.networkFee;
  static String get feeAboveStandardWarning => l10n.feeAboveStandardWarning;
  static String get changeIndexUnusualWarning => l10n.changeIndexUnusualWarning;
  static String get backToYou => l10n.backToYou;
  static String get transactionDetails => l10n.transactionDetails;
  static String get transactionDetailsContents =>
      l10n.transactionDetailsContents;
  static String amountSemantics(String label, String amount) =>
      l10n.labelValue(label, amount);
  static String fullAddress(String address) => l10n.fullAddress(address);
  static String get rawMemoBytes => l10n.rawMemoBytes;
  static String get amount => l10n.amount;
  static String transactionCount(int count) => l10n.transactionCount(count);
  static String get linkedSequence => l10n.linkedSequence;
  static String get toRecipients => l10n.toRecipients;
  static String addressBelongsTo(String account) =>
      l10n.addressBelongsTo(account);
  static String get scheduledAtBlock => l10n.scheduledAtBlock;
  static String get targetBlock => l10n.targetBlock;
  static String get offlineChainLimit => l10n.offlineChainLimit;
  static String get requestDigest => l10n.requestDigest;
  static String get effectHash => l10n.effectHash;
  static String fromTransaction(int index) => l10n.fromTransaction(index);
  static String outputOrdinal(int index) => l10n.outputOrdinal(index);
  static String get delegate => l10n.delegateAction;
  static String get votingAuthority => l10n.votingAuthority;
  static String get noFundsSent => l10n.noFundsSent;
  static String get round => l10n.round;
  static String get delegationRecipient => l10n.delegationRecipientLabel;
  static String delegationRecipientSemantics(String address) =>
      l10n.delegationRecipientSemantics(address);
  static String get delegationDetails => l10n.delegationDetails;
  static String get amountBeforeRounding => l10n.amountBeforeRounding;
  static String get snapshotHeight => l10n.snapshotHeight;
  static String get snapshotFromWallet => l10n.snapshotFromWallet;
  static String stageAndPart(int stage, int part) =>
      l10n.stageAndPartValue(stage, part);
  static String get scheduleDetail => l10n.scheduleDetail;
  static String get oneTimeAddress => l10n.oneTimeAddress;
  static String get transparentAddress => l10n.transparentAddress;
  static String get funding => l10n.funding;
  static String get inputs => l10n.inputs;
  static String get outputs => l10n.outputs;
  static String get net => l10n.net;
  static String inputOrdinal(int index) => l10n.inputOrdinal(index);
  static String get keep => l10n.keep;

  // Shared signing request flow.
  static String get checkingRequest => l10n.checkingRequest;
  static String get allowCameraAccess => l10n.allowCameraAccess;
  static String get pointCameraAtRequest => l10n.pointCameraAtRequest;
  static String get receivingRequestLabel => l10n.receivingRequestLabel;
  static String receivingRequest(int percent) => l10n.receivingRequest(percent);
  static String get openVaultSettings => l10n.openVaultSettings;
  static String get openSettings => l10n.openSettings;
  static String get scanNewRequest => l10n.scanNewRequest;
  static String get tryAgain => l10n.tryAgain;
  static String get closeRequest => l10n.closeRequest;
  static String get requestHidden => l10n.requestHidden;
  static String get closingTakingLonger => l10n.closingTakingLonger;
  static String get votingPowerVerb => l10n.votingPowerVerb;
  static String get shieldVerb => l10n.shieldVerb;
  static String get moveFundsVerb => l10n.moveFundsVerb;
  static String sendAmountVerb(String amount, {String? unit}) =>
      l10n.sendAmountVerb(amountWithUnit(amount, unit: unit));
  static String protectAmountVerb(String amount, {String? unit}) =>
      l10n.protectAmountVerb(amountWithUnit(amount, unit: unit));
  static String moveAmountVerb(String amount, {String? unit}) =>
      l10n.moveAmountVerb(amountWithUnit(amount, unit: unit));
  static String delegateAmountVerb(String amount, {String? unit}) =>
      l10n.delegateAmountVerb(amountWithUnit(amount, unit: unit));
  static String get thisAccount => l10n.thisAccount;
  static String get delegateVotingPower => l10n.delegateVotingPower;
  static String get reviewShielding => l10n.reviewShielding;
  static String get reviewTransactions => l10n.reviewTransactions;
  static String get reviewTransfer => l10n.reviewTransfer;
  static String get reviewInternalMove => l10n.reviewInternalMove;
  static String get reviewPayment => l10n.reviewPayment;
  static String get reviewMigration => l10n.reviewMigration;
  static String get signedResponseQr => l10n.signedResponseQr;
  static String get signed => l10n.signed;
  static String get signingRequest => l10n.signingRequest;
  static String get votingPower => l10n.votingPower;
  static String get to => l10n.toLabel;
  static String get done => l10n.done;
  static String slideTo(String action) => l10n.slideTo(action);
  static String get cancelScan => l10n.cancelScan;
  static String get requestScanGuidance => l10n.requestScanGuidance;
  static String get retryUnreadableRequest => l10n.retryUnreadableRequest;
  static String get requestMalformed => l10n.requestMalformed;
  static String get requestAccountMismatch => l10n.requestAccountMismatch;
  static String get requestSigningFailed => l10n.requestSigningFailed;
  static String get checkRequestAccount => l10n.checkRequestAccount;
  static String get prepareNewRequest => l10n.prepareNewRequest;
  static String get checkWalletBeforeSigning => l10n.checkWalletBeforeSigning;
  static String responseBoundary(String boundary) =>
      l10n.responseBoundary(boundary);
  static String failureCode(String code) => supportCode(code);
  static String signingPhase(String phase) => l10n.signingPhase(phase);
  static String failureReason(String reason) => l10n.failureReason(reason);
  static String keychainStatus(int status) => l10n.keychainStatus(status);
  static String nativeStatus(int status) => l10n.nativeStatus(status);
  static String keystoreStatus(int status) => l10n.keystoreStatus(status);
  static String get paymentCannotBeSigned => l10n.paymentCannotBeSigned;
  static String get scanARequest => l10n.scanARequest;
  static String get signedResponseUnavailable => l10n.signedResponseUnavailable;
  static String get reviewExpired => l10n.reviewExpired;
  static String get reviewExpiredDetail => l10n.reviewExpiredDetail;
  static String get wrongNetwork => l10n.wrongNetwork;
  static String get cameraAccessNeeded => l10n.cameraAccessNeeded;
  static String get allowCameraToScan => l10n.allowCameraToScan;
  static String get cameraSettingsGuidance => l10n.cameraSettingsGuidance;
  static String get backToHomeAfterScan => l10n.backToHomeAfterScan;
  static String get restartVault => l10n.restartVault;
  static String get walletAccessUnavailable => l10n.walletAccessUnavailable;
  static String get requestExceedsLimits => l10n.requestExceedsLimits;
  static String get expiryTooEarly => l10n.expiryTooEarly;
  static String get expiryOutOfRange => l10n.expiryOutOfRange;
  static String get requestVerificationFailed => l10n.requestVerificationFailed;
  static String get requestNotApproved => l10n.requestNotApproved;
  static String get signingNotApproved => l10n.signingNotApproved;
  static String get signingStopped => l10n.signingStopped;
  static String get requestCancelled => l10n.requestCancelled;
  static String get requestClosed => l10n.requestClosed;
  static String get requestUnavailable => l10n.requestUnavailable;
  static String get nothingWasSigned => l10n.nothingWasSigned;
  static String get thisRequestWasNotSigned => l10n.thisRequestWasNotSigned;
  static String get otherWalletRefusal => l10n.otherWalletRefusal;
  static String get otherWalletRefusalDetail => l10n.otherWalletRefusalDetail;
  static String get lockVault => l10n.lockVault;
  static String get refusalOpenSettings => l10n.refusalOpenSettings;
  static String get howToUpdate => l10n.howToUpdate;
  static String get updateRequestRefusal => l10n.updateRequestRefusal;
  static String get oneTimeOffRefusal => l10n.oneTimeOffRefusal;
  static String get oneTimeOffRefusalDetail => l10n.oneTimeOffRefusalDetail;
  static String wrongNetworkRefusal({
    required String requestNetwork,
    required String? walletName,
    required String walletNetwork,
  }) => walletName == null
      ? l10n.wrongNetworkRefusalThisVault(
          _networkWord(requestNetwork),
          _networkWord(walletNetwork),
        )
      : l10n.wrongNetworkRefusal(
          _networkWord(requestNetwork),
          walletName,
          _networkWord(walletNetwork),
        );
  static String _networkWord(String network) => switch (network) {
    'mainnet' => l10n.mainnetWord,
    'testnet' => l10n.testnetWord,
    _ => network,
  };
  static String get unreadableQrRefusal => l10n.unreadableQrRefusal;
  static String get unreadableQrRefusalDetail => l10n.unreadableQrRefusalDetail;
  static String get unreviewableMemoRefusal => l10n.unreviewableMemoRefusal;
  static String get unreviewableMemoRefusalDetail =>
      l10n.unreviewableMemoRefusalDetail;
  static String get requestSizeRefusal => l10n.requestSizeRefusal;
  static String get requestSizeRefusalDetail => l10n.requestSizeRefusalDetail;
  static String get externalSaplingRecipientRefusal =>
      l10n.externalSaplingRecipientRefusal;
  static String get externalSaplingRecipientRefusalDetail =>
      l10n.externalSaplingRecipientRefusalDetail;
  static String get orchardInflowRefusal => l10n.orchardInflowRefusal;
  static String get orchardInflowRefusalDetail =>
      l10n.orchardInflowRefusalDetail;
  static String get saplingNewFundsRefusal => l10n.saplingNewFundsRefusal;
  static String get saplingNewFundsRefusalDetail =>
      l10n.saplingNewFundsRefusalDetail;
  static String get upgradeExpiryRefusal => l10n.upgradeExpiryRefusal;
  static String get upgradeExpiryRefusalDetail =>
      l10n.upgradeExpiryRefusalDetail;
  static String get unsupportedRequestRefusal => l10n.unsupportedRequestRefusal;
  static String get roundContinuationRefusal => l10n.roundContinuationRefusal;
  static String get expiryOutOfRangeRefusal => l10n.expiryOutOfRangeRefusal;
  static String get expiryOutOfRangeRefusalDetail =>
      l10n.expiryOutOfRangeRefusalDetail;
  static String get scanAgain => l10n.scanAgain;
  static String get backToHome => l10n.backToHomeAfterScan;
  static String get verifyingRequestAnnouncement =>
      l10n.verifyingRequestAnnouncement;
  static String get reviewReadyAnnouncement => l10n.reviewReadyAnnouncement;
  static String get signedResponseAnnouncement =>
      l10n.signedResponseAnnouncement;

  static String get fee => l10n.fee;
  static String get change => l10n.change;
  static String get zeroValueShieldedOutput => l10n.zeroValueShieldedOutput;
  static String get opaqueZeroOutputDetail => l10n.opaqueZeroOutputDetail;
  static String get memo => l10n.memo;
  static String actionAmount(String action, String amount) => '$action $amount';
  static String get zecSuffix => ' $amountUnit';
  static String get zecNonBreakingSuffix => '\u00a0$amountUnit';
  static String transactionOf(int index, int count) =>
      l10n.transactionOf(index, count);

  // Request result next steps.
  static String get requestClosedNextStep => l10n.requestClosedNextStep;
  static String get requestVerificationRetryNextStep =>
      l10n.requestVerificationRetryNextStep;
  static String get signingStoppedNextStep => l10n.signingStoppedNextStep;

  // Support details.
  static String get walletAccessCheckLimit => l10n.walletAccessCheckLimit;
  static String vaultInspectionDiagnostic(String phase, String reason) =>
      l10n.vaultInspectionDiagnostic(phase, reason);
  static String storageInspectionDiagnostic(String phase, String reason) =>
      l10n.storageInspectionDiagnostic(phase, reason);
  static String supportCode(String code) => l10n.supportCodeValue(code);
  static String supportVersion(String version) => l10n.supportVersion(version);
  static String supportNetwork(String network) => l10n.supportNetwork(network);
  static String removalPhase(String phase) => l10n.removalPhase(phase);
}
