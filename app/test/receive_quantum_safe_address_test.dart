import 'support/account_display_native_fake.dart';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/tokens.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/qr/qr_lifetime.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/account/screens/receive_address_screen.dart';
import 'package:vizor_vault/features/settings/native/experimental_setting_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/vault_semantic_finders.dart';

Map<String, Object> _frameOf() => {
  'size': 21,
  'modules': List.generate(21 * 21, (i) => i.isEven ? '1' : '0').join(),
};

String _quantumSafe(String seed) => 'tutest1${seed * 88}';
String _shielded(String seed) => 'utest1${seed * 76}';

Map<String, Object> _quantumSafeReceipt(String seed) => {
  'ok': true,
  'kind': 'pqReceiveAddress',
  'network': 'testnet',
  'address': _quantumSafe(seed),
  'frame': _frameOf(),
};

Map<String, Object> _shieldedReceipt(String seed) => {
  'ok': true,
  'kind': 'receiveAddress',
  'network': 'testnet',
  'address': _shielded(seed),
  'frame': _frameOf(),
};

class _Account extends RecordingAccountService
    implements QuantumSafeAddressAccountClient {
  final quantumSafeReveals = <String>[];
  Future<AccountDisplay> Function()? onQuantumSafeReveal;

  @override
  Future<AccountDisplay> revealQuantumSafeAddress(String id) async {
    quantumSafeReveals.add(id);
    if (onQuantumSafeReveal == null) {
      throw const NativeFailure('vault_cancelled');
    }
    return onQuantumSafeReveal!();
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

typedef _Harness = ({AppController controller, _Account account});

Future<_Harness> _open(
  WidgetTester tester, {
  required bool enabled,
  GlobalKey? boundary,
  Brightness brightness = Brightness.light,
}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final signer = VaultController(CustodyObservationNative());
  final account = _Account();
  account.onReceiveAddressReveal = () async =>
      AccountDisplay.fromReceiveAddress(
        _shieldedReceipt('q'),
        lifetime: const UntimedQrLifetime(),
      );
  account.onQuantumSafeReveal = () async =>
      AccountDisplay.fromQuantumSafeAddress(
        _quantumSafeReceipt('p'),
        lifetime: const UntimedQrLifetime(),
      );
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
  controller.openReceiveAddress();
  await tester.pumpWidget(
    RepaintBoundary(
      key: boundary,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildAppTheme(brightness),
        home: ListenableBuilder(
          listenable: controller,
          builder: (_, _) => ReceiveAddressScreen(
            controller: controller,
            presentationService: _Presentation(),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (controller: controller, account: account);
}

void main() {
  if (const bool.hasEnvironment('VAULT_CAPTURE_DIRECTORY')) {
    setUpAll(loadCaptureFonts);
  }
  setUp(() => _selectNetwork(2));
  tearDown(() => _selectNetwork(1));

  test('a Quantum-Safe receipt must be a Testnet pqReceiveAddress', () {
    final valid = AccountDisplay.fromQuantumSafeAddress(
      _quantumSafeReceipt('p'),
      lifetime: const UntimedQrLifetime(),
    );
    expect(valid.quantumSafe, isTrue);
    expect(valid.receiveAddress, _quantumSafe('p'));
    valid.close();
    // Rust encodes the address. Keep the presentation bounds independent of its alphabet.
    for (final address in ['b' * 8, 'b' * 128]) {
      final display = AccountDisplay.fromQuantumSafeAddress({
        ..._quantumSafeReceipt('p'),
        'address': address,
      }, lifetime: const UntimedQrLifetime());
      expect(display.receiveAddress, address);
      display.close();
    }
    for (final mutation in <Map<String, Object>>[
      {'kind': 'receiveAddress'},
      {'network': 'mainnet'},
      {'address': 1},
      {'address': 'b' * 7},
      {'address': 'b' * 129},
      {'height': 1},
    ]) {
      expect(
        () => AccountDisplay.fromQuantumSafeAddress({
          ..._quantumSafeReceipt('p'),
          ...mutation,
        }, lifetime: const UntimedQrLifetime()),
        throwsA(isA<NativeFailure>()),
        reason: '$mutation',
      );
    }
    expect(
      () => AccountDisplay.fromReceiveAddress(
        _quantumSafeReceipt('p'),
        lifetime: const UntimedQrLifetime(),
      ),
      throwsA(isA<NativeFailure>()),
    );
  });

  test('a Quantum-Safe receipt is refused on Mainnet', () async {
    await _selectNetwork(1);
    expect(
      () => AccountDisplay.fromQuantumSafeAddress(
        _quantumSafeReceipt('p'),
        lifetime: const UntimedQrLifetime(),
      ),
      throwsA(isA<NativeFailure>()),
    );
  });

  testWidgets('the switch stays hidden while Quantum-Safe signing is off', (
    tester,
  ) async {
    final h = await _open(tester, enabled: false);
    expect(h.controller.quantumSafeReceiveAvailable, isFalse);
    expect(
      vaultControl(VaultSemanticIds.receiveAddressQuantumSafe),
      findsNothing,
    );
    expect(find.text(ScreenCopy.rotateAddress), findsOneWidget);
    expect(h.account.receiveAddressReveals, hasLength(1));
    expect(h.account.quantumSafeReveals, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the switch stays hidden on Mainnet', (tester) async {
    await _selectNetwork(1);
    final h = await _open(tester, enabled: true);
    expect(h.controller.quantumSafeReceiveAvailable, isFalse);
    expect(
      vaultControl(VaultSemanticIds.receiveAddressQuantumSafe),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  for (final brightness in Brightness.values) {
    testWidgets('the seal label follows the ${brightness.name} theme', (
      tester,
    ) async {
      await _open(tester, enabled: true, brightness: brightness);
      await tester.tap(
        vaultControl(VaultSemanticIds.receiveAddressQuantumSafe),
      );
      await tester.pumpAndSettle();
      final label = tester.widget<Text>(
        find.text(ScreenCopy.quantumSafeSealHint),
      );
      expect(
        label.style?.color,
        brightness == Brightness.light
            ? VaultColors.light.ink
            : const Color(0xFFD6D4E0),
      );
    });
  }

  testWidgets(
    'Quantum-Safe closes the shielded display, waits under its seal and has no rotation',
    (tester) async {
      final h = await _open(tester, enabled: true);
      expect(h.controller.quantumSafeReceiveAvailable, isTrue);
      expect(h.controller.receiveQuantumSafe, isFalse);
      expect(find.text(ScreenCopy.rotateAddress), findsOneWidget);
      expect(
        vaultControl(VaultSemanticIds.receiveAddressQuantumSafeSeal),
        findsNothing,
      );
      final shieldedId = h.account.receiveAddressReveals.single;

      final semantics = tester.ensureSemantics();
      expect(find.bySemanticsLabel(_shielded('q')), findsOneWidget);
      await tester.tap(
        vaultControl(VaultSemanticIds.receiveAddressQuantumSafe),
      );
      // Mid-switch the leaving view slides away without its address.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.bySemanticsLabel(_shielded('q')), findsNothing);
      semantics.dispose();
      await tester.pumpAndSettle();
      expect(h.account.cancellations, contains(shieldedId));
      // Choosing the view asks for nothing; the seal does.
      expect(h.account.quantumSafeReveals, isEmpty);
      expect(h.controller.receiveQuantumSafe, isTrue);
      expect(h.controller.accountDisplay, isNull);
      expect(
        vaultControl(VaultSemanticIds.receiveAddressQuantumSafeSeal),
        findsOneWidget,
      );
      expect(find.text(ScreenCopy.rotateAddress), findsNothing);
      expect(find.text(ScreenCopy.showQuantumSafeAddress), findsNothing);

      await tester.tap(
        vaultControl(VaultSemanticIds.receiveAddressQuantumSafeSeal),
      );
      await tester.pumpAndSettle();
      expect(h.account.quantumSafeReveals, hasLength(1));
      expect(h.controller.accountDisplay?.quantumSafe, isTrue);
      expect(
        vaultControl(VaultSemanticIds.receiveAddressQuantumSafeSeal),
        findsNothing,
      );
      expect(find.textContaining('· transparent'), findsOneWidget);
      expect(find.text(ScreenCopy.rotateAddress), findsNothing);
      await h.controller.rotateReceiveAddress();
      expect(h.account.quantumSafeReveals, hasLength(1));

      await tester.tap(vaultControl(VaultSemanticIds.receiveAddressShielded));
      await tester.pumpAndSettle();
      expect(h.account.receiveAddressReveals, hasLength(2));
      expect(h.controller.accountDisplay?.quantumSafe, isFalse);
      expect(find.textContaining('· transparent'), findsNothing);
      expect(find.text(ScreenCopy.rotateAddress), findsOneWidget);

      // Every Quantum-Safe view is sealed again and asks again.
      await tester.tap(
        vaultControl(VaultSemanticIds.receiveAddressQuantumSafe),
      );
      await tester.pumpAndSettle();
      expect(h.account.quantumSafeReveals, hasLength(1));
      expect(
        vaultControl(VaultSemanticIds.receiveAddressQuantumSafeSeal),
        findsOneWidget,
      );
      await tester.tap(
        vaultControl(VaultSemanticIds.receiveAddressQuantumSafeSeal),
      );
      await tester.pumpAndSettle();
      expect(h.account.quantumSafeReveals, hasLength(2));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a cancelled credential keeps My address open under the seal', (
    tester,
  ) async {
    final h = await _open(tester, enabled: true);
    final pending = h.account.onQuantumSafeReveal;
    h.account.onQuantumSafeReveal = null;
    await tester.tap(vaultControl(VaultSemanticIds.receiveAddressQuantumSafe));
    await tester.pumpAndSettle();
    await tester.tap(
      vaultControl(VaultSemanticIds.receiveAddressQuantumSafeSeal),
    );
    await tester.pumpAndSettle();
    expect(h.account.quantumSafeReveals, hasLength(1));
    expect(h.controller.stage, AppStage.accountReveal);
    expect(h.controller.accountDisplay, isNull);
    expect(h.controller.accountMessage, isNull);
    expect(
      vaultControl(VaultSemanticIds.receiveAddressQuantumSafeSeal),
      findsOneWidget,
    );
    expect(find.text(ScreenCopy.addressCannotBeShown), findsNothing);

    h.account.onQuantumSafeReveal = pending;
    await tester.tap(
      vaultControl(VaultSemanticIds.receiveAddressQuantumSafeSeal),
    );
    await tester.pumpAndSettle();
    expect(h.account.quantumSafeReveals, hasLength(2));
    expect(h.controller.accountDisplay?.quantumSafe, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a refused Quantum-Safe reveal is unavailable, not a custody warning',
    (tester) async {
      // The setting, the read's grant or the selection refused it. Native code reports
      // that as unavailable (iOS) or denied; neither is a sign of damaged custody.
      for (final code in ['vault_unavailable', 'vault_denied']) {
        final h = await _open(tester, enabled: true);
        h.account.onQuantumSafeReveal = () async => throw NativeFailure(code);
        await tester.tap(
          vaultControl(VaultSemanticIds.receiveAddressQuantumSafe),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          vaultControl(VaultSemanticIds.receiveAddressQuantumSafeSeal),
        );
        await tester.pumpAndSettle();
        expect(h.account.quantumSafeReveals, hasLength(1), reason: code);
        expect(h.controller.accountDisplay, isNull, reason: code);
        expect(
          h.controller.accountMessage,
          AppMessage.accountRevealActive,
          reason: code,
        );
        await tester.pumpWidget(const SizedBox.shrink());
      }
    },
  );

  testWidgets('a shielded receipt is refused where Quantum-Safe was asked', (
    tester,
  ) async {
    final h = await _open(tester, enabled: true);
    h.account.onQuantumSafeReveal = () async =>
        AccountDisplay.fromReceiveAddress(
          _shieldedReceipt('z'),
          lifetime: const UntimedQrLifetime(),
        );
    await tester.tap(vaultControl(VaultSemanticIds.receiveAddressQuantumSafe));
    await tester.pumpAndSettle();
    await tester.tap(
      vaultControl(VaultSemanticIds.receiveAddressQuantumSafeSeal),
    );
    await tester.pumpAndSettle();
    expect(h.account.quantumSafeReveals, hasLength(1));
    expect(h.controller.accountDisplay, isNull);
    expect(find.text(_shielded('z')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  if (const bool.hasEnvironment('VAULT_CAPTURE_DIRECTORY')) {
    for (final viewport in captureViewports) {
      testWidgets('capture My address with Quantum-Safe at ${viewport.name}', (
        tester,
      ) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        final boundary = GlobalKey();
        final h = await _open(
          tester,
          enabled: true,
          boundary: boundary,
          brightness: viewport.brightness,
        );
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'receive-shielded-switch',
          viewport: viewport,
          primaryControls: const [ScreenCopy.done],
        );
        await tester.tap(
          vaultControl(VaultSemanticIds.receiveAddressQuantumSafe),
        );
        await tester.pumpAndSettle();
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'receive-quantum-safe-sealed',
          viewport: viewport,
          primaryControls: const [ScreenCopy.done],
        );
        await tester.tap(
          vaultControl(VaultSemanticIds.receiveAddressQuantumSafeSeal),
        );
        await tester.pumpAndSettle();
        expect(h.controller.accountDisplay?.quantumSafe, isTrue);
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'receive-quantum-safe',
          viewport: viewport,
          primaryControls: const [ScreenCopy.done],
        );
      });
    }
  }
}
