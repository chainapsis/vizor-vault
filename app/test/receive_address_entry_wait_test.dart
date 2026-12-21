import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart' show AppStage;
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/copy/app_copy.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/motion/reveal.dart';
import 'package:vizor_vault/core/design/motion/vault_motion.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/account/screens/receive_address_screen.dart';
import 'package:vizor_vault/features/home/screens/home_content.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/receive_address_fixture.dart';
import 'support/vault_semantic_finders.dart';

// Public synthetic parser-valid display data; no wallet material is disclosed.
AccountDisplay _display(String symbol) => AccountDisplay.fromReceiveAddress({
  'ok': true,
  'kind': 'receiveAddress',
  'quantumSafe': quantumSafeHalfFixture(),
  'network': kSignerNetwork,
  'address': '${kSignerNetwork == 'mainnet' ? 'u1' : 'utest1'}${symbol * 76}',
  'frame': {'size': 21, 'modules': '1' * (21 * 21)},
});

Future<void> _flush() => Future<void>.delayed(Duration.zero);

Future<void> _paint(WidgetTester tester) async {
  await tester.runAsync(_flush);
  await tester.pump();
  await tester.runAsync(_flush);
  await tester.pump();
  await tester.runAsync(_flush);
}

void main() {
  Future<RetirementRig> mount(WidgetTester tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final rig = RetirementRig();
    final messenger = tester.binding.defaultBinaryMessenger;
    const channel = MethodChannel('com.keplr.vizor.vault/native');
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'beginQrPresentation' ||
          call.method == 'endQrPresentation') {
        final args = call.arguments as Map;
        if (call.method == 'beginQrPresentation') {
          expect(args['boostBrightness'], isFalse);
        }
        return {
          'version': 1,
          'id': args['id'],
          'status': call.method == 'beginQrPresentation' ? 'active' : 'ended',
        };
      }
      return null;
    });
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await rig.dispose();
      messenger.setMockMethodCallHandler(channel, null);
    });
    await rig.app.refreshInventory();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(controller: rig.app),
      ),
    );
    await tester.pumpAndSettle();
    return rig;
  }

  Future<void> open(WidgetTester tester) async {
    final address = vaultControl(VaultSemanticIds.homeShowMyAddress);
    await tester.ensureVisible(address);
    await tester.pumpAndSettle();
    await tester.tap(address);
    await _paint(tester);
  }

  testWidgets(
    'first receive wait retains the same Home and blocks duplicate taps',
    (tester) async {
      final rig = await mount(tester);
      final native = Completer<AccountDisplay>();
      rig.account.onReceiveAddressReveal = () => native.future;
      final home = tester.element(find.byType(HomeContent));
      await open(tester);
      expect(rig.app.waitingForReceiveAddress, isTrue);
      expect(tester.element(find.byType(HomeContent)), same(home));
      expect(find.byType(ReceiveAddressScreen), findsNothing);
      expect(find.byType(StorageScreen), findsNothing);
      expect(find.text('Opening your wallet…'), findsNothing);
      expect(rig.app.accountDisplay, isNull);
      for (final id in [
        VaultSemanticIds.homeShowMyAddress,
        VaultSemanticIds.homeConnectWallet,
      ]) {
        final action = vaultControl(id);
        expect(
          tester.widget<Semantics>(action).properties.enabled,
          isFalse,
          reason: id,
        );
      }
      final outgoingScan = vaultControl(VaultSemanticIds.actionScanRequest);
      expect(outgoingScan.hitTestable(), findsNothing);
      await tester.tapAt(tester.getCenter(outgoingScan));
      expect(rig.request.starts, isEmpty);
      await tester.pump(const Duration(milliseconds: 400));
      expect(vaultControl(VaultSemanticIds.actionScanRequest), findsNothing);
      expect(find.byKey(const ValueKey('home-scan-busy')), findsOneWidget);
      await tester.tapAt(
        tester.getCenter(vaultControl(VaultSemanticIds.homeShowMyAddress)),
      );
      rig.app.openReceiveAddress();
      await _paint(tester);
      expect(rig.account.receiveAddressReveals, hasLength(1));
      final display = _display('q');
      native.complete(display);
      await _paint(tester);
      expect(
        tester
            .widget<VaultPageTransition>(find.byType(VaultPageTransition))
            .animate,
        isTrue,
      );
      final pageFade = find
          .ancestor(
            of: find.byType(ReceiveAddressScreen),
            matching: find.byType(Reveal),
          )
          .first;
      expect(tester.widget<Reveal>(pageFade).enabled, isTrue);
      await tester.pump(const Duration(milliseconds: 100));
      final opacity = find
          .descendant(of: pageFade, matching: find.byType(FadeTransition))
          .first;
      expect(
        tester.widget<FadeTransition>(opacity).opacity.value,
        inExclusiveRange(0, 1),
      );
      await tester.pumpAndSettle();
      expect(rig.app.waitingForReceiveAddress, isFalse);
      expect(rig.app.accountDisplay, same(display));
      expect(find.byType(ReceiveAddressScreen), findsOneWidget);
      expect(find.byType(HomeContent), findsNothing);
      expect(vaultControl(VaultSemanticIds.receiveAddressQr), findsOneWidget);
      expect(rig.account.reveals, isEmpty);
    },
  );

  testWidgets(
    'cancelling a first receive wait closes a late display without QR',
    (tester) async {
      final rig = await mount(tester);
      final native = Completer<AccountDisplay>();
      rig.account.onReceiveAddressReveal = () => native.future;
      await open(tester);
      final closing = rig.app.closeAccountReveal();
      await _paint(tester);
      await tester.runAsync(() => closing);
      final late = _display('p');
      native.complete(late);
      await _paint(tester);
      expect(late.isClosed, isTrue);
      expect(rig.app.accountDisplay, isNull);
      expect(rig.app.waitingForReceiveAddress, isFalse);
      expect(find.byType(HomeContent), findsOneWidget);
      expect(find.byType(ReceiveAddressScreen), findsNothing);
      expect(vaultControl(VaultSemanticIds.receiveAddressQr), findsNothing);
      expect(rig.account.receiveAddressReveals, hasLength(1));
      expect(rig.account.cancellations, hasLength(1));
    },
  );

  testWidgets(
    'failed first receive stays on Home until cleanup then shows typed failure',
    (tester) async {
      final rig = await mount(tester);
      final native = Completer<AccountDisplay>();
      final cleanup = Completer<void>();
      rig.account.onReceiveAddressReveal = () => native.future;
      rig.account.onCancel = () => cleanup.future;
      final home = tester.element(find.byType(HomeContent));
      await open(tester);
      native.completeError(const NativeFailure('vault_unavailable'));
      await _paint(tester);
      expect(rig.account.cancellations, hasLength(1));
      expect(rig.app.waitingForReceiveAddress, isTrue);
      expect(tester.element(find.byType(HomeContent)), same(home));
      expect(find.byType(ReceiveAddressScreen), findsNothing);
      cleanup.complete();
      await _paint(tester);
      await tester.pumpAndSettle();
      expect(rig.app.waitingForReceiveAddress, isFalse);
      expect(rig.app.accountMessage, AppMessage.accountRevealActive);
      expect(find.byType(ReceiveAddressScreen), findsOneWidget);
      expect(find.text(ScreenCopy.addressCannotBeShown), findsOneWidget);
      expect(
        find.text(AppCopy.message(AppMessage.accountRevealActive)),
        findsOneWidget,
      );
      expect(vaultControl(VaultSemanticIds.receiveAddressQr), findsNothing);
      expect(rig.account.receiveAddressReveals, hasLength(1));
    },
  );

  testWidgets('a deferred receive retry waits on its current receive form', (
    tester,
  ) async {
    final rig = await mount(tester);
    rig.account.onReceiveAddressReveal = () async =>
        throw const NativeFailure('vault_busy');
    await open(tester);
    await tester.pumpAndSettle();
    expect(find.byType(ReceiveAddressScreen), findsOneWidget);
    expect(find.text(ScreenCopy.showMyAddress), findsOneWidget);
    final page = tester.element(find.byType(ReceiveAddressScreen));
    final retry = tester.getRect(find.text(ScreenCopy.showMyAddress));
    final heading = tester.getRect(find.text(ScreenCopy.myAddress));
    final next = Completer<AccountDisplay>();
    rig.account.onReceiveAddressReveal = () => next.future;
    await tester.tap(find.text(ScreenCopy.showMyAddress));
    await _paint(tester);
    expect(rig.app.waitingForReceiveAddress, isFalse);
    expect(tester.element(find.byType(ReceiveAddressScreen)), same(page));
    expect(find.byType(HomeContent), findsNothing);
    expect(tester.getRect(find.text(ScreenCopy.myAddress)), heading);
    expect(find.text(ScreenCopy.showMyAddress), findsOneWidget);
    expect(tester.getRect(find.text(ScreenCopy.showMyAddress)), retry);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.tapAt(retry.center);
    await _paint(tester);
    expect(rig.account.receiveAddressReveals, hasLength(2));
    next.complete(_display('r'));
    await _paint(tester);
    await tester.pumpAndSettle();
    expect(vaultControl(VaultSemanticIds.receiveAddressQr), findsOneWidget);
    expect(rig.account.receiveAddressReveals, hasLength(2));
  });

  testWidgets('a deferred rotation returns to a usable stable retry form', (
    tester,
  ) async {
    final rig = await mount(tester);
    rig.account.onReceiveAddressReveal = () async => _display('q');
    await open(tester);
    await tester.pumpAndSettle();
    rig.account.onReceiveAddressReveal = () async =>
        throw const NativeFailure('vault_busy');
    await tester.ensureVisible(
      vaultControl(VaultSemanticIds.receiveAddressRotate),
    );
    await tester.tap(vaultControl(VaultSemanticIds.receiveAddressRotate));
    await _paint(tester);
    await tester.pumpAndSettle();
    final retry = find.text(ScreenCopy.showMyAddress);
    expect(retry, findsOneWidget);
    final bounds = tester.getRect(retry);
    final next = Completer<AccountDisplay>();
    rig.account.onReceiveAddressReveal = () => next.future;
    await tester.tap(retry);
    await _paint(tester);
    expect(tester.getRect(retry), bounds);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    next.complete(_display('r'));
    await _paint(tester);
    await tester.pumpAndSettle();
    expect(vaultControl(VaultSemanticIds.receiveAddressQr), findsOneWidget);
    expect(rig.account.receiveAddressReveals, hasLength(3));
  });

  testWidgets(
    'rotation retains Receive, and Done shows Home while cleanup is open',
    (tester) async {
      final rig = await mount(tester);
      rig.account.onReceiveAddressReveal = () async => _display('q');
      await open(tester);
      await tester.pumpAndSettle();
      final page = tester.element(find.byType(ReceiveAddressScreen));
      final replacement = Completer<AccountDisplay>();
      rig.account.onReceiveAddressReveal = () => replacement.future;
      await tester.ensureVisible(
        vaultControl(VaultSemanticIds.receiveAddressRotate),
      );
      await tester.tap(vaultControl(VaultSemanticIds.receiveAddressRotate));
      await _paint(tester);
      expect(rig.account.receiveAddressReveals, hasLength(2));
      expect(rig.app.waitingForReceiveAddress, isFalse);
      expect(tester.element(find.byType(ReceiveAddressScreen)), same(page));
      expect(find.byType(HomeContent), findsNothing);
      replacement.complete(_display('p'));
      await _paint(tester);
      await tester.pumpAndSettle();
      expect(vaultControl(VaultSemanticIds.receiveAddressQr), findsOneWidget);
      final cleanup = Completer<void>();
      rig.account.onCancel = () => cleanup.future;
      await tester.ensureVisible(find.text(ScreenCopy.done));
      await tester.tap(find.text(ScreenCopy.done));
      await _paint(tester);
      expect(rig.app.waitingForReceiveAddress, isFalse);
      expect(rig.app.stage, AppStage.accountReveal);
      expect(find.byType(HomeContent), findsOneWidget);
      expect(find.byType(ReceiveAddressScreen), findsNothing);
      cleanup.complete();
      await _paint(tester);
      expect(find.byType(HomeContent), findsOneWidget);
      expect(find.byType(ReceiveAddressScreen), findsNothing);
    },
  );
}
