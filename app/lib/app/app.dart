import '../features/settings/state/pin_shuffle_controller.dart';
import '../features/home/widgets/padlock_preload.dart';
import '../features/settings/native/app_appearance_client.dart';
import '../features/settings/native/app_language_client.dart';

import 'dart:async';

import '../core/wallet/wallet_display_lookup_client.dart';

import '../core/design/motion/vault_motion.dart';
import '../core/design/widgets/keyboard_toolbar.dart';
import '../core/design/widgets/vault_identity.dart';
import '../core/design/widgets/step_progress.dart';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kDebugMode;
import 'package:material_ui/material_ui.dart';

import '../core/copy/shell_copy.dart';
import '../core/design/theme/vault_icons.dart';
import '../core/design/widgets/vault_result.dart';
import '../core/design/widgets/task_components.dart';
import '../core/native/privacy_event_client.dart';
import '../core/native/credential_operation_client.dart';
import 'privacy_cover_controller.dart';
import 'app_privacy_host.dart';
import '../core/native/credential_operation_contract.dart';
import '../features/wallet/state/credential_route_controller.dart';
import '../features/wallet/widgets/credential_route_presenter.dart';
import '../features/wallet/widgets/vault_keyboard_presence.dart';
import '../features/account/native/account_client.dart';
import '../features/wallet/state/account_display_name_controller.dart';
import '../features/address_check/native/address_check_client.dart';
import '../features/scanning/native/camera_permission_client.dart';
import '../features/connectivity/native/connection_state_client.dart';
import '../features/setup/native/recovery_client.dart';
import '../features/wallet/native/retirement_client.dart';
import '../features/wallet/native/passphrase_client.dart';
import '../features/signing/native/signing_round_client.dart';
import '../features/scanning/native/unified_scan_client.dart';
import '../features/wallet/native/vault_client.dart';
import '../core/wallet/signer_network_client.dart';
import 'app_controller.dart';
import '../core/native/word_display_contract.dart';
import '../features/connectivity/state/connection_state_controller.dart';
import '../core/design/theme/app_theme.dart';
import 'product_shell.dart';
import '../features/scanning/widgets/qr_camera.dart';
import '../core/design/widgets/scroll_affordance.dart';
import 'vault_controller.dart';
import '../core/l10n/vault_l10n.dart';
import '../l10n/app_localizations.dart';

import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;

import 'debug/fixture_network.dart';

class VaultApp extends StatefulWidget {
  const VaultApp({
    super.key,
    required this.controller,
    this.cameraBuilder,
    this.vaultService,
    this.networkService,
    this.recoveryService,
    this.passphraseService,
    this.retirementService,
    this.accountService,
    this.accountDisplayNameStore,
    this.displayLookupClient,
    this.sharedSpendService,
    this.requestCameraService,
    this.addressService,
    this.addressCameraService,
    this.unifiedScanService,
    this.unifiedCameraService,
    this.connectionStateService,
    this.credentialClient,
    this.appearanceClient,
    this.languageClient,
    this.screenshotBlockedEvents,
    this.coverMarkReady,
  });

  final VaultController controller;

  final CameraBuilder? cameraBuilder;
  final VaultClient? vaultService;
  final SignerNetworkClient? networkService;
  final RecoveryClient? recoveryService;
  final PassphraseClient? passphraseService;
  final RetirementClient? retirementService;
  final AccountClient? accountService;
  final AccountDisplayNameClient? accountDisplayNameStore;
  final WalletDisplayLookupClient? displayLookupClient;

  final SigningRoundClient? sharedSpendService;
  final CameraPermissionClient? requestCameraService;
  final AddressCheckClient? addressService;
  final CameraPermissionClient? addressCameraService;
  final UnifiedScanClient? unifiedScanService;
  final CameraPermissionClient? unifiedCameraService;
  final ConnectionStateClient? connectionStateService;
  final CredentialOperationClient? credentialClient;
  final AppAppearanceClient? appearanceClient;
  final AppLanguageClient? languageClient;

  /// Defaults to the native iOS screenshot-shield event.
  final Stream<void>? screenshotBlockedEvents;

  /// Holds the first cover until Flutter can paint the same mark under it.
  final Future<void>? coverMarkReady;

  @override
  State<VaultApp> createState() => _VaultAppState();
}

class _VaultAppState extends State<VaultApp> with WidgetsBindingObserver {
  bool _holdingInitialFrame = true;
  late final CredentialOperationClient _secretClient;
  late final PrivacyCoverController _privacy;
  late final CredentialRouteController _credentials;
  int? _lastPrivacySelectionEpoch;
  int _presentationReadinessEpoch = 0;
  Completer<void>? _explicitLockFrame;
  final _navigatorKey = GlobalKey<NavigatorState>();
  StreamSubscription<void>? _screenshotsBlocked;
  bool _screenshotSheetOpen = false;
  late final StreamSubscription<void> _storageFull;
  bool _storageNoticePending = false;
  bool _storageNoticeScheduled = false;
  bool _storageSheetOpen = false;
  late final _connectionState = ConnectionStateController(
    widget.connectionStateService ?? const PlatformConnectionStateClient(),
  );
  late final AppController _appController = AppController(
    widget.controller,
    appearanceService: widget.appearanceClient,
    languageService: widget.languageClient,
    connections: _connectionState,
    vaultService: widget.vaultService,
    credentialOperations: _credentials,
    networkService: widget.networkService,
    recoveryService: widget.recoveryService,
    passphraseService: widget.passphraseService,
    retirementService: widget.retirementService,
    accountService: widget.accountService,
    accountDisplayNameStore: widget.accountDisplayNameStore,
    displayLookupClient: widget.displayLookupClient,
    sharedSpendService: widget.sharedSpendService,
    requestCameraService: widget.requestCameraService,
    addressService: widget.addressService,
    addressCameraService: widget.addressCameraService,
    unifiedScanService: widget.unifiedScanService,
    unifiedCameraService: widget.unifiedCameraService,
    waitForHiddenFrame: () => WidgetsBinding.instance.endOfFrame,
    prepareExplicitLock: _prepareExplicitLock,
    initialStage: AppStage.loading,
  );
  late final Listenable _startupListenable = Listenable.merge([
    _appController.appearance,
    _appController.language,
    _appController.pinShuffle,
  ]);
  late final Listenable _shellListenable = Listenable.merge([
    _appController,
    _credentials,
  ]);

  Future<bool> _prepareExplicitLock() async {
    final frame = Completer<void>();
    _explicitLockFrame = frame;
    try {
      await frame.future.timeout(const Duration(milliseconds: 100));
      return mounted &&
          _appController.preparingExplicitLock &&
          identical(_explicitLockFrame, frame);
    } catch (_) {
      return false;
    } finally {
      if (identical(_explicitLockFrame, frame)) {
        _explicitLockFrame = null;
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _secretClient =
        widget.credentialClient ?? PlatformCredentialOperationClient();
    _credentials = CredentialRouteController(
      _secretClient,
      vaultKeyboard: () => _appController.vaultKeyboard,
      contextFor: (flow) => _appController.credentialContext(flow),
      initiallyActive:
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
    );
    _credentials.addListener(_credentialChanged);
    _privacy = PrivacyCoverController(
      _secretClient,
      // Unsubmitted passphrase input survives only a transient open cover.
      // Base wallet lock, unsafe cover states, selection changes, and actual
      // backgrounding retire and clear the draft immediately.
      clearInput: () {
        _credentials.clearForPrivacy();
        final cover = _privacy.current;
        if (cover != null) {
          if (cover.state != PrivacyState.open ||
              (_lastPrivacySelectionEpoch != null &&
                  cover.selectionEpoch != _lastPrivacySelectionEpoch)) {
            _appController.passphraseAccounts.clearForPrivacy();
          }
          _lastPrivacySelectionEpoch = cover.selectionEpoch;
        }
      },
      released: () {
        _credentials.restoreAfterPrivacy();
        if (defaultTargetPlatform == TargetPlatform.android) {
          _appController.onAndroidPrivacyReleased();
        }
      },
    );
    _privacy.addListener(_privacyChanged);
    _storageFull = PlatformPrivacyEventClient.instance.storageFull.listen((_) {
      if (_storageSheetOpen) return;
      _storageNoticePending = true;
      _scheduleStorageNotice();
    });
    _screenshotsBlocked =
        (widget.screenshotBlockedEvents ??
                PlatformPrivacyEventClient.instance.screenshotsBlocked)
            .listen((_) => _showScreenshotBlocked());
    WidgetsBinding.instance.deferFirstFrame();
    _appController.addListener(_presentationChanged);
    _appController.language.addListener(_languageChanged);
    if (kDebugMode) bindFixtureNetwork(_appController);
    WidgetsBinding.instance.addObserver(this);
    _connectionState.onLifecycle(
      WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.detached,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _appController.onLifecycle(
          WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.detached,
        );
        _schedulePresentationReadiness();
      }
    });
  }

  /// Native kept the current flow; this only explains the blank image. It is a
  /// route above the current screen, so no flow, owner or deadline changes.
  /// Events during PIN/password entry or the privacy cover are dropped rather
  /// than replayed over the screen the person reaches afterward.
  bool get _effectiveCover => AppPrivacyHost.effectiveCover(
    nativeCovered: _privacy.covered,
    failure:
        _appController.privacyLockFailure ||
        _appController.failureRetryChecking ||
        _appController.failureRetryFailed,
    preparingExplicitLock:
        _appController.preparingExplicitLock &&
        !_credentials.hasOpaquePresentation,
  );

  void _showScreenshotBlocked() {
    if (_screenshotSheetOpen ||
        _storageSheetOpen ||
        _effectiveCover ||
        _credentials.hasOpaquePresentation) {
      return;
    }
    final context = _navigatorKey.currentState?.overlay?.context;
    if (context == null) return;
    _screenshotSheetOpen = true;
    unawaited(
      showVaultSheet<void>(
        context,
        builder: (context, onClose) => Semantics(
          key: const ValueKey('screenshot-blocked-sheet'),
          liveRegion: true,
          child: VaultResult(
            variant: VaultResultVariant.notice,
            title: ShellCopy.screenshotBlockedTitle,
            detail: ShellCopy.screenshotBlockedBody,
            noticeIcon: VaultIcons.screenshotOff,
            onClose: onClose,
          ),
        ),
      ).whenComplete(() {
        _screenshotSheetOpen = false;
        if (mounted) _scheduleStorageNotice();
      }),
    );
  }

  // A write may fail while a credential or the privacy cover owns the
  // screen. Wait for a public frame without changing the underlying flow.
  void _scheduleStorageNotice() {
    if (!_storageNoticePending || _storageNoticeScheduled) return;
    _storageNoticeScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _storageNoticeScheduled = false;
      if (!mounted ||
          _effectiveCover ||
          _credentials.hasOpaquePresentation ||
          _screenshotSheetOpen ||
          _holdingInitialFrame ||
          _appController.stage == AppStage.loading ||
          _appController.inventoryBusy ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return;
      }
      final context = _navigatorKey.currentState?.overlay?.context;
      if (context == null) return;
      _storageNoticePending = false;
      if (_appController.stage == AppStage.storageBlocked) {
        _appController.presentStorageFull();
        return;
      }
      _storageSheetOpen = true;
      unawaited(
        showVaultSheet<void>(
          context,
          builder: (context, onClose) => Semantics(
            liveRegion: true,
            child: VaultResult(
              variant: VaultResultVariant.notice,
              title: ShellCopy.storageFullTitle,
              detail: ShellCopy.storageFullBody,
              noticeIcon: VaultIcons.alert,
              onClose: onClose,
            ),
          ),
        ).whenComplete(() => _storageSheetOpen = false),
      );
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  void _privacyChanged() {
    final tuple = _privacy.current;
    if (tuple != null) {
      _lastPrivacySelectionEpoch = tuple.selectionEpoch;
      _appController.onNativePrivacyCover(tuple);
    }
    _presentationChanged();
  }

  void _schedulePresentationReadiness() {
    final epoch = ++_presentationReadinessEpoch;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          epoch == _presentationReadinessEpoch &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        unawaited(_attachPresentationClients(epoch));
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  Future<void> _attachPresentationClients(int epoch) async {
    try {
      await _secretClient.attach();
    } catch (_) {
      // Native retains its cover; no credential frame has been admitted.
    }
  }

  VoidCallback? _discardPinPreload;

  void _updatePinPreload() {
    final frame = _credentials.frame;
    if (!_effectiveCover &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        frame?.purpose == CredentialPurpose.unlock &&
        frame?.method == CredentialMethod.pin) {
      if (_credentials.phase == CredentialRoutePhase.active) {
        _discardPinPreload ??= PadlockPreload.start(
          after: PadlockPreload.afterEntrance,
        );
      }
      return; // Keep the same load paused across checks and retries.
    }
    final discard = _discardPinPreload;
    if (discard == null) return;
    _discardPinPreload = null;
    if (!_effectiveCover &&
        _credentials.phase == CredentialRoutePhase.absent &&
        _appController.stage == AppStage.shell) {
      // Home takes ownership in initState on the incoming frame.
      WidgetsBinding.instance.addPostFrameCallback((_) => discard());
    } else {
      discard();
    }
  }

  void _credentialChanged() {
    PadlockPreload.setCredentialChecking(
      _credentials.phase == CredentialRoutePhase.checking,
    );
    _presentationChanged();
  }

  @override
  void didHaveMemoryPressure() {
    // Leave the callback in place so a retry cannot immediately reload it.
    _discardPinPreload?.call();
  }

  AppLanguage _shownLanguage = vaultLanguage;

  /// Most copy is read without a BuildContext, so an inherited locale would
  /// miss it. Everything rebuilds where it stands: the open flow, focus and
  /// typed input are kept, and nothing asks native to unlock or cancel.
  void _languageChanged() {
    if (_shownLanguage == vaultLanguage) return;
    _shownLanguage = vaultLanguage;
    rebuildForLanguage(context);
  }

  @override
  void didChangeLocales(List<Locale>? locales) =>
      _appController.language.deviceLanguagesChanged();

  void _presentationChanged() {
    _scheduleStorageNotice();
    _updatePinPreload();
    if (_holdingInitialFrame &&
        _appController.appearance.ready &&
        _appController.language.ready &&
        _appController.pinShuffle.ready &&
        (_appController.initialPresentationReady ||
            _credentials.hasOpaquePresentation ||
            _privacy.current != null)) {
      _holdingInitialFrame = false;
      WidgetsBinding.instance.allowFirstFrame();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    ++_presentationReadinessEpoch;
    _credentials.setForeground(state == AppLifecycleState.resumed);
    _privacy.setForeground(state == AppLifecycleState.resumed);
    if (const {
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.detached,
    }.contains(state)) {
      _appController.passphraseAccounts.clearForPrivacy();
    }
    _connectionState.onLifecycle(state);
    _appController.onLifecycle(state);
    if (state == AppLifecycleState.resumed) {
      _schedulePresentationReadiness();
      _scheduleStorageNotice();
    }
  }

  @override
  Future<bool> didPopRoute() async {
    if (!_credentials.hasOpaquePresentation) {
      return _effectiveCover;
    }
    for (final action in [CredentialAction.back, CredentialAction.cancel]) {
      if (!_credentials.canPerform(action)) continue;
      unawaited(_credentials.perform(action));
      break;
    }
    return true;
  }

  @override
  void dispose() {
    ++_presentationReadinessEpoch;
    unawaited(_storageFull.cancel());
    unawaited(_screenshotsBlocked?.cancel());
    _appController.language.removeListener(_languageChanged);
    _appController.removeListener(_presentationChanged);
    _credentials.removeListener(_credentialChanged);
    _discardPinPreload?.call();
    PadlockPreload.setCredentialChecking(false);
    _privacy.removeListener(_privacyChanged);
    _privacy.dispose();
    _credentials.dispose();
    if (widget.credentialClient == null) {
      (_secretClient as PlatformCredentialOperationClient).dispose();
    }
    if (_holdingInitialFrame) {
      _holdingInitialFrame = false;
      WidgetsBinding.instance.allowFirstFrame();
    }
    if (kDebugMode) unbindFixtureNetwork();
    WidgetsBinding.instance.removeObserver(this);
    _connectionState.dispose();
    _appController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _startupListenable,
      builder: (context, _) =>
          !_appController.appearance.ready ||
              !_appController.language.ready ||
              !_appController.pinShuffle.ready
          ? const SizedBox.shrink()
          : PinShuffleScope(
              controller: _appController.pinShuffle,
              child: _materialApp(),
            ),
    );
  }

  Widget _materialApp() => MaterialApp(
    navigatorKey: _navigatorKey,
    title: ShellCopy.vizorVault,
    debugShowCheckedModeBanner: false,
    theme: buildAppTheme(Brightness.light),
    darkTheme: buildAppTheme(Brightness.dark),
    themeMode: _appController.appearance.themeMode,
    locale: vaultLanguage.locale,
    supportedLocales: [for (final it in AppLanguage.values) it.locale],
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
    ],
    scrollBehavior: const VaultScrollBehavior(),
    builder: (context, child) => ListenableBuilder(
      listenable: _shellListenable,
      child: VaultKeyboardHost(
        preference: _appController.vaultKeyboard,
        child: VaultKeyboardToolbar(
          child: SetupProgressScope(
            listenable: _shellListenable,
            shouldReset: () => _appController.stage == AppStage.welcome,
            builder: (context) => CredentialRoutePresenter(
              credentials: _credentials,
              destinationIdentity: (
                _appController.walletPresentationEpoch,
                _appController.stage,
                _appController.section,
                _appController.requests.phase,
                _appController.accountDisplay,
                _appController.setupFlow.publicFrame,
              ),
              child: ListenableBuilder(
                listenable: _privacy,
                child: child!,
                builder: (context, navigator) => VaultBackGate(
                  blocked:
                      _effectiveCover || _credentials.hasOpaquePresentation,
                  child: navigator!,
                ),
              ),
            ),
          ),
        ),
      ),
      builder: (context, shellChild) => VaultIdentityScope(
        name: _appController.homeWalletName,
        shortId: _appController.walletDisplayIdentity?.shortId,
        child: AppPrivacyHost(
          privacy: _privacy,
          coverMarkReady: widget.coverMarkReady,
          lockFailure: _appController.privacyLockFailure,
          preparingExplicitLock:
              _appController.preparingExplicitLock &&
              !_credentials.hasOpaquePresentation,
          explicitLockFrameKey: ObjectKey(_explicitLockFrame),
          onExplicitLockPresented: () {
            final frame = _explicitLockFrame;
            if (frame != null && !frame.isCompleted) frame.complete();
          },
          retrying: _appController.failureRetryChecking,
          retryFailed: _appController.failureRetryFailed,
          onRetry: _appController.canRetryFailure
              ? _appController.retryFailure
              : null,
          child: shellChild!,
        ),
      ),
    ),
    home: ProductShell(
      controller: _appController,
      connectionState: _connectionState,
      cameraBuilder: widget.cameraBuilder,
      wordClient: _secretClient is WordDisplayClient
          ? _secretClient as WordDisplayClient
          : null,
    ),
  );
}
