import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/vault_icons.dart';
import 'package:vizor_vault/core/design/widgets/review_currency.dart';
import 'package:vizor_vault/core/design/widgets/scroll_affordance.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/features/home/screens/home_content.dart';
import 'package:vizor_vault/features/wallet/screens/account_avatar_picker.dart';

import 'account.dart';
import 'device.dart';
import 'pin.dart';
import 'scan.dart';
import 'signing.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // Never retain a signing session behind a broken presentation, or copy
  // exception text (possibly containing scan data) to the developer console.
  Never abort() {
    stderr.writeln('Vault Simulator closed after a presentation failure.');
    exit(1);
  }

  FlutterError.onError = (_) => abort();
  WidgetsBinding.instance.platformDispatcher.onError = (_, _) => abort();
  runApp(const Simulator());
}

class Simulator extends StatefulWidget {
  const Simulator({super.key, this.prepare = Device.prepare});
  final Future<Device> Function() prepare;

  @override
  State<Simulator> createState() => _VaultState();
}

class _VaultState extends State<Simulator> with WidgetsBindingObserver {
  GlobalKey<NavigatorState> _navigator = GlobalKey<NavigatorState>();
  Device? _device;
  bool _occupied = false;
  bool _unlocked = false;
  bool _hidden = false;
  bool _unavailable = false;
  int _generation = 0;
  String? _notice;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _prepare();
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
        state == AppLifecycleState.detached) {
      _hidden = true;
      _lock();
    } else if (state == AppLifecycleState.resumed && _hidden) {
      _hidden = false;
      _prepare();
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
      device.onUnexpectedExit = () {
        if (mounted && identical(_device, device)) {
          _lock('The test session ended.');
        }
      };
      setState(() => _device = device);
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() => _unavailable = true);
      }
    }
  }

  Future<void> _unlock(Uint8List pin) async {
    final device = _device;
    if (device == null) return;
    try {
      await device.unlock(pin);
      if (!mounted || device != _device) return;
      setState(() {
        _unlocked = true;
        _notice = null;
      });
    } catch (error) {
      if (mounted && identical(device, _device)) {
        _lock(error is DeviceFailure ? error.message : 'Unlock failed.');
      }
    }
  }

  void _lock([String? notice]) {
    _generation++;
    final device = _device;
    // Complete pending route futures so their owners release the QR buffers.
    // Replace the whole navigator as well: pop animations would otherwise
    // repaint the previous account or review when a hidden window resumes.
    _navigator.currentState?.popUntil((route) => route.isFirst);
    setState(() {
      _navigator = GlobalKey<NavigatorState>();
      _device = null;
      _unlocked = false;
      _notice = notice;
    });
    unawaited(device?.close());
    if (!_hidden) _prepare();
  }

  Future<void> _open(Future<void> Function(Device) action) async {
    final device = _device;
    if (_occupied ||
        device == null ||
        !_unlocked ||
        _navigator.currentState?.canPop() != false) {
      return;
    }
    _occupied = true;
    try {
      await action(device);
    } catch (failure) {
      if (mounted && identical(_device, device)) {
        _lock(
          failure is DeviceFailure
              ? failure.message
              : 'The test session ended.',
        );
      }
    } finally {
      _occupied = false;
      if (mounted && identical(device, _device) && device.closed) _lock();
    }
  }

  Future<T?> _show<T>(Widget page) =>
      _navigator.currentState!.push<T>(MaterialPageRoute(builder: (_) => page));

  Future<void> _scan() => _open((device) async {
    final scanned = await _show<Scanned>(ScanPage(device: device));
    if (!mounted || scanned == null || device.closed) return;
    final round = DesktopRound(device, scanned.review, (ready) async {
      await device.beginSigning(ready.binding.reviewHash);
      if (!mounted || device.closed || device != _device) return null;
      final review = ready.review;
      final amount = review.isPayment
          ? review.network.amount(review.presentation.headlineZat)
          : null;
      try {
        final receipt = await confirm(
          _navigator.currentContext!,
          amount == null ? 'To sign the vote' : 'To sign $amount',
          device.sign,
          signing: true,
          amount: amount,
        );
        if (receipt == null && mounted && device == _device) {
          _lock('Signing cancelled.');
        }
        return receipt;
      } on DeviceFailure catch (failure) {
        if (mounted && device == _device) _lock(failure.message);
        return null;
      }
    });
    await _show<void>(SigningPage(round: round, expected: scanned.expected));
  });

  Future<void> _connect() => _open((device) async {
    await device.beginAccount();
    if (!mounted || device.closed || device != _device) return;
    final receipt = await confirm(
      _navigator.currentContext!,
      'Show account QR',
      device.account,
    );
    if (receipt == null && mounted && device == _device) {
      _lock('Account QR cancelled.');
    }
    if (receipt == null || !mounted || device.closed) return;
    final display = await AccountFrames.read(device, receipt);
    try {
      if (mounted && !device.closed) {
        await _show<void>(AccountPage(display: display));
      }
    } finally {
      display.close();
      if (!device.closed) await device.done();
    }
  });

  Future<void> _address() => _open((device) async {
    final data = await device.receive();
    if (!mounted || device.closed) return;
    await _show<void>(AddressPage(data: data));
  });

  Future<void> _settings() => _open((device) async {
    await _show<void>(
      Builder(
        builder: (route) => StepScaffold(
          title: 'Simulator',
          subtitle: 'This public Testnet vault resets when locked. Never use real funds or private credentials.',
          onBack: () => Navigator.pop(route),
          content: const [
            Text(
              'Scan request opens example payments and voting requests. You can also choose a file containing raw QR frames.',
            ),
            SizedBox(height: 22),
            Text(
              'The public PIN is 012345. Review each request before signing.',
            ),
          ],
          actions: [
            VaultButton(
              label: 'Lock test vault',
              icon: const Icon(VaultIcons.lock),
              onPressed: _lock,
            ),
          ],
        ),
      ),
    );
  });

  @override
  Widget build(BuildContext context) => MaterialApp(
    navigatorKey: _navigator,
    title: 'Vizor Vault Simulator',
    debugShowCheckedModeBanner: false,
    theme: buildAppTheme(Brightness.light),
    darkTheme: buildAppTheme(Brightness.dark),
    scrollBehavior: const VaultScrollBehavior(),
    home: _home(),
  );

  Widget _home() {
    if (_unavailable) {
      return const Scaffold(
        body: Center(
          child: Text('Test vault unavailable. Reopen the simulator.'),
        ),
      );
    }
    if (_device == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (!_unlocked) {
      return PinPage(
        key: ObjectKey(_device),
        notice: _notice,
        onSubmit: _unlock,
      );
    }
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyO, meta: true): _scan,
        const SingleActivator(LogicalKeyboardKey.keyL, meta: true): _lock,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: HomeContent(
            name: 'Test vault',
            avatar: const AccountAvatarImage(),
            isTestnet: true,
            onSettings: _settings,
            onScan: _scan,
            onConnect: _connect,
            onAddress: _address,
          ),
        ),
      ),
    );
  }
}
