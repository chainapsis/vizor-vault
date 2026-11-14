import 'dart:async';

import 'ui/copy/shell_copy.dart';

import 'package:material_ui/material_ui.dart';

import 'data/account_service.dart';
import 'data/app_appearance.dart';
import 'data/account_display_name.dart';
import 'data/address_service.dart';
import 'data/camera_service.dart';
import 'data/connection_state_service.dart';
import 'data/home_art_store.dart';
import 'data/native_service.dart';
import 'data/recovery_service.dart';
import 'data/retirement_service.dart';
import 'data/phrase_service.dart';
import 'data/passphrase_service.dart';
import 'data/shared_spend_service.dart';
import 'data/unified_scan_service.dart';
import 'data/vault_service.dart';
import 'data/signer_network.dart';
import 'data/presentation_preferences_service.dart';
import 'data/setup_metadata_service.dart';
import 'ui/app_controller.dart';
import 'ui/app_appearance_controller.dart';
import 'ui/connection_state_controller.dart';
import 'ui/error_reporting.dart';
import 'ui/home_art_controller.dart';
import 'ui/app_theme.dart';
import 'ui/product_shell.dart';
import 'ui/presentation_activity_observer.dart';
import 'ui/qr_camera.dart';
import 'ui/scroll_affordance.dart';
import 'ui/vault_controller.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  installVaultErrorHandlers();
  final appearance = AppAppearanceController(PlatformAppAppearanceStore());
  await appearance.load();
  final homeArt = HomeArtController(PlatformHomeArtStore());
  await homeArt.load();
  runApp(
    VaultApp(
      controller: VaultController(PlatformNativeService()),
      appearance: appearance,
      homeArt: homeArt,
      accountDisplayNameStore: PlatformAccountDisplayNameStore(),
      setupMetadataService: PlatformSetupMetadataService(),
    ),
  );
}

class VaultApp extends StatefulWidget {
  const VaultApp({
    super.key,
    required this.controller,
    this.cameraBuilder,
    this.appearance,
    this.vaultService,
    this.networkService,
    this.recoveryService,
    this.phraseService,
    this.passphraseService,
    this.retirementService,
    this.accountService,
    this.accountDisplayNameStore,
    this.homeArt,
    this.setupMetadataService,
    this.sharedSpendService,
    this.requestCameraService,
    this.addressService,
    this.addressCameraService,
    this.unifiedScanService,
    this.unifiedCameraService,
    this.connectionStateService,
  });

  final VaultController controller;

  /// A supplied controller remains owned by the caller.
  final AppAppearanceController? appearance;
  final CameraBuilder? cameraBuilder;
  final VaultService? vaultService;
  final NetworkService? networkService;
  final RecoveryService? recoveryService;
  final PhraseService? phraseService;
  final PassphraseService? passphraseService;
  final RetirementService? retirementService;
  final AccountService? accountService;
  final AccountDisplayNameStore? accountDisplayNameStore;

  /// A supplied controller remains owned by the caller, like appearance.
  final HomeArtController? homeArt;
  final SetupMetadataService? setupMetadataService;
  final SharedSpendService? sharedSpendService;
  final CameraService? requestCameraService;
  final AddressService? addressService;
  final CameraService? addressCameraService;
  final UnifiedScanService? unifiedScanService;
  final CameraService? unifiedCameraService;
  final ConnectionStateService? connectionStateService;

  @override
  State<VaultApp> createState() => _VaultAppState();
}

class _VaultAppState extends State<VaultApp> with WidgetsBindingObserver {
  late final bool _ownsAppearance;
  late final bool _ownsHomeArt;
  late final _appearance =
      widget.appearance ??
      AppAppearanceController(PlatformAppAppearanceStore());
  late final _homeArt =
      widget.homeArt ?? HomeArtController(PlatformHomeArtStore());
  late final _connectionState = ConnectionStateController(
    widget.connectionStateService ?? const PlatformConnectionStateService(),
  );
  late final AppController _appController = AppController(
    widget.controller,
    vaultService: widget.vaultService,
    networkService: widget.networkService,
    recoveryService: widget.recoveryService,
    phraseService: widget.phraseService,
    passphraseService: widget.passphraseService,
    retirementService: widget.retirementService,
    accountService: widget.accountService,
    accountDisplayNameStore: widget.accountDisplayNameStore,
    setupMetadataService: widget.setupMetadataService,
    sharedSpendService: widget.sharedSpendService,
    requestCameraService: widget.requestCameraService,
    addressService: widget.addressService,
    addressCameraService: widget.addressCameraService,
    unifiedScanService: widget.unifiedScanService,
    unifiedCameraService: widget.unifiedCameraService,
    waitForHiddenFrame: () => WidgetsBinding.instance.endOfFrame,
    initialStage: AppStage.loading,
  );

  @override
  void initState() {
    super.initState();
    _ownsAppearance = widget.appearance == null;
    _ownsHomeArt = widget.homeArt == null;
    if (!_appearance.loaded) unawaited(_appearance.load());
    if (!_homeArt.loaded) unawaited(_homeArt.load());
    WidgetsBinding.instance.addObserver(this);
    _connectionState.onLifecycle(
      WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.detached,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _appController.onLifecycle(
          WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.detached,
        );
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _connectionState.onLifecycle(state);
    _appController.onLifecycle(state);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _connectionState.dispose();
    if (_ownsAppearance) _appearance.dispose();
    if (_ownsHomeArt) _homeArt.dispose();
    _appController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _appearance,
      builder: (context, _) => AppAppearanceScope(
        controller: _appearance,
        child: HomeArtScope(
          controller: _homeArt,
          child: MaterialApp(
            title: ShellCopy.vizorVault,
            debugShowCheckedModeBanner: false,
            theme: buildAppTheme(Brightness.light),
            darkTheme: buildAppTheme(Brightness.dark),
            themeMode: _appearance.themeMode,
            scrollBehavior: const VaultScrollBehavior(),
            builder: (context, child) =>
                PresentationActivityObserver(child: child!),
            home: ProductShell(
              controller: _appController,
              connectionState: _connectionState,
              cameraBuilder: widget.cameraBuilder,
            ),
          ),
        ),
      ),
    );
  }
}
