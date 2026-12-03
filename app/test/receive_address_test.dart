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
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/vault_semantic_finders.dart';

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

  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async {
    expect(boostBrightness, isFalse);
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
      expect(find.text(ScreenCopy.checkAnAddress), findsNothing);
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
    'rotation hides and releases the exact old presentation before requesting the next',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final signer = VaultController(CustodyObservationNative());
      final account = RecordingAccountService();
      final presentation = _Presentation();
      final oldDisplay = _display('q');
      final nextDisplay = _display('z');
      final cancellation = Completer<void>();
      account.onReceiveAddressReveal = () async =>
          account.receiveAddressReveals.length == 1 ? oldDisplay : nextDisplay;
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
            builder: (_, _) => ReceiveAddressScreen(
              controller: controller,
              presentationService: presentation,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final revealed = vaultControl(VaultSemanticIds.receiveAddressValue);
      expect(revealed, findsOneWidget);
      expect(
        find.text(ScreenCopy.shieldedReceiveWallet(controller.homeWalletName)),
        findsOneWidget,
      );
      expect(
        find.text(
          ScreenCopy.receiveWalletExplanation(controller.homeWalletName),
        ),
        findsNothing,
      );
      expect(
        tester.getTopLeft(find.text(ScreenCopy.checkAnAddress)).dy,
        lessThan(tester.getTopLeft(find.text(ScreenCopy.done)).dy),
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
      await tester.tap(vaultControl(VaultSemanticIds.receiveAddressRotate));
      await tester.pump();
      expect(revealed, findsNothing);
      expect(oldDisplay.isClosed, isTrue);
      expect(
        tester.getTopLeft(find.text(ScreenCopy.done)).dy,
        lessThan(tester.getTopLeft(find.text(ScreenCopy.checkAnAddress)).dy),
      );
      expect(account.cancellations, [oldId]);
      expect(account.receiveAddressReveals, [oldId]);
      cancellation.complete();
      await tester.pumpAndSettle();
      expect(
        account.reveals,
        isEmpty,
        reason: 'Receive never discloses the account key.',
      );
      expect(presentation.open, {account.receiveAddressReveals.last});
      expect(controller.accountDisplay, same(nextDisplay));
      expect(revealed, findsOneWidget);
    },
  );
}
