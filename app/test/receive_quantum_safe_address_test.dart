import 'dart:math' as math;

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
import 'package:vizor_vault/core/design/widgets/review_parts.dart'
    show AddressBlock;
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/qr/widgets/qr_frame_player.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/account/screens/receive_address_screen.dart';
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

String _quantumSafe(String seed) =>
    '${kSignerNetwork == 'mainnet' ? 'tu1' : 'tutest1'}${seed * 88}';
String _shielded(String seed) =>
    '${kSignerNetwork == 'mainnet' ? 'u1' : 'utest1'}${seed * 104}';

Map<String, Object> _receipt({String shielded = 'q', String quantum = 'p'}) => {
  'ok': true,
  'kind': 'receiveAddress',
  'network': kSignerNetwork,
  'address': _shielded(shielded),
  'frame': _frameOf(),
  'quantumSafe': {'address': _quantumSafe(quantum), 'frame': _frameOf()},
};

class _Presentation implements QrPresentationClient {
  final begins = <String>[], ends = <String>[];

  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async =>
      begins.add(id);

  @override
  Future<void> end(String id) async => ends.add(id);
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
  RecordingAccountService account,
  _Presentation presentation,
});

Future<_Harness> _open(
  WidgetTester tester, {
  GlobalKey? boundary,
  Brightness brightness = Brightness.light,
  bool reduced = false,
}) async {
  if (!const bool.hasEnvironment('VAULT_CAPTURE_DIRECTORY')) {
    tester.view
      ..physicalSize = const Size(375, 812)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final signer = VaultController(CustodyObservationNative());
  final account = RecordingAccountService();
  final presentation = _Presentation();
  // Rust draws a new shielded address on every read. The other one repeats.
  account.onReceiveAddressReveal = () async =>
      AccountDisplay.fromReceiveAddress(
        _receipt(
          shielded: 'qz'[(account.receiveAddressReveals.length - 1) % 2],
        ),
      );
  final controller = AppController(
    signer,
    passphraseService: PassphraseFake(),
    accountService: account,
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
          builder: (context, _) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
            child: ReceiveAddressScreen(
              controller: controller,
              presentationService: presentation,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (controller: controller, account: account, presentation: presentation);
}

/// A page on screen, found by the address it paints.
Finder _page(String address) => find.byWidgetPredicate(
  (widget) => widget is AddressBlock && widget.address == address,
);

double _opacity(WidgetTester tester, String address) => tester
    .widgetList<Opacity>(
      find.ancestor(of: _page(address), matching: find.byType(Opacity)),
    )
    .fold(1, (value, widget) => value * widget.opacity);

/// The page with [address] is on screen with its own QR, at least half opaque.
void _expectFilled(WidgetTester tester, String address, String reason) {
  expect(_page(address), findsOneWidget, reason: reason);
  expect(_opacity(tester, address), greaterThanOrEqualTo(.5), reason: reason);
  final layout = find.ancestor(
    of: _page(address),
    matching: find.byWidgetPredicate(
      (widget) => '${widget.runtimeType}' == '_ReceiveAddressLayout',
    ),
  );
  final player = tester.widget<QrFramePlayer>(
    find.descendant(of: layout, matching: find.byType(QrFramePlayer)),
  );
  expect(player.preparing, isFalse, reason: reason);
  expect(player.isClosed(), isFalse, reason: reason);
  expect(player.frameOpacity, 1, reason: reason);
}

List<Object?> _recordHaptics(WidgetTester tester) {
  final ticks = <Object?>[];
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'HapticFeedback.vibrate') ticks.add(call.arguments);
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return ticks;
}

void main() {
  if (const bool.hasEnvironment('VAULT_CAPTURE_DIRECTORY')) {
    setUpAll(loadCaptureFonts);
  }
  setUp(() => _selectNetwork(2));
  tearDown(() => _selectNetwork(1));

  test('one receipt carries a bounded Quantum-Safe address beside the shielded one', () {
    final valid = AccountDisplay.fromReceiveAddress(_receipt());
    expect(valid.receiveAddress, _shielded('q'));
    expect(valid.quantumSafe!.address, _quantumSafe('p'));
    expect(valid.quantumSafe!.frames, hasLength(1));
    valid.close();
    AccountDisplay withHalf(Object? half) => AccountDisplay.fromReceiveAddress({
      ..._receipt(),
      'quantumSafe': ?half,
    });
    // Rust encodes the address. Keep the presentation bounds independent of its alphabet.
    for (final address in ['b' * 8, 'b' * 128]) {
      final display = withHalf({'address': address, 'frame': _frameOf()});
      expect(display.quantumSafe!.address, address);
      display.close();
    }
    for (final half in <Object>[
      'address',
      {'address': _quantumSafe('p')},
      {'address': 1, 'frame': _frameOf()},
      {'address': 'b' * 7, 'frame': _frameOf()},
      {'address': 'b' * 129, 'frame': _frameOf()},
      {'address': _quantumSafe('p'), 'frame': _frameOf(), 'height': 1},
      {
        'address': _quantumSafe('p'),
        'frame': {'size': 21, 'modules': '1'},
      },
    ]) {
      expect(() => withHalf(half), throwsA(isA<Exception>()), reason: '$half');
    }
    expect(
      () =>
          AccountDisplay.fromReceiveAddress(_receipt()..remove('quantumSafe')),
      throwsA(isA<NativeFailure>()),
    );
  });

  test('Mainnet refuses a stale Testnet display', () async {
    final stale = _receipt();
    await _selectNetwork(1);
    expect(
      () => AccountDisplay.fromReceiveAddress(stale),
      throwsA(isA<NativeFailure>()),
    );
  });

  for (final network in [1, 2]) {
    testWidgets('network $network opens both addresses with one read', (
      tester,
    ) async {
      await _selectNetwork(network);
      final h = await _open(tester);
      expect(h.account.receiveAddressReveals, hasLength(1));
      expect(_page(_shielded('q')), findsOneWidget);
      // Handed over with the display, but not on screen until it is chosen.
      expect(_page(_quantumSafe('p')), findsNothing);
      expect(h.controller.accountDisplay!.quantumSafe, isNotNull);
      expect(find.text(ScreenCopy.rotateAddress), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final reduced in [false, true]) {
    testWidgets('a switch never shows an empty frame, reduced=$reduced', (
      tester,
    ) async {
      final h = await _open(tester, reduced: reduced);
      final display = h.controller.accountDisplay!;
      final addresses = {false: _shielded('q'), true: _quantumSafe('p')};
      final qr = vaultControl(VaultSemanticIds.receiveAddressQr);
      // Each page keeps its own plate on every return.
      final plates = {false: tester.getRect(qr)};
      for (final quantum in [true, false, true, false]) {
        await tester.tap(
          vaultControl(
            quantum
                ? VaultSemanticIds.receiveAddressQuantumSafe
                : VaultSemanticIds.receiveAddressShielded,
          ),
        );
        for (var frame = 0; frame < 25; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          final shown = [
            for (final address in addresses.values)
              if (_page(address).evaluate().isNotEmpty) address,
          ];
          // Either page alone is opaque; two pages sharing the screen are not
          // both faint.
          expect(shown, isNotEmpty, reason: 'frame $frame');
          for (final address in shown) {
            _expectFilled(tester, address, 'frame $frame');
          }
          expect(
            shown.map((address) => _opacity(tester, address)).reduce(math.max),
            greaterThanOrEqualTo(.75),
            reason: 'frame $frame',
          );
          if (reduced) expect(_page(addresses[!quantum]!), findsNothing);
        }
        expect(h.controller.receiveQuantumSafe, quantum);
        expect(_opacity(tester, addresses[quantum]!), 1);
        expect(_page(addresses[!quantum]!), findsNothing);
        final plate = tester.getRect(qr);
        expect(plate, plates.putIfAbsent(quantum, () => plate));
        expect(
          vaultControl(VaultSemanticIds.receiveAddressRotate).hitTestable(),
          quantum ? findsNothing : findsOneWidget,
        );
      }
      // One read, one lease and one shielded address for every switch.
      expect(h.controller.accountDisplay, same(display));
      expect(h.account.receiveAddressReveals, hasLength(1));
      expect(h.account.cancellations, isEmpty);
      expect(h.presentation.begins, hasLength(1));
      expect(h.presentation.ends, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a swipe follows the finger and ticks once at the half', (
    tester,
  ) async {
    final ticks = _recordHaptics(tester);
    final h = await _open(tester);
    final start = tester.getCenter(
      vaultControl(VaultSemanticIds.receiveAddressQr),
    );
    final finger = await tester.startGesture(start);
    for (var step = 0; step < 4; step++) {
      await finger.moveBy(const Offset(-40, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    // Both pages are filled while they share the screen.
    _expectFilled(tester, _shielded('q'), 'leaving');
    _expectFilled(tester, _quantumSafe('p'), 'incoming');
    expect(h.controller.receiveQuantumSafe, isFalse);
    expect(ticks, isEmpty);
    for (var step = 0; step < 14; step++) {
      await finger.moveBy(const Offset(-25, 0));
      await tester.pump(const Duration(milliseconds: 16));
      _expectFilled(tester, _quantumSafe('p'), 'incoming $step');
    }
    expect(h.controller.receiveQuantumSafe, isTrue);
    expect(ticks, ['HapticFeedbackType.mediumImpact']);
    await finger.up();
    await tester.pumpAndSettle();
    expect(_opacity(tester, _quantumSafe('p')), 1);
    expect(_page(_shielded('q')), findsNothing);
    expect(ticks, hasLength(1));

    // Past the last page there is nowhere to go.
    await tester.fling(
      vaultControl(VaultSemanticIds.receiveAddressQr),
      const Offset(-250, 0),
      1200,
    );
    await tester.pumpAndSettle();
    expect(h.controller.receiveQuantumSafe, isTrue);
    expect(ticks, hasLength(1));

    // A short flick is enough to go back, and a tap ticks once too.
    await tester.fling(
      vaultControl(VaultSemanticIds.receiveAddressQr),
      const Offset(80, 0),
      1200,
    );
    await tester.pumpAndSettle();
    expect(h.controller.receiveQuantumSafe, isFalse);
    expect(_opacity(tester, _shielded('q')), 1);
    expect(ticks, hasLength(2));
    await tester.tap(vaultControl(VaultSemanticIds.receiveAddressQuantumSafe));
    await tester.pumpAndSettle();
    expect(ticks, hasLength(3));
    expect(h.account.receiveAddressReveals, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a swipe let go early returns without a tick', (tester) async {
    final ticks = _recordHaptics(tester);
    final h = await _open(tester);
    final finger = await tester.startGesture(
      tester.getCenter(vaultControl(VaultSemanticIds.receiveAddressQr)),
    );
    for (var step = 0; step < 5; step++) {
      await finger.moveBy(const Offset(-20, 0));
      await tester.pump(const Duration(milliseconds: 100));
    }
    // Hold still, so the release is not a fling.
    await tester.pump(const Duration(milliseconds: 300));
    await finger.up();
    await tester.pumpAndSettle();
    expect(h.controller.receiveQuantumSafe, isFalse);
    expect(_opacity(tester, _shielded('q')), 1);
    expect(_page(_quantumSafe('p')), findsNothing);
    expect(ticks, isEmpty);
  });

  testWidgets('Reduce Motion switches a swipe without sliding', (tester) async {
    final ticks = _recordHaptics(tester);
    final h = await _open(tester, reduced: true);
    final qr = vaultControl(VaultSemanticIds.receiveAddressQr);
    final plate = tester.getRect(qr);
    final finger = await tester.startGesture(tester.getCenter(qr));
    for (var step = 0; step < 12; step++) {
      await finger.moveBy(const Offset(-25, 0));
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.getRect(qr), plate, reason: 'step $step');
      expect(_page(_quantumSafe('p')), findsNothing);
    }
    await finger.up();
    await tester.pump();
    expect(h.controller.receiveQuantumSafe, isTrue);
    expect(_opacity(tester, _quantumSafe('p')), 1);
    expect(_page(_shielded('q')), findsNothing);
    expect(ticks, hasLength(1));
  });

  testWidgets(
    'only Rotate reads again, and it keeps the Quantum-Safe address',
    (tester) async {
      final h = await _open(tester);
      await tester.tap(vaultControl(VaultSemanticIds.receiveAddressRotate));
      await tester.pumpAndSettle();
      expect(h.account.receiveAddressReveals, hasLength(2));
      expect(_page(_shielded('z')), findsOneWidget);
      await tester.tap(
        vaultControl(VaultSemanticIds.receiveAddressQuantumSafe),
      );
      await tester.pumpAndSettle();
      expect(_page(_quantumSafe('p')), findsOneWidget);
      expect(find.textContaining('· transparent'), findsOneWidget);
      await h.controller.rotateReceiveAddress();
      expect(h.account.receiveAddressReveals, hasLength(2));
      await tester.tap(vaultControl(VaultSemanticIds.receiveAddressShielded));
      await tester.pumpAndSettle();
      expect(_page(_shielded('z')), findsOneWidget);
      expect(h.account.receiveAddressReveals, hasLength(2));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('only the chosen page is in the accessibility tree', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _open(tester);
    expect(find.semantics.byLabel(_shielded('q')), findsOne);
    expect(find.semantics.byLabel(_quantumSafe('p')), findsNothing);
    await tester.tap(vaultControl(VaultSemanticIds.receiveAddressQuantumSafe));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.semantics.byLabel(_shielded('q')), findsNothing);
    expect(find.semantics.byLabel(_quantumSafe('p')), findsOne);
    await tester.pumpAndSettle();
    semantics.dispose();
  });

  testWidgets('closing erases both addresses at once', (tester) async {
    final h = await _open(tester);
    final display = h.controller.accountDisplay!;
    await tester.tap(vaultControl(VaultSemanticIds.receiveAddressQuantumSafe));
    await tester.pump(const Duration(milliseconds: 100));
    final closing = h.controller.closeAccountReveal(returnHome: false);
    await tester.pump();
    expect(display.isClosed, isTrue);
    for (final address in [_shielded('q'), _quantumSafe('p')]) {
      expect(
        find.byWidgetPredicate(
          (widget) => widget is AddressBlock && widget.address == address,
          skipOffstage: false,
        ),
        findsNothing,
      );
    }
    await closing;
  });

  testWidgets('a cancelled reveal keeps My address open with a retry', (
    tester,
  ) async {
    final h = await _open(tester);
    final reveal = h.account.onReceiveAddressReveal!;
    h.account.onReceiveAddressReveal = () async =>
        throw const NativeFailure('vault_cancelled');
    await tester.tap(vaultControl(VaultSemanticIds.receiveAddressRotate));
    await tester.pumpAndSettle();
    expect(h.controller.stage, AppStage.accountReveal);
    expect(h.controller.accountDisplay, isNull);
    expect(h.controller.accountMessage, isNull);
    expect(find.text(ScreenCopy.addressCannotBeShown), findsNothing);
    h.account.onReceiveAddressReveal = reveal;
    await tester.tap(find.text(ScreenCopy.showMyAddress));
    await tester.pumpAndSettle();
    expect(h.account.receiveAddressReveals, hasLength(3));
    expect(_page(_shielded('q')), findsOneWidget);
    expect(find.text(ScreenCopy.showMyAddress), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a refused reveal is unavailable, not a custody warning', (
    tester,
  ) async {
    // Native code reports a refused viewing context or selection as
    // unavailable (iOS) or denied; neither is a sign of damaged custody.
    for (final code in ['vault_unavailable', 'vault_denied']) {
      final h = await _open(tester);
      h.account.onReceiveAddressReveal = () async => throw NativeFailure(code);
      await tester.tap(vaultControl(VaultSemanticIds.receiveAddressRotate));
      await tester.pumpAndSettle();
      expect(h.controller.accountDisplay, isNull, reason: code);
      expect(
        h.controller.accountMessage,
        AppMessage.accountRevealActive,
        reason: code,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    }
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
        expect(h.controller.receiveQuantumSafe, isTrue);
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
