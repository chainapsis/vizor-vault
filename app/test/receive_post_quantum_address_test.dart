import 'support/receive_address_fixture.dart';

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
import 'package:vizor_vault/core/design/widgets/grouped.dart' show GroupCard;
import 'package:vizor_vault/core/design/widgets/review_parts.dart'
    show AddressBlock;
import 'package:vizor_vault/core/l10n/vault_l10n.dart';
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

String _postQuantum(String seed) =>
    '${kSignerNetwork == 'mainnet' ? 'tu1' : 'tutest1'}${seed * 88}';
String _shielded(String seed) =>
    '${kSignerNetwork == 'mainnet' ? 'u1' : 'utest1'}${seed * 104}';

Map<String, Object> _receipt({
  String shielded = 'q',
  String postQuantum = 'p',
}) => {
  'ok': true,
  'kind': 'receiveAddress',
  'network': kSignerNetwork,
  'address': _shielded(shielded),
  'frameSize': 21,
  'quantumSafe': {'address': _postQuantum(postQuantum), 'frameSize': 21},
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
  account.onReceiveAddressReveal = () async => receiveDisplayFixture(
    _receipt(shielded: 'qz'[(account.receiveAddressReveals.length - 1) % 2]),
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

/// The plates can share the screen, but only the nearer one's address is shown.
void _expectFilled(WidgetTester tester, String address, String reason) {
  expect(_page(address), findsOneWidget, reason: reason);
  expect(_opacity(tester, address), greaterThanOrEqualTo(.5), reason: reason);
  final players = tester.widgetList<QrFramePlayer>(find.byType(QrFramePlayer));
  expect(players, isNotEmpty, reason: reason);
  for (final player in players) {
    expect(player.preparing, isFalse, reason: reason);
    expect(player.isClosed(), isFalse, reason: reason);
    expect(player.frameOpacity, 1, reason: reason);
  }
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

  testWidgets('the address kinds follow a language change', (tester) async {
    addTearDown(() => applyVaultLanguage(AppLanguage.en));
    await _open(tester);
    expect(find.text('Shielded'), findsOneWidget);
    expect(find.text('Post-quantum'), findsOneWidget);

    applyVaultLanguage(AppLanguage.ko);
    rebuildForLanguage(tester.element(find.byType(MaterialApp)));
    await tester.pumpAndSettle();
    expect(find.text('Shielded'), findsNothing);
    expect(find.text('Post-quantum'), findsNothing);
    expect(find.text(ScreenCopy.shieldedAddressKind), findsOneWidget);
    expect(find.text(ScreenCopy.postQuantumAddressKind), findsOneWidget);
  });

  test('one receipt carries a bounded post-quantum address beside the shielded one', () {
    final valid = receiveDisplayFixture(_receipt());
    expect(valid.receiveAddress, _shielded('q'));
    expect(valid.postQuantum!.address, _postQuantum('p'));
    expect(valid.postQuantum!.frames, hasLength(1));
    valid.close();
    AccountDisplay withHalf(Object? half) =>
        receiveDisplayFixture({..._receipt(), 'quantumSafe': ?half});
    // Rust encodes the address. Keep the presentation bounds independent of its alphabet.
    for (final address in ['b' * 8, 'b' * 128]) {
      final display = withHalf({'address': address, 'frameSize': 21});
      expect(display.postQuantum!.address, address);
      display.close();
    }
    for (final half in <Object>[
      'address',
      {'address': _postQuantum('p')},
      {'address': 1, 'frameSize': 21},
      {'address': 'b' * 7, 'frameSize': 21},
      {'address': 'b' * 129, 'frameSize': 21},
      {'address': _postQuantum('p'), 'frameSize': 21, 'height': 1},
      {'address': _postQuantum('p'), 'frameSize': 22},
    ]) {
      expect(() => withHalf(half), throwsA(isA<Exception>()), reason: '$half');
    }
    expect(
      () => receiveDisplayFixture(_receipt()..remove('quantumSafe')),
      throwsA(isA<NativeFailure>()),
    );
  });

  test('Mainnet refuses a stale Testnet display', () async {
    final stale = _receipt();
    await _selectNetwork(1);
    expect(() => receiveDisplayFixture(stale), throwsA(isA<NativeFailure>()));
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
      expect(_page(_postQuantum('p')), findsNothing);
      expect(h.controller.accountDisplay!.postQuantum, isNotNull);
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
      final addresses = {false: _shielded('q'), true: _postQuantum('p')};
      final qr = vaultControl(VaultSemanticIds.receiveAddressQr);
      // Each page keeps its own plate on every return.
      final plates = {false: tester.getRect(qr)};
      for (final postQuantum in [true, false, true, false]) {
        await tester.tap(
          vaultControl(
            postQuantum
                ? VaultSemanticIds.receiveAddressPostQuantum
                : VaultSemanticIds.receiveAddressShielded,
          ),
        );
        for (var frame = 0; frame < 25; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          final shown = [
            for (final address in addresses.values)
              if (_page(address).evaluate().isNotEmpty) address,
          ];
          expect(shown, hasLength(1), reason: 'frame $frame');
          _expectFilled(tester, shown.single, 'frame $frame');
          expect(_opacity(tester, shown.single), 1, reason: 'frame $frame');
          if (reduced) expect(_page(addresses[!postQuantum]!), findsNothing);
        }
        expect(h.controller.receivePostQuantum, postQuantum);
        expect(_opacity(tester, addresses[postQuantum]!), 1);
        expect(_page(addresses[!postQuantum]!), findsNothing);
        final plate = tester.getRect(qr);
        expect(plate, plates.putIfAbsent(postQuantum, () => plate));
        expect(
          vaultControl(VaultSemanticIds.receiveAddressRotate).hitTestable(),
          postQuantum ? findsNothing : findsOneWidget,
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

  testWidgets(
    'only the selected address opens full screen and keeps its lease',
    (tester) async {
      final h = await _open(tester);
      final display = h.controller.accountDisplay!;
      final qr = vaultControl(VaultSemanticIds.receiveAddressQr);
      for (final frame in [
        display.frames.single,
        display.postQuantum!.frames.single,
      ]) {
        await tester.tap(qr);
        await tester.pumpAndSettle();
        expect(
          vaultControl(VaultSemanticIds.qrCloseFullscreen),
          findsOneWidget,
        );
        final painted = tester.widget<CustomPaint>(
          find.byWidgetPredicate(
            (w) => w is CustomPaint && w.painter is QrMatrixPainter,
          ),
        );
        expect((painted.painter! as QrMatrixPainter).frame, same(frame));
        await tester.tap(qr);
        await tester.pumpAndSettle();
        expect(vaultControl(VaultSemanticIds.qrCloseFullscreen), findsNothing);
        if (!h.controller.receivePostQuantum) {
          final center = tester.getCenter(qr);
          await tester.tap(
            vaultControl(VaultSemanticIds.receiveAddressPostQuantum),
          );
          // A tap on the departing plate must never open the old address.
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 30));
          await tester.tapAt(center);
          await tester.pump();
          expect(
            vaultControl(VaultSemanticIds.qrCloseFullscreen),
            findsNothing,
          );
          await tester.pumpAndSettle();
        }
      }
      expect(h.presentation.begins, hasLength(1));
      expect(h.presentation.ends, isEmpty);
      expect(h.controller.accountDisplay, same(display));
    },
  );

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
    // Both QR plates are filled, with one stationary address underneath.
    expect(find.byType(QrFramePlayer), findsNWidgets(2));
    _expectFilled(tester, _shielded('q'), 'leaving');
    expect(h.controller.receivePostQuantum, isFalse);
    expect(ticks, isEmpty);
    for (var step = 0; step < 14; step++) {
      await finger.moveBy(const Offset(-25, 0));
      await tester.pump(const Duration(milliseconds: 16));
      _expectFilled(
        tester,
        h.controller.receivePostQuantum ? _postQuantum('p') : _shielded('q'),
        'incoming $step',
      );
    }
    expect(h.controller.receivePostQuantum, isTrue);
    expect(ticks, ['HapticFeedbackType.mediumImpact']);
    await finger.up();
    await tester.pumpAndSettle();
    expect(_opacity(tester, _postQuantum('p')), 1);
    expect(_page(_shielded('q')), findsNothing);
    expect(ticks, hasLength(1));

    // Past the last page there is nowhere to go.
    await tester.fling(
      vaultControl(VaultSemanticIds.receiveAddressQr),
      const Offset(-250, 0),
      1200,
    );
    await tester.pumpAndSettle();
    expect(h.controller.receivePostQuantum, isTrue);
    expect(ticks, hasLength(1));

    // A short flick is enough to go back, and a tap ticks once too.
    await tester.fling(
      vaultControl(VaultSemanticIds.receiveAddressQr),
      const Offset(80, 0),
      1200,
    );
    await tester.pumpAndSettle();
    expect(h.controller.receivePostQuantum, isFalse);
    expect(_opacity(tester, _shielded('q')), 1);
    expect(ticks, hasLength(2));
    await tester.tap(vaultControl(VaultSemanticIds.receiveAddressPostQuantum));
    await tester.pumpAndSettle();
    expect(ticks, hasLength(3));
    expect(h.account.receiveAddressReveals, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'only the QR slides during swipes and taps between unequal addresses',
    (tester) async {
      final h = await _open(tester);
      final card = find.byType(GroupCard);
      final text = find.byType(AddressBlock);
      final before = tester.getRect(card);
      final origin = tester.getTopLeft(text);
      final plate = find.byType(QrFramePlayer);
      final center = tester.getCenter(plate);
      final display = h.controller.accountDisplay!;
      void expectFixed() {
        expect(card, findsOneWidget);
        expect(tester.getRect(card), before);
        expect(text, findsOneWidget);
        expect(tester.getTopLeft(text), origin);
        final nearest = tester
            .widgetList<QrFramePlayer>(plate)
            .reduce(
              (a, b) =>
                  (tester.getCenter(find.byWidget(a)) - center).distance <
                      (tester.getCenter(find.byWidget(b)) - center).distance
                  ? a
                  : b,
            );
        expect(
          tester.widget<AddressBlock>(text).address,
          identical(nearest.frames, display.frames)
              ? display.receiveAddress
              : display.postQuantum!.address,
        );
      }

      final drag = await tester.startGesture(center);
      for (var step = 0; step < 11; step++) {
        await drag.moveBy(const Offset(-24, 0));
        await tester.pump(const Duration(milliseconds: 16));
        expectFixed();
      }
      expect(tester.getCenter(plate.first).dx, lessThan(center.dx));
      await drag.up();
      await tester.pumpAndSettle();
      expectFixed();
      expect(_page(_postQuantum('p')), findsOneWidget);
      await tester.tap(vaultControl(VaultSemanticIds.receiveAddressShielded));
      for (var i = 0; i < 22; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expectFixed();
      }
      expect(_page(_shielded('q')), findsOneWidget);
      expect(h.account.receiveAddressReveals, hasLength(1));
    },
  );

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
    expect(h.controller.receivePostQuantum, isFalse);
    expect(_opacity(tester, _shielded('q')), 1);
    expect(_page(_postQuantum('p')), findsNothing);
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
      expect(_page(_postQuantum('p')), findsNothing);
    }
    await finger.up();
    await tester.pump();
    expect(h.controller.receivePostQuantum, isTrue);
    expect(_opacity(tester, _postQuantum('p')), 1);
    expect(_page(_shielded('q')), findsNothing);
    expect(ticks, hasLength(1));
  });

  testWidgets(
    'only Rotate reads again, and it keeps the post-quantum address',
    (tester) async {
      final h = await _open(tester);
      await tester.tap(vaultControl(VaultSemanticIds.receiveAddressRotate));
      await tester.pumpAndSettle();
      expect(h.account.receiveAddressReveals, hasLength(2));
      expect(_page(_shielded('z')), findsOneWidget);
      await tester.tap(
        vaultControl(VaultSemanticIds.receiveAddressPostQuantum),
      );
      await tester.pumpAndSettle();
      expect(_page(_postQuantum('p')), findsOneWidget);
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
    expect(find.semantics.byLabel(_postQuantum('p')), findsNothing);
    await tester.tap(vaultControl(VaultSemanticIds.receiveAddressPostQuantum));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.semantics.byLabel(_shielded('q')), findsNothing);
    expect(find.semantics.byLabel(_postQuantum('p')), findsOne);
    await tester.pumpAndSettle();
    semantics.dispose();
  });

  testWidgets('closing erases both addresses at once', (tester) async {
    final h = await _open(tester);
    final display = h.controller.accountDisplay!;
    await tester.tap(vaultControl(VaultSemanticIds.receiveAddressPostQuantum));
    await tester.pump(const Duration(milliseconds: 100));
    final closing = h.controller.closeAccountReveal(returnHome: false);
    await tester.pump();
    expect(display.isClosed, isTrue);
    for (final address in [_shielded('q'), _postQuantum('p')]) {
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
      testWidgets('capture My address with post-quantum at ${viewport.name}', (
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
          primaryControls: [ScreenCopy.done],
        );
        await tester.tap(
          vaultControl(VaultSemanticIds.receiveAddressPostQuantum),
        );
        await tester.pumpAndSettle();
        expect(h.controller.receivePostQuantum, isTrue);
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'receive-quantum-safe',
          viewport: viewport,
          primaryControls: [ScreenCopy.done],
        );
      });
    }
  }
}
