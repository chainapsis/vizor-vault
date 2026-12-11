import '../review/review_format.dart' show reviewAmountUnit;
import '../../features/signing/review/review_presentation.dart'
    show reviewAddressGroups;

/// User-visible copy shared by Vault's Dart screens and components.
///
/// Keep protocol identifiers, diagnostic codes, asset paths, and internal
/// bindings at their point of use; this catalog owns display copy only.
abstract final class ScreenCopy {
  static const scanNotWorking = 'Scan not working?';
  // Approved Figma-first display copy; existing semantic action IDs stay stable.
  static const offlineSignerForVizorWallet =
      'Offline transaction signer for Vizor Wallet';
  static const showMyAddress = 'Show my address';
  static const myAddress = 'My address';
  static const addressQr = 'Address QR';
  static const rotateAddress = 'Rotate address';
  static const checkAnAddress = 'Check an address';
  static String shieldedReceiveWallet(String wallet) => '$wallet · shielded';
  static String quantumSafeReceiveWallet(String wallet) =>
      '$wallet · transparent';
  static const quantumSafeSealHint = 'Tap to show';
  static const shieldedAddressKind = 'Shielded';
  static const quantumSafeAddressKind = 'Quantum-Safe';
  static const showQuantumSafeAddress = 'Show Quantum-Safe address';
  static String receiveWalletExplanation(String wallet) =>
      'Every address shown here goes to $wallet.';
  static const quantumStoragePublic =
      'Quantum storage payments are public on chain.';
  static const showQrWithQuantumStorage = 'Show QR with Quantum storage';
  static const shieldedOnlyInstead = 'Shielded only instead';
  static const carriesShielded = 'Shielded';
  static const carriesQuantumStorage = 'Quantum storage';
  static const welcomeToVault = 'Welcome to the Vizor Vault';
  static const networkLabel = 'Network';
  static const verificationSetting = 'One-time address verification';
  static const pqTransparentSigningSetting = 'Quantum-Safe signing';
  static const sharePublicKeys = 'Share public keys';
  static const quantumStorage = 'Quantum storage';
  static const moveToQuantumStorage = 'Move to Quantum storage';
  static const withdrawFromQuantumStorage = 'Withdraw from Quantum storage';
  static const sendFromQuantumStorage = 'Send from Quantum storage';
  static const backToQuantumStorage = 'Back to Quantum storage';
  static const quantumStorageCheckedAtSigning =
      'Vault checks that the Quantum storage address is yours when you sign.';
  static const quantumStorageChangeCheckedAtSigning =
      'Vault checks that the Quantum storage change address is yours when you sign.';
  static const quantumStorageNotOwnedTitle =
      "Quantum storage address doesn't match";
  static const quantumStorageMoveInNote =
      'Funds in Quantum storage are public. Moving them out costs a higher fee.';
  static const quantumStorageShieldNote =
      'This move is public. Once shielded, your funds stay private.';
  static const quantumStorageMoveOutNote =
      'This move is public, and so is your transparent balance.';
  static const quantumStoragePaymentNote =
      'Your recipient and amount are public.';
  static const shieldedYours = 'Shielded · yours';
  static const transparentYours = 'Transparent · yours';
  static const sharePublicKeysVerb = 'share public keys';
  static const slideToShare = 'Slide to share';
  static const sharingPublicKeys = 'Sharing public keys';
  static const sharingLabel = 'Sharing';
  static String publicKeyCount(int count) =>
      count == 1 ? '1 public key' : '$count public keys';
  static const publicKeysAccess =
      'Vizor Wallet can make receiving addresses with these keys and see payments to them.';
  static const settingOff = 'Off';
  static const checkThisPhone = 'Check this phone';
  static const setPhoneOffline = 'Set this phone offline';
  static const openControlCenterAdvice =
      'Open Control Center and turn on Airplane Mode.';
  static const bluetooth = 'Bluetooth';
  static const wifi = 'Wi-Fi';
  static const airplaneMode = 'Airplane Mode';
  static const thisPhoneNow = 'This phone now';
  static const homeTurnOnAirplaneMode = 'Turn on Airplane Mode';
  static const homeTurnOffLocationServices = 'Turn off Location Services';
  static const homeCheckingConnection = 'Checking…';
  static const homeConnectionSettingsAdvice =
      'Airplane Mode, Wi-Fi & Bluetooth: system connection settings.';
  static const homeLocationSettingsAdvice =
      'Location Services: system location settings.';
  static const networkConnection = 'Network connection';
  static const connectedToNetwork = 'Connected to a network';
  static const online = 'Online';
  static const ignoredUntilYouLock = 'Ignored until you lock';
  static const connectedUntilVaultLocks = '$online · $ignoredUntilYouLock';
  static const openLocationSettings = 'Open location settings';
  static const locationSettingsAdvice =
      'Location Services is in Settings › Privacy & Security.';
  static const turnOffLocationServices = 'Turn off Location Services.';
  static const ignoreAndProceed = 'Ignore until Vizor Vault locks';
  static const locationServices = 'Location Services';
  static const checkAgain = 'Check again';
  static const vaultQrCode = 'Scan with Vizor Wallet';
  static const walletLabel = 'Vault';
  static const accountQrAccessCaution =
      "Anyone who scans this can see this vault's activity.";
  static const later = 'Later';
  static const readyShowMyQr = "I'm ready, show my QR code";
  static const vizorShowsAndSends = 'Vizor Wallet shows and sends';
  static const thisPhoneHoldsKeys = 'Vizor Vault holds the keys';
  static const linkedByQrOnly = 'Linked by QR codes only';
  static const turnOffWifi = 'Turn off Wi-Fi';
  static const turnOffBluetooth = 'Turn off Bluetooth';
  static const offlineAcknowledgement = 'My phone is offline';
  static String get amountUnit => reviewAmountUnit;
  static String amountWithUnit(String amount) => '$amount $amountUnit';
  static String approvingAmount(String action, String amount) =>
      'Approving $action: ${amountWithUnit(amount)}';
  static String approvingPayment(String amount, int recipients) =>
      recipients == 1
      ? 'Approving ${amountWithUnit(amount)} to the address above'
      : 'Approving ${amountWithUnit(amount)} to $recipients recipients';
  static String approvingTransactions(int count) =>
      'Approving $count transactions';
  static const enterWalletPasscode = 'Enter this vault’s PIN or password';
  static const offlineUpdate = 'Update Vizor Vault';
  static const iosOfflineUpdateSource = 'iOS · App Store';
  static const androidOfflineUpdateSource = 'Android · Google Play';
  static const iosOfflineUpdateSummary =
      'This phone goes online only for the update.';
  static const androidOfflineUpdateSummary =
      'This phone goes online only for the update.';
  static const iosOfflineUpdateSteps = [
    (
      title: 'Check your backup',
      detail: 'Make sure your 24-word secret passphrase backup is safe.',
    ),
    (
      title: 'Update from the App Store',
      detail: 'Connect for a moment and update Vizor Vault.',
    ),
    (
      title: 'Go offline again',
      detail: 'Turn Airplane Mode back on. Turn Wi-Fi, Bluetooth and Location Services off before signing.',
    ),
  ];
  static const androidOfflineUpdateSteps = [
    (
      title: 'Check your backup',
      detail: 'Make sure your 24-word secret passphrase backup is safe.',
    ),
    (
      title: 'Update from Google Play',
      detail: 'Connect for a moment and update Vizor Vault.',
    ),
    (
      title: 'Go offline again',
      detail: 'Turn Airplane Mode back on. Turn Wi-Fi, Bluetooth and Location Services off before signing.',
    ),
  ];
  static const recoveryWordsConsent =
      'Your secret passphrase gives full access to your funds. View it in private, and never share or record it.';
  static const delegationRecipientLabel = 'Delegation recipient';
  static const snapshotAndRoundProvenance =
      'Snapshot and round name are from your wallet app.';
  static const accountLabel = 'Account';
  // Approved shared signing presentation.
  static const youSend = 'You send',
      youShield = 'You shield',
      youMove = 'You move',
      youDelegate = 'You delegate';
  static const scanKeepCameraGuidance =
      "Keep the camera on your wallet app's QR until it finishes.";
  static const wrongNetworkCause =
      'This request uses a different network. Use the same network as this vault in your wallet app, then scan again.';
  static const scanResponse = 'Show to Vizor Wallet';
  static const responseInstruction =
      'Screen stays awake. Scan this with Vizor Wallet to finish this request.';
  static const intentTotal = 'Total', intentNone = 'None';
  static const fromPrefix = 'From ';
  static const publicRecipientCaution = 'This recipient is public.';
  static const saplingToIronwoodPrivacy =
      'The amount moving out of Sapling is visible on the blockchain.';
  static String? recipientPrivacyCaution(
    int publicCount, {
    required bool movesSaplingToIronwood,
  }) {
    final messages = [
      if (publicCount == 1)
        publicRecipientCaution
      else if (publicCount > 1)
        '$publicCount recipients are public.',
      if (movesSaplingToIronwood) saplingToIronwoodPrivacy,
    ];
    return messages.isEmpty ? null : messages.join('\n');
  }

  static const publicInputPrivacy =
      'Shielded recipient. Transparent amounts are public.';
  static const crossPoolPrivacy =
      'Shielded recipient. Cross-pool amounts are public.';
  static const privateIntent = 'Your recipient and amount stay private.';
  static const retainedCrossPoolPrivacy =
      'Stays in your wallet. Cross-pool amounts are public.';
  static const retainedPublicInputPrivacy =
      'Stays in your wallet. Transparent amounts are public.';
  static const verifiedThisAccount = 'Verified as this account';
  static const votingRoundLabel = 'Voting round';
  static const memoDataDetails = 'Data · see transaction details';
  static const saplingAddress = 'Sapling address';
  static String intentTo(String type) => 'To · $type';
  static String intentMemo(int index) => 'Memo $index';
  static String toRecipientCount(int count) => 'To $count recipients';

  static const replaceUnavailableProfileMetadata =
      'Your profile image could not be loaded. Choose a new image and save, or close and try again later.';
  static const profileImageReadFailed =
      'Your profile image could not be loaded. Try again, or close this sheet to continue.';
  static const loadingProfileImage = 'Loading profile image';
  // Theme and local profile presentation.
  static const accountNameTitle = 'Account name';
  static const profileImage = 'Profile image';
  static const profileImageSaveFailed =
      'Profile image could not be saved. Try again.';
  static const profileImagesUnavailable =
      'Profile images are unavailable in this vault. Close this sheet to continue.';
  static String accountNameCounterSemantics(int count, int maximum) =>
      '$count of $maximum characters';

  // Common actions and labels.
  static const back = 'Back';
  static const cancel = 'Cancel';
  static const close = 'Close';
  static const continueAction = 'Continue';
  static const details = 'Details';
  static const fullRecoverySteps = 'Full recovery steps';
  static const detailsForSupport = 'Details for support';
  static const settings = 'Settings';
  static const experimentalFeatureIsOff = 'Experimental feature is off';

  // Account naming.
  static String accountNameCounter(int count, int maximum) => '$count/$maximum';
  static String accountNumberNonBreaking(String number) =>
      'Account\u00a0$number';

  // Account connection.
  static const accountQr = 'Account QR';

  // Receive-address verification.
  static const addressHidden = 'Address hidden';
  static const checkReceiveAddress = 'Check receive address';
  static const closeAddressCheck = 'Close address check';
  static const addressCheckConfirms = 'What this check confirms';
  static const checkingAddress = 'Checking address…';
  static const verifyingReceiveAddress = 'Checking this address…';
  static const addressCheckUnavailable = 'Address check unavailable';
  static const scanAddressAgain = 'Return home and scan the address again.';
  static const scanReceiveAddressInVizor = 'Scan an address';
  static const addressQrOnly = 'Open Receive in Vizor Wallet.';
  static const addressResultType = 'Type';
  static const addressResultShielded = 'Shielded';
  static const addressResultWallet = 'Vault';
  static const changeAddress = 'This is a change address';
  static const checkReceivingAddress = 'Check this receiving address';
  static const addressNotFromVault = 'Not an address from this Vizor Vault';
  static const doNotReceiveAtForeignAddress =
      "Don't use it to receive into this wallet.";
  static const addressNotConfirmed = 'Address not confirmed';
  static String addressShieldedOwnershipUnconfirmedBody(String account) =>
      "This phone couldn't confirm that this shielded address belongs to $account. This check doesn't verify one-time addresses. If you expected an address from $account, check the account selected in your wallet app.";
  static const addressPartlyChecked = 'Address only partly checked';
  static const addressDoesNotFullyMatch = "Address doesn't fully match";
  static const addressTypeUnsupported = 'Address type not supported';
  static const differentNetwork = 'Different network';
  static const networkUnsupported = 'Network not supported';
  static const addressOwnedMixedBody =
      'It includes a change address. Ask your wallet app for a receiving address instead.';
  static const useReceivingAddressInstead =
      'Ask your wallet app for a receiving address instead.';
  static const addressInconclusiveWithUnsupportedBody =
      "This phone couldn't confirm the public option and can't check every other option. Check the account and full address in your wallet app before using it.";
  static const addressInconclusiveBody =
      "This phone couldn't confirm the public option. Check the account in your wallet app, or use a shielded receiving address.";
  static const addressPartialBody =
      "This phone can't check every receiving option. Confirm the full address and account in your wallet app before using it.";
  static const addressUnsupportedBody =
      "This phone can't check this address. Ask your wallet app for a supported receiving address.";
  static const addressRegtestBody =
      "This address is for Regtest, which Vault can't check. Show an address for the current network in your wallet app.";
  static String addressMixedMismatchBody(String account) =>
      "Part of this address isn't from $account. Check the account in your wallet app before using it.";
  static const wrongAddressNetworkBody =
      'This address uses a different network. Use a receiving address for this vault’s network.';
  static const matchesThisAccount = 'Matches this account';
  static const changeAddressComponent = 'Change address';
  static const notConfirmed = 'Not confirmed';
  static const notChecked = 'Not checked';
  static String shieldedOption(String state) => 'Shielded option — $state';
  static String publicOption(String state) => 'Public option — $state';
  static const otherOptionsNotChecked = 'Other options — Not checked';
  static const addressCheckedWhole =
      'This phone checked the supported address options against this account.';
  static const addressNotCheckedWhole =
      'This phone could not verify this whole address against this account.';
  static const addressSearchWindow =
      ' Checked the first 256 receiving and 256 change addresses.';
  static const addressCheckLimit =
      ' It cannot verify your wallet app, balances or confirmations.';
  static const unifiedAddress = 'Unified address';
  static const shieldedAddress = 'Shielded address';
  static const noTransparentMemo = 'None (transparent)';
  static const checkedAddress = 'Checked address';

  // Storage and address outcome family.
  static const screenRecordingOrMirroringIsOn =
      'Screen recording or mirroring is on';
  static const screenshotTaken = 'Screenshot taken';
  static const addressCannotBeShown = 'Address can’t be shown';

  // Recovery-word viewing and recovery guidance.
  static const recoveryWords = 'Secret passphrase';
  static const recoveryBackup = 'Secret passphrase';
  static const slideToViewWords = 'Slide to view secret passphrase';
  static const slideToView = 'Slide to view';
  static const viewWords = 'View secret passphrase';
  static const closePhraseViewing = 'Close secret passphrase viewing';
  static const phraseViewingDetails =
      'Enter your secret passphrase only in the offline signer’s recovery screen. Never enter it in your wallet app or send it through a QR. Screen capture protection depends on your operating system. Keep cameras and other people away. A hidden vault also needs its exact passphrase. The secret passphrase does not include it.';
  static const viewingStopped = 'Viewing stopped';
  static const securityLogCouldNotBeLoaded = 'Security log couldn’t be loaded';
  static const retryWhileAppActive = 'Try again while this app is active.';
  static const finishPhraseViewing =
      'Finish viewing on this phone before continuing.';
  static const recovery = 'Recovery';
  static const reopenBeforeProtectedAction =
      'Close and reopen this app before another protected action.';
  static const finishingOnThisPhone = 'Finishing on this phone…';
  static const closeCheckFailed = 'This step could not be closed safely';
  static const retryCloseCheck =
      'Try again. If it still fails,\nclose and reopen the app.';
  static const checkingAgain = 'Checking again';
  static const waitBeforeContinuing = 'Please wait before continuing.';
  static const checkingAgainAction = 'Checking…';
  static const reopenApp = 'Close and reopen the app';
  static const closeCheckStillFailed =
      'The check still couldn’t finish safely.\nReopen Vizor Vault before continuing.';
  static const restoredWordsRemainExposed =
      'Restoring the same secret passphrase does not make it secret again.';
  static const keepUntilRestoredVerified =
      'Keep this phone and your backup until the restored account is verified.';
  static String numberedStep(int number, String title) => '$number. $title';
  static const keepRecoveryWordsOffline =
      'Keep your secret passphrase off connected devices';
  static const recoveryGuideDetail =
      'Enter your secret passphrase only on a prepared offline signer. Never send it through QR or type it into your wallet app. A device fault does not by itself prove that your secret passphrase was exposed.';
  static const reviewPhoneProblem = 'Review a phone or wallet data problem';
  static const recoveryWordsMayBeExposed = 'Secret passphrase may be exposed';
  static const danger = 'Danger';
  static const removeWalletFromPhone = 'Remove vault from this phone';
  static const backToWalletCheck = 'Back to wallet check';
  static const freshWalletStep = 'Create a fresh wallet';
  static const freshWalletStepDetail =
      'Use a different secret passphrase on another prepared offline signer.';
  static const connectFreshAccountStep = 'Connect and verify the new account';
  static const connectFreshAccountStepDetail =
      'Use the new signer’s account QR to connect it to your wallet app, then verify its receiving address on that signer before sending funds.';
  static const moveFundsStep = 'Move funds with your wallet app';
  static const moveFundsStepDetail =
      'If protected access still works, use your existing signer to authorize the move. Otherwise, restore the old wallet on another prepared offline signer first. Keep access to the old wallet until your wallet app confirms the move to the fresh wallet.';
  static const retireOldSignerStep = 'Retire the old signer last';
  static const retireOldSignerStepDetail =
      'Confirm the transfer in your wallet app before removing old custody. This guide does not erase a vault.';
  static const keepRecoveryBackupStep = 'Keep your secret passphrase';
  static const keepRecoveryBackupStepDetail =
      'Keep this phone and your backup. Do not overwrite its storage or reinstall the app as a repair.';
  static const restoreOfflineStep = 'Restore on another offline phone';
  static const restoreOfflineStepDetail =
      'Prepare another offline phone, then enter your existing secret passphrase directly in its recovery screen.';
  static const verifyRecoveryStep = 'Verify before using it';
  static const verifyRecoveryStepDetail =
      'Check that the restored account and receiving address match your existing account. Retire the old signer only after verifying recovery.';

  // Wallet retirement.
  static const removingWallet = 'Removing vault…';
  static const checkWalletRemoval = 'Check vault removal';
  static const removeThisWallet = 'Remove this vault?';
  static const removalUnconfirmed =
      'Vault removal could not be confirmed. Check this vault before trying again.';
  static String removeWalletDescription(String account) =>
      'This removes $account from this phone. Keep its secret passphrase to restore it.';
  static const removeWallet = 'Remove vault';
  static const confirmRecoveryWordsFirst =
      'Make sure you have your secret passphrase first.';
  static const exposedWordsMoveFunds =
      'Words may be exposed? Move your funds first';
  static const removalNeedsAttention = 'Removal needs attention';
  static const checkRemovalAgain = 'Check removal again';
  static const slideToRemove = 'Slide to remove';
  static const keepWallet = 'Keep vault';

  // Shared scanning.
  static const scanRequest = 'Scan request';
  static String scanSemantics(String context, String message) =>
      '$context. $message';

  // QR presentation and scanning.
  static const preparingQr = 'Preparing QR…';
  static String qrFrameSemantics(String label, int index, int count) =>
      '$label frame $index of $count. Scan with your wallet app.';
  static String qrPart(int index, int count) => 'Part $index of $count';
  static const pause = 'Pause';
  static const play = 'Play';
  static const pauseQr = 'Pause QR';
  static const playQr = 'Play QR';
  static const next = 'Next';
  static const nextFrame = 'Next frame';
  static const flashlight = 'Flashlight';
  static const scanFlashlightHint = 'Tap for light';
  static const scanFlashlightHintOn = 'Tap to turn off';
  static const qrCameraPreview = 'QR scanner camera preview';
  static const qrCameraHint = 'Keep the full QR code inside the camera frame.';
  static const cameraRequiresMobile = 'Camera requires Android or iOS.';
  static const scanHidden = 'Scan hidden';
  static const openingRequest = 'Opening this request…';

  // Welcome and global presentation.
  static const walletReady = 'Wallet ready';
  static const productName = 'Vizor Vault';
  static const productNameFirst = 'Vizor';
  static const productNameSecond = ' Vault';
  static const fromWalletApp = 'From your wallet app';

  // Approval controls.
  static const slideToSign = 'Slide to sign';
  static const cancelRequest = 'Cancel request';
  static const slideApprovalHint =
      'Drag the arrow to the end. Assistive technology can activate directly.';

  // Transaction review labels.
  static const expiresAtBlock = 'Expires at block';
  static const expiry = 'Expiry';
  static const noExpiry = 'No expiry';
  static String expiryLabel(int height) =>
      height == 0 ? expiry : expiresAtBlock;
  static String expiryValue(int height) => height == 0 ? noExpiry : '$height';
  static const ironwood = 'Ironwood';
  static const transparent = 'Transparent';
  static const sapling = 'Sapling';
  static const orchard = 'Orchard';
  static const signingWith = 'Signing with';
  static const zcashMainnet = 'Zcash mainnet';
  static const zcashTestnet = 'Zcash testnet';
  static String backToAccountVerified(String account) =>
      'Back to $account · verified by this phone';
  static const spendingFrom = 'Spending from';
  static const shield = 'Shield';
  static const send = 'Send';
  static const shieldingTransaction = 'Shielding transaction';
  static const shieldedOutput = 'Shielded output';
  static const move = 'Move';
  static const becomesPrivate = 'Becomes private';
  static const staysInWallet = 'Stays in your wallet';
  static const movedWithinWallet = 'Moved within your wallet';
  static const publicRecipient = 'Public recipient';
  static const includesPublicRecipient = 'Includes a public recipient';
  static const includesPublicFunds = 'Includes public funds';
  static const checkedPayment = 'Checked payment';
  static const privatePayment = 'Private payment';
  static const shieldedRecipient = 'Shielded recipient';
  static const shieldedRecipients = 'Shielded recipients';
  static const shieldingPublicSourceDetail =
      'These funds become shielded in your wallet. Their public source addresses and amounts remain on the blockchain.';
  static const publicRecipientDetail =
      'This amount and address will be visible on the blockchain.';
  static const publicRecipientsDetail =
      'Public recipient amounts and addresses will be visible on the blockchain.';
  static const transparentAmountsDetail =
      'Transparent addresses and their amounts are public on the blockchain.';
  static const checkedDestinationDetail =
      'The complete destination and checked amounts are shown below.';
  static const shieldedRecipientPublicSourceDetail =
      'The recipient is shielded. The source address and amount are public.';
  static const shieldedRecipientsPublicSourceDetail =
      'The recipients are shielded. The source address and amount are public.';
  static const shieldedRecipientCrossPoolDetail =
      'The recipient is shielded. Cross-pool amounts are public.';
  static const shieldedRecipientsCrossPoolDetail =
      'The recipients are shielded. Cross-pool amounts are public.';
  static const shieldedRecipientUnknownPrivacyDetail =
      'The recipient is shielded; the source privacy is not established here.';
  static String sourceSemantics(
    String account,
    String amountLabel,
    String amount,
    String? pool, [
    String? addressSource,
  ]) =>
      'From $account, ${amountLabel.toLowerCase()} $amount${pool == null ? '' : ', input pool $pool'}${addressSource == null ? '' : ', $addressSource'}';
  static const recipient = 'Recipient';
  static String recipients(int count) => '$count recipients';
  static const changePool = 'Change pool';
  static const recipientPool = 'Recipient pool';
  static const destinationPool = 'Destination pool';
  static const texAddress = 'TEX address';
  static String poolSemantics(String label, String pool) => '$label, $pool';
  static const shieldedPayment = 'Shielded payment';
  static const toRecipient = 'To recipient';
  static String recipientOrdinal(int index) => 'Recipient $index';
  static String recipientOf(int index, int count) =>
      'Recipient $index of $count';
  static const networkFee = 'Network fee';
  static const feeAboveStandardWarning = 'Higher than the usual network fee';
  static const changeIndexUnusualWarning =
      'Change returns to an address a wallet restore may not find.';
  static const backToYou = 'Back to you';
  static String backToYouOf(int index, int count) =>
      'Back to you $index of $count';
  static const transactionDetails = 'Transaction details';
  static const transactionDetailsContents = 'Pools, inputs, outputs, expiry';
  static String amountSemantics(String label, String amount) =>
      '$label, $amount';
  static String fullAddress(String address) =>
      'Full address, ${reviewAddressGroups(address).join(' ')}';
  static const rawMemoBytes = 'Raw memo bytes';
  static const amount = 'Amount';
  static String messageSemantics(String message) => '$memo, $message';
  static String rawMemoBytesSemantics(String rawHex) =>
      'Raw memo bytes, $rawHex';
  static String rawZeroMemoBytes(int count) =>
      'Raw memo bytes, $count zero bytes';
  static String rawMemoPrefixWithZeroBytes(String prefix, int count) =>
      'Raw memo bytes, $prefix, plus $count zero bytes';
  static String addedZeroBytes(int count) => '+ $count zero bytes';
  static String showAllMemoBytes(int count) => 'Show all $count memo bytes';
  static String transactionCount(int count) => '$count transactions';
  static const linkedSequence =
      'This request is part of a linked transaction sequence.';
  static const toRecipients = 'To recipients';
  static String addressBelongsTo(String account) =>
      'This address belongs to $account';
  static String rawMemoOutput(int index) => 'Raw memo bytes · Output $index';
  static const scheduledAtBlock = 'Scheduled at block';
  static const targetBlock = 'Target block';
  static String parentEffectHash(int index) =>
      'Parent transaction $index effect hash';
  static const offlineChainLimit =
      'This offline signer cannot check the current chain height or whether inputs remain unspent.';
  static const requestDigest = 'Request digest';
  static const effectHash = 'Effect hash';
  static const shieldedSignatureHash = 'Shielded signature hash';
  static const linkedTransactionDetails = 'Linked transaction details';
  static const linkedOutputsDetail =
      'These verified outputs are used by another transaction in this operation.';
  static String fromTransaction(int index) => 'From transaction $index';
  static String outputOrdinal(int index) => 'Output $index';
  static const delegate = 'Delegate';
  static const votingAuthority = 'Voting authority';
  static const noFundsSent = 'No funds are sent';
  static const round = 'Round';
  static const delegationRecipient = 'Delegation recipient';
  static String delegationRecipientSemantics(String address) =>
      'Delegation recipient, ${reviewAddressGroups(address).join(' ')}';
  static const delegationDetails = 'Delegation details';
  static const amountBeforeRounding = 'Amount before rounding';
  static const snapshotHeight = 'Snapshot height';
  static const snapshotFromWallet =
      'Snapshot and round name are from your wallet app.';
  static String stageAndPart(int stage, int part) =>
      'Stage $stage · Part $part';
  static const scheduleDetail =
      'The schedule is separate from the time available to review. Returning the response does not broadcast or complete the operation.';
  static const oneTimeAddress = 'One-time address';
  static const transparentAddress = 'Transparent address';
  static const funding = 'Funding';
  static const feeAndExpiry = 'Fee & expiry';
  static const inputs = 'Inputs';
  static const outputs = 'Outputs';
  static const technicalDetails = 'Technical details';
  static const hashesAndMemoBytes = 'Hashes and memo bytes';
  static const net = 'Net';
  static String inputOrdinal(int index) => 'Input $index';
  static const mixedAddresses = 'Mixed addresses';
  static const poolNetDetail =
      'Pool net is inputs minus outputs. The sum of pool nets equals the verified network fee.';
  static String staysInAccountVerified(String account) =>
      'Stays in $account · verified by this phone';
  static const keep = 'Keep';
  static String inputCount(int count) =>
      '$count ${count == 1 ? 'input' : 'inputs'}';

  // Shared signing request flow.
  static const checkingRequest = 'Checking request';
  static const allowCameraAccess = 'Allow camera access to scan.';
  static const pointCameraAtRequest = 'Point your camera at the request';
  static const receivingRequestLabel = 'Receiving request';
  static String receivingRequest(int percent) =>
      'Receiving request · $percent%';
  static const openVaultSettings = 'Open Vault settings';
  static const openSettings = 'Open Settings';
  static const scanNewRequest = 'Scan new request';
  static const tryAgain = 'Try again';
  static const closeRequest = 'Close request';
  static const requestHidden = 'Request hidden';
  static const shieldVerb = 'shield';
  static const moveFundsVerb = 'move funds';
  static String sendAmountVerb(String amount) =>
      'send ${amountWithUnit(amount)}';
  static String protectAmountVerb(String amount) =>
      'protect ${amountWithUnit(amount)}';
  static String moveAmountVerb(String amount) =>
      'move ${amountWithUnit(amount)}';
  static String delegateAmountVerb(String amount) =>
      'delegate ${amountWithUnit(amount)}';
  static const thisAccount = 'This account';
  static const stepTwoOfTwo = 'Step 2 of 2';
  static const continueVotingDelegation = 'Continue voting delegation';
  static const delegateVotingPower = 'Delegate voting power';
  static const reviewShielding = 'Review shielding';
  static const reviewTransactions = 'Review transactions';
  static const reviewTransfer = 'Review transfer';
  static const reviewInternalMove = 'Review internal move';
  static const reviewPayment = 'Review payment';
  static const reviewOneTimePayment = 'Review one-time payment';
  static const reviewMigration = 'Review migration';
  static const signedResponseQr = 'Signed response QR';
  static const responseQr = 'Response QR';
  static const signed = 'Signed';
  static const shared = 'Shared';
  static String signedOf(int index, int count) => 'Signed $index of $count';
  static String closesIn(int minutes, int seconds) =>
      'Closes in $minutes:${seconds.toString().padLeft(2, '0')}';
  static const signingRequest = 'Signing request';
  static const votingPower = 'Voting power';
  static const to = 'To';
  static const reviewClosesIn = 'Review closes in';
  static const reviewOneMinuteAnnouncement =
      'One minute left to review this request.';
  static const scanNextRequest = 'Scan next request';
  static const signNextRound = 'Sign next round';
  static String voteResponseStep(int index, int count) =>
      'Round $index of $count · $stepTwoOfTwo';
  static const done = 'Done';
  static String slideTo(String action) => 'Slide to $action';
  static String capitalizedAction(String action) =>
      '${action[0].toUpperCase()}${action.substring(1)}';
  static const cancelScan = 'Cancel scan';
  static const requestScanGuidance =
      'Show the request QR in your wallet app, then scan it here.';
  static const retryUnreadableRequest =
      'Scan the request again. If it still cannot be read, create a new request in your wallet app.';
  static const requestMalformed = "Request couldn't be read";
  static const requestAccountMismatch = "Request doesn't match this vault";
  static const requestSigningFailed = "Couldn't sign this request";
  static const checkRequestAccount =
      'Check that your wallet app is connected to this account, then create the request again.';
  static const prepareNewRequest =
      'Return to your wallet app to prepare a new request.';
  static const checkWalletBeforeSigning =
      'Check your wallet app before signing again.';
  static String requestOf(int index, int count) => 'Request $index of $count';
  static String responseBoundary(String boundary) =>
      'Response boundary: $boundary';
  static String failureCode(String code) => supportCode(code);
  static String signingPhase(String phase) => 'Signing phase: $phase';
  static String sharingPhase(String phase) =>
      'Sharing phase: ${phase.replaceFirst('signing-', '')}';
  static String failureReason(String reason) => 'Failure reason: $reason';
  static String keychainStatus(int status) => 'Keychain OSStatus: $status';
  static String nativeStatus(int status) => 'Native status: $status';
  static String keystoreStatus(int status) => 'Keystore status: $status';
  static const paymentCannotBeSigned = "This payment can't be signed here";
  static const scanARequest = 'Scan a request';
  static const signedResponseExpired = 'Signed response expired';
  static const signedResponseExpiredBody =
      'This response is no longer available on this phone. Start a new request in your wallet app.';
  static const signedResponseUnavailable = 'Signed response unavailable';
  static const responseUnavailable = 'Response unavailable';
  static const reviewExpired = 'Review expired';
  static const wrongNetwork = 'Wrong network';
  static const cameraAccessNeeded = 'Camera access needed';
  static const allowCameraToScan = 'Allow the camera to scan';
  static const cameraSettingsGuidance =
      'Vault only reads QR codes from Vizor. Turn on Camera for Vizor Vault in Settings.';
  static const backToHomeAfterScan = 'Back to home';
  static const restartVault = 'Restart Vizor Vault';
  static const walletAccessUnavailable = 'Wallet access unavailable';
  static const requestExceedsLimits = 'Request exceeds supported limits';
  static const expiryTooEarly = 'Expiry height is too early';
  static const expiryOutOfRange = 'Expiry height is out of range';
  static const requestVerificationFailed = "Couldn't verify this request";
  static const requestNotApproved = 'Request not approved';
  static const signingNotApproved = 'Signing not approved';
  static const signingStopped = 'Signing stopped';
  static const requestCancelled = 'Request cancelled';
  static const requestClosed = 'Request closed';
  static const requestUnavailable = 'Request unavailable';
  static const nothingWasSigned = 'Nothing was signed.';
  static const otherWalletRefusal = "This vault can't sign this request.";
  static const otherWalletRefusalDetail =
      'Check the account in your wallet app.';
  static const lockVault = 'Lock Vizor Vault';
  static const refusalOpenSettings = 'Open settings';
  static const howToUpdate = 'How to update';
  static const updateRequestRefusal = 'Check for a Vizor Vault update';
  static const iosUpdateRequestRefusalDetail =
      'This version cannot check this request format. Check the App Store for a newer version.';
  static const androidUpdateRequestRefusalDetail =
      'This version cannot check this request format. Check Google Play for a newer version.';
  static const oneTimeOffRefusal = 'One-time addresses are off';
  static const oneTimeOffRefusalDetail =
      'Turn them on in Settings › Experimental, then scan again.';
  static const pqTransparentOffRefusal = 'Experimental signing is off';
  static const pqTransparentOffRefusalDetail =
      'Turn on Quantum-Safe signing in Settings › Experimental, then scan again.';
  static String wrongNetworkRefusal({
    required String requestNetwork,
    required String walletName,
    required String walletNetwork,
  }) =>
      'This request is for Zcash $requestNetwork. $walletName is on $walletNetwork.';
  static const unreadableQrRefusal = 'Vault can’t read this QR';
  static const unreadableQrRefusalDetail =
      'Part of the code was damaged or missed. On Vizor, show the request again, then scan it from the start.';
  static const requestSizeRefusal = 'This request is too large to sign at once';
  static const requestSizeRefusalDetail =
      'On Vizor, send a smaller amount or fund fewer gift cards, then scan the new request.';
  static const saplingResponseViewingWarning =
      "Anyone who scans this can see this vault's Sapling activity.";
  static const externalSaplingRecipientRefusal =
      "Vault can't send Sapling funds to a Sapling address";
  static const externalSaplingRecipientRefusalDetail =
      "Sapling funds can go to an Ironwood or transparent address, or stay in this vault.";
  static const orchardInflowRefusal = "This request would add funds to Orchard";
  static const orchardInflowRefusalDetail =
      "Since the network upgrade, funds can't move into Orchard. Start a new request on Vizor.";
  static const saplingNewFundsRefusal = "Vault doesn't add new Sapling funds";
  static const saplingNewFundsRefusalDetail =
      "This request would put funds into the older Sapling pool. Start a new request on Vizor.";
  static const saplingRefusal = 'Vault can’t sign Sapling funds';
  static const saplingRefusalDetail =
      'Some of these funds are in the older Sapling pool.';
  static const upgradeExpiryRefusal =
      'This request would expire during a network upgrade';
  static const upgradeExpiryRefusalDetail =
      'A Zcash network upgrade comes before this request could be confirmed. Start a new request on Vizor.';
  static const expiryOutOfRangeRefusal =
      'This request has no valid expiry height';
  static const expiryOutOfRangeRefusalDetail =
      'Its expiry height is missing or higher than the network accepts. Start a new request on Vizor.';
  static const scanAgain = 'Scan again';
  static const backToHome = 'Back to home';
  static const verifyingRequestAnnouncement =
      'Verifying the request before review.';
  static const reviewReadyAnnouncement =
      'Request ready for review. Check the request details before signing.';
  static const keysReviewReadyAnnouncement =
      'Request ready for review. Check the request details.';
  static const responseAnnouncement =
      'Response ready. Scan it with your wallet app.';
  static const signedResponseAnnouncement =
      'Signed response ready. Scan it with your wallet app.';

  static const fee = 'Fee';
  static const change = 'Change';
  static const zeroValueShieldedOutput = 'Zero-value shielded output';
  static const opaqueZeroOutputDetail =
      'This phone could not read its address and memo.';
  static const memo = 'Memo';
  static String actionAmount(String action, String amount) => '$action $amount';
  static String get zecSuffix => ' $amountUnit';
  static String get zecNonBreakingSuffix => '\u00a0$amountUnit';
  static const sendVerbPrefix = 'send ';
  static String phaseTime(String label, int minutes, int seconds) =>
      '$label $minutes:${seconds.toString().padLeft(2, '0')}';
  static String transactionOf(int index, int count) =>
      'Transaction $index of $count';

  // Request result next steps.
  static const requestClosedNextStep = 'Start a new scan when you are ready.';
  static const requestVerificationRetryNextStep = 'Try scanning again.';
  static const signingStoppedNextStep =
      'Scan a new request when you are ready.';

  // Support details.
  static const walletAccessCheckLimit =
      'Checking wallet access does not show your secret passphrase or sign a transaction.';
  static String vaultInspectionError(String code) => supportCode(code);
  static String vaultInspectionDiagnostic(String phase, String reason) =>
      'Vault inspection diagnostic: $phase / $reason';
  static String phraseErrorCode(String code) => supportCode(code);
  static String phraseDiagnostic(String phase, String reason) =>
      'Phrase diagnostic: $phase / $reason';
  static String storageInspectionDiagnostic(String phase, String reason) =>
      'Storage inspection diagnostic: $phase / $reason';
  static String supportCode(String code) => 'Code: $code';
  static String supportVersion(String version) => 'Version: $version';
  static String supportNetwork(String network) => 'Network: $network';
  static String removalPhase(String phase) => 'Removal phase: $phase';
}
