import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/qr/qr_lifetime.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/account/screens/account_screen.dart';
import 'package:vizor_vault/features/settings/native/experimental_setting_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'support/current_account_display_fixture.dart';
import 'support/account_display_native_fake.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart' show precacheVisibleImages;
import 'support/passphrase_fakes.dart';
import 'support/vault_semantic_finders.dart';

/// The selected network's account display, with or without Quantum storage keys.
AccountDisplay _display({required bool quantumStorage}) =>
    AccountDisplay.fromNative({
      ...currentAccountDisplayFixture(),
      if (quantumStorage) 'quantumStorage': true,
    }, lifetime: const UntimedQrLifetime());

class _Account extends RecordingAccountService
    implements QuantumStorageAccountClient {
  final quantumStorageReveals = <String>[];
  Future<AccountDisplay> Function()? onQuantumStorageReveal;

  @override
  Future<AccountDisplay> revealQuantumSafeAccount(String id) async {
    quantumStorageReveals.add(id);
    if (onQuantumStorageReveal == null) {
      throw const NativeFailure('vault_cancelled');
    }
    return onQuantumStorageReveal!();
  }
}

class _Setting implements ExperimentalSettingClient {
  _Setting({required this.enabled});
  bool enabled;

  @override
  Future<ExperimentalPreference> read() async =>
      ExperimentalPreference(enabled: enabled);

  @override
  Future<ExperimentalPreference> set({required bool enabled}) async =>
      ExperimentalPreference(enabled: this.enabled = enabled);
}

class _Presentation implements QrPresentationClient {
  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async {}

  @override
  Future<void> end(String id) async {}
}

const _channel = MethodChannel('com.keplr.vizor.vault/native');

Future<void> _selectNetwork(int network) async {
  final epoch = signerNetworkState.epoch + 1;
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, (call) async {
        if (call.method == 'networkState') {
          return {'version': 1, 'network': network, 'epoch': epoch};
        }
        throw MissingPluginException(call.method);
      });
  await verifyNativeSignerNetwork();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, null);
  installDefaultAccountDisplayNativeFake();
}

typedef _Harness = ({
  AppController controller,
  _Account account,
  GlobalKey boundary,
});

/// Connect Vizor Wallet on [network] with the Quantum-Safe setting [enabled].
Future<_Harness> _open(
  WidgetTester tester, {
  required int network,
  required bool enabled,
}) async {
  await _selectNetwork(network);
  tester.view
    ..physicalSize = const Size(393, 852)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final signer = VaultController(CustodyObservationNative());
  final account = _Account();
  account.onReveal = () async => _display(quantumStorage: false);
  account.onQuantumStorageReveal = () async => _display(quantumStorage: true);
  final controller = AppController(
    signer,
    passphraseService: PassphraseFake(),
    accountService: account,
    pqTransparentSigningService: _Setting(enabled: enabled),
    vaultService: MemoryVaultService(
      state: VaultState.locked,
      profile: RecoveryProfile.androidStrongBox.wireId,
    ),
  );
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    signer.dispose();
    await account.privacy.close();
  });
  await controller.refreshInventory();
  // Opening the page loads the setting on Testnet; Mainnet never offers it.
  controller.openAccountReveal();
  final boundary = GlobalKey();
  await tester.pumpWidget(
    RepaintBoundary(
      key: boundary,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildAppTheme(Brightness.light),
        home: ListenableBuilder(
          listenable: controller,
          builder: (_, _) => AccountScreen(
            controller: controller,
            presentationService: _Presentation(),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (controller: controller, account: account, boundary: boundary);
}

Future<Uint8List> _pixels(WidgetTester tester, GlobalKey boundary) async {
  // Decoded icons, so that no render depends on when its image arrived.
  await precacheVisibleImages(tester);
  final render =
      boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  return (await tester.runAsync(() async {
    final image = await render.toImage();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    return bytes!.buffer.asUint8List();
  }))!;
}

void _expectPlainPage() {
  expect(find.text('Show account QR'), findsOneWidget);
  expect(find.text(ScreenCopy.showQrWithQuantumStorage), findsNothing);
  expect(find.text(ScreenCopy.shieldedOnlyInstead), findsNothing);
  expect(find.text(ScreenCopy.quantumStoragePublic), findsNothing);
  expect(
    vaultControl(VaultSemanticIds.accountExportShieldedOnly),
    findsNothing,
  );
}

void main() {
  tearDown(() => _selectNetwork(1));

  test('a Quantum storage receipt is a Testnet account display', () async {
    await _selectNetwork(2);
    final plain = _display(quantumStorage: false);
    expect(plain.carriesQuantumStorage, isFalse);
    final carrying = _display(quantumStorage: true);
    expect(carrying.carriesQuantumStorage, isTrue);
    expect(carrying.frames, hasLength(2));
    for (final value in <Object?>[false, 1, 'true', null]) {
      expect(
        () => AccountDisplay.fromNative({
          ...currentAccountDisplayFixture(),
          'quantumStorage': value,
        }, lifetime: const UntimedQrLifetime()),
        throwsA(isA<NativeFailure>()),
        reason: '$value',
      );
    }
    await _selectNetwork(1);
    expect(
      () => AccountDisplay.fromNative({
        ...currentAccountDisplayFixture(),
        'quantumStorage': true,
      }, lifetime: const UntimedQrLifetime()),
      throwsA(isA<NativeFailure>()),
    );
    expect(_display(quantumStorage: false).carriesQuantumStorage, isFalse);
  });

  // Each page renders in its own test, so no state carries from one to the next.
  final rendered = <String, Uint8List>{};
  for (final (network, enabled) in [
    (1, false),
    (1, true),
    (2, false),
    (2, true),
  ]) {
    testWidgets('render network $network, setting $enabled', (tester) async {
      final harness = await _open(tester, network: network, enabled: enabled);
      final split = network == 2 && enabled;
      expect(harness.controller.accountQuantumStorageAvailable, split);
      if (!split) _expectPlainPage();
      rendered['$network $enabled'] = await _pixels(tester, harness.boundary);
    });
  }

  test(
    'the page renders exactly as before unless Testnet has the setting on',
    () {
      final reference = rendered['1 false']!;
      expect(rendered['1 true'], reference);
      expect(rendered['2 false'], reference);
      expect(rendered['2 true'], isNot(reference));
    },
  );

  testWidgets('Testnet with the setting on splits the two account QRs', (
    tester,
  ) async {
    final harness = await _open(tester, network: 2, enabled: true);
    expect(find.text('Show account QR'), findsNothing);
    final primary = vaultControl(VaultSemanticIds.accountExportApprove);
    expect(
      tester.getSemantics(primary).label,
      ScreenCopy.showQrWithQuantumStorage,
    );
    final link = vaultControl(VaultSemanticIds.accountExportShieldedOnly);
    expect(link.hitTestable(), findsOneWidget);
    expect(tester.getSemantics(link).label, ScreenCopy.shieldedOnlyInstead);
    final note = find.text(ScreenCopy.quantumStoragePublic);
    expect(note, findsOneWidget);
    // One footnote above the primary button, which sits above the link.
    expect(
      tester.getRect(note).bottom,
      lessThanOrEqualTo(tester.getRect(primary).top),
    );
    expect(
      tester.getRect(primary).bottom,
      lessThanOrEqualTo(tester.getRect(link).top),
    );

    await tester.tap(primary);
    await tester.pumpAndSettle();
    expect(harness.account.quantumStorageReveals, hasLength(1));
    expect(harness.account.reveals, isEmpty);
    final display = harness.controller.accountDisplay!;
    expect(display.carriesQuantumStorage, isTrue);
    expect(find.text(ScreenCopy.carriesShielded), findsOneWidget);
    expect(find.text(ScreenCopy.carriesQuantumStorage), findsOneWidget);
  });

  testWidgets('shielded only instead takes the account QR without keys', (
    tester,
  ) async {
    final harness = await _open(tester, network: 2, enabled: true);
    await tester.tap(vaultControl(VaultSemanticIds.accountExportShieldedOnly));
    await tester.pumpAndSettle();
    expect(harness.account.reveals, hasLength(1));
    expect(harness.account.quantumStorageReveals, isEmpty);
    expect(harness.controller.accountDisplay!.carriesQuantumStorage, isFalse);
    expect(find.text(ScreenCopy.carriesShielded), findsNothing);
    expect(find.text(ScreenCopy.carriesQuantumStorage), findsNothing);
    expect(find.text(ScreenCopy.done), findsOneWidget);
  });

  testWidgets('the pills follow what native code returned, not the button', (
    tester,
  ) async {
    // Either path refuses an account QR of the other kind and shows nothing.
    for (final quantumStorage in [true, false]) {
      final harness = await _open(tester, network: 2, enabled: true);
      harness.account.onReveal = () async => _display(quantumStorage: true);
      harness.account.onQuantumStorageReveal = () async =>
          _display(quantumStorage: false);
      await tester.tap(
        vaultControl(
          quantumStorage
              ? VaultSemanticIds.accountExportApprove
              : VaultSemanticIds.accountExportShieldedOnly,
        ),
      );
      await tester.pumpAndSettle();
      expect(harness.controller.accountDisplay, isNull);
      expect(harness.controller.accountMessage, isNotNull);
      expect(find.text(ScreenCopy.carriesQuantumStorage), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    }
    // On the plain page, the account QR keeps no pills.
    final plain = await _open(tester, network: 1, enabled: true);
    await tester.tap(vaultControl(VaultSemanticIds.accountExportApprove));
    await tester.pumpAndSettle();
    expect(plain.account.reveals, hasLength(1));
    expect(plain.controller.accountDisplay!.carriesQuantumStorage, isFalse);
    expect(find.text(ScreenCopy.carriesQuantumStorage), findsNothing);
  });

  testWidgets(
    'a refused Quantum storage account QR is unavailable, not a custody warning',
    (tester) async {
      for (final code in ['vault_unavailable', 'vault_denied']) {
        final harness = await _open(tester, network: 2, enabled: true);
        harness.account.onQuantumStorageReveal = () async =>
            throw NativeFailure(code);
        await tester.tap(vaultControl(VaultSemanticIds.accountExportApprove));
        await tester.pumpAndSettle();
        expect(
          harness.account.quantumStorageReveals,
          hasLength(1),
          reason: code,
        );
        expect(
          harness.controller.accountMessage,
          AppMessage.accountRevealActive,
          reason: code,
        );
        await tester.pumpWidget(const SizedBox.shrink());
      }
      // The account QR without keys keeps its message for the same refusal.
      final plain = await _open(tester, network: 2, enabled: true);
      plain.account.onReveal = () async =>
          throw const NativeFailure('vault_unavailable');
      await tester.tap(
        vaultControl(VaultSemanticIds.accountExportShieldedOnly),
      );
      await tester.pumpAndSettle();
      expect(plain.controller.accountMessage, AppMessage.accountRevealStorage);
    },
  );

  testWidgets('the controller asks for keys only where the page offers them', (
    tester,
  ) async {
    final harness = await _open(tester, network: 1, enabled: true);
    harness.controller.acknowledgeAccount(true);
    await harness.controller.revealAccount(quantumStorage: true);
    expect(harness.account.quantumStorageReveals, isEmpty);
    expect(harness.account.reveals, isEmpty);
    expect(harness.controller.accountDisplay, isNull);
  });
}
