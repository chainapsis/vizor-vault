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
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/account/screens/account_screen.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'support/current_account_display_fixture.dart';
import 'support/account_display_native_fake.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart' show precacheVisibleImages;
import 'support/passphrase_fakes.dart';
import 'support/vault_semantic_finders.dart';

/// The selected network's account display, with or without post-quantum keys.
AccountDisplay _display({required bool includePostQuantumKeys}) =>
    AccountDisplay.fromNative(
      currentAccountDisplayFixture((m) {
        if (includePostQuantumKeys) m['quantumStorage'] = true;
      }),
    );

class _Account extends RecordingAccountService
    implements QuantumStorageAccountClient {
  final postQuantumReveals = <String>[];
  Future<AccountDisplay> Function()? onPostQuantumReveal;

  @override
  Future<AccountDisplay> revealPostQuantumAccount(String id) async {
    postQuantumReveals.add(id);
    if (onPostQuantumReveal == null) {
      throw const NativeFailure('vault_cancelled');
    }
    return onPostQuantumReveal!();
  }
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

/// Connect Vizor Wallet on [network] without a signing setting.
Future<_Harness> _open(
  WidgetTester tester, {
  required int network,
  Size size = const Size(393, 852),
  double scale = 1,
}) async {
  await _selectNetwork(network);
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
  tester.view.viewPadding = const FakeViewPadding(top: 47, bottom: 34);
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  addTearDown(tester.view.reset);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final signer = VaultController(CustodyObservationNative());
  final account = _Account();
  account.onReveal = () async => _display(includePostQuantumKeys: false);
  account.onPostQuantumReveal = () async =>
      _display(includePostQuantumKeys: true);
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

void main() {
  tearDown(() => _selectNetwork(1));

  for (final network in [1, 2]) {
    testWidgets(
      'expired account QR points to the available actions on network $network',
      (tester) async {
        final harness = await _open(tester, network: network);
        Future<AccountDisplay> expire() async =>
            throw const NativeFailure('vault_expired');
        harness.account.onReveal = expire;
        harness.account.onPostQuantumReveal = expire;
        await tester.tap(vaultControl(VaultSemanticIds.accountExportApprove));
        await tester.pumpAndSettle();
        expect(harness.controller.accountDisplay, isNull);
        expect(harness.controller.accountAcknowledged, isFalse);
        expect(
          find.text('Account QR expired. Choose a QR again.').hitTestable(),
          findsOneWidget,
        );
      },
    );
  }

  for (final (size, scale) in const [
    (Size(320, 568), 2.0),
    (Size(320, 740), 2.0),
    (Size(393, 852), 1.0),
  ]) {
    for (final postQuantum in [true, false]) {
      testWidgets(
        'Testnet $size at $scale reaches ${postQuantum ? "post-quantum keys" : "Shielded only"}',
        (tester) async {
          final harness = await _open(
            tester,
            network: 2,
            size: size,
            scale: scale,
          );
          final back = vaultControl(VaultSemanticIds.actionBack);
          final primary = vaultControl(VaultSemanticIds.accountExportApprove);
          final alternate = vaultControl(
            VaultSemanticIds.accountExportShieldedOnly,
          );
          final page = find.byType(Scrollable).first;
          expect(tester.getSize(page).height, greaterThan(0));
          expect(
            tester.getRect(back).bottom,
            lessThanOrEqualTo(tester.getRect(page).top),
          );
          expect(
            tester.getRect(page).bottom,
            lessThanOrEqualTo(tester.getRect(primary).top),
          );
          expect(back.hitTestable(), findsOneWidget);
          expect(primary.hitTestable(), findsOneWidget);
          final pinned = tester.getRect(primary);
          await tester.drag(page, const Offset(0, -120));
          await tester.pumpAndSettle();
          expect(tester.getRect(primary), pinned);
          if (!postQuantum) {
            await tester.ensureVisible(alternate);
            await tester.pumpAndSettle();
            expect(alternate.hitTestable(), findsOneWidget);
            await tester.tap(alternate);
            await tester.pumpAndSettle();
          }
          expect(tester.getSemantics(primary).label, 'Show QR');
          expect(harness.account.reveals, isEmpty);
          expect(harness.account.postQuantumReveals, isEmpty);
          await tester.tap(primary);
          await tester.pumpAndSettle();
          expect(
            harness.account.postQuantumReveals,
            hasLength(postQuantum ? 1 : 0),
          );
          expect(harness.account.reveals, hasLength(postQuantum ? 0 : 1));
          expect(
            harness.controller.accountDisplay!.carriesPostQuantumKeys,
            postQuantum,
          );
          final qr = find.byKey(const ValueKey('qr-plate-square'));
          await tester.ensureVisible(qr);
          await tester.pumpAndSettle();
          final rect = tester.getRect(qr);
          final viewport = tester.getRect(
            find.ancestor(of: qr, matching: find.byType(Scrollable)).first,
          );
          expect(rect.width, inInclusiveRange(272, 327));
          expect(rect.height, rect.width);
          expect(rect.left, greaterThanOrEqualTo(24));
          expect(rect.right, lessThanOrEqualTo(size.width - 24));
          expect(rect.top, greaterThanOrEqualTo(viewport.top));
          expect(rect.bottom, lessThanOrEqualTo(viewport.bottom));
          final done = vaultControl(VaultSemanticIds.accountExportHide);
          expect(done.hitTestable(), findsOneWidget);
          if (postQuantum) {
            final badge = find.text(ScreenCopy.carriesPostQuantumKeys);
            await tester.ensureVisible(badge);
            await tester.pumpAndSettle();
            expect(badge.hitTestable(), findsOneWidget);
            expect(
              tester.getRect(badge).right,
              lessThanOrEqualTo(size.width - 24),
            );
          } else {
            expect(find.text(ScreenCopy.carriesPostQuantumKeys), findsNothing);
          }
          expect(done.hitTestable(), findsOneWidget);
          await tester.tap(done);
          await tester.pumpAndSettle();
          expect(harness.controller.accountDisplay, isNull);
        },
      );
    }
  }

  testWidgets('Testnet offers both account QRs without a signing setting', (
    tester,
  ) async {
    final harness = await _open(tester, network: 2);
    expect(harness.controller.accountPostQuantumKeysAvailable, isTrue);
    expect(find.text(ScreenCopy.showQr), findsOneWidget);
    expect(find.text(ScreenCopy.shieldedOnly), findsOneWidget);
    await tester.tap(vaultControl(VaultSemanticIds.accountExportShieldedOnly));
    await tester.pumpAndSettle();
    await tester.tap(vaultControl(VaultSemanticIds.accountExportApprove));
    await tester.pumpAndSettle();
    expect(harness.account.reveals, hasLength(1));
    expect(harness.account.postQuantumReveals, isEmpty);
    expect(harness.controller.accountDisplay!.carriesPostQuantumKeys, isFalse);
  });

  test('Post-quantum keys must match the selected network', () async {
    await _selectNetwork(2);
    final plain = _display(includePostQuantumKeys: false);
    expect(plain.carriesPostQuantumKeys, isFalse);
    final carrying = _display(includePostQuantumKeys: true);
    expect(carrying.carriesPostQuantumKeys, isTrue);
    expect(carrying.frames, hasLength(2));
    for (final value in <Object?>[false, 1, 'true', null]) {
      expect(
        () => AccountDisplay.fromNative(
          currentAccountDisplayFixture((m) => m['quantumStorage'] = value),
        ),
        throwsA(isA<NativeFailure>()),
        reason: '$value',
      );
    }
    await _selectNetwork(1);
    expect(
      _display(includePostQuantumKeys: true).carriesPostQuantumKeys,
      isTrue,
    );
    expect(
      () => AccountDisplay.fromNative(
        currentAccountDisplayFixture(
          (m) => m.addAll({'network': 'testnet', 'quantumStorage': true}),
        ),
      ),
      throwsA(isA<NativeFailure>()),
    );
    expect(
      _display(includePostQuantumKeys: false).carriesPostQuantumKeys,
      isFalse,
    );
  });

  // Each page renders in its own test, so no state carries from one to the next.
  final rendered = <String, Uint8List>{};
  for (final network in [1, 2]) {
    testWidgets('render account QR choices on network $network', (
      tester,
    ) async {
      final harness = await _open(tester, network: network);
      expect(harness.controller.accountPostQuantumKeysAvailable, isTrue);
      expect(find.text(ScreenCopy.showQr), findsOneWidget);
      expect(find.text(ScreenCopy.shieldedOnly), findsOneWidget);
      rendered['$network'] = await _pixels(tester, harness.boundary);
    });
  }

  test('Both networks show the same account QR choices', () {
    expect(rendered['2'], equals(rendered['1']!));
  });

  testWidgets('Testnet splits the two account QRs', (tester) async {
    final harness = await _open(tester, network: 2);
    expect(find.text('Show account QR'), findsNothing);
    expect(
      find.text('Choose what to include in the QR. Tap Show QR, then confirm.'),
      findsOneWidget,
    );
    expect(find.text('Tap Show account QR below.'), findsNothing);
    final primary = vaultControl(VaultSemanticIds.accountExportApprove);
    expect(tester.getSemantics(primary).label, ScreenCopy.showQr);
    final shielded = vaultControl(VaultSemanticIds.accountExportShieldedOnly);
    final postQuantum = vaultControl(VaultSemanticIds.accountExportPostQuantum);
    expect(
      find.text('Post-quantum payments are public on chain.'),
      findsOneWidget,
    );
    expect(find.text('You can add post-quantum keys later.'), findsOneWidget);
    expect(
      tester.getRect(postQuantum).bottom,
      lessThanOrEqualTo(tester.getRect(shielded).top),
    );
    expect(
      tester.getRect(shielded).bottom,
      lessThanOrEqualTo(tester.getRect(primary).top),
    );
    for (final row in [shielded, postQuantum]) {
      expect(
        tester.getSemantics(row).getSemanticsData().flagsCollection.isChecked,
        ui.CheckedState.isFalse,
      );
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(
        tester.getSemantics(row).getSemanticsData().flagsCollection.isChecked,
        ui.CheckedState.isTrue,
      );
      expect(harness.account.reveals, isEmpty);
      expect(harness.account.postQuantumReveals, isEmpty);
    }
    await tester.tap(primary);
    await tester.pumpAndSettle();
    expect(harness.account.postQuantumReveals, hasLength(1));
    expect(harness.account.reveals, isEmpty);
    final display = harness.controller.accountDisplay!;
    expect(display.carriesPostQuantumKeys, isTrue);
    expect(find.text(ScreenCopy.carriesShielded), findsOneWidget);
    expect(find.text(ScreenCopy.carriesPostQuantumKeys), findsOneWidget);
  });

  testWidgets('shielded only takes the account QR without keys', (
    tester,
  ) async {
    final harness = await _open(tester, network: 2);
    await tester.tap(vaultControl(VaultSemanticIds.accountExportShieldedOnly));
    await tester.pumpAndSettle();
    await tester.tap(vaultControl(VaultSemanticIds.accountExportApprove));
    await tester.pumpAndSettle();
    expect(harness.account.reveals, hasLength(1));
    expect(harness.account.postQuantumReveals, isEmpty);
    expect(harness.controller.accountDisplay!.carriesPostQuantumKeys, isFalse);
    expect(find.text(ScreenCopy.carriesShielded), findsNothing);
    expect(find.text(ScreenCopy.carriesPostQuantumKeys), findsNothing);
    expect(find.text(ScreenCopy.done), findsOneWidget);
  });

  testWidgets('the pills follow what native code returned, not the button', (
    tester,
  ) async {
    // Either path refuses an account QR of the other kind and shows nothing.
    for (final includePostQuantumKeys in [true, false]) {
      final harness = await _open(tester, network: 2);
      harness.account.onReveal = () async =>
          _display(includePostQuantumKeys: true);
      harness.account.onPostQuantumReveal = () async =>
          _display(includePostQuantumKeys: false);
      if (!includePostQuantumKeys) {
        await tester.tap(
          vaultControl(VaultSemanticIds.accountExportShieldedOnly),
        );
        await tester.pumpAndSettle();
      }
      await tester.tap(vaultControl(VaultSemanticIds.accountExportApprove));
      await tester.pumpAndSettle();
      expect(harness.controller.accountDisplay, isNull);
      expect(harness.controller.accountMessage, isNotNull);
      expect(find.text(ScreenCopy.carriesPostQuantumKeys), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    }
    // Mainnet shielded-only export carries no keys.
    final plain = await _open(tester, network: 1);
    await tester.tap(vaultControl(VaultSemanticIds.accountExportShieldedOnly));
    await tester.pumpAndSettle();
    await tester.tap(vaultControl(VaultSemanticIds.accountExportApprove));
    await tester.pumpAndSettle();
    expect(plain.account.reveals, hasLength(1));
    expect(plain.controller.accountDisplay!.carriesPostQuantumKeys, isFalse);
    expect(find.text(ScreenCopy.carriesPostQuantumKeys), findsNothing);
  });

  testWidgets(
    'a refused post-quantum keys account QR is unavailable, not a custody warning',
    (tester) async {
      for (final code in ['vault_unavailable', 'vault_denied']) {
        final harness = await _open(tester, network: 2);
        harness.account.onPostQuantumReveal = () async =>
            throw NativeFailure(code);
        await tester.tap(vaultControl(VaultSemanticIds.accountExportApprove));
        await tester.pumpAndSettle();
        expect(harness.account.postQuantumReveals, hasLength(1), reason: code);
        expect(
          harness.controller.accountMessage,
          AppMessage.accountRevealActive,
          reason: code,
        );
        await tester.pumpWidget(const SizedBox.shrink());
      }
      // The account QR without keys keeps its message for the same refusal.
      final plain = await _open(tester, network: 2);
      plain.account.onReveal = () async =>
          throw const NativeFailure('vault_unavailable');
      await tester.tap(
        vaultControl(VaultSemanticIds.accountExportShieldedOnly),
      );
      await tester.pumpAndSettle();
      await tester.tap(vaultControl(VaultSemanticIds.accountExportApprove));
      await tester.pumpAndSettle();
      expect(plain.controller.accountMessage, AppMessage.accountRevealActive);
    },
  );

  testWidgets('Mainnet can reveal the account QR with keys', (tester) async {
    final harness = await _open(tester, network: 1);
    await tester.tap(vaultControl(VaultSemanticIds.accountExportApprove));
    await tester.pumpAndSettle();
    expect(harness.account.postQuantumReveals, hasLength(1));
    expect(harness.account.reveals, isEmpty);
    expect(harness.controller.accountDisplay!.carriesPostQuantumKeys, isTrue);
  });
}
