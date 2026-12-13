import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/qr/qr_lifetime.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/features/account/screens/receive_address_screen.dart';
import 'package:vizor_vault/core/qr/widgets/qr_presentation_surface.dart';
import 'package:vizor_vault/core/qr/widgets/qr_frame_player.dart';
import 'package:vizor_vault/core/design/widgets/grouped.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart'
    show AddressBlock;
import 'package:vizor_vault/core/design/widgets/vault_components.dart'
    show VaultChunkedValue;
import 'package:vizor_vault/features/signing/review/review_presentation.dart'
    show reviewAddressGroups;
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/vault_semantic_finders.dart';
import 'support/address_layout_expectations.dart';

String _publicAddress(String seed) =>
    '${kSignerNetwork == 'mainnet' ? 'u1' : 'utest1'}${seed * 76}';

Map<String, Object> _receipt(String seed) => {
  'ok': true,
  'kind': 'receiveAddress',
  'network': kSignerNetwork,
  'address': _publicAddress(seed),
  'frame': {'size': 21, 'modules': '1' * (21 * 21)},
};

AccountDisplay _display(String seed) => AccountDisplay.fromReceiveAddress(
  _receipt(seed),
  lifetime: const UntimedQrLifetime(),
);

class _Presentation implements QrPresentationClient {
  final open = <String>{};
  Completer<void>? beginGate;

  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async {
    expect(boostBrightness, isFalse);
    await beginGate?.future;
    open.add(id);
  }

  @override
  Future<void> end(String id) async => open.remove(id);
}

void main() {
  testWidgets(
    'failed receive reveal has one Close and does not replay disclosure',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final signer = VaultController(CustodyObservationNative());
      final account = RecordingAccountService()
        ..onReceiveAddressReveal = () async =>
            throw const NativeFailure('vault_unavailable');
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
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ListenableBuilder(
            listenable: controller,
            builder: (_, _) => ReceiveAddressScreen(controller: controller),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(ScreenCopy.addressCannotBeShown), findsOneWidget);
      expect(find.text(ScreenCopy.showMyAddress), findsNothing);
      expect(
        vaultControl(VaultSemanticIds.homeCheckReceiveAddress),
        findsNothing,
      );
      expect(find.text(ScreenCopy.done), findsNothing);
      expect(vaultControl(VaultSemanticIds.actionClose), findsNothing);
      expect(vaultControl(VaultSemanticIds.actionPageClose), findsOneWidget);
      expect(account.receiveAddressReveals, hasLength(1));
      await tester.tap(vaultControl(VaultSemanticIds.actionPageClose));
      await tester.pumpAndSettle();
      expect(controller.stage, AppStage.shell);
      expect(account.receiveAddressReveals, hasLength(1));
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'bound address receipts reject foreign network, URI and extra fields',
    () {
      for (final mutation in <Map<String, Object>>[
        {'network': 'foreign'},
        {'address': 'zcash:${_publicAddress('q')}'},
        {'address': _publicAddress('b')},
        {'height': 420000},
      ]) {
        expect(
          () => AccountDisplay.fromReceiveAddress({
            ..._receipt('q'),
            ...mutation,
          }, lifetime: const UntimedQrLifetime()),
          throwsA(isA<NativeFailure>()),
        );
      }
    },
  );

  testWidgets(
    'native presentation and close waits preserve layout without private semantics',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final semantics = tester.ensureSemantics();
      try {
        final signer = VaultController(CustodyObservationNative());
        final account = RecordingAccountService()
          ..onReceiveAddressReveal = () async => _display('q');
        final gate = Completer<void>();
        final cancelGate = Completer<void>();
        account.onCancel = () => cancelGate.future;
        final presentation = _Presentation()..beginGate = gate;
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
          if (!gate.isCompleted) gate.complete();
          if (!cancelGate.isCompleted) cancelGate.complete();
          await tester.pumpWidget(const SizedBox.shrink());
          controller.dispose();
          signer.dispose();
          await account.privacy.close();
        });
        await controller.refreshInventory();
        controller.openReceiveAddress();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: ListenableBuilder(
              listenable: controller,
              builder: (_, _) => ReceiveAddressScreen(
                controller: controller,
                presentationService: presentation,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final pending = tester.getRect(find.byType(QrPresentationSurface));
        expect(presentation.open, isEmpty);
        expect(find.bySemanticsLabel(_publicAddress('q')), findsNothing);
        expect(
          find.bySemanticsIdentifier(VaultSemanticIds.receiveAddressQr),
          findsNothing,
        );
        gate.complete();
        await tester.pumpAndSettle();
        expect(presentation.open, {account.receiveAddressReveals.single});
        expect(tester.getRect(find.byType(QrPresentationSurface)), pending);
        expect(find.bySemanticsLabel(_publicAddress('q')), findsOneWidget);
        expect(
          find.bySemanticsIdentifier(VaultSemanticIds.receiveAddressQr),
          findsOneWidget,
        );
        final checkBefore = tester.getRect(
          vaultControl(VaultSemanticIds.homeCheckReceiveAddress),
        );
        final doneBefore = tester.getRect(find.text(ScreenCopy.done));
        final displayed = controller.accountDisplay!;
        final closing = controller.closeAccountReveal();
        await tester.pump();
        expect(displayed.isClosed, isTrue);
        expect(find.bySemanticsLabel(_publicAddress('q')), findsNothing);
        expect(
          find.bySemanticsIdentifier(VaultSemanticIds.receiveAddressQr),
          findsNothing,
        );
        expect(
          tester.getRect(
            vaultControl(VaultSemanticIds.homeCheckReceiveAddress),
          ),
          checkBefore,
        );
        expect(tester.getRect(find.text(ScreenCopy.done)), doneBefore);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        cancelGate.complete();
        await closing;
        expect(controller.stage, AppStage.shell);
        expect(account.receiveAddressReveals, hasLength(1));
      } finally {
        semantics.dispose();
      }
    },
  );

  for (final (scale, reduced) in [(1.0, false), (2.0, false), (2.0, true)]) {
    testWidgets(
      'rotation preserves layout while releasing the exact old presentation at ${scale}x reduced=$reduced',
      (tester) async {
        tester.view.physicalSize = const Size(393, 852);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final signer = VaultController(CustodyObservationNative());
        final account = RecordingAccountService();
        final presentation = _Presentation();
        final oldDisplay = _display('q');
        final nextDisplay = _display('z');
        final cancellation = Completer<void>();
        account.onReceiveAddressReveal = () async =>
            account.receiveAddressReveals.length == 1
            ? oldDisplay
            : nextDisplay;
        account.onCancel = () => cancellation.future;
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
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: ListenableBuilder(
              listenable: controller,
              builder: (context, _) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(disableAnimations: reduced),
                child: ReceiveAddressScreen(
                  controller: controller,
                  presentationService: presentation,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final revealed = vaultControl(VaultSemanticIds.receiveAddressValue);
        expect(revealed, findsOneWidget);
        final semantics = tester.ensureSemantics();
        try {
          await tester.ensureVisible(revealed);
          await tester.pumpAndSettle();
          expectAddressLayout(
            tester,
            find.descendant(
              of: revealed,
              matching: find.byType(VaultChunkedValue),
            ),
            groups: reviewAddressGroups(oldDisplay.receiveAddress!),
          );
        } finally {
          semantics.dispose();
        }
        final qr = find.byType(QrFramePlayer);
        expect(tester.widget<QrFramePlayer>(qr).maxSide, 312);
        expect(
          tester.getSize(find.byKey(const ValueKey('qr-plate-square'))).width,
          scale > 1 ? 200 : inInclusiveRange(200, 312),
        );
        final owner = find.text(
          ScreenCopy.shieldedReceiveWallet(controller.homeWalletName),
        );
        final ownerRow = find
            .ancestor(of: owner, matching: find.byType(Row))
            .first;
        final addressCard = find
            .ancestor(of: revealed, matching: find.byType(GroupCard))
            .first;
        expect(
          tester.getTopLeft(addressCard).dy - tester.getBottomLeft(ownerRow).dy,
          24,
        );
        final addressPadding = tester.widget<Padding>(
          find.ancestor(of: revealed, matching: find.byType(Padding)).first,
        );
        expect(addressPadding.padding, const EdgeInsets.all(16));
        final rotate = vaultControl(VaultSemanticIds.receiveAddressRotate);
        expect(
          tester.getTopLeft(rotate).dy - tester.getBottomLeft(addressCard).dy,
          8,
        );
        expect(tester.getCenter(rotate).dx, tester.getCenter(addressCard).dx);
        expect(
          find.text(
            ScreenCopy.shieldedReceiveWallet(controller.homeWalletName),
          ),
          findsOneWidget,
        );
        expect(
          find.text(
            'Every address shown here goes to ${controller.homeWalletName}.',
          ),
          findsNothing,
        );
        // Check an address sits at the end of the top bar, across from Close.
        final topBarClose = vaultControl(VaultSemanticIds.actionClose);
        expect(
          tester
              .getCenter(vaultControl(VaultSemanticIds.homeCheckReceiveAddress))
              .dy,
          tester.getCenter(topBarClose).dy,
        );
        expect(
          tester
              .getCenter(vaultControl(VaultSemanticIds.homeCheckReceiveAddress))
              .dx,
          greaterThan(tester.getCenter(revealed).dx),
        );
        final close = vaultControl(VaultSemanticIds.actionClose).hitTestable();
        expect(close, findsOneWidget);
        expect(
          tester.getCenter(close).dx,
          lessThan(tester.getCenter(revealed).dx),
        );
        final oldId = account.receiveAddressReveals.single;
        expect(presentation.open, {oldId});
        await tester.ensureVisible(
          vaultControl(VaultSemanticIds.receiveAddressRotate),
        );
        final checkBefore = tester.getRect(
          vaultControl(VaultSemanticIds.homeCheckReceiveAddress),
        );
        final doneBefore = tester.getRect(find.text(ScreenCopy.done));
        final rotateBefore = tester.getRect(rotate);
        final cardBefore = tester.getRect(addressCard);
        final plateBefore = tester.getRect(
          find.byKey(const ValueKey('qr-plate-square')),
        );
        final ownerBefore = tester.getRect(owner);
        Color? labelColor(String label) =>
            tester.widget<Text>(find.text(label)).style?.color;
        final rotateInk = labelColor(ScreenCopy.rotateAddress);
        final scroll = tester
            .state<ScrollableState>(
              find
                  .ancestor(of: revealed, matching: find.byType(Scrollable))
                  .first,
            )
            .position;
        final extentBefore = scroll.maxScrollExtent;
        final offsetBefore = scroll.pixels;
        await tester.tap(vaultControl(VaultSemanticIds.receiveAddressRotate));
        await tester.pump();
        expect(revealed, findsNothing);
        expect(oldDisplay.isClosed, isTrue);
        expect(find.byType(AddressBlock), findsNothing);
        expect(tester.getRect(find.byType(GroupCard)), cardBefore);
        expect(
          tester.getRect(find.byKey(const ValueKey('qr-plate-square'))),
          plateBefore,
        );
        expect(tester.getRect(owner), ownerBefore);
        expect(tester.getRect(rotate), rotateBefore);
        expect(labelColor(ScreenCopy.rotateAddress), rotateInk);
        for (final action in [
          rotate,
          vaultControl(VaultSemanticIds.homeCheckReceiveAddress),
        ]) {
          final semantics = tester.widget<Semantics>(action).properties;
          expect(semantics.enabled, isFalse);
          expect(semantics.onTap, isNull);
          await tester.tap(action);
        }
        await tester.pump();
        expect(controller.stage, AppStage.accountReveal);
        expect(
          tester.getRect(
            vaultControl(VaultSemanticIds.homeCheckReceiveAddress),
          ),
          checkBefore,
        );
        expect(tester.getRect(find.text(ScreenCopy.done)), doneBefore);
        expect(scroll.maxScrollExtent, closeTo(extentBefore, .01));
        expect(scroll.pixels, closeTo(offsetBefore, .01));
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(account.cancellations, [oldId]);
        expect(account.receiveAddressReveals, [oldId]);
        cancellation.complete();
        for (var tick = 0; tick < 5; tick++) {
          await tester.pump();
        }
        expect(revealed, findsOneWidget);
        final qrFade = find
            .ancestor(
              of: qr,
              matching: find.byType(TweenAnimationBuilder<double>),
            )
            .first;
        final addressFade = find
            .ancestor(
              of: revealed,
              matching: find.byType(TweenAnimationBuilder<double>),
            )
            .first;
        expect(tester.element(qrFade), same(tester.element(addressFade)));
        double addressOpacity() => tester
            .widget<Opacity>(
              find.descendant(of: revealed, matching: find.byType(Opacity)),
            )
            .opacity;
        expect(tester.widget<QrFramePlayer>(qr).frameOpacity, 0);
        expect(addressOpacity(), 0);
        await tester.pump(const Duration(milliseconds: 60));
        final opacity = tester.widget<QrFramePlayer>(qr).frameOpacity;
        expect(opacity, inExclusiveRange(0, 1));
        expect(addressOpacity(), opacity);
        final iconMotion = tester.widget<TweenAnimationBuilder<double>>(
          find.descendant(
            of: rotate,
            matching: find.byType(TweenAnimationBuilder<double>),
          ),
        );
        expect(
          iconMotion.duration,
          reduced ? Duration.zero : const Duration(milliseconds: 300),
        );
        expect(iconMotion.tween.end, .5);
        await tester.pumpAndSettle();
        expect(
          account.reveals,
          isEmpty,
          reason: 'Receive never discloses the account key.',
        );
        expect(presentation.open, {account.receiveAddressReveals.last});
        expect(controller.accountDisplay, same(nextDisplay));
        expect(revealed, findsOneWidget);
        account.onReceiveAddressReveal = () async =>
            throw const NativeFailure('vault_unavailable');
        await tester.tap(rotate);
        await tester.pumpAndSettle();
        expect(nextDisplay.isClosed, isTrue);
        expect(revealed, findsNothing);
        expect(find.byType(QrFramePlayer), findsNothing);
        expect(find.text(ScreenCopy.addressCannotBeShown), findsOneWidget);
      },
    );
  }
}
