import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/motion/vault_motion.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_toolbar.dart';
import 'package:vizor_vault/core/design/widgets/scroll_affordance.dart';
import 'package:vizor_vault/core/design/widgets/vault_identity.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/settings/state/pin_shuffle_controller.dart';
import 'package:vizor_vault/features/signing/state/request_phase.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_entry_public_screen.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_presenter.dart';
import 'package:vizor_vault/features/wallet/widgets/vault_keyboard_presence.dart';

import 'account.dart';
import 'device.dart';
import 'pin.dart';
import 'scan.dart';
import 'signing.dart';

void main() {
  DesktopBinding();
  Never abort() {
    stderr.writeln('Vault Simulator closed after a presentation failure.');
    exit(1);
  }

  FlutterError.onError = (_) => abort();
  WidgetsBinding.instance.platformDispatcher.onError = (_, _) => abort();
  runApp(const Simulator());
}

/// On a Mac two windows are visible side by side. Selecting Wallet must not
/// blank a QR or pause the window the user explicitly chose to scan. A real
/// hide/minimize still closes the entire device, including the native camera.
class DesktopBinding extends WidgetsFlutterBinding {
  static bool Function()? exchanging;

  @override
  void handleAppLifecycleStateChanged(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive &&
        lifecycleState == AppLifecycleState.resumed &&
        exchanging?.call() == true) {
      return;
    }
    super.handleAppLifecycleStateChanged(state);
  }
}

class Simulator extends StatefulWidget {
  const Simulator({super.key, this.prepare = Device.prepare});
  final Future<Device> Function() prepare;

  @override
  State<Simulator> createState() => _SimulatorState();
}

class _SimulatorState extends State<Simulator> with WidgetsBindingObserver {
  Device? _device;
  bool _hidden = false;
  bool _failed = false;
  bool _mismatch = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_prepare());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_device?.close());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _hidden = true;
      _lock();
    } else if (state == AppLifecycleState.resumed && _hidden) {
      _hidden = false;
      unawaited(_prepare());
    }
  }

  Future<void> _prepare() async {
    final generation = ++_generation;
    try {
      final device = await widget.prepare();
      if (!mounted || _hidden || generation != _generation) {
        await device.close();
        return;
      }
      if (device.closed) throw const DeviceFailure();
      device.onReset = ({bool mismatch = false}) {
        if (mounted && identical(device, _device)) _lock(mismatch: mismatch);
      };
      setState(() => _device = device);
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() => _failed = true);
      }
    }
  }

  void _lock({bool mismatch = false}) {
    if (!mounted) return;
    final device = _device;
    final generation = ++_generation;
    setState(() {
      _device = null;
      _mismatch = mismatch;
      _failed = false;
    });
    unawaited(device?.close());
    // Retire the Navigator and its private surfaces, including animated routes.
    if (!_hidden) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && generation == _generation && !_hidden) {
          unawaited(_prepare());
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final device = _device;
    if (device == null) {
      return MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildAppTheme(Brightness.light),
        darkTheme: buildAppTheme(Brightness.dark),
        home: WalletEntryPublicScreen(
          state: _failed
              ? WalletEntryPublicState.lockFailure
              : WalletEntryPublicState.waiting,
          onRetry: _failed ? _lock : null,
        ),
      );
    }
    return _MobileSession(
      key: ObjectKey(device),
      device: device,
      mismatch: _mismatch,
      lock: () {
        if (identical(_device, device)) _lock();
      },
    );
  }
}

class _MobileSession extends StatefulWidget {
  const _MobileSession({
    super.key,
    required this.device,
    required this.mismatch,
    required this.lock,
  });
  final Device device;
  final bool mismatch;
  final VoidCallback lock;

  @override
  State<_MobileSession> createState() => _MobileSessionState();
}

/// Compose the mobile product tree with desktop platform services. The
/// simulator has no UI routes of its own.
class _MobileSessionState extends State<_MobileSession>
    with WidgetsBindingObserver {
  late final _credentials = DesktopCredentials(
    widget.device,
    mismatch: widget.mismatch,
  );
  late final _vault = DesktopVault(widget.device, _credentials, widget.lock);
  late final DesktopScan _scan = DesktopScan(
    widget.device,
    widget.lock,
    _cancelScan,
  );

  Future<void> _cancelScan() async {
    if (!mounted) return;
    if (_app.stage == AppStage.unifiedScan) {
      await _app.closeUnifiedScan();
    } else if (_app.stage == AppStage.requestReview &&
        _app.requests.phase == RequestPhase.scanning) {
      await _app.closeRequestReview();
    }
  }

  late final _profile = DesktopProfile(_vault);
  late final _signer = VaultController(PlatformCapabilityClient());
  late final _app = AppController(
    _signer,
    vaultService: _vault,
    displayLookupClient: _vault,
    accountDisplayNameStore: _profile,
    accountAvatarStore: DesktopAvatar(_profile),
    accountService: DesktopAccounts(widget.device, _credentials),
    sharedSpendService: DesktopSigning(widget.device, _scan, _credentials),
    unifiedScanService: _scan,
    unifiedCameraService: _scan,
    waitForHiddenFrame: () => WidgetsBinding.instance.endOfFrame,
    prepareExplicitLock: () async {
      await WidgetsBinding.instance.endOfFrame;
      return mounted;
    },
  );

  bool get _exchanging =>
      !_credentials.routes.hasOpaquePresentation &&
      (_app.accountDisplay != null ||
          _app.stage == AppStage.unifiedScan ||
          (_app.stage == AppStage.requestReview &&
              const {
                RequestPhase.scanning,
                RequestPhase.verifying,
                RequestPhase.responded,
              }.contains(_app.requests.phase)));

  @override
  void initState() {
    super.initState();
    _credentials.routes = CredentialRouteController(
      _credentials,
      vaultKeyboard: () => _app.vaultKeyboard,
      contextFor: _app.credentialContext,
      initiallyActive:
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
    );
    DesktopBinding.exchanging = () => mounted && _exchanging;
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _app.onLifecycle(
          WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.detached,
        );
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _credentials.routes.setForeground(state == AppLifecycleState.resumed);
    _app.onLifecycle(state);
  }

  @override
  void dispose() {
    DesktopBinding.exchanging = null;
    WidgetsBinding.instance.removeObserver(this);
    _credentials.routes.dispose();
    _app.dispose();
    _scan.dispose();
    _vault.dispose();
    _signer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_app.appearance, _app.pinShuffle]),
    builder: (_, _) => !_app.appearance.ready || !_app.pinShuffle.ready
        ? const SizedBox.shrink()
        : PinShuffleScope(
            controller: _app.pinShuffle,
            child: MaterialApp(
              title: 'Vizor Vault',
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(Brightness.light),
              darkTheme: buildAppTheme(Brightness.dark),
              themeMode: _app.appearance.themeMode,
              scrollBehavior: const VaultScrollBehavior(),
              builder: (_, child) => ListenableBuilder(
                listenable: Listenable.merge([_app, _credentials.routes]),
                child: child,
                builder: (_, navigator) => VaultIdentityScope(
                  name: _app.homeWalletName,
                  shortId: _app.walletDisplayIdentity?.shortId,
                  child: VaultKeyboardHost(
                    preference: _app.vaultKeyboard,
                    child: VaultKeyboardToolbar(
                      child: CredentialRoutePresenter(
                        credentials: _credentials.routes,
                        destinationIdentity: (
                          _app.walletPresentationEpoch,
                          _app.stage,
                          _app.section,
                          _app.requests.phase,
                          _app.accountDisplay,
                        ),
                        child: VaultBackGate(
                          blocked: _credentials.routes.hasOpaquePresentation,
                          child: navigator!,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              home: ProductShell(controller: _app, cameraBuilder: _scan.camera),
            ),
          ),
  );
}
