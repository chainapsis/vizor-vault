import '../../data/review.dart' show reviewAmountUnit;
import '../review_presentation.dart' show reviewAddressGroups;

/// User-visible copy shared by Vault's Dart screens and components.
///
/// Keep protocol identifiers, diagnostic codes, asset paths, and internal
/// bindings at their point of use; this catalog owns display copy only.
abstract final class ScreenCopy {
  // Approved Figma-first display copy; existing semantic action IDs stay stable.
  static const vaultInYourHands = 'Vault in your hands';
  static const newVault = 'New Vault';
  static const importVault = 'Import Vault';
  static const draftScanRequest = 'Scan Request';
  static const connectWallet = 'Connect wallet';
  static const checkAddress = 'Check address';
  static const welcomeToVault = 'Welcome to the Vizor Vault';
  static const firstScanGuidance =
      'Hit here to scan the QR request from Vizor Wallet';
  static const networkLabel = 'Network';
  static const verificationSetting = 'One-time address verification';
  static const settingOff = 'Off';
  static const prepareVaultPhone = 'Prepare Vault Phone';
  static const setPhonePasscode = 'Set a passcode';
  static const setScreenLockAdvice =
      'Set a screen lock for this phone before you create a wallet.';
  static const updatePhoneOs = 'Update the OS';
  static const updatePhoneOsAdvice =
      'Check the latest system update for your system.';
  static const preparePaper = 'Prepare pen & paper';
  static const preparePaperAdvice =
      'Vault won’t let you copy a seed phrase, so you will need to write this down.';
  static const setPhoneOffline = 'Set this phone offline';
  static const phoneOfflineAdvice =
      'This phone must stay offline for a proper security, so your Keys stay safe.';
  static const checkMyPhoneProtection = 'Check my phone protection';
  static const openControlCenterAdvice =
      'Open Control Center and turn on Airplane Mode.';
  static const settingOn = 'On';
  static const cellular = 'Cellular';
  static const bluetooth = 'Bluetooth';
  static const wifi = 'Wi-Fi';
  static const airplaneMode = 'Airplane Mode';
  static const readinessResult = 'Readiness check result';
  static const readinessGood = 'Good';
  static const readinessNotReady = 'Not ready';
  static const phoneCanBeVault = 'This phone can be a vault';
  static const phoneCannotBeVault = "This phone can't be a vault yet";
  static const disabled = 'Disabled';
  static const checkInSettings = 'Check in Settings';
  static const deviceProtected = 'Device protected';
  static const checkAgain = 'Check again';
  static const seeDetails = 'See details';
  static const extraSecurityOptions = 'Extra security options';
  static const createWalletAction = 'Create Wallet';
  static const importWalletAction = 'Import Wallet';
  static const vaultQrCode = 'Vault QR Code';
  static String birthdateMonth(String month) => 'Birthdate: $month';
  static const accountQrAccessCaution =
      'Be careful,\nAnyone who has this QR code can connect to your wallet.';
  static const connectVizorWallet = 'Connect Vizor Wallet';
  static const readyShowMyQr = "I'm ready, show my QR code";
  static const connectStepWalletOne = '1 Vizor Wallet';
  static const connectStepVault = '2 Vizor Vault';
  static const connectStepWalletThree = '3 Vizor Wallet';
  static const goToImportWallet = 'Go to “Import Wallet”';
  static const thenSelectConnectVault = 'Then select Connect Vizor Vault.';
  static const revealConnectQr = 'Reveal connect QR Code';
  static const tapButtonOnThisPhone = 'Tap the button below on this phone.';
  static const scanWithVizor = 'Scan with Vizor App';
  static const pointWalletCamera =
      "Point Vizor Wallet's camera at this screen.";
  static String setBirthdate(String month) => 'Set the birth date to $month';
  static const importWalletFromVault = 'Import Wallet from the Vault';
  static const vaultIsReady = 'Vault is ready';
  static const yourVaultIsReady = 'Your vault is ready';
  static const keepReadyPhoneOffline = 'Keep this phone offline';
  static const keepReadyPhoneOfflineAdvice =
      'Leave airplane mode on. Vault never needs a connection.';
  static const phoneHoldsSeedphrase = 'This phone holds the Seedphrase';
  static const phoneHoldsSeedphraseAdvice =
      'Your keys stay on this phone. Keep your written backup somewhere safe.';
  static const openMyVault = 'Open my vault';
  static const deviceReadinessCheck = 'Device readiness check';
  static const checkingYourDevice = 'Checking your device';
  static const checkingPhoneProtection =
      'Checking how this phone can protect your keys';
  static const howVaultWorks = 'How Vizor Vault works';
  static const vaultPhone = 'Phone 1: Vizor Vault';
  static const vaultPhoneDescription = 'Holds your keys offline, on this phone';
  static const holdsSeedPhrase = 'Holds your Seed Phrase offline';
  static const noBalanceAccess = 'No access to balance';
  static const noTransactionAccess = 'No access to transactions';
  static const offlineSigningQr = 'Offline signing QR Codes';
  static const onlyBetweenPhones =
      'The only thing that passes between the two phones.';
  static const walletPhone = 'Phone 2: Vizor Wallet';
  static const walletPhoneDescription = 'Stays online, view-only access';
  static const balanceAccess = 'Access to balance';
  static const transactionAccess = 'Access to transactions';
  static const addressAccess = 'Access to addresses';
  static const cannotSpend = 'Can’t spend';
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
  static const enterWalletPasscode = 'Enter this wallet’s passcode';
  static const thisPhone = 'This phone';
  static const supportedNetworkUpgrade = 'Supported network upgrade';
  static const recoveryWordsConsent =
      'Your recovery words give full access to your funds. View them in private, and never share or record them.';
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
      'This request uses a different network. Match the network in Vault Settings and your wallet app.';
  static const selectedOnPhone = 'Selected on this phone';
  static const scanResponse = 'Scan response';
  static const responseSendingInstruction =
      'Scan this with your wallet app to finish sending.';
  static const responseDelegatingInstruction =
      'Scan this with your wallet app to finish delegating.';
  static const responseRequestInstruction =
      'Scan this with your wallet app to finish this request.';
  static const responseSent = 'Sent';
  static const intentTotal = 'Total', intentNone = 'None';
  static const fromPrefix = 'From ';
  static const publicRecipientCaution = 'This recipient is public.';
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
      'Profile images are unavailable in this wallet. Close this sheet to continue.';
  static const theme = 'Theme';
  static const savingTheme = 'Saving theme';
  static String accountNameCounterSemantics(int count, int maximum) =>
      '$count of $maximum characters';

  // Common actions and labels.
  static const back = 'Back';
  static const cancel = 'Cancel';
  static const close = 'Close';
  static const continueAction = 'Continue';
  static const details = 'Details';
  static const detailsForSupport = 'Details for support';
  static const settings = 'Settings';
  static const experimentalFeatureIsOff = 'Experimental feature is off';
  static const save = 'Save';
  static const saving = 'Saving';

  // Account naming.
  static const accountNameTooLong =
      'This name is too long. Try a shorter name.';
  static const accountNameInvalid =
      'Use a single line without control characters.';
  static const accountNameSaveFailed =
      'Account name could not be saved. Try again.';
  static const accountNameField = 'Name';
  static const accountNameHelper = 'Leave blank to use Account 0.';
  static const clearAccountName = 'Clear name';
  static String accountNameCounter(int count, int maximum) => '$count/$maximum';
  static String accountNumberNonBreaking(String number) =>
      'Account\u00a0$number';

  // Account connection.
  static const connectWalletApp = 'Connect a wallet app';
  static const viewingAccessWarning =
      'Anyone who copies this QR keeps the same viewing access, even after you hide it.';
  static const slideToShowAccountQr = 'Slide to show QR';
  static const showAccountQr = 'Show QR';
  static const closeAccountQr = 'Close account QR';
  static const accountQr = 'Account QR';
  static const hideAccountQr = 'Hide account QR';
  static const viewingAccessCapabilities =
      'WITH VIEWING ACCESS, YOUR WALLET APP';
  static const viewingAccessPayments = 'Sees every payment, amount and memo';
  static const viewingAccessHistory = 'In this account, past and future.';
  static const viewingAccessPublicAddresses =
      'Tracks public receiving and refund addresses';
  static const viewingAccessCreateAddresses =
      'It can also create them for this account.';
  static const viewingAccessCannotSpend = 'Can’t spend or sign';
  static const viewingAccessKeysStay =
      'Recovery words and signing keys stay on this phone.';
  static const howToConnect = 'How to connect';
  static const connectChooseVault =
      'In your wallet app, choose to connect Vizor Vault.';
  static const connectScanQr = "Tap “I'm ready, show my QR code”, then scan it.";
  static const connectOtherPhone = 'On your other phone · Vizor';
  static const connectThisPhone = 'On this phone · Vizor Vault';
  static const connectCheckWalletStart =
      'Check the wallet start it shows, then continue.';
  static String sharedWalletStartHeight(int height) =>
      'Shared as block $height';
  static String walletStartHeightSummary(int height) =>
      'Wallet start: block $height or earlier';
  static const connectConfirmAccount =
      'Your wallet app should show Account found with the same account and network.';
  static String createdWalletStart(String month) =>
      'Set the wallet start to $month or earlier.';
  static String restoredWalletStart(String month) =>
      'Set the wallet start to the wallet’s original date. If you don’t know it, pick an earlier date, not $month.';
  static const unknownWalletStart =
      'This phone doesn’t know when this wallet was created. Pick the earliest date you might have used these recovery words.';
  static const walletStartEarlierFootnote =
      'An earlier start date is always safe. Your wallet app just takes longer to catch up.';
  static String createdWalletStartSummary(String month) =>
      'Wallet start: $month or earlier';
  static String restoredWalletStartSummary(String month) =>
      'Wallet start: its original date, not $month';
  static const unknownWalletStartSummary = 'Wallet start: pick an early date';

  // Receive-address verification.
  static const addressHidden = 'Address hidden';
  static const checkReceiveAddress = 'Check receive address';
  static const closeAddressCheck = 'Close address check';
  static const addressCheckConfirms = 'What this check confirms';
  static const checkingAddress = 'Checking this address…';
  static const addressCheckUnavailable = 'Address check unavailable';
  static const scanAddressAgain = 'Return home and scan the address again.';
  static const hideAndReturnHome = 'Hide and return home';
  static const receiveAddressVerified = 'Receive address verified';
  static const changeAddress = 'This is a change address';
  static const checkReceivingAddress = 'Check this receiving address';
  static String addressNotFrom(String account) => 'Not from $account';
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
  static const checkSelectedAccount =
      'Check the account selected in your wallet app before receiving funds.';
  static const addressInconclusiveWithUnsupportedBody =
      "This phone couldn't confirm the public option and can't check every other option. Check the account and full address in your wallet app before using it.";
  static const addressInconclusiveBody =
      "This phone couldn't confirm the public option. Check the account in your wallet app, or use a shielded receiving address.";
  static const addressPartialBody =
      "This phone can't check every receiving option. Confirm the full address and account in your wallet app before using it.";
  static const addressUnsupportedBody =
      "This phone can't check this address. Ask your wallet app for a supported receiving address.";
  static const addressRegtestBody =
      "This address is for Regtest, which Vault can't check. Show a Mainnet or Testnet address in your wallet app.";
  static String addressMixedMismatchBody(String account) =>
      "Part of this address isn't from $account. Check the account in your wallet app before using it.";
  static String wrongAddressNetworkBody(String _) =>
      'This address uses a different network. Match the network in Vault Settings and your wallet app.';
  static const matchesThisAccount = 'Matches this account';
  static const changeAddressComponent = 'Change address';
  static const doesNotMatchThisAccount = "Doesn't match this account";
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
  static const publicAddress = 'Public address';
  static const shieldedAddress = 'Shielded address';
  static const mainnet = 'Mainnet';
  static const testnet = 'Testnet';
  static const regtest = 'Regtest';
  static const checkedAddress = 'Checked address';

  // Recovery-word viewing and recovery guidance.
  static const recoveryWords = 'Recovery words';
  static const viewInPrivate = 'View in private';
  static const recoveryWordsWarning =
      'Your recovery words give full access to your funds. View them in private, and never share or record them.';
  static const recoveryBackup = 'Recovery backup';
  static const slideToViewWords = 'Slide to view words';
  static const viewWords = 'View words';
  static const closePhraseViewing = 'Close phrase viewing';
  static const phraseViewingDetails =
      'Enter recovery words only in the offline signer’s recovery screen. Never enter them in your wallet app or send them through a QR. Screen capture protection depends on your operating system; keep cameras and other people away. A passphrase wallet also needs its exact passphrase; these recovery words do not include it.';
  static const viewingStopped = 'Viewing stopped';
  static const retryWhileAppActive = 'Try again while this app is active.';
  static const finishPhraseViewing =
      'Finish viewing on this phone before continuing.';
  static const recovery = 'Recovery';
  static const reopenBeforeProtectedAction =
      'Close and reopen this app before another protected action.';
  static const restoredWordsRemainExposed =
      'Restoring the same recovery words does not make them secret again.';
  static const keepUntilRestoredVerified =
      'Keep this phone and your backup until the restored account is verified.';
  static String numberedStep(int number, String title) => '$number. $title';
  static const keepRecoveryWordsOffline =
      'Keep recovery words off connected devices';
  static const recoveryGuideDetail =
      'Enter recovery words only on a prepared offline signer. Never send them through QR or type them into your wallet app. A device fault does not by itself prove that recovery words were exposed.';
  static const reviewPhoneProblem = 'Review a phone or wallet data problem';
  static const recoveryWordsMayBeExposed = 'Recovery words may be exposed';
  static const danger = 'Danger';
  static const removeWalletFromPhone = 'Remove wallet from this phone';
  static const backToWalletCheck = 'Back to wallet check';
  static const freshWalletStep = 'Create a fresh wallet';
  static const freshWalletStepDetail =
      'Use different recovery words on another prepared offline signer.';
  static const connectFreshAccountStep = 'Connect and verify the new account';
  static const connectFreshAccountStepDetail =
      'Use the new signer’s account QR to connect it to your wallet app, then verify its receiving address on that signer before sending funds.';
  static const moveFundsStep = 'Move funds with your wallet app';
  static const moveFundsStepDetail =
      'If protected access still works, use your existing signer to authorize the move. Otherwise, restore the old wallet on another prepared offline signer first. Keep access to the old wallet until your wallet app confirms the move to the fresh wallet.';
  static const retireOldSignerStep = 'Retire the old signer last';
  static const retireOldSignerStepDetail =
      'Confirm the transfer in your wallet app before removing old custody. This guide does not erase a vault.';
  static const keepRecoveryBackupStep = 'Keep your recovery backup';
  static const keepRecoveryBackupStepDetail =
      'Keep this phone and your backup. Do not overwrite its storage or reinstall the app as a repair.';
  static const restoreOfflineStep = 'Restore on another offline phone';
  static const restoreOfflineStepDetail =
      'Prepare another offline phone, then enter your existing recovery words directly in its native recovery screen.';
  static const verifyRecoveryStep = 'Verify before using it';
  static const verifyRecoveryStepDetail =
      'Check that the restored account and receiving address match your existing account. Retire the old signer only after verifying recovery.';

  // Wallet retirement.
  static const removingWallet = 'Removing wallet…';
  static const checkWalletRemoval = 'Check wallet removal';
  static const removeThisWallet = 'Remove this wallet?';
  static String removingWalletDescription(String account) =>
      'Keep this app open while this phone removes $account.';
  static const removalUnconfirmed =
      'Wallet removal could not be confirmed. Check this wallet before trying again.';
  static String removeWalletDescription(String account) =>
      'This phone will stop signing for $account; your recovery words can restore it later. You’ll confirm removal on the next screen.';
  static const removeWallet = 'Remove wallet';
  static const confirmRecoveryWordsFirst =
      'Make sure you have your recovery words first.';
  static const exposedWordsMoveFunds =
      'Words may be exposed? Move your funds first';
  static const removalCancelled = 'Removal cancelled';
  static const walletRemains = 'Your wallet remains on this phone.';
  static const removalNeedsAttention = 'Removal needs attention';
  static const checkRemovalAgain = 'Check removal again';
  static const slideToRemove = 'Slide to remove';
  static const keepWallet = 'Keep wallet';

  static const recoveryOptions = 'Recovery options';
  static const recoveryOptionsDetail =
      'You can restore this wallet with your recovery words on another prepared offline phone. Keep this phone and your backup until you’ve checked that the restored account matches. Do not reinstall the app as a repair. Enter recovery words only in the offline signer’s recovery screen, never in your wallet app or a QR.';

  // Shared scanning.
  static const scanRequest = 'Scan request';
  static const sharedScanGuidance =
      'Show a signing request or receiving address from your wallet app.';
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
  static const qrCameraPreview = 'QR scanner camera preview';
  static const qrCameraHint = 'Keep the full QR code inside the camera frame.';
  static const cameraRequiresMobile = 'Camera requires Android or iOS.';
  static const scanHidden = 'Scan hidden';
  static const openingRequest = 'Opening this request…';

  // Welcome and global presentation.
  static const privacyByDefault = 'Privacy by default';
  static const privacyByDefaultStacked = 'Privacy\nby default';
  static const createWallet = 'Create wallet';
  static const restoreWallet = 'Restore wallet';
  static const walletReady = 'Wallet ready';
  static const productName = 'Vizor Vault';
  static const productNameFirst = 'Vizor';
  static const productNameSecond = ' Vault';
  static const fromWalletApp = 'From your wallet app';
  static const toWalletApp = 'To your wallet app';

  // Approval controls.
  static const slideToSign = 'Slide to sign';
  static const cancelRequest = 'Cancel request';
  static const slideApprovalHint =
      'Drag the arrow to the end. Assistive technology can activate directly.';

  // Transaction review labels.
  static const linkedPaymentSummary =
      'This payment uses two linked transactions, signed together.';
  static const twoLinkedTransactions = 'Two linked transactions';
  static const linkedTexDetail =
      'The payment spends the temporary output created by the funding transaction. Both must stay together.';
  static const linkedTransparentDetail =
      'The second transaction spends the temporary output created by the first. Both must stay together.';
  static const fundTemporaryAddress = 'Fund temporary address';
  static const payTexRecipient = 'Pay TEX recipient';
  static const createTemporaryOutput = 'Create temporary output';
  static const completePayment = 'Complete payment';
  static const selectedIronwoodInput = 'Selected Ironwood input';
  static const temporaryOutput = 'Temporary output';
  static const temporaryInput = 'Temporary input';
  static const fundingFee = 'Funding fee';
  static const paymentFee = 'Payment fee';
  static const transactionFee = 'Transaction fee';
  static const expiresAtBlock = 'Expires at block';
  static const expiry = 'Expiry';
  static const noExpiry = 'No expiry';
  static String expiryLabel(int height) =>
      height == 0 ? expiry : expiresAtBlock;
  static String expiryValue(int height) => height == 0 ? noExpiry : '$height';
  static const chainStatusUnavailable =
      'This phone cannot check the current chain height or whether the funding input remains unspent.';
  static const ironwood = 'Ironwood';
  static const transparent = 'Transparent';
  static const sapling = 'Sapling';
  static const orchard = 'Orchard';
  static const signingWith = 'Signing with';
  static const zcashMainnet = 'Zcash mainnet';
  static const zcashTestnet = 'Zcash testnet';
  static String accountAndNetwork(String account, String network) =>
      '$account · $network';
  static String backToAccountVerified(String account) =>
      'Back to $account · verified by this phone';
  static String inAccountVerified(String account) =>
      'In $account · verified by this phone';
  static const spendingFrom = 'Spending from';
  static const shield = 'Shield';
  static const send = 'Send';
  static const shieldingTransaction = 'Shielding transaction';
  static const paymentTransaction = 'Payment transaction';
  static const shieldedOutput = 'Shielded output';
  static const transparentInputs = 'Transparent inputs';
  static const shieldedInputs = 'Shielded inputs';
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
  static const toRecipient = 'To recipient';
  static String recipientOrdinal(int index) => 'Recipient $index';
  static String recipientOf(int index, int count) =>
      'Recipient $index of $count';
  static const networkFee = 'Network fee';
  static const feeAboveStandardWarning = 'Higher than the usual network fee';
  static const changeIndexUnusualWarning =
      'This change address is far beyond your usual addresses. A restore may not find it.';
  static const backToYou = 'Back to you';
  static String backToYouOf(int index, int count) =>
      'Back to you $index of $count';
  static String totalLeaving(String account) => 'Total leaving $account';
  static const transactionDetails = 'Transaction details';
  static String amountSemantics(String label, String amount) =>
      '$label, $amount';
  static String fullAddress(String address) =>
      'Full address, ${reviewAddressGroups(address).join(' ')}';
  static const rawMemoBytes = 'Raw memo bytes';
  static const amount = 'Amount';
  static String messageSemantics(String message) => 'Message, $message';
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
  static const privatePayments = 'Private payments';
  static const publicAmountsDetail =
      'Public amounts and addresses will be visible on the blockchain.';
  static String addressBelongsTo(String account) =>
      'This address belongs to $account';
  static const verifiedByPhone = 'Verified by this phone';
  static String poolInputs(String pool) => '$pool inputs';
  static String poolOutputs(String pool) => '$pool outputs';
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
  static const howFunded = 'How this is funded';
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
  static String inputAddressSource(int index, String pool, String source) =>
      'Input $index · $pool · $source';
  static const poolNetDetail =
      'Pool net is inputs minus outputs. The sum of pool nets equals the verified network fee.';
  static String staysInAccountVerified(String account) =>
      'Stays in $account · verified by this phone';
  static const keep = 'Keep';
  static String inputCount(int count) =>
      '$count ${count == 1 ? 'input' : 'inputs'}';

  // Shared signing request flow.
  static const checkingRequest = 'Checking request';
  static const requestReceived = 'Request received';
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
  static const approveVotingDelegation = 'Approve voting delegation';
  static const approveShielding = 'Approve shielding';
  static const approveTransfer = 'Approve transfer';
  static const approveMigration = 'Approve migration';
  static const approveInternalMove = 'Approve internal move';
  static String approveTransactions(int count) => 'Approve $count transactions';
  static const approveLinkedTransactions = 'Approve linked transactions';
  static const approvePayment = 'Approve payment';
  static const delegateVerb = 'delegate';
  static const shieldVerb = 'shield';
  static const moveFundsVerb = 'move funds';
  static const keepInWalletVerb = 'keep in wallet';
  static String sendAmountVerb(String amount) =>
      'send ${amountWithUnit(amount)}';
  static String protectAmountVerb(String amount) =>
      'protect ${amountWithUnit(amount)}';
  static String moveAmountVerb(String amount) =>
      'move ${amountWithUnit(amount)}';
  static String delegateAmountVerb(String amount) =>
      'delegate ${amountWithUnit(amount)}';
  static String shieldedBalance(String account) =>
      '$account · Shielded balance';
  static const thisAccount = 'This account';
  static const showResponse = 'Show response';
  static const stepTwoOfTwo = 'Step 2 of 2';
  static const continueVotingDelegation = 'Continue voting delegation';
  static const delegateVotingPower = 'Delegate voting power';
  static const reviewShielding = 'Review shielding';
  static const reviewTransactions = 'Review transactions';
  static const reviewTransfer = 'Review transfer';
  static const reviewInternalMove = 'Review internal move';
  static const reviewPayment = 'Review payment';
  static const reviewMigration = 'Review migration';
  static const signedResponseQr = 'Signed response QR';
  static const qrClosesIn = 'QR closes in';
  static String closesIn(int minutes, int seconds) =>
      'Closes in $minutes:${seconds.toString().padLeft(2, '0')}';
  static const signingRequest = 'Signing request';
  static const votingPower = 'Voting power';
  static const to = 'To';
  static const responseRetentionDetail =
      'Hiding this QR does not erase a response already copied to your wallet app. Check your wallet app before signing again.';
  static const reviewClosesIn = 'Review closes in';
  static const reviewOneMinuteAnnouncement =
      'One minute left to review this request.';
  static const scanNextRequest = 'Scan next request';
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
  static const requestAccountMismatch = "Request doesn't match this wallet";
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
  static const reviewExpired = 'Review expired';
  static const wrongNetwork = 'Wrong network';
  static const cameraAccessNeeded = 'Camera access needed';
  static const restartVault = 'Restart Vizor Vault';
  static const walletAccessUnavailable = 'Wallet access unavailable';
  static const requestExceedsLimits = 'Request exceeds supported limits';
  static const expiryTooEarly = 'Expiry height is too early';
  static const requestVerificationFailed = "Couldn't verify this request";
  static const requestNotApproved = 'Request not approved';
  static const signingNotApproved = 'Signing not approved';
  static const signingStopped = 'Signing stopped';
  static const requestCancelled = 'Request cancelled';
  static const requestClosed = 'Request closed';
  static const requestUnavailable = 'Request unavailable';
  static const verifyingRequestAnnouncement =
      'Verifying the request before review.';
  static const reviewReadyAnnouncement =
      'Request ready for review. Check the request details before signing.';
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

  // Support details.
  static const walletAccessCheckLimit =
      'Checking wallet access does not show recovery words or sign a transaction.';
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
