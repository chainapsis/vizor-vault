// ignore_for_file: deprecated_member_use

// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Chinese (`zh`).
class AppLocalizationsZh extends AppLocalizations {
  AppLocalizationsZh([String locale = 'zh']) : super(locale);

  @override
  String get walletUnavailable => '保险库不可用';

  @override
  String get nativeCapabilityInspectionIsUnavailable => '无法检查设备的保护功能。';

  @override
  String get thisAddressTimedOutCloseAnd => '地址显示已超时。请关闭“我的地址”后重新打开。';

  @override
  String get connectionQrExpiredChooseAQr => '账户二维码已过期。请重新选择二维码。';

  @override
  String get vaultSetupCompletedKeepYourSecret => '保险库初始设置已完成。请妥善保管助记词。';

  @override
  String get couldntOpenAppSettingsOpenThis => '未能打开应用设置。请在手机设置中手动打开此应用的设置。';

  @override
  String get vaultSetupCouldNotBeConfirmed =>
      '未能确认保险库的初始设置是否完成。请保管好助记词，并在继续前检查此保险库。';

  @override
  String get theVaultOnThisPhoneIs => '这部手机上的保险库已不可用。选择恢复方式前，请保管好助记词。';

  @override
  String get thisPhonesWalletProtectionHasChanged =>
      '这部手机的保险库保护状态已发生变化。请保管好助记词，并在继续前检查此保险库。';

  @override
  String get openingTimedOutEnterYourPassphrase => '打开已超时。请重新输入密码短语，从头开始。';

  @override
  String get thisOptionCantBeUsedIn => '当前保险库无法使用此选项。';

  @override
  String get openingWithAPassphraseIsUnavailable => '这部手机无法使用密码短语打开账户。';

  @override
  String get theWalletCouldNotBeChanged => '未能切换保险库。请关闭应用并重新打开，然后再继续。';

  @override
  String get theWalletCouldNotBeChangedTryAgain => '未能切换保险库。请重试。';

  @override
  String get vaultUnlockCredentialChanged => '保险库的解锁方式已更改。';

  @override
  String get couldntChangeTheVaultPinOr => '未能更改保险库 PIN 码或密码。请重试。';

  @override
  String get couldntChangeSigningConfirmationTryAgain => '未能更改签名前的验证设置。请重试。';

  @override
  String get thisChangeTimedOutTryAgain => '更改已超时。请重试。';

  @override
  String get turnOffScreenRecordingOrMirroring => '请关闭录屏或屏幕镜像，然后重试。';

  @override
  String get aScreenshotInterruptedThisChangeTry => '检测到截屏，更改已中断。请在私密环境中重试。';

  @override
  String get checkYourInputAndTryAgain => '请检查输入内容，然后重试。';

  @override
  String get couldntChangeBiometricsTryAgain => '未能更改生物识别设置。请重试。';

  @override
  String get couldntChangeFaceIdTryAgain => '未能更改面容 ID 设置。请重试。';

  @override
  String get couldntChangeTouchIdTryAgain => '未能更改触控 ID 设置。请重试。';

  @override
  String get setupTimeRanOutStartAgain => '初始设置已超时。请在私密环境中重新开始。';

  @override
  String get thisSetupStepCouldNotBe => '未能安全关闭此设置步骤。请关闭应用并重新打开，然后再重试。';

  @override
  String get vaultSetupDidNotFinishCheck => '保险库的初始设置未完成。重试前，请先检查此保险库。';

  @override
  String get vaultSetupDidNotFinishStart => '保险库的初始设置未完成。准备好后，请重新开始。';

  @override
  String get vaultSetupStoppedWhenVizorVault =>
      'Vizor Vault 离开屏幕后，初始设置已停止。未保存任何内容。请重新开始。';

  @override
  String get yourSecretPassphraseWasHiddenBecause =>
      '录屏或屏幕镜像已开启，助记词已隐藏。请将其关闭后重试。';

  @override
  String get setupStoppedBecauseAScreenshotWas =>
      '检测到截屏，初始设置已停止。未保存任何内容。请从“照片”和“最近删除”中删除截屏，然后重新开始初始设置。';

  @override
  String get setupStoppedBecauseAScreenshotWasTakenNothingWas =>
      '检测到截屏，初始设置已停止。未保存任何内容，也不会使用该助记词。请删除截屏，然后重新开始初始设置。';

  @override
  String get aScreenshotMayContainYourSecret =>
      '截屏中可能包含你的助记词。请从“照片”和“最近删除”中将其删除，然后查看助记词泄露后的处理方法。';

  @override
  String get thisStepCouldNotBeClosed => '未能安全关闭此步骤。请关闭应用并重新打开，然后再继续。';

  @override
  String get theAccountQrCouldNotBe => '未能显示账户二维码。请重新尝试显示。';

  @override
  String get accountDetailsCouldNotBeShown => '未能显示账户详情。请保管好助记词，并在重试前检查此保险库。';

  @override
  String get theAccountCouldNotBeRevealed => '未能显示账户。请在应用处于打开状态时重试。';

  @override
  String get removalCancelledThisVaultIsStill => '已取消移除。此保险库仍在这部手机上。';

  @override
  String get vaultRemovalCouldNotBeConfirmed => '未能确认保险库是否已移除。重试前，请先检查此保险库。';

  @override
  String get thisRemovalStepCouldNotBe =>
      '未能安全关闭此移除步骤。请保管好助记词，关闭应用并重新打开，然后再继续。';

  @override
  String get vaultRemovedFromThisPhoneAny => '已从这部手机移除保险库。其他副本不受影响。';

  @override
  String get notUnlockedYouCanTryAgain => '未解锁。你可以重试。';

  @override
  String get vizorVaultCouldNotFinishClosing =>
      'Vizor Vault 未能完全关闭此次扫描。请关闭应用后重新打开。';

  @override
  String get vizorVaultCouldNotFinishClosingThisStepClose =>
      'Vizor Vault 未能完全关闭此步骤。请关闭应用后重新打开。';

  @override
  String get theRemainingRequestsWereCancelledWhen =>
      'Vizor Vault 离开屏幕后，剩余请求已取消。继续前，请先查看 Vizor Wallet。';

  @override
  String get privateAddressCleanupCouldNotBe =>
      '未能确认地址信息是否已清除。请关闭应用并重新打开，然后再继续。';

  @override
  String get addressCheckClosedStartANew => '地址核对已关闭。准备好后，请重新开始扫描。';

  @override
  String get addressCheckExpiredScanItAgain => '地址核对已超时。请重新扫描并再次核对。';

  @override
  String get theAddressScanCouldNotBe => '未能安全读取扫描的地址。请重新开始核对。';

  @override
  String get thisAddressMayUseADifferent =>
      '此地址可能使用了不同的网络或不支持的格式。请在 Vizor Wallet 中检查网络，然后扫描其他收款地址。';

  @override
  String get theAddressCouldNotBeChecked => '未能核对地址。请在应用处于打开状态时重试。';

  @override
  String get cameraPermissionIsRequiredAllowIt => '需要相机权限。请在设置中允许，然后重试。';

  @override
  String get cameraAccessIsUnavailableReturnTo => '无法使用相机。请返回此应用后重试。';

  @override
  String get protectedVaultAccessFailedReviewRecovery =>
      '未能访问受保护的保险库。再次进行受保护的操作前，请先查看恢复步骤。';

  @override
  String get requestClosedStartANewScan => '请求已关闭。准备好后，请重新开始扫描。';

  @override
  String get approvalTimedOutSlideToSign => '批准时间已过。请再次滑动签名。';

  @override
  String get requestExpiredScanItAgainTo => '请求已过期。请重新扫描并再次核对。';

  @override
  String get privateRequestCleanupCouldNotBe =>
      '未能确认私密请求信息是否已清除。请关闭应用并重新打开，然后再继续。';

  @override
  String get theRequestCouldNotBeOpened => '未能打开请求。请保管好助记词，并在应用处于打开状态时重试。';

  @override
  String get qrRequestRejectedOrCameraUnavailable => '二维码请求被拒绝，或相机不可用。请重新开始扫描。';

  @override
  String get reviewChangedScanTheRequestAgain => '核对内容已变化。请重新扫描请求。';

  @override
  String get signingStoppedScanANewRequest => '签名已中止。准备好后，请扫描新请求。';

  @override
  String get signedResponseUnavailableCheckVizorWallet =>
      '无法显示签名响应。开始新请求前，请先查看 Vizor Wallet。';

  @override
  String get couldNotOpenYourVaultOn => '未能打开这部手机上的保险库。重试前，请先查看恢复步骤。';

  @override
  String get theSigningNetworkCouldNotBe => '未能验证签名网络。';

  @override
  String get thisRequestCouldntBeReadScan =>
      '未能读取此请求。请重新扫描。如果仍然无法读取，请在 Vizor Wallet 中创建新的请求。';

  @override
  String get thisRequestDoesntMatchThisVault =>
      '此请求与此保险库不匹配。请确认 Vizor Wallet 已连接此账户，然后重新创建请求。';

  @override
  String get thisRequestCouldntBeSignedReturn =>
      '未能为此请求签名。请返回 Vizor Wallet，创建新的请求。';

  @override
  String get nothingWasSignedCreateANew => '未进行任何签名。请在 Vizor Wallet 中创建新的请求。';

  @override
  String get thisRequestExceedsTheSupportedLimits =>
      '此请求超出支持的上限。请返回 Vizor Wallet，创建新的请求。';

  @override
  String get thisSigningRequestUsesAFormat =>
      '此签名请求使用了 Vizor Vault 不支持的格式。请更新 Vizor Vault，然后在 Vizor Wallet 中创建新的请求。';

  @override
  String get cameraAccessIsUnavailableTryScanning => '无法使用相机。请重新尝试扫描。';

  @override
  String get checkVizorWalletBeforeSigningThis =>
      '再次为此交易签名前，请先查看 Vizor Wallet。';

  @override
  String get checkVizorWalletBeforeRequestingAnother =>
      '再次请求投票签名前，请先查看 Vizor Wallet。';

  @override
  String get theRequestCouldNotBeVerified => '未能验证请求。请重新尝试扫描。';

  @override
  String get theRequestCouldNotBeVerifiedScanItAgain => '未能验证请求。请重新扫描。';

  @override
  String get signingWasNotApprovedScanA => '签名未获批准。准备好后，请扫描新请求。';

  @override
  String get thisRequestWasNotApprovedScan => '此请求未获批准。准备好后，请扫描新请求。';

  @override
  String get thisRequestWasStoppedStartA => '此请求已中止。准备好后，请重新开始扫描。';

  @override
  String get signedResponseUnavailableCheckVizorWalletBeforeSigningAgain =>
      '无法显示签名响应。再次签名前，请先查看 Vizor Wallet。';

  @override
  String get theResponseQrWasClosedCheck =>
      '签名响应二维码已关闭。再次为此请求签名前，请先查看 Vizor Wallet。';

  @override
  String get showASigningRequestOrReceiving =>
      '请在 Vizor Wallet 中显示签名请求或收款地址的二维码。';

  @override
  String get thisIsASigningRequestUse => '这是签名请求。请使用首页的“扫描请求”。';

  @override
  String get thisSigningSessionHasEndedCancel =>
      '此次签名会话已结束。请在 Vizor Wallet 中取消请求，然后重新开始。';

  @override
  String get paymentLinksCantBeCheckedHere =>
      '此处无法核对付款链接。请在 Vizor Wallet 中显示仅包含地址的二维码。';

  @override
  String get thisQrIsntARequestOr => '此二维码不是来自 Vizor Wallet 的请求或地址。';

  @override
  String get thisScanExpiredStartANew => '扫描已超时。准备好后，请重新开始扫描。';

  @override
  String get theScanCouldNotBeCompleted => '未能完成扫描。请重新开始扫描。';

  @override
  String get theCameraIsUnavailableBecauseAnother => '另一项扫描正在进行，相机不可用。';

  @override
  String get theCameraResultCouldNotBe => '未能安全读取相机结果。';

  @override
  String get theScanCouldNotBeCompletedSafelyTryAgain => '未能安全完成扫描。请重试。';

  @override
  String get couldntReadThisAddressShowThe =>
      '未能读取此地址。请在 Vizor Wallet 中显示完整地址二维码，然后重新扫描。';

  @override
  String get thisAddressIsTooLongTo =>
      '此地址过长，无法核对。请在 Vizor Wallet 中使用较短的地址，然后重新扫描。';

  @override
  String get thisAddressUsesANetworkVault =>
      '此地址使用了 Vizor Vault 不支持的网络，且过长，无法核对。请在 Vizor Wallet 中显示当前网络的较短地址。';

  @override
  String get theScannerIsUnavailableBecauseAnother =>
      '另一项扫描正在进行，扫描器不可用。请关闭该扫描，然后重试。';

  @override
  String get theScanStoppedBeforeItCould => '扫描在完成前停止了。准备好后，请重新开始扫描。';

  @override
  String get theScanWasNotApprovedStart => '扫描未获批准。准备好后，请重新开始扫描。';

  @override
  String get theScanCouldNotAccessSecure => '扫描时未能访问安全存储。请关闭应用并重新打开，然后重试。';

  @override
  String get thisSettingCouldNotBeChecked => '未能检查此设置。请重试。';

  @override
  String get thisSettingCouldNotBeChanged => '未能更改此设置。请重新检查。';

  @override
  String get turnOnOneTimeAddressSigning =>
      '如需使用此请求，请在“设置”›“实验功能”中开启“一次性地址签名”。';

  @override
  String get youCanContinue => '可以继续。';

  @override
  String get readyToScanConsiderTurningOff => '可以扫描了。\n建议同时关闭定位服务。';

  @override
  String get connectionSettingsCouldNotBeOpened => '未能打开连接设置。请手动打开系统设置，然后重新检查。';

  @override
  String get appSettingsCouldNotBeOpened => '未能打开应用设置。请手动打开此应用的设置，然后重试。';

  @override
  String get mainnet => '主网';

  @override
  String get testnet => '测试网';

  @override
  String get thisNetwork => '此网络';

  @override
  String get passcodeScreenCaptureActive =>
      '由于录屏或屏幕镜像已开启，PIN 码或密码输入界面未打开。请将其关闭后重试。';

  @override
  String get passcodeScreenshotTaken => '由于检测到截屏，PIN 码或密码输入界面已关闭。请删除截屏，然后重试。';

  @override
  String get account0 => '账户 0';

  @override
  String get androidTrustedEnvironment => 'Android 可信执行环境';

  @override
  String get iosDeviceOnlyKeychain => 'iOS 仅限本机的钥匙串';

  @override
  String get unknownProtectionProfile => '未知的保护方式';

  @override
  String get available => '可用';

  @override
  String get unavailable => '不可用';

  @override
  String get unverified => '未验证';

  @override
  String get invalidObservation => '检查结果无效';

  @override
  String get unknownPlatform => '未知平台';

  @override
  String get theNativeCapabilityObservationWasMissing => '设备保护功能的检查结果缺失或无效。';

  @override
  String get noWiFiCellularOrWired => '未检测到 Wi-Fi、蜂窝网络或有线连接。';

  @override
  String get wiFiConnectionDetected => '检测到 Wi-Fi 连接。';

  @override
  String get cellularConnectionDetected => '检测到蜂窝网络连接。';

  @override
  String get wiredConnectionDetected => '检测到有线连接。';

  @override
  String get networkConnectionDetected => '检测到网络连接。';

  @override
  String airplaneModeIsOff(String os) {
    return '飞行模式已关闭。';
  }

  @override
  String get wiFiIsOn => 'Wi-Fi 已开启。';

  @override
  String get bluetoothIsOn => '蓝牙已开启。';

  @override
  String get locationServicesIsOn => '定位服务已开启。';

  @override
  String get usbDebuggingIsOn => 'USB 调试已开启。';

  @override
  String get someConnectionSettingsCouldNotBe => '部分连接设置未能检查。';

  @override
  String get trustedEnvironment => '可信执行环境';

  @override
  String get deviceOnlyKeychain => '仅限本机的钥匙串';

  @override
  String get emptyMemo => '空备注';

  @override
  String get binaryMemo => '二进制备注';

  @override
  String get zcashMainnet => 'Zcash 主网';

  @override
  String get zcashTestnet => 'Zcash 测试网';

  @override
  String get signingNetworkMismatch => '签名网络不一致';

  @override
  String get unlockTimedOut => '解锁已超时';

  @override
  String get storageCouldNotBeChecked => '未能确认存储状态';

  @override
  String get protectedStorageIsMissing => '找不到受保护的存储';

  @override
  String get yourWalletDataDidntPassIts => '保险库数据未通过验证';

  @override
  String get walletDataFromAPreviousInstallation => '仍有先前安装留下的保险库数据';

  @override
  String get walletRecordsDoNotMatch => '保险库记录不一致';

  @override
  String get walletProtectionChanged => '保险库保护状态已变化';

  @override
  String get vaultSetupUnconfirmedTitle => '未能确认保险库的初始设置是否完成';

  @override
  String get thisStepCouldNotBeClosedSafely => '未能安全关闭此步骤';

  @override
  String get theSelectedNetworkCouldNotBe => '未能验证所选网络。请关闭应用后重新打开。';

  @override
  String get enterYourPinOrPasswordAgain => '如需打开保险库，请重新输入 PIN 码或密码。';

  @override
  String get closeThisAppCompletelyThenReopen => '请完全关闭此应用，然后重新打开以检查保险库。';

  @override
  String get unlockWasCancelledTryAgainTo => '解锁已取消。如需打开保险库，请重试。';

  @override
  String get returnToThisAppAndCheck => '请返回此应用，然后重新检查能否访问保险库。';

  @override
  String get vizorVaultCouldntVerifyYourWallet =>
      'Vizor Vault 未能验证保险库数据。请勿卸载此应用。';

  @override
  String get yourWalletDataCouldNotBe => '找不到保险库数据。进行任何更改前，请保管好助记词并查看恢复步骤。';

  @override
  String get keepYourSecretPassphraseBeforeContinuing => '继续前，请保管好助记词。';

  @override
  String get thisPhoneStillHasWalletData =>
      '这部手机上仍有先前安装留下的保险库数据。如果你持有助记词，请从这部手机移除保险库，然后重新开始。';

  @override
  String get yourWalletDataDidntPassItsCheckKeepYour =>
      '保险库数据未通过验证。继续前，请保管好助记词。';

  @override
  String get thisPhonesProtectionChangedKeepYour =>
      '这部手机的保护状态已变化。使用此保险库前，请保管好助记词并查看恢复步骤。';

  @override
  String get theAppCouldNotConfirmYour => '初始设置后，应用未能确认保险库。请保管好助记词，然后重新检查。';

  @override
  String get closeAndReopenThisAppBefore =>
      '再次进行受保护的操作前，请关闭并重新打开此应用。如果问题持续出现，请了解如何在另一部离线手机上恢复。';

  @override
  String get showFullscreen => '全屏显示';

  @override
  String get scanNotWorking => '无法扫描？';

  @override
  String get offlineSignerForVizorWallet => '为 Vizor Wallet 的交易离线签名';

  @override
  String get showMyAddress => '显示我的地址';

  @override
  String get myAddress => '我的地址';

  @override
  String get addressQr => '地址二维码';

  @override
  String get rotateAddress => '更换地址';

  @override
  String get checkAnAddress => '核对地址';

  @override
  String get shieldedAddressKind => '隐私';

  @override
  String get postQuantumAddressKind => '后量子';

  @override
  String get postQuantumKeys => '隐私查看密钥 + 后量子密钥';

  @override
  String get postQuantumPublic => '后量子付款会在链上公开。';

  @override
  String get showQr => '显示二维码';

  @override
  String get shieldedOnly => '仅隐私查看密钥';

  @override
  String get addKeysLater => '后量子密钥可以稍后添加。';

  @override
  String get chooseAccountQr => '请选择二维码包含的内容。点按“显示二维码”，然后确认。';

  @override
  String get carriesPostQuantumKeys => '后量子密钥';

  @override
  String get networkLabel => '网络';

  @override
  String get verificationSetting => '一次性地址签名';

  @override
  String get postQuantumAddress => '后量子地址';

  @override
  String get moveToPostQuantumFunds => '转入后量子资金';

  @override
  String get withdrawFromPostQuantumFunds => '从后量子资金提取';

  @override
  String get sendFromPostQuantumFunds => '使用后量子资金付款';

  @override
  String get sendFromTransparentFunds => '使用公开资金付款';

  @override
  String get sendFromMixedFunds => '使用混合资金付款';

  @override
  String get withdrawFromMixedFunds => '从混合资金提取';

  @override
  String get mixed => '混合';

  @override
  String get paymentToOwnAddress => '付款到自己的地址';

  @override
  String get toOwnAddress => '发送至自己的地址';

  @override
  String get postQuantumOwnPaymentCheckedAtSigning =>
      '签名时，Vizor Vault 会验证发送至你自己后量子地址的付款是否使用你的密钥。';

  @override
  String get postQuantumAddressNotOwnedTitle => '后量子地址不匹配';

  @override
  String get postQuantumFundsMoveInNote => '后量子资金是公开的。提取时手续费更高。';

  @override
  String get postQuantumFundsShieldNote => '此次转移是公开的。转为隐私余额后，你的资金将保持隐私。';

  @override
  String get postQuantumFundsMoveOutNote => '此次转移和你的公开余额都是公开的。';

  @override
  String get postQuantumFundsPaymentNote => '收款方和金额都是公开的。';

  @override
  String get shieldedYours => '隐私 · 我的';

  @override
  String get transparentYours => '公开 · 我的';

  @override
  String get settingOff => '关闭';

  @override
  String get openControlCenterAdvice => '请打开控制中心并开启飞行模式。';

  @override
  String get bluetooth => '蓝牙';

  @override
  String get wifi => 'Wi-Fi';

  @override
  String airplaneMode(String os) {
    return '飞行模式';
  }

  @override
  String homeTurnOnAirplaneMode(String os) {
    return '打开飞行模式';
  }

  @override
  String get homeTurnOffLocationServices => '关闭定位服务';

  @override
  String get homeCheckingConnection => '正在检查…';

  @override
  String get networkConnection => '网络连接';

  @override
  String get connectedToNetwork => '已连接网络';

  @override
  String get online => '在线';

  @override
  String get ignored => '已忽略';

  @override
  String get locationSettingsAdvice => '定位服务位于“设置”›“隐私与安全性”。';

  @override
  String get ignoreAndProceed => '在 Vizor Vault 关闭前忽略';

  @override
  String get locationServices => '定位服务';

  @override
  String get checkAgain => '重新检查';

  @override
  String get vaultQrCode => '请用 Vizor Wallet 扫描';

  @override
  String get walletLabel => '保险库';

  @override
  String get connectionQrAccessCaution => '任何人扫描此二维码后，都能看到此保险库的活动记录。';

  @override
  String get walletNameVisibility => '会显示在这部手机上，以及向 Vizor Wallet 出示的账户二维码中。';

  @override
  String get later => '稍后';

  @override
  String get vizorShowsAndSends => 'Vizor Wallet 负责查看和发送';

  @override
  String get thisPhoneHoldsKeys => 'Vizor Vault 保管密钥并签名';

  @override
  String get linkedByQrOnly => '仅通过二维码连接';

  @override
  String get turnOffWifi => '关闭 Wi-Fi';

  @override
  String get turnOffBluetooth => '关闭蓝牙';

  @override
  String get retryWalletPasscode => '解锁保险库';

  @override
  String get enterWalletPasscode => '请输入保险库 PIN 码或密码';

  @override
  String get offlineUpdate => '更新 Vizor Vault';

  @override
  String get iosAppStore => 'iOS · App Store';

  @override
  String get thisPhoneGoesOnlineOnlyFor => '这部手机仅在更新时联网。';

  @override
  String get checkYourBackup => '检查备份';

  @override
  String get makeSureYour24WordSecret => '请确认由 24 个单词组成的助记词已安全备份。';

  @override
  String get updateFromTheAppStore => '从 App Store 更新';

  @override
  String get connectForAMomentAndUpdate => '短暂联网，更新 Vizor Vault。';

  @override
  String get goOfflineAgain => '恢复离线';

  @override
  String turnAirplaneModeBackOnTurn(String os) {
    return '重新打开飞行模式。签名前，请关闭 Wi-Fi、蓝牙和定位服务。';
  }

  @override
  String get thisVersionCannotCheckThisRequest =>
      '此版本无法验证这种请求格式。请前往 App Store 查看是否有新版本。';

  @override
  String get androidGooglePlay => 'Android · Google Play';

  @override
  String get updateFromGooglePlay => '从 Google Play 更新';

  @override
  String get thisVersionCannotCheckThisRequestFormatCheckGoogle =>
      '此版本无法验证这种请求格式。请前往 Google Play 查看是否有新版本。';

  @override
  String get androidOfflineApk => 'Android · 离线 APK';

  @override
  String get thisPhoneStaysOfflineTheWhole => '这部手机全程保持离线。';

  @override
  String get downloadOnAnotherDevice => '在另一台设备上下载';

  @override
  String get getTheNewVizorVaultApk => '从官方发布页面获取新版 Vizor Vault APK。';

  @override
  String get copyTheApk => '复制 APK';

  @override
  String get putItOnAUsbDrive => '将其保存到 U 盘或 microSD 卡。';

  @override
  String get installItOnThisPhone => '安装到这部手机';

  @override
  String get installTheApkWhileThisPhone => '请在这部手机离线时安装 APK。';

  @override
  String get thisVersionCannotCheckThisRequestFormatInstallThe =>
      '此版本无法验证这种请求格式。请安装官方发布的新版 APK。';

  @override
  String get delegationRecipientLabel => '受托方';

  @override
  String get accountLabel => '账户';

  @override
  String get youSend => '发送金额';

  @override
  String get youShield => '转为隐私余额的金额';

  @override
  String get youMove => '转移金额';

  @override
  String get youDelegate => '委托的投票权';

  @override
  String get scanKeepCameraGuidance => '读取完成前，请让相机一直对准 Vizor Wallet 的二维码。';

  @override
  String get wrongNetworkCause =>
      '此请求使用了不同的网络。请在 Vizor Wallet 中使用与此保险库相同的网络，然后重新扫描。';

  @override
  String get scanResponse => '向 Vizor Wallet 出示';

  @override
  String get saplingResponseWarning =>
      '请仅用你自己的 Vizor Wallet 扫描。任何人扫描此二维码后，都能看到此保险库的 Sapling 活动记录。';

  @override
  String get responseInstruction => '屏幕会保持常亮。请用 Vizor Wallet 扫描此二维码，以完成此请求。';

  @override
  String get intentNone => '无';

  @override
  String get privateIntent => '收款方和金额不会公开。';

  @override
  String get verifiedThisAccount => '已验证为此账户';

  @override
  String get votingRoundLabel => '投票轮次';

  @override
  String get memoDataDetails => '数据 · 请查看交易详情';

  @override
  String get saplingAddress => 'Sapling 地址';

  @override
  String get replaceUnavailableProfileMetadata => '未能加载头像。请选择新图片并保存，或关闭后稍后重试。';

  @override
  String get profileImageReadFailed => '未能加载头像。请重试，或关闭此面板以继续。';

  @override
  String get accountNameTitle => '账户名称';

  @override
  String get profileImage => '头像';

  @override
  String get profileImageSaveFailed => '未能保存头像。请重试。';

  @override
  String get back => '返回';

  @override
  String get cancel => '取消';

  @override
  String get close => '关闭';

  @override
  String get continueAction => '继续';

  @override
  String get details => '详情';

  @override
  String get wordsExposed => '助记词泄露';

  @override
  String get removeThisVault => '移除此保险库';

  @override
  String get detailsForSupport => '用于支持的详情';

  @override
  String get settings => '设置';

  @override
  String get experimentalFeatureIsOff => '实验功能已关闭';

  @override
  String get connectionQr => '账户二维码';

  @override
  String get addressHidden => '地址已隐藏';

  @override
  String get checkReceiveAddress => '核对收款地址';

  @override
  String get closeAddressCheck => '关闭地址核对';

  @override
  String get checkingAddress => '正在核对地址…';

  @override
  String get verifyingReceiveAddress => '正在核对此地址…';

  @override
  String get addressCheckUnavailable => '无法核对地址';

  @override
  String get scanAddressAgain => '请返回首页，重新扫描地址。';

  @override
  String get scanReceiveAddressInVizor => '扫描地址';

  @override
  String get addressQrOnly => '请在 Vizor Wallet 中打开“接收”。';

  @override
  String get addressResultType => '类型';

  @override
  String get changeAddress => '这是找零地址';

  @override
  String get checkReceivingAddress => '请核对此收款地址';

  @override
  String get addressNotFromVault => '不是此 Vizor Vault 的地址';

  @override
  String get doNotReceiveAtForeignAddress => '请勿使用此地址向此保险库收款。';

  @override
  String get addressNotConfirmed => '未能确认地址';

  @override
  String get addressPartlyChecked => '仅核对了部分地址';

  @override
  String get addressDoesNotFullyMatch => '地址不完全匹配';

  @override
  String get addressTypeUnsupported => '不支持此地址类型';

  @override
  String get differentNetwork => '网络不一致';

  @override
  String get networkUnsupported => '不支持此网络';

  @override
  String get addressOwnedMixedBody => '其中包含找零地址。请改为在 Vizor Wallet 中显示收款地址。';

  @override
  String get useReceivingAddressInstead => '请改为在 Vizor Wallet 中显示收款地址。';

  @override
  String get addressInconclusiveWithUnsupportedBody =>
      '这部手机未能确认公开地址，也无法核对其他所有地址。使用前，请在 Vizor Wallet 中核对账户和完整地址。';

  @override
  String get addressInconclusiveBody =>
      '这部手机未能确认公开地址。请在 Vizor Wallet 中检查账户，或使用隐私收款地址。';

  @override
  String get addressPartialBody =>
      '这部手机无法核对所有收款选项。使用前，请在 Vizor Wallet 中核对完整地址和账户。';

  @override
  String get addressUnsupportedBody =>
      '这部手机无法核对此地址。请使用 Vizor Wallet 中受支持的收款地址。';

  @override
  String get addressRegtestBody =>
      '此地址属于 Regtest，Vizor Vault 无法核对。请在 Vizor Wallet 中显示当前网络的地址。';

  @override
  String get wrongAddressNetworkBody => '此地址使用了不同的网络。请使用此保险库所在网络的收款地址。';

  @override
  String get matchesThisAccount => '与此账户匹配';

  @override
  String get changeAddressComponent => '找零地址';

  @override
  String get notConfirmed => '未能确认';

  @override
  String get notChecked => '未核对';

  @override
  String get otherOptionsNotChecked => '其他地址 — 未核对';

  @override
  String get unifiedAddress => '统一地址';

  @override
  String get shieldedAddress => '隐私地址';

  @override
  String get noTransparentMemo => '无（公开地址）';

  @override
  String get checkedAddress => '已核对的地址';

  @override
  String get screenRecordingOrMirroringIsOn => '录屏或屏幕镜像已开启';

  @override
  String get screenshotTaken => '检测到截屏';

  @override
  String get addressCannotBeShown => '无法显示地址';

  @override
  String get recoveryWords => '助记词';

  @override
  String get viewingStopped => '已停止查看';

  @override
  String get securityLogCouldNotBeLoaded => '未能加载安全记录';

  @override
  String get retryWhileAppActive => '请在应用处于打开状态时重试。';

  @override
  String get recovery => '恢复';

  @override
  String get reopenBeforeProtectedAction => '再次进行受保护的操作前，请关闭并重新打开此应用。';

  @override
  String get retryCloseCheck => '请重试。如果仍然无法完成，\n请关闭应用后重新打开。';

  @override
  String get checkingAgain => '正在重新检查';

  @override
  String get waitBeforeContinuing => '请稍候再继续。';

  @override
  String get reopenApp => '请关闭应用后重新打开';

  @override
  String get closeCheckStillFailed => '仍未能安全完成检查。\n继续前，请重新打开 Vizor Vault。';

  @override
  String get restoredWordsRemainExposed => '请勿再次使用已泄露的助记词。';

  @override
  String get keepUntilRestoredVerified => '请在另一部离线手机上恢复访问。';

  @override
  String get keepRecoveryWordsOffline => '请离线保管助记词';

  @override
  String get reviewPhoneProblem => '手机出现问题';

  @override
  String get recoveryWordsMayBeExposed => '助记词可能已泄露';

  @override
  String get danger => '危险';

  @override
  String get removeWalletFromPhone => '从这部手机移除保险库';

  @override
  String get backToWalletCheck => '返回保险库检查';

  @override
  String get freshWalletStep => '创建新保险库';

  @override
  String get freshWalletStepDetail => '离线生成新的单词。';

  @override
  String get connectFreshAccountStep => '连接 Vizor Wallet';

  @override
  String get connectFreshAccountStepDetail => '扫描新的二维码，并在离线手机上核对地址。';

  @override
  String get moveFundsStep => '转移资金';

  @override
  String get moveFundsStepDetail => '发送至新地址，并用旧保险库批准。';

  @override
  String get retireOldSignerStep => '确认转移完成';

  @override
  String get retireOldSignerStepDetail => '仅在资金到账后再移除旧保险库。';

  @override
  String get keepRecoveryBackupStep => '保持这部手机原样';

  @override
  String get keepRecoveryBackupStepDetail => '请勿清除应用数据或重新安装 Vizor Vault。';

  @override
  String get restoreOfflineStep => '在另一部手机上恢复';

  @override
  String get restoreOfflineStepDetail => '请离线使用助记词。';

  @override
  String get verifyRecoveryStep => '核对恢复的保险库';

  @override
  String get verifyRecoveryStepDetail => '停用这部手机前，请核对账户和地址是否一致。';

  @override
  String get removingWallet => '正在移除保险库…';

  @override
  String get checkWalletRemoval => '检查保险库移除情况';

  @override
  String get removeThisWallet => '移除此保险库？';

  @override
  String get removeWallet => '移除保险库';

  @override
  String get confirmRecoveryWordsFirst => '请先确认你持有助记词。';

  @override
  String get exposedWordsMoveFunds => '助记词可能已泄露？请先转移资金';

  @override
  String get removalNeedsAttention => '请检查移除情况';

  @override
  String get checkRemovalAgain => '重新检查移除情况';

  @override
  String get slideToRemove => '滑动移除';

  @override
  String get keepWallet => '保留保险库';

  @override
  String get scanRequest => '扫描请求';

  @override
  String get enlargeQr => '全屏显示二维码';

  @override
  String get closeFullscreenQr => '关闭全屏二维码';

  @override
  String get preparingQr => '正在准备二维码…';

  @override
  String get pause => '暂停';

  @override
  String get play => '播放';

  @override
  String get pauseQr => '暂停二维码';

  @override
  String get playQr => '播放二维码';

  @override
  String get next => '下一步';

  @override
  String get nextFrame => '下一个二维码';

  @override
  String get flashlight => '手电筒';

  @override
  String get scanFlashlightHint => '点按开灯';

  @override
  String get scanFlashlightHintOn => '点按关灯';

  @override
  String get qrCameraPreview => '二维码扫描相机预览';

  @override
  String get qrCameraHint => '请将完整的二维码保持在相机取景框内。';

  @override
  String get cameraRequiresMobile => '相机仅支持 Android 或 iOS。';

  @override
  String get scanHidden => '扫描画面已隐藏';

  @override
  String get openingRequest => '正在打开此请求…';

  @override
  String get walletReady => '保险库已就绪';

  @override
  String get slideToSign => '滑动签名';

  @override
  String get cancelRequest => '取消请求';

  @override
  String get slideApprovalHint => '请将箭头滑到底。使用辅助功能时可直接执行。';

  @override
  String get expiresAtBlock => '到期区块';

  @override
  String get expiry => '有效期';

  @override
  String get noExpiry => '无期限';

  @override
  String get ironwood => 'Ironwood';

  @override
  String get transparent => '公开';

  @override
  String get sapling => 'Sapling';

  @override
  String get orchard => 'Orchard';

  @override
  String get signingWith => '签名账户';

  @override
  String get shield => '转为隐私余额';

  @override
  String get send => '发送';

  @override
  String get shieldingTransaction => '隐私转换交易';

  @override
  String get shieldedOutput => '隐私输出';

  @override
  String get move => '转移';

  @override
  String get staysInWallet => '保留在你的保险库中';

  @override
  String get movedWithinWallet => '在你的保险库内转移';

  @override
  String get shieldedRecipient => '隐私收款方';

  @override
  String get transparentAmountsDetail => '公开地址及其金额会在区块链上公开。';

  @override
  String get shieldedRecipientPublicSourceDetail => '收款方不会公开。来源地址和金额会公开。';

  @override
  String get shieldedRecipientPublicOwnOutputDetail =>
      '收款方不会公开。来源地址、你自己的输出地址及其金额会公开。';

  @override
  String get recipient => '收款方';

  @override
  String get texAddress => 'TEX 地址';

  @override
  String get sameRecipient => '同一收款方的公开地址';

  @override
  String get texPaymentNote => '资金会先经过此保险库中的临时地址。收款方和金额都是公开的。';

  @override
  String get temporaryAddress => '临时地址';

  @override
  String get paymentRoute => '付款路径';

  @override
  String get combinedFee => '合计手续费';

  @override
  String get texFundingFee => '转账手续费';

  @override
  String get texPaymentFee => '付款手续费';

  @override
  String get shieldedPayment => '隐私付款';

  @override
  String get toRecipient => '发送至收款方';

  @override
  String get networkFee => '网络手续费';

  @override
  String get feeAboveStandardWarning => '高于通常的网络手续费';

  @override
  String get changeIndexUnusualWarning => '找零会退回到恢复时可能无法找到的地址。';

  @override
  String get backToYou => '退回给你';

  @override
  String get transactionDetails => '交易详情';

  @override
  String get transactionDetailsContents => '资金池、输入、输出、有效期';

  @override
  String get rawMemoBytes => '备注原始字节';

  @override
  String get amount => '金额';

  @override
  String get linkedSequence => '此请求属于一组相互关联的交易。';

  @override
  String get toRecipients => '发送至收款方';

  @override
  String get scheduledAtBlock => '计划区块';

  @override
  String get targetBlock => '目标区块';

  @override
  String get offlineChainLimit => '此离线签名应用无法检查当前区块高度，也无法确认输入是否仍未花费。';

  @override
  String get requestDigest => '请求摘要';

  @override
  String get effectHash => '效果哈希';

  @override
  String get delegateAction => '委托';

  @override
  String get votingAuthority => '投票权限';

  @override
  String get noFundsSent => '不会发送资金';

  @override
  String get round => '轮次';

  @override
  String get delegationDetails => '委托详情';

  @override
  String get amountBeforeRounding => '取整前的金额';

  @override
  String get snapshotHeight => '快照高度';

  @override
  String get snapshotFromWallet => '轮次名称和快照来自 Vizor Wallet。';

  @override
  String get scheduleDetail => '计划时间与可用于核对的时间无关。返回响应并不会广播或完成该操作。';

  @override
  String get oneTimeAddress => '一次性地址';

  @override
  String get transparentAddress => '公开地址';

  @override
  String get funding => '资金来源';

  @override
  String get inputs => '输入';

  @override
  String get outputs => '输出';

  @override
  String get net => '净额';

  @override
  String get keep => '保留';

  @override
  String get checkingRequest => '正在验证请求';

  @override
  String get allowCameraAccess => '请允许访问相机以进行扫描。';

  @override
  String get pointCameraAtRequest => '请将相机对准请求二维码';

  @override
  String get receivingRequestLabel => '正在读取请求';

  @override
  String get openVaultSettings => '打开 Vizor Vault 设置';

  @override
  String get openSettings => '打开设置';

  @override
  String get scanNewRequest => '扫描新请求';

  @override
  String get tryAgain => '重试';

  @override
  String get closeRequest => '关闭请求';

  @override
  String get requestHidden => '请求已隐藏';

  @override
  String get closingTakingLonger => '关闭用时超出预期。如果画面没有变化，请关闭应用后重新打开。';

  @override
  String get thisAccount => '此账户';

  @override
  String get delegateVotingPower => '委托投票权';

  @override
  String get reviewShielding => '核对隐私转换';

  @override
  String get reviewTransactions => '核对交易';

  @override
  String get reviewTransfer => '核对转账信息';

  @override
  String get reviewInternalMove => '核对内部转移';

  @override
  String get reviewPayment => '核对付款信息';

  @override
  String get reviewMigration => '核对迁移信息';

  @override
  String get signedResponseQr => '签名响应二维码';

  @override
  String get signed => '已签名';

  @override
  String get signingRequest => '正在签名';

  @override
  String get votingPower => '投票权';

  @override
  String get toLabel => '发送至';

  @override
  String get done => '完成';

  @override
  String get cancelScan => '取消扫描';

  @override
  String get requestScanGuidance => '请在 Vizor Wallet 中显示请求二维码，然后在此扫描。';

  @override
  String get retryUnreadableRequest =>
      '请重新扫描请求。如果仍然无法读取，请在 Vizor Wallet 中创建新的请求。';

  @override
  String get requestMalformed => '未能读取请求';

  @override
  String get requestAccountMismatch => '请求与此保险库不匹配';

  @override
  String get requestSigningFailed => '未能为此请求签名';

  @override
  String get checkRequestAccount => '请确认 Vizor Wallet 已连接此账户，然后重新创建请求。';

  @override
  String get prepareNewRequest => '请返回 Vizor Wallet，创建新的请求。';

  @override
  String get checkWalletBeforeSigning => '再次签名前，请先查看 Vizor Wallet。';

  @override
  String get paymentCannotBeSigned => '无法在此为这笔付款签名';

  @override
  String get scanARequest => '扫描请求';

  @override
  String get signedResponseUnavailable => '无法显示签名响应';

  @override
  String get reviewExpired => '核对已超时';

  @override
  String get reviewExpiredDetail => '请重新扫描请求并再次核对。';

  @override
  String get wrongNetwork => '网络不一致';

  @override
  String get cameraAccessNeeded => '需要相机权限';

  @override
  String get allowCameraToScan => '请允许使用相机进行扫描';

  @override
  String get cameraSettingsGuidance =>
      'Vizor Vault 只读取 Vizor Wallet 的二维码。请在“设置”中为 Vizor Vault 开启相机权限。';

  @override
  String get backToHomeAfterScan => '返回首页';

  @override
  String get restartVault => '请重新打开 Vizor Vault';

  @override
  String get walletAccessUnavailable => '无法访问保险库';

  @override
  String get requestExceedsLimits => '请求超出支持的上限';

  @override
  String get expiryTooEarly => '到期高度过早';

  @override
  String get expiryOutOfRange => '到期高度超出范围';

  @override
  String get requestVerificationFailed => '未能验证此请求';

  @override
  String get requestNotApproved => '请求未获批准';

  @override
  String get signingNotApproved => '签名未获批准';

  @override
  String get signingStopped => '签名已中止';

  @override
  String get requestCancelled => '请求已取消';

  @override
  String get requestClosed => '请求已关闭';

  @override
  String get requestUnavailable => '请求不可用';

  @override
  String get nothingWasSigned => '未进行任何签名。';

  @override
  String get thisRequestWasNotSigned => '未对此请求签名。';

  @override
  String get otherWalletRefusal => '此保险库无法为此请求签名。';

  @override
  String get otherWalletRefusalDetail => '请在 Vizor Wallet 中检查账户。';

  @override
  String get lockVault => '锁定 Vizor Vault';

  @override
  String get refusalOpenSettings => '打开设置';

  @override
  String get howToUpdate => '查看更新方法';

  @override
  String get updateRequestRefusal => '请检查 Vizor Vault 更新';

  @override
  String get oneTimeOffRefusal => '一次性地址已关闭';

  @override
  String get oneTimeOffRefusalDetail => '请在“设置”›“实验功能”中开启，然后重新扫描。';

  @override
  String get unreadableQrRefusal => '无法读取此二维码';

  @override
  String get unreadableQrRefusalDetail =>
      '二维码有部分损坏或漏扫。请在 Vizor Wallet 中重新显示请求，然后从头扫描。';

  @override
  String get unreviewableMemoRefusal => '此请求包含无法查看的备注';

  @override
  String get unreviewableMemoRefusalDetail =>
      '包含无法查看的备注时，不会签名。请返回 Vizor Wallet，创建新的请求。';

  @override
  String get requestSizeRefusal => '此请求过大，无法一次签名';

  @override
  String get requestSizeRefusalDetail => '请在 Vizor Wallet 中减少发送金额，或拆分为多个请求。';

  @override
  String get externalSaplingRecipientRefusal => '无法将 Sapling 资金发送至 Sapling 地址';

  @override
  String get externalSaplingRecipientRefusalDetail =>
      'Sapling 资金可以发送至 Ironwood 地址或公开地址，也可以保留在此保险库中。';

  @override
  String get orchardInflowRefusal => '此请求会向 Orchard 增加资金';

  @override
  String get orchardInflowRefusalDetail =>
      '网络升级后，资金无法再转入 Orchard。请在 Vizor Wallet 中发起新的请求。';

  @override
  String get saplingNewFundsRefusal => '无法向 Sapling 增加新资金';

  @override
  String get saplingNewFundsRefusalDetail =>
      '此请求会将资金转入旧的 Sapling 资金池。请在 Vizor Wallet 中发起新的请求。';

  @override
  String get upgradeExpiryRefusal => '此请求过早到期';

  @override
  String get unsupportedRequestRefusal => '不支持此请求';

  @override
  String get roundContinuationRefusal => '无法在此继续签名';

  @override
  String get expiryOutOfRangeRefusal => '此请求没有有效的到期高度';

  @override
  String get expiryOutOfRangeRefusalDetail =>
      '到期高度缺失，或高于网络允许的值。请在 Vizor Wallet 中发起新的请求。';

  @override
  String get scanAgain => '重新扫描';

  @override
  String get verifyingRequestAnnouncement => '正在验证请求，随后即可核对。';

  @override
  String get reviewReadyAnnouncement => '请求内容已显示。签名前，请核对请求详情。';

  @override
  String get signedResponseAnnouncement => '签名响应已就绪。请用 Vizor Wallet 扫描。';

  @override
  String get fee => '手续费';

  @override
  String get change => '找零';

  @override
  String get zeroValueShieldedOutput => '金额为零的隐私输出';

  @override
  String get opaqueZeroOutputDetail => '这部手机未能读取其地址和备注。';

  @override
  String get memo => '备注';

  @override
  String get requestClosedNextStep => '准备好后，请重新开始扫描。';

  @override
  String get requestVerificationRetryNextStep => '请重新尝试扫描。';

  @override
  String get signingStoppedNextStep => '准备好后，请扫描新请求。';

  @override
  String get walletAccessCheckLimit => '检查保险库访问时，不会显示助记词，也不会签署交易。';

  @override
  String get biometricsArentAvailableOnThisPhone => '目前无法在这部手机上使用生物识别。';

  @override
  String get imageUnavailableTapToRetry => '图片不可用。点按查看选项。';

  @override
  String get notice => '提示';

  @override
  String get storageFullTitle => '设备存储空间已满';

  @override
  String get storageFullBody =>
      '请勿删除或重新安装此应用，也不要清除应用数据。\n\n请释放此设备的存储空间，然后重新打开 Vizor Vault，并在重试前检查已保存的内容。';

  @override
  String get screenshotBlockedTitle => '截屏已被阻止';

  @override
  String get screenshotBlockedBody => 'Vizor Vault 会在截屏中隐藏此画面。';

  @override
  String get reviewRecoverySteps => '查看恢复步骤';

  @override
  String get changePasscode => '更改 PIN 码或密码';

  @override
  String get walletRemoved => '保险库已移除';

  @override
  String get closeVaultAndOpenAgain => '请关闭 Vizor Vault 后重新打开。';

  @override
  String get cannotAddWallet => '无法添加保险库';

  @override
  String get walletCapacityReached => '这部手机最多可容纳 5 个保险库。请先移除一个。';

  @override
  String get checkThisWallet => '检查此保险库';

  @override
  String get checkThisWalletBeforeContinuing => '继续前，请先检查此保险库。';

  @override
  String get checkWallet => '检查保险库';

  @override
  String get noWalletOnThisPhone => '这部手机上没有保险库';

  @override
  String get createAWalletOrRestoreYourRecoveryWordsToStart =>
      '请创建保险库，或用助记词恢复，以开始签名。';

  @override
  String get setUpAWallet => '设置保险库';

  @override
  String get onState => '开启';

  @override
  String get checkManually => '需手动检查';

  @override
  String get openConnectionSettings => '打开连接设置';

  @override
  String get cellular => '蜂窝网络';

  @override
  String turnOnAirplaneModeBeforeSigning(String os) {
    return '签名前，请打开飞行模式。';
  }

  @override
  String get name => '名称';

  @override
  String get loading => '正在加载…';

  @override
  String get couldnTLoadTapToRetry => '未能加载。点按重试。';

  @override
  String get protection => '保护方式';

  @override
  String get checkSettingAgain => '重新检查设置';

  @override
  String get passphraseAccount => '密码短语账户';

  @override
  String get closePassphraseWallet => '密码短语账户';

  @override
  String get discardWhatYouEntered => '放弃已输入的单词？';

  @override
  String get discardThisSetup => '放弃本次初始设置？';

  @override
  String get keepGoing => '继续';

  @override
  String get youllNeedToEnterYourWords => '你需要重新输入单词。写在纸上的备份仍然有效。';

  @override
  String get the24WordsYouWereShown => '刚才显示的 24 个单词不会打开任何保险库。下次会显示新的单词。';

  @override
  String get discard => '放弃';

  @override
  String get discardSetup => '放弃初始设置';

  @override
  String get supportCode => '支持代码';

  @override
  String get appVersion => '应用版本';

  @override
  String get releaseToConfirm => '松开即确认';

  @override
  String get prepare => '准备';

  @override
  String get lock => '锁定方式';

  @override
  String get backUp => '备份';

  @override
  String get previousFrame => '上一个二维码';

  @override
  String get vizorWallet2ndPhone => 'Vizor Wallet · 另一部手机';

  @override
  String get goToImportAccountConnectVizor =>
      '前往“导入账户”›“连接 Vizor Vault”（Import account › Connect Vizor Vault）。';

  @override
  String get vizorVaultThisPhone => 'Vizor Vault · 这部手机';

  @override
  String get scanTheQr => '扫描二维码。';

  @override
  String get vizorWalletWillSeeThisVaults =>
      'Vizor Wallet 将能看到此保险库的余额、活动记录和消息。没有 Vizor Vault，它无法动用资金。';

  @override
  String get connectVizorWallet => '连接 Vizor Wallet';

  @override
  String get preparingAddress => '正在准备地址…';

  @override
  String get networkStillDetected => '仍检测到网络。';

  @override
  String get thisPhoneIsConnectedToA => '这部手机已连接网络';

  @override
  String get noNetworkDetected => '未检测到网络。';

  @override
  String get checkSettingsManually => '请手动检查设置';

  @override
  String get thisPhoneIsntFullyOffline => '这部手机尚未完全离线';

  @override
  String get thisPhoneIsStillNotOffline => '这部手机仍未离线。';

  @override
  String get vaultCouldntVerifyThisPhonesNetwork =>
      'Vizor Vault 未能确认这部手机的网络连接。';

  @override
  String get controlCenter => '控制中心';

  @override
  String get turnOnAirplaneMode => '打开飞行模式。';

  @override
  String get turnOffWiFiAndBluetooth => '关闭 Wi-Fi 和蓝牙。';

  @override
  String get locationServicesIsOff => '定位服务已关闭。';

  @override
  String get locationServicesIsOnForExtra =>
      '定位服务已开启。为加强隐私保护，请在“设置”›“隐私与安全性”中将其关闭。';

  @override
  String get forExtraPrivacyTurnOffLocation =>
      '为加强隐私保护，请在“设置”›“隐私与安全性”中关闭定位服务。';

  @override
  String setAPhonePasscode(String os) {
    return '设置手机锁屏密码';
  }

  @override
  String phonePasscode(String os) {
    return '手机锁屏密码';
  }

  @override
  String get checkNetworkConnection => '检查网络连接';

  @override
  String get updateTheSystem => '更新系统';

  @override
  String get havePenAndPaper => '准备好纸和笔';

  @override
  String get vizorVaultChecks => '由 Vizor Vault 检查';

  @override
  String get youConfirm => '请自行确认';

  @override
  String get detected => '已检测到';

  @override
  String get notDetected => '未检测到';

  @override
  String get slideUpToUnlockVizorVault => '向上滑动\n解锁 Vizor Vault';

  @override
  String get slideUpToUnlockUnbroken => '向上滑动\n解锁 Vizor Vault';

  @override
  String get unlockVizorVault => '解锁 Vizor Vault';

  @override
  String get theLockCouldNotBeDrawn => '未能绘制锁的图像。';

  @override
  String get preparingScanner => '正在准备扫描器…';

  @override
  String get selectWord => '选择单词';

  @override
  String get findItOnYourPaperAfter => '请对照纸上的记录选择。\n选错 3 次后，将从头开始。';

  @override
  String get yourSecretPassphraseIsShownAgain => '已再次显示助记词。';

  @override
  String get vizorVaultCanNeverShowThese =>
      '完成初始设置后，Vizor Vault 将永远无法再次显示这些单词。';

  @override
  String get yourRecoveryWords => '你的助记词';

  @override
  String get showWords => '显示单词';

  @override
  String get iWroteThemDown => '我已抄写';

  @override
  String get accessibilityReadsWordPositionsOnlyNever =>
      '读屏功能只读出单词的位置，绝不会读出单词。';

  @override
  String get writeAll24WordsOnPaper => '请按顺序将全部 24 个单词抄写在纸上。';

  @override
  String get system => '跟随系统';

  @override
  String get light => '浅色';

  @override
  String get dark => '深色';

  @override
  String get vaultCreated => '已创建保险库';

  @override
  String get vaultRestored => '已恢复保险库';

  @override
  String get signedRequest => '已为请求签名';

  @override
  String get networkDetected => '检测到网络';

  @override
  String get onlineWarningIgnored => '已忽略在线警告';

  @override
  String get securitySettingsChanged => '安全设置已更改';

  @override
  String get recoveryPhraseViewed => '已查看助记词';

  @override
  String get wrongPinOrPasswordEntered => '输入了错误的 PIN 码或密码';

  @override
  String get immediately => '立即';

  @override
  String get after30Seconds => '30 秒后';

  @override
  String get after1Minute => '1 分钟后';

  @override
  String get autoLock => '自动锁定';

  @override
  String get chooseWhenThisVaultLocksAfter => '选择离开应用后何时锁定此保险库。';

  @override
  String get selected => '已选择';

  @override
  String get lockingThisPhoneAlwaysLocksVizor =>
      '锁定这部手机时，Vizor Vault 始终会立即锁定。离开应用后，已输入的机密内容会立即清除。';

  @override
  String get couldntReadAutoLockCheckThe => '未能读取自动锁定设置。请重新检查设置。';

  @override
  String get couldntConfirmTheChangeCheckThe => '未能确认更改。请重新检查设置。';

  @override
  String get thisPhoneIsNotOffline => '这部手机未离线';

  @override
  String get notConnected => '未连接';

  @override
  String get connectionSettingsChecked => '已检查连接设置';

  @override
  String get checkThisPhone => '检查这部手机';

  @override
  String get checkTheItemsBelowOnThis => '请在这部手机上检查以下项目。';

  @override
  String get securityLog => '安全记录';

  @override
  String get localEventsOnlyNoAmountsOr => '仅记录本机事件。不会保存金额或地址。';

  @override
  String get loadingEvents => '正在加载记录…';

  @override
  String get noEventsYet => '暂无记录。';

  @override
  String get recentEventsForThisVault => '此保险库的近期记录。';

  @override
  String get today => '今天';

  @override
  String get yesterday => '昨天';

  @override
  String get checkingSetting => '正在检查设置…';

  @override
  String get couldntConfirmUsingVaultForNow => '未能确认设置。暂时使用 Vizor Vault 键盘。';

  @override
  String get couldntTurnOffTheVaultKeyboard => '未能关闭 Vizor Vault 键盘。';

  @override
  String get couldntTurnOnTheVaultKeyboard => '未能开启 Vizor Vault 键盘。';

  @override
  String get addAnotherVault => '添加另一个保险库';

  @override
  String get security => '安全';

  @override
  String get unlockMethod => '解锁方式';

  @override
  String get askBeforeSigning => '签名前验证';

  @override
  String get offlineCheck => '离线检查';

  @override
  String get offline => '离线';

  @override
  String get checkSetting => '需检查设置';

  @override
  String get display => '显示';

  @override
  String get theme => '主题';

  @override
  String get experimental => '实验功能';

  @override
  String get theNetworkCouldNotBeChanged => '未能更改网络。请重试。';

  @override
  String get about => '关于';

  @override
  String get aboutAndUpdateGuide => '关于与更新指南';

  @override
  String get privacyPolicy => '隐私政策';

  @override
  String get scanWithAnotherDeviceToRead => '请用另一台设备扫描，以阅读隐私政策。';

  @override
  String get privacyPolicyQrCode => '隐私政策二维码';

  @override
  String get notAvailableInThisVault => '此选项不可用';

  @override
  String get thisPassphraseAccountWillLockYou => '此密码短语账户将被锁定。你可以随时再次解锁。';

  @override
  String get returnAction => '返回';

  @override
  String get appliesToThisAppOnThis => '适用于此设备上的此应用。';

  @override
  String get onThisDevice => '在此设备上';

  @override
  String get couldntConfirmShufflingForNow => '未能确认设置。暂时打乱键盘。';

  @override
  String get couldntTurnOffPinShuffle => '未能关闭 PIN 码键盘乱序。';

  @override
  String get couldntTurnOnPinShuffle => '未能开启 PIN 码键盘乱序。';

  @override
  String get shuffleDigitsForEachPinEntry => '所有保险库每次输入 PIN 码时都会打乱数字。';

  @override
  String get thisVault => '此保险库';

  @override
  String get changePassword => '更改密码';

  @override
  String get changePin => '更改 PIN 码';

  @override
  String get extraSecurity => '额外保护';

  @override
  String get anExtraCheckAfterYourPin => '输入 PIN 码或密码后，再验证一次。';

  @override
  String get vizorVaultAsksForThisEvery => 'Vizor Vault 每次签名时都会要求此验证。';

  @override
  String get bothChecksEveryTime => '每次都需完成两项验证。';

  @override
  String get turnOnInUnlockMethod => '在“解锁方式”中开启';

  @override
  String get theSameCheckProtectsYourAccount => '查看账户二维码时也需要同样的验证。';

  @override
  String get save => '保存';

  @override
  String get shufflePinKeypad => '打乱 PIN 码键盘';

  @override
  String get forAllVaultsOnThisDevice => '适用于此设备上的所有保险库。';

  @override
  String get digitsMoveBeforeEachPinEntry =>
      '每次输入 PIN 码前，数字位置都会变化。适用于此设备上的所有保险库。';

  @override
  String get couldntLoadThePinKeypadSetting => '未能加载 PIN 码键盘设置。';

  @override
  String get couldntSaveThePinKeypadSetting => '未能保存 PIN 码键盘设置。请重试。';

  @override
  String get vaultKeyboard => 'Vizor Vault 键盘';

  @override
  String get passwordsPassphrasesAndRecoveryPhrases => '用于输入密码、密码短语和助记词';

  @override
  String get addMoreVaults => '添加保险库';

  @override
  String get connectUpTo5Vaults => '最多可连接 5 个保险库';

  @override
  String get eachVaultCanConnectToA => '每个保险库都可以连接各自的 Vizor Wallet。';

  @override
  String get aUniquePinOrPassword => '每个保险库使用不同的 PIN 码或密码';

  @override
  String get enterAVaultsPinOrPassword => '输入某个保险库的 PIN 码或密码，即可打开该保险库。';

  @override
  String get twoPhonesOneWallet => '两部手机，\n配合使用';

  @override
  String get onYour2ndPhoneVizorWallet => '在另一部手机上，用 Vizor Wallet 查看余额并发送交易。';

  @override
  String get onThisPhoneVizorVaultKeeps =>
      '这部手机上的 Vizor Vault 保管助记词并负责签名。没有它的签名，Vizor Wallet 无法动用资金。';

  @override
  String get thisPhoneStaysOfflineNothingPasses =>
      '这部手机始终保持离线。两部手机之间只通过二维码传递信息。';

  @override
  String get continueEnteringYourSecretPassphrase => '请继续输入助记词。';

  @override
  String get chooseAMatchingWordOrKeep => '请选择匹配的单词，或继续输入。';

  @override
  String get word24AcceptedAll24Words => '第 24 个单词已输入。24 个单词已全部输入。';

  @override
  String get theseWordsDontFormAValid => '这些单词不能组成有效的助记词。';

  @override
  String get theseWordsDontWork => '无法用这些单词恢复';

  @override
  String get aWordMayBeWrongOr => '可能有单词输错或顺序不对。请重新输入全部 24 个单词。';

  @override
  String get startOver => '重新开始';

  @override
  String get enterYourSecretPassphrase => '输入助记词';

  @override
  String get enterYour24WordsInOrder => '请按顺序输入 24 个单词。';

  @override
  String get recoveryWordInput => '助记词单词输入框';

  @override
  String get all24WordsEntered => '24 个单词已全部输入。';

  @override
  String get viewEnteredWords => '查看已输入的单词';

  @override
  String get viewEntered => '查看已输入';

  @override
  String get previousWord => '上一个单词';

  @override
  String get checkYourPaper => '请检查纸上的记录';

  @override
  String get threeChoicesWereWrongVizorVault =>
      '已选错 3 次。Vizor Vault 会再次显示 24 个单词，然后从第 1 个单词重新开始。';

  @override
  String get showMyWords => '再次显示单词';

  @override
  String get backupConfirmed => '备份已确认';

  @override
  String get protectYourVaultOnThisDevice =>
      '将保险库保存到此设备即可完成初始设置。请将写在纸上的备份存放在安全的地方。';

  @override
  String get howDoYouWantToUnlock => '选择 Vizor Vault 的解锁方式';

  @override
  String get sixDigitPin => '6 位 PIN 码';

  @override
  String get fastToEnter1PinPer => '输入快捷 · 每个保险库一个 PIN 码';

  @override
  String get password => '密码';

  @override
  String get lettersNumbersAndSymbols => '包含英文字母、数字和符号。';

  @override
  String get setUpAStrongFingerprintOr => '请先在这部手机上设置高安全级别的指纹或人脸识别。';

  @override
  String get biometricsAreTemporarilyLocked => '生物识别已暂时锁定。';

  @override
  String get couldntLoadThePinKeypadSettingTryAgain => '未能加载 PIN 码键盘设置。请重试';

  @override
  String get youCanTurnThisOnLater => '你可以稍后在“设置”›“解锁方式”中开启。';

  @override
  String get prepareThisPhone => '准备这部手机';

  @override
  String get vizorVaultKeepsYourKeysOn => 'Vizor Vault 将密钥保存在一部保持离线的手机上。';

  @override
  String get screenshotsAreOffInVizorVault => 'Vizor Vault 中已禁用截屏。';

  @override
  String get checkingThisPhone => '正在检查这部手机…';

  @override
  String get protectionCouldNotBeConfirmed => '未能确认这部手机的保护功能';

  @override
  String get turnOffActiveConnectionsFirst => '请先关闭已开启的连接';

  @override
  String get thisPhoneIsReadyForVizor => '这部手机可以使用 Vizor Vault 了';

  @override
  String setAPasscodeInSettingsBefore(String os) {
    return '在这部手机保存密钥前，请先在“设置”中设置锁屏密码。';
  }

  @override
  String get swipeDownFromTheTopRight =>
      '从屏幕右上角向下轻扫，打开飞行模式并关闭蓝牙。定位服务位于“设置”›“隐私与安全性”。';

  @override
  String get swipeDownFromTheTopOf => '从屏幕顶部向下滑动，打开飞行模式，并关闭蓝牙和位置信息。';

  @override
  String get continueAnyway => '仍要继续';

  @override
  String get setupNeedsAttention => '请检查初始设置';

  @override
  String get setUpNewVault => '创建新保险库';

  @override
  String get restoreFromSecretPassphrase => '用助记词恢复';

  @override
  String get setupIsStillClosingIfThis => '上一次初始设置仍在关闭。如果一直停在这里，请关闭应用后重新打开。';

  @override
  String get closeEnteredWords => '关闭已输入的单词';

  @override
  String get enteredWords => '已输入的单词';

  @override
  String get saveVault => '保存保险库';

  @override
  String get protectingYourVault => '正在保存保险库';

  @override
  String get saving => '正在保存…';

  @override
  String get restoring => '正在恢复…';

  @override
  String airplaneModeFact(String os) {
    return '飞行模式';
  }

  @override
  String get active => '已开启';

  @override
  String airplaneOff(String os) {
    return '飞行模式关闭';
  }

  @override
  String get disconnectFromAllNetworks => '断开所有网络';

  @override
  String get networkAndBluetooth => '网络和蓝牙';

  @override
  String get turnOffLocationServicesAndBluetooth => '关闭定位服务和蓝牙';

  @override
  String get youConfirmed => '你已确认';

  @override
  String turnOnAirplaneModeTask(String os) {
    return '打开飞行模式';
  }

  @override
  String phonePasscodeIsSet(String os) {
    return '已设置手机锁屏密码';
  }

  @override
  String get networkConnectionChecked => '已检查网络连接';

  @override
  String airplaneModeIsOn(String os) {
    return '飞行模式已开启';
  }

  @override
  String get wiFiIsOff => 'Wi-Fi 已关闭';

  @override
  String get bluetoothIsOff => '蓝牙已关闭';

  @override
  String get locationServicesOffFact => '定位服务已关闭';

  @override
  String get systemIsUpToDate => '系统已是最新版本';

  @override
  String get penAndPaperAreReady => '纸和笔已备好';

  @override
  String get toThisVault => '发送至此保险库';

  @override
  String get toOtherRecipients => '发送至其他收款方';

  @override
  String get totalFees => '手续费总计';

  @override
  String get txFee => '交易手续费';

  @override
  String get totalLeaving => '转出总额';

  @override
  String get sentSeparatelyOneCanSucceedWhile => '分别发送。其中一笔可能成功，而另一笔失败。';

  @override
  String get backToSummary => '返回摘要';

  @override
  String get pools => '资金池';

  @override
  String get staysShielded => '保持隐私';

  @override
  String get shielding => '隐私转换';

  @override
  String get shieldedValueIncrease => '隐私资金增加额';

  @override
  String get backToReview => '返回核对';

  @override
  String get toALaterTransaction => '发送至后续交易';

  @override
  String get stageAndPart => '阶段与部分';

  @override
  String get refundAddress => '退款地址';

  @override
  String get fromLabel => '来源';

  @override
  String get spentFromAnEarlierTransaction => '来自先前的交易';

  @override
  String get moves => '转移';

  @override
  String get staysIn => '保留于';

  @override
  String get signVote => '为投票签名';

  @override
  String get shieldFunds => '将资金转为隐私余额';

  @override
  String get moveToIronwood => '转移到 Ironwood';

  @override
  String get moveSaplingFunds => '转移 Sapling 资金';

  @override
  String get votingKeyFromVizorWallet => '来自 Vizor Wallet 的投票密钥';

  @override
  String get vaultFunds => '保险库资金';

  @override
  String get transparentYoursStacked => '公开\n（我的）';

  @override
  String get migration => '迁移';

  @override
  String get passphrase => '密码短语';

  @override
  String get confirmPassphrase => '再次输入密码短语';

  @override
  String get thisPassphraseIsTooLongEnter => '此密码短语过长。请输入更短的密码短语。';

  @override
  String get theEntriesDoNotMatchEnter => '两次输入的密码短语不一致。请重新输入。';

  @override
  String get thisPassphraseCannotBeUsedEnter => '无法使用此密码短语。请重新输入。';

  @override
  String get notSavedOnThisPhoneSpaces => '不会保存在这部手机上。请注意空格和大小写，输错会打开另一个空账户。';

  @override
  String get leavingTheAppOrOpeningSystem =>
      '离开应用或打开系统控制界面时，此账户会锁定并返回主账户。自动锁定时间仍然适用，最长 15 秒。';

  @override
  String get thePassphraseHasASpaceAt => '密码短语的开头或结尾有空格，或有两个连续空格。空格也是密码短语的一部分。';

  @override
  String get unlocking => '正在解锁…';

  @override
  String get unlock => '解锁';

  @override
  String get enterAVaultsPin => '请输入保险库 PIN 码';

  @override
  String get useAPassword => '改用密码';

  @override
  String get thisNameIsTooLongTry => '名称过长。请使用更短的名称。';

  @override
  String get chooseADifferentVaultName => '请选择其他保险库名称。';

  @override
  String get nameOrPictureCouldNotBe => '未能保存名称或图片。';

  @override
  String get nameAndPicture => '名称和图片';

  @override
  String get vaultName => '保险库名称';

  @override
  String get picture => '图片';

  @override
  String get toSign => '为交易签名';

  @override
  String get setAPassword => '设置密码';

  @override
  String get setAPin => '设置 PIN 码';

  @override
  String get confirmPassword => '再次输入密码';

  @override
  String get confirmPin => '再次输入 PIN 码';

  @override
  String get enter6DigitsForThisVault => '请输入用于此保险库的 6 位数字。';

  @override
  String get enterTheSame6DigitsAgain => '请再次输入相同的 6 位数字。';

  @override
  String get enterTheSamePasswordAgain => '请再次输入相同的密码。';

  @override
  String get toChangeThisVaultsUnlockMethod => '用于更改此保险库的解锁方式。';

  @override
  String get toChangeHowThisVaultUnlocks => '用于更改此保险库的解锁方式。';

  @override
  String get enterAVaultsPassword => '请输入保险库密码';

  @override
  String get authenticationWasCancelledTryAgain => '验证已取消。请重试。';

  @override
  String get faceIdIsUnavailableCheckAccess =>
      '面容 ID 不可用。请在“设置”中检查 Vizor Vault 的访问权限，然后重试。';

  @override
  String get touchIdIsUnavailableCheckAccess =>
      '触控 ID 不可用。请在“设置”中检查 Vizor Vault 的访问权限，然后重试。';

  @override
  String get biometricsAreUnavailableCheckAccessFor =>
      '生物识别不可用。请在“设置”中检查 Vizor Vault 的访问权限，然后重试。';

  @override
  String biometricsAreLockedForNowUnlock(String os) {
    return '生物识别已暂时锁定。请用手机锁屏密码解锁设备，然后重试。';
  }

  @override
  String get thatPasswordDidntOpenAVault => '输入的密码未能打开保险库。';

  @override
  String get thatPinDidntOpenAVault => '输入的 PIN 码未能打开保险库。';

  @override
  String get passwordsDidntMatchTryAgain => '两次输入的密码不一致。请重试。';

  @override
  String get pinsDidntMatchTryAgain => '两次输入的 PIN 码不一致。请重试。';

  @override
  String get anotherVaultUsesThisPasswordChoose => '其他保险库正在使用此密码。请设置不同的密码。';

  @override
  String get anotherVaultUsesThisPinChoose => '其他保险库正在使用此 PIN 码。请设置不同的 PIN 码。';

  @override
  String get toSignTheVote => '为投票签名';

  @override
  String get toSignThisRequest => '为此请求签名';

  @override
  String get useA6DigitPin => '改用 6 位 PIN 码';

  @override
  String get passwordLengthRule => '8–64 个字符';

  @override
  String get englishLettersNumbersAndSymbols => '包含英文字母、数字和符号';

  @override
  String get bothEntriesMatch => '两次输入一致';

  @override
  String get enterItAgain => '再次输入';

  @override
  String get pinKeypadDigitsShuffled => 'PIN 码键盘，数字已打乱。';

  @override
  String get keypadShuffleIsUnavailableUsingThe => '键盘乱序不可用。使用标准布局。';

  @override
  String get delete => '删除';

  @override
  String get useSystemKeyboardForThisEntry => '此次输入使用系统键盘。会清除当前单词。';

  @override
  String get useSystemKeyboardForThisEntryClearsWhatYou =>
      '此次输入使用系统键盘。会清除已输入的内容。';

  @override
  String get systemKeyboard => '系统键盘';

  @override
  String get systemKeyboardShort => '系统';

  @override
  String get hideKeyboard => '隐藏键盘';

  @override
  String get space => '空格';

  @override
  String get exclamationMark => '感叹号';

  @override
  String get doubleQuote => '双引号';

  @override
  String get numberSign => '井号';

  @override
  String get dollarSign => '美元符号';

  @override
  String get percent => '百分号';

  @override
  String get ampersand => '和号';

  @override
  String get apostrophe => '撇号';

  @override
  String get leftParenthesis => '左圆括号';

  @override
  String get rightParenthesis => '右圆括号';

  @override
  String get asterisk => '星号';

  @override
  String get plus => '加号';

  @override
  String get comma => '逗号';

  @override
  String get hyphen => '连字符';

  @override
  String get period => '句点';

  @override
  String get slash => '斜杠';

  @override
  String get colon => '冒号';

  @override
  String get semicolon => '分号';

  @override
  String get lessThan => '小于号';

  @override
  String get equals => '等号';

  @override
  String get greaterThan => '大于号';

  @override
  String get questionMark => '问号';

  @override
  String get atSign => 'at 符号';

  @override
  String get leftBracket => '左方括号';

  @override
  String get backslash => '反斜杠';

  @override
  String get rightBracket => '右方括号';

  @override
  String get caret => '脱字符';

  @override
  String get underscore => '下划线';

  @override
  String get backtick => '反引号';

  @override
  String get leftBrace => '左花括号';

  @override
  String get verticalBar => '竖线';

  @override
  String get rightBrace => '右花括号';

  @override
  String get tilde => '波浪号';

  @override
  String get aZOnlyBip39 => '仅 a–z · BIP-39';

  @override
  String get shift => 'Shift';

  @override
  String get returnToLetters => '返回字母';

  @override
  String get letters => '字母';

  @override
  String get numbersAndSymbols => '数字和符号';

  @override
  String get moreSymbols => '更多符号';

  @override
  String biometricPolicyChanged(String name) {
    return '这部手机上的生物识别信息已变化（$name）。你可以在“设置”›“解锁方式”中重新开启。';
  }

  @override
  String get unsupportedSigningRequest =>
      'Vizor Vault 无法读取此签名请求。请返回 Vizor Wallet，创建新的请求。';

  @override
  String addressTooLongWrongNetwork(String network) {
    return '此地址适用于$network，且过长，无法核对。请使用 Vizor Wallet 中与此保险库网络相同且较短的收款地址。';
  }

  @override
  String profileAvatar(String id) {
    return '头像 $id';
  }

  @override
  String shieldedReceiveWallet(String name) {
    return '$name · 隐私';
  }

  @override
  String postQuantumReceiveWallet(String name) {
    return '$name · 公开';
  }

  @override
  String approvingAction(String action, String amount) {
    return '正在为$action签名：$amount';
  }

  @override
  String approvingPayment(int count, String amount) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '正在为向 $count 位收款方发送 $amount 的交易签名',
      one: '正在为向上方地址发送 $amount 的交易签名',
    );
    return '$_temp0';
  }

  @override
  String approvingTransactions(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '正在为 $count 笔交易签名',
    );
    return '$_temp0';
  }

  @override
  String get votingPowerVerb => '委托投票权';

  @override
  String get shieldVerb => '隐私转换';

  @override
  String get moveFundsVerb => '资金转移';

  @override
  String sendAmountVerb(String amount) {
    return '发送 $amount 的交易';
  }

  @override
  String protectAmountVerb(String amount) {
    return '将 $amount 转为隐私余额的交易';
  }

  @override
  String moveAmountVerb(String amount) {
    return '转移 $amount 的交易';
  }

  @override
  String delegateAmountVerb(String amount) {
    return '委托 $amount 投票权';
  }

  @override
  String slideTo(String action) {
    return '为$action签名';
  }

  @override
  String get crossPoolDisclosure => '任何人都能看到在资金池之间转移的金额。';

  @override
  String transparentDisclosure(int count, String moves) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '任何人都能看到此保险库和 $count 位收款方的公开地址及金额，以及在资金池之间转移的金额。',
      zero: '任何人都能看到公开地址及其金额，以及在资金池之间转移的金额。',
    );
    String _temp1 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '任何人都能看到此保险库和 $count 位收款方的公开地址及金额。',
      zero: '任何人都能看到公开地址及其金额。',
    );
    String _temp2 = intl.Intl.selectLogic(moves, {
      'yes': '$_temp0',
      'other': '$_temp1',
    });
    return '$_temp2';
  }

  @override
  String recipientDisclosure(int count, String scope, String moves) {
    String _temp0 = intl.Intl.selectLogic(scope, {
      'some': '任何人都能看到 1 位收款方的地址和金额，以及在资金池之间转移的金额。',
      'other': '任何人都能看到收款地址和金额，以及在资金池之间转移的金额。',
    });
    String _temp1 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '任何人都能看到 $count 位收款方的地址和金额，以及在资金池之间转移的金额。',
      one: '$_temp0',
    );
    String _temp2 = intl.Intl.selectLogic(scope, {
      'some': '任何人都能看到 1 位收款方的地址和金额。',
      'other': '任何人都能看到收款地址和金额。',
    });
    String _temp3 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '任何人都能看到 $count 位收款方的地址和金额。',
      one: '$_temp2',
    );
    String _temp4 = intl.Intl.selectLogic(moves, {
      'yes': '$_temp1',
      'other': '$_temp3',
    });
    return '$_temp4';
  }

  @override
  String get onlineIgnored => '在线 · 已忽略';

  @override
  String intentTo(String type) {
    return '发送至 · $type';
  }

  @override
  String intentMemo(int index) {
    return '备注 $index';
  }

  @override
  String toRecipientCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '发送至 $count 位收款方',
    );
    return '$_temp0';
  }

  @override
  String accountNumber(String number) {
    return '账户 $number';
  }

  @override
  String addressShieldedOwnershipUnconfirmedBody(String account) {
    return '这部手机未能确认此隐私地址属于“$account”。此项核对不会验证一次性地址。如果你认为它应是“$account”的地址，请检查 Vizor Wallet 中选择的账户。';
  }

  @override
  String addressMixedMismatchBody(String account) {
    return '此地址的一部分不属于“$account”。使用前，请在 Vizor Wallet 中检查账户。';
  }

  @override
  String shieldedOption(String state) {
    return '隐私地址 — $state';
  }

  @override
  String publicOption(String state) {
    return '公开地址 — $state';
  }

  @override
  String removeWalletDescription(String name) {
    return '将从这部手机移除保险库“$name”。请保管好它的助记词，以便日后恢复。';
  }

  @override
  String qrFrameSemantics(String label, int index, int count) {
    return '$label，第 $index 个，共 $count 个。请用 Vizor Wallet 扫描。';
  }

  @override
  String qrPart(int index, int count) {
    return '$index / $count';
  }

  @override
  String batchNoExpiry(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 笔交易无期限',
    );
    return '$_temp0';
  }

  @override
  String recipientsCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 位收款方',
    );
    return '$_temp0';
  }

  @override
  String transactionCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 笔交易',
    );
    return '$_temp0';
  }

  @override
  String fullAddress(String address) {
    return '完整地址，$address';
  }

  @override
  String addressBelongsTo(String account) {
    return '此地址属于“$account”';
  }

  @override
  String fromTransaction(int index) {
    return '来自第 $index 笔交易';
  }

  @override
  String outputOrdinal(int index) {
    return '输出 $index';
  }

  @override
  String inputOrdinal(int index) {
    return '输入 $index';
  }

  @override
  String delegationRecipientSemantics(String address) {
    return '受托方，$address';
  }

  @override
  String stageAndPartValue(int stage, int part) {
    return '第 $stage 阶段 · 第 $part 部分';
  }

  @override
  String receivingRequest(int percent) {
    return '正在读取请求 · $percent%';
  }

  @override
  String responseBoundary(String value) {
    return '响应边界：$value';
  }

  @override
  String signingPhase(String value) {
    return '签名阶段：$value';
  }

  @override
  String failureReason(String value) {
    return '失败原因：$value';
  }

  @override
  String keychainStatus(int value) {
    return '钥匙串 OSStatus：$value';
  }

  @override
  String nativeStatus(int value) {
    return '原生状态：$value';
  }

  @override
  String keystoreStatus(int value) {
    return '密钥库状态：$value';
  }

  @override
  String wrongNetworkRefusal(
    String requestNetwork,
    String walletName,
    String walletNetwork,
  ) {
    return '此请求适用于 Zcash $requestNetwork。保险库“$walletName”使用的是 Zcash $walletNetwork。';
  }

  @override
  String wrongNetworkRefusalThisVault(
    String requestNetwork,
    String walletNetwork,
  ) {
    return '此请求适用于 Zcash $requestNetwork。此保险库使用的是 Zcash $walletNetwork。';
  }

  @override
  String get mainnetWord => '主网';

  @override
  String get testnetWord => '测试网';

  @override
  String get upgradeExpiryRefusalDetail =>
      '此请求会在所需的 Zcash 网络升级开始前到期。请返回 Vizor Wallet，创建新的请求。';

  @override
  String transactionOf(int index, int count) {
    return '第 $index 笔交易，共 $count 笔';
  }

  @override
  String vaultInspectionDiagnostic(String phase, String reason) {
    return '保险库检查诊断：$phase / $reason';
  }

  @override
  String storageInspectionDiagnostic(String phase, String reason) {
    return '存储检查诊断：$phase / $reason';
  }

  @override
  String supportCodeValue(String value) {
    return '代码：$value';
  }

  @override
  String supportVersion(String value) {
    return '版本：$value';
  }

  @override
  String supportNetwork(String value) {
    return '网络：$value';
  }

  @override
  String removalPhase(String value) {
    return '移除阶段：$value';
  }

  @override
  String biometricUnavailable(String name) {
    return 'Vizor Vault 目前无法使用$name。';
  }

  @override
  String diagnostic(String phase, String reason) {
    return '诊断：$phase / $reason';
  }

  @override
  String revealField(String label) {
    return '显示$label';
  }

  @override
  String concealField(String label) {
    return '隐藏$label';
  }

  @override
  String wordPlaceholder(int index) {
    return '第 $index 个单词';
  }

  @override
  String stepOf(int index, int count) {
    return '第 $index 步，共 $count 步';
  }

  @override
  String stepOfNamed(int index, int count, String label) {
    return '第 $index 步，共 $count 步：$label';
  }

  @override
  String stepOfThree(int index) {
    return '第 $index 步，共 3 步。';
  }

  @override
  String stepNumber(int index) {
    return '第 $index 步';
  }

  @override
  String vaultIdSpoken(String id) {
    return '保险库 ID $id';
  }

  @override
  String opensSettings(String label, String value) {
    return '$label，$value，打开设置';
  }

  @override
  String labelValue(String label, String value) {
    return '$label，$value';
  }

  @override
  String quizTries(int count, String shown) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '剩余机会：$shown 次',
    );
    return '$_temp0';
  }

  @override
  String selectWordNumber(String number) {
    return '选择第 $number 个单词';
  }

  @override
  String resumedQuizAnnouncement(String heading, String tries) {
    return '$heading。$tries。';
  }

  @override
  String optionNumber(int index) {
    return '选项 $index';
  }

  @override
  String labelUnavailable(String label) {
    return '$label，不可用';
  }

  @override
  String wordNumber(int index) {
    return '第 $index 个单词';
  }

  @override
  String wordOf24(int index) {
    return '第 $index 个单词，共 24 个';
  }

  @override
  String wordAccepted(int index) {
    return '第 $index 个单词已输入。';
  }

  @override
  String wordSuggestion(int index) {
    return '候选单词 $index';
  }

  @override
  String recoveryWordNumber(int index) {
    return '助记词第 $index 个单词';
  }

  @override
  String wordsEntered(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已输入 $count 个单词，共 24 个',
    );
    return '$_temp0';
  }

  @override
  String repeatedTimes(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: ' · $count 次',
    );
    return '$_temp0';
  }

  @override
  String get repeatedTimesCapped => ' · 超过 255 次';

  @override
  String logDate(String month, int day) {
    String _temp0 = intl.Intl.selectLogic(month, {
      'm1': '1',
      'm2': '2',
      'm3': '3',
      'm4': '4',
      'm5': '5',
      'm6': '6',
      'm7': '7',
      'm8': '8',
      'm9': '9',
      'm10': '10',
      'm11': '11',
      'other': '12',
    });
    return '$_temp0 月 $day 日';
  }

  @override
  String vaultCountOfFive(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count / 5',
    );
    return '$_temp0';
  }

  @override
  String get fiveOfFiveVaults => '已有 5 个保险库，达到上限';

  @override
  String returnToVault(String name) {
    return '返回保险库“$name”？';
  }

  @override
  String get returnToBaseVault => '返回保险库？';

  @override
  String signingDefaultDetail(String name) {
    return '默认方式。无需$name。';
  }

  @override
  String pinThenBiometric(String name) {
    return '先输入 PIN 码，再使用$name';
  }

  @override
  String passwordThenBiometric(String name) {
    return '先输入密码，再使用$name';
  }

  @override
  String biometricOffForVault(String name) {
    return '此保险库未开启$name。';
  }

  @override
  String get wrongPinDelaysOnly => 'PIN 码输错只会延长等待时间。Vizor Vault 绝不会自行清除数据。';

  @override
  String get wrongPasswordDelaysOnly => '密码输错只会延长等待时间。Vizor Vault 绝不会自行清除数据。';

  @override
  String biometricNotSetUp(String name) {
    return '此设备尚未设置$name。';
  }

  @override
  String biometricLocked(String name) {
    return '已暂时锁定$name。';
  }

  @override
  String useBiometricAfterCredential(String name) {
    return '输入 PIN 码或密码后使用$name';
  }

  @override
  String reviewTransactionCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '核对 $count 笔交易',
    );
    return '$_temp0';
  }

  @override
  String ownedOutputs(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 个自有输出',
    );
    return '$_temp0';
  }

  @override
  String transactionToThisVault(int index) {
    return '第 $index 笔交易 · 发送至此保险库';
  }

  @override
  String transactionNumber(int index) {
    return '第 $index 笔交易';
  }

  @override
  String feeDestinationOwned(String fee, String destination, int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '手续费 $fee · $destination · $count 笔发送至此保险库',
    );
    return '$_temp0';
  }

  @override
  String feeDestination(String fee, String destination) {
    return '手续费 $fee · $destination';
  }

  @override
  String recipientNumber(int index) {
    return '第 $index 位收款方';
  }

  @override
  String recipientOf(int index, int count) {
    return '第 $index 位收款方，共 $count 位';
  }

  @override
  String paymentOf(int index, int count) {
    return '第 $index 笔付款，共 $count 笔';
  }

  @override
  String inSeparateTransactions(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '分为 $count 笔交易',
    );
    return '$_temp0';
  }

  @override
  String toRecipientsCaption(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '发送至 $count 位收款方',
    );
    return '$_temp0';
  }

  @override
  String paymentCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 笔付款',
    );
    return '$_temp0';
  }

  @override
  String inputsFrom(String source) {
    return '输入 · $source';
  }

  @override
  String noteCount(int count, String pool) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 个票据 · $pool',
    );
    return '$_temp0';
  }

  @override
  String toAddress(String address) {
    return '发送至 $address';
  }

  @override
  String poolsSemantics(String direction, String label) {
    return '$direction资金池，$label。显示各资金池金额';
  }

  @override
  String transferFundsPayment(int index) {
    return '转账的第 $index 个输出用于支付此付款。';
  }

  @override
  String notesInOneTransaction(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '1 笔交易包含 $count 个票据',
    );
    return '$_temp0';
  }

  @override
  String fromVault(String name) {
    return '来自保险库“$name”';
  }

  @override
  String transparentYoursAddress(String address) {
    return '公开，我的，$address';
  }

  @override
  String flowFromTo(String from, String to) {
    return '从 $from 到 $to';
  }

  @override
  String pictureNumber(int index) {
    return '图片 $index';
  }

  @override
  String get enterCurrentPin => '请输入当前 PIN 码';

  @override
  String get enterCurrentPassword => '请输入当前密码';

  @override
  String get enterThisVaultsPin => '请输入此保险库的 PIN 码';

  @override
  String get enterThisVaultsPassword => '请输入此保险库的密码';

  @override
  String get enterYourPin => '请输入 PIN 码';

  @override
  String get enterYourPassword => '请输入密码';

  @override
  String removesVault(String name) {
    return '将从这部手机移除保险库“$name”。';
  }

  @override
  String get removesThisVault => '将从这部手机移除此保险库。';

  @override
  String showAccountQrFor(String name) {
    return '用于显示保险库“$name”的账户二维码。';
  }

  @override
  String get showAccountQrForThisVault => '用于显示此保险库的账户二维码。';

  @override
  String turnOnTestnetFor(String name) {
    return '用于为保险库“$name”开启测试网。';
  }

  @override
  String get turnOnTestnetForThisVault => '用于为此保险库开启测试网。';

  @override
  String tryAgainIn(String time) {
    return '请在 $time 后重试';
  }

  @override
  String toSignAmount(String amount) {
    return '为 $amount 的交易签名';
  }

  @override
  String ruleMet(String rule) {
    return '$rule，已满足';
  }

  @override
  String ruleNotMet(String rule) {
    return '$rule，未满足';
  }

  @override
  String digitsEntered(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已输入 $count 位，共 6 位',
    );
    return '$_temp0';
  }

  @override
  String capitalLetter(String letter) {
    return '大写 $letter';
  }

  @override
  String lowercaseLetter(String letter) {
    return '小写 $letter';
  }

  @override
  String get fingerprint => '指纹';

  @override
  String get biometrics => '生物识别';

  @override
  String get faceId => '面容 ID';

  @override
  String get touchId => '触控 ID';

  @override
  String get opticId => 'Optic ID';

  @override
  String get pin => 'PIN 码';

  @override
  String get language => '语言';

  @override
  String get languageSystem => '跟随设备设置';

  @override
  String get languageScope => '适用于此设备上的所有保险库。';

  @override
  String get languageOpenPicker => '更改语言';
}
