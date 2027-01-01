import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/widgets/note.dart';
import 'package:vizor_vault/core/design/widgets/pool_badge.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/design/widgets/settings_toggle.dart';
import 'package:vizor_vault/core/design/widgets/vault_identity.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/account/screens/account_screen.dart';
import 'package:vizor_vault/features/account/screens/receive_address_screen.dart';
import 'package:vizor_vault/features/address_check/native/address_check_client.dart';
import 'package:vizor_vault/features/address_check/screens/address_screen.dart';
import 'package:vizor_vault/features/address_check/state/address_controller.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/signing/review/review_pool_flow.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'support/account_display_native_fake.dart';
import 'support/address_fakes.dart';
import 'support/current_account_display_fixture.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/independent_adapter_fixtures.dart';
import 'support/passphrase_fakes.dart';
import 'support/product_review_harness.dart';
import 'support/receive_address_fixture.dart';
import 'support/request_fakes.dart';
import 'support/vault_semantic_finders.dart';

/// One table names an address or its funds on My address, Connect Vizor
/// Wallet, Check an address and the signing review. Shielded funds on new keys
/// and standard transparent ones carry no qualifier.
const _viewport = (
  name: '390-light',
  size: Size(390, 844),
  textScale: 1.0,
  brightness: Brightness.light,
);
const _vault = 'Main Vault';
const _shortId = '8F2A 91C4';
const _channel = MethodChannel('com.keplr.vizor.vault/native');

/// Both networks follow the same rules; the tag only names a capture.
String _tag(int network) => network == 2 ? 'testnet' : 'mainnet';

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

class _Presentation implements QrPresentationClient {
  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async {}
  @override
  Future<void> end(String id) async {}
}

class _Account extends RecordingAccountService
    implements QuantumStorageAccountClient {
  @override
  Future<AccountDisplay> revealPostQuantumAccount(String id) async =>
      AccountDisplay.fromNative(
        currentAccountDisplayFixture((m) => m['quantumStorage'] = true),
      );
}

String _shielded(String seed, {int length = 104}) =>
    '${kSignerNetwork == 'mainnet' ? 'u1' : 'utest1'}${seed * length}';

Future<AppController> _app(WidgetTester tester, _Account account) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final signer = VaultController(CustodyObservationNative());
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
  return controller;
}

Widget _frame(GlobalKey boundary, Widget home) => RepaintBoundary(
  key: boundary,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: buildAppTheme(Brightness.light),
    home: VaultIdentityScope(name: _vault, shortId: _shortId, child: home),
  ),
);

Future<void> _shot(WidgetTester tester, GlobalKey boundary, String name) =>
    captureDesignSurface(
      tester,
      boundaryKey: boundary,
      scenario: name,
      viewport: _viewport,
      primaryControls: const [],
    );

/// A hybrid address opens as its two ends, which leaves [rows] on the first
/// screen with nothing to scroll.
Future<void> _expectFolded(
  WidgetTester tester,
  String address,
  List<String> rows,
) async {
  expect(find.byType(AddressBlock), findsNothing);
  expect(find.text(address), findsNothing);
  expect(
    find.text(
      '${address.substring(0, 24)}…${address.substring(address.length - 24)}',
    ),
    findsOneWidget,
  );
  expect(find.text(ScreenCopy.showFullAddress).hitTestable(), findsOneWidget);
  expect(find.text(ScreenCopy.hideFullAddress), findsNothing);
  for (final row in rows) {
    expect(find.text(row).hitTestable(), findsOneWidget, reason: row);
  }
}

/// The control shows every character in place and folds it back again.
Future<void> _expectUnfolds(
  WidgetTester tester,
  String address,
  Future<void> Function() shot,
) async {
  await tester.tap(find.text(ScreenCopy.showFullAddress));
  await tester.pumpAndSettle();
  final whole = tester.widget<AddressBlock>(find.byType(AddressBlock));
  expect(whole.address, address);
  expect(find.text(address), findsOneWidget);
  expect(find.text(ScreenCopy.showFullAddress), findsNothing);
  await shot();
  final hide = find.text(ScreenCopy.hideFullAddress);
  await tester.ensureVisible(hide);
  await tester.pumpAndSettle();
  await tester.tap(hide);
  await tester.pumpAndSettle();
  await _expectFolded(tester, address, const []);
}

AddressVerification _verification(
  String id,
  String handle, {
  required String kind,
  required int mask,
  String orchard = 'absent',
  String keys = 'absent',
  String transparent = 'absent',
  int limit = 0,
  required String address,
}) => AddressVerification.fromReply(
  {
    'version': 3,
    'id': id,
    'verification': {
      'handle': handle,
      'accountIndex': 0,
      'verdict': 'ownedReceive',
      'addressKind': kind,
      'activeNetwork': kSignerNetwork,
      'detectedNetwork': kSignerNetwork,
      'receiverMask': mask,
      'orchardState': orchard,
      'orchardKeys': keys,
      'saplingState': 'absent',
      'transparentState': transparent,
      'unsupportedMask': 0,
      'searchLimit': limit,
      'address': address,
    },
  },
  id: id,
  handle: handle,
);

/// The hybrid payment native reviews on the signer network, whose recipient
/// is a complete hybrid address.
Map<String, dynamic> _hybridPayment() => (jsonDecode(
  File(
    '../fixtures/app/nu9/'
    '${kSignerNetwork == 'mainnet' ? 'mainnet_' : ''}'
    'hybrid_payment.json',
  ).readAsStringSync(),
) as Map).cast<String, dynamic>();

String _hybridAddress() =>
    ((_hybridPayment()['content'] as Map)['payment'] as Map)['address']
        as String;

Map<String, dynamic> _onMainnet(Map<String, dynamic> source) {
  Object? walk(Object? value) => switch (value) {
    final Map map => {
      for (final entry in map.entries)
        entry.key: entry.key == 'network' && entry.value == 'testnet'
            ? 'mainnet'
            : walk(entry.value),
    },
    final List list => list.map(walk).toList(),
    _ => value,
  };
  return (walk(jsonDecode(jsonEncode(source))) as Map).cast<String, dynamic>();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  tearDown(() => _selectNetwork(1));

  test('the label table has five entries', () {
    expect(ScreenCopy.shieldedAddressKind, 'Shielded');
    expect(ScreenCopy.shieldedOldKeysKind, 'Shielded · old keys');
    expect(ScreenCopy.shieldedHybridKind, 'Shielded · Hybrid');
    expect(ScreenCopy.transparent, 'Transparent');
    expect(ScreenCopy.postQuantumAddressKind, 'Transparent · Post-quantum');
  });

  for (final network in [2, 1]) {
    final tag = _tag(network);

    testWidgets('My address on $tag marks only what is not the default', (
      tester,
    ) async {
      await _selectNetwork(network);
      configureCaptureViewport(tester, _viewport, safeArea: true);
      final account = _Account();
      account.onReceiveAddressReveal = () async => receiveDisplayFixture({
        'ok': true,
        'kind': 'receiveAddress',
        'network': kSignerNetwork,
        'address': _shielded('q'),
        'frameSize': 21,
        'quantumSafe': postQuantumHalfFixture(),
      });
      final controller = await _app(tester, account);
      controller.openReceiveAddress();
      final boundary = GlobalKey();
      await tester.pumpWidget(
        _frame(
          boundary,
          ListenableBuilder(
            listenable: controller,
            builder: (_, _) => ReceiveAddressScreen(
              controller: controller,
              presentationService: _Presentation(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final wallet = controller.homeWalletName;
      // Privacy names the two tabs, each led by its pool sign.
      for (final (id, label, shielded) in [
        (VaultSemanticIds.receiveAddressShielded, 'Shielded', true),
        (VaultSemanticIds.receiveAddressPostQuantum, 'Transparent', false),
      ]) {
        final tab = vaultControl(id);
        expect(
          find.descendant(of: tab, matching: find.text(label)),
          findsOneWidget,
        );
        final sign = tester.widget<PoolIcon>(
          find.descendant(of: tab, matching: find.byType(PoolIcon)),
        );
        expect(sign.shielded, shielded, reason: label);
        expect(sign.size, 18);
      }
      expect(
        tester.getSize(vaultControl(VaultSemanticIds.receiveAddressShielded)),
        tester.getSize(
          vaultControl(VaultSemanticIds.receiveAddressPostQuantum),
        ),
      );
      // The address is of the new shielded keys on either network.
      expect(find.text('$wallet · shielded'), findsOneWidget);
      expect(find.textContaining('old keys'), findsNothing);
      void expectNoExtras() {
        for (final absent in ['Public on chain', 'Keys', 'Encryption']) {
          expect(find.textContaining(absent), findsNothing, reason: absent);
        }
      }

      expectNoExtras();
      expect(find.textContaining('ost-quantum'), findsNothing);
      expect(find.text(ScreenCopy.rotateAddress).hitTestable(), findsOneWidget);
      await _shot(tester, boundary, 'receive-shielded-$tag');

      await tester.tap(
        vaultControl(VaultSemanticIds.receiveAddressPostQuantum),
      );
      await tester.pumpAndSettle();
      // The owner line names the pool alone, as the shielded tab does.
      final owner = find.text('$wallet · transparent');
      expect(owner, findsOneWidget);
      expect(find.textContaining('ost-quantum'), findsNothing);
      final ownerSign = tester.widget<PoolIcon>(
        find.descendant(
          of: find.ancestor(of: owner, matching: find.byType(Row)).first,
          matching: find.byType(PoolIcon),
        ),
      );
      expect(ownerSign.shielded, isFalse);
      expect(find.textContaining('old keys'), findsNothing);
      expect(find.text(ScreenCopy.rotateAddress).hitTestable(), findsNothing);
      expectNoExtras();
      await _shot(tester, boundary, 'receive-transparent-$tag');
    });

    for (final withKeys in [true, false]) {
      testWidgets(
        'account QR on $tag ${withKeys ? 'with' : 'without'} post-quantum transparent keys',
        (tester) async {
          await _selectNetwork(network);
          configureCaptureViewport(tester, _viewport, safeArea: true);
          final account = _Account();
          account.onReveal = () async =>
              AccountDisplay.fromNative(currentAccountDisplayFixture());
          final controller = await _app(tester, account);
          controller.openAccountReveal();
          final boundary = GlobalKey();
          await tester.pumpWidget(
            _frame(
              boundary,
              ListenableBuilder(
                listenable: controller,
                builder: (_, _) => AccountScreen(
                  controller: controller,
                  presentationService: _Presentation(),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          // The guide, the trust boundary and one switch; nothing else.
          expect(find.text(ScreenCopy.chooseAccountQr), findsOneWidget);
          expect(
            find.text(
              "Vizor Wallet will see this vault's balance, activity and messages. It can't spend without Vizor Vault.",
            ),
            findsOneWidget,
          );
          final toggle = find.byType(VaultSettingsToggle);
          expect(toggle, findsOneWidget);
          // Off by default on either network.
          expect(tester.widget<VaultSettingsToggle>(toggle).value, isFalse);
          expect(
            find.text('Turn on only if you need a transparent address.'),
            findsOneWidget,
          );
          for (final gone in ['Public on chain', 'QR includes']) {
            expect(find.textContaining(gone), findsNothing, reason: gone);
          }
          if (!withKeys) await _shot(tester, boundary, 'export-connect-$tag');
          await setAccountQrPostQuantumKeys(tester, withKeys);
          await tester.tap(vaultControl(VaultSemanticIds.accountExportApprove));
          await tester.pumpAndSettle();
          expect(controller.accountDisplay!.carriesPostQuantumKeys, withKeys);
          // The QR page names no pools, with or without the optional keys.
          for (final gone in [
            'Shielded',
            'Transparent · Post-quantum',
            'Public on chain',
          ]) {
            expect(find.textContaining(gone), findsNothing, reason: gone);
          }
          expect(find.byType(PoolIcon), findsNothing);
          await _shot(
            tester,
            boundary,
            'export-qr-$tag-${withKeys ? 'with-transparent' : 'shielded-only'}',
          );
        },
      );
    }

    for (final (name, build, label, shielded)
        in <
          (String, AddressVerification Function(String, String), String, bool)
        >[
          (
            'shielded-new',
            (id, handle) => _verification(
              id,
              handle,
              kind: 'UA',
              mask: 1,
              orchard: 'ownedReceive',
              keys: 'switched',
              address: _shielded('n'),
            ),
            'Shielded',
            true,
          ),
          (
            'shielded-old',
            (id, handle) => _verification(
              id,
              handle,
              kind: 'UA',
              mask: 1,
              orchard: 'ownedReceive',
              keys: 'legacy',
              address: _shielded('o', length: 76),
            ),
            'Shielded · old keys',
            true,
          ),
          (
            'shielded-hybrid',
            (id, handle) => _verification(
              id,
              handle,
              kind: 'UA',
              mask: 0x40,
              orchard: 'ownedReceive',
              keys: 'switched',
              address: _hybridAddress(),
            ),
            'Shielded · Hybrid',
            true,
          ),
          (
            'transparent-post-quantum',
            (id, handle) => _verification(
              id,
              handle,
              kind: 'UA',
              mask: 0x20,
              transparent: 'ownedReceive',
              address: postQuantumAddressFixture(),
            ),
            'Transparent · Post-quantum',
            false,
          ),
          (
            'transparent',
            (id, handle) => _verification(
              id,
              handle,
              kind: 'P2PKH',
              mask: 2,
              transparent: 'ownedReceive',
              limit: 256,
              address: kSignerNetwork == 'mainnet'
                  ? 't1JEqX7n7BoFB9YXmjrJdYE6iEQsDG4iECM'
                  : 'tmSyntheticPresentationAddressAAAAAA',
            ),
            'Transparent',
            false,
          ),
        ]) {
      testWidgets('Check an address on $tag types $name as "$label"', (
        tester,
      ) async {
        await _selectNetwork(network);
        configureCaptureViewport(tester, _viewport, safeArea: true);
        final service = RecordingAddressService()
          ..onVerify = (id, handle) async => build(id, handle);
        final controller = AddressController(
          service,
          camera: RequestCamera(),
          waitForHiddenFrame: Future<void>.value,
        );
        addTearDown(() async {
          await controller.close();
          controller.dispose();
          await service.privacy.close();
        });
        await controller.start();
        final handle = controller.scanHandle!;
        controller.acceptCameraResult(controller.operationId!, handle, {
          'ok': true,
          'handle': handle,
          'status': 'addressAccepted',
        });
        final boundary = GlobalKey();
        await tester.pumpWidget(
          _frame(
            boundary,
            AddressScreen(
              controller: controller,
              walletName: _vault,
              onExit: controller.close,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(ScreenCopy.addressBelongsTo(_vault)), findsOneWidget);
        final type = tester
            .widgetList<DetailRow>(find.byType(DetailRow))
            .singleWhere((row) => row.label == ScreenCopy.addressResultType);
        expect(type.value, label);
        expect((type.valueLeading! as PoolIcon).shielded, shielded);
        expect(
          type.valueColor,
          shielded
              ? isNull
              : tester.element(find.byType(AddressScreen)).colors.warnInk,
        );
        // The result adds no guidance or disclosure under its title.
        for (final absent in ['Public on chain', 'new shielded address']) {
          expect(find.textContaining(absent), findsNothing, reason: absent);
        }
        final address = tester
            .widget<FoldableAddress>(find.byType(FoldableAddress))
            .address;
        if (name == 'shielded-hybrid') {
          expect(address.length, network == 2 ? 2626 : 2622);
          await _expectFolded(tester, address, [
            label,
            ScreenCopy.addressResultWallet,
          ]);
        } else {
          // Every other address is shown whole and has nothing to unfold.
          expect(address.length, lessThanOrEqualTo(512));
          expect(find.text(address), findsOneWidget);
          expect(find.text(ScreenCopy.showFullAddress), findsNothing);
        }
        await _shot(tester, boundary, 'check-$name-$tag');
        if (name == 'shielded-hybrid') {
          await _expectUnfolds(
            tester,
            address,
            () => _shot(tester, boundary, 'check-$name-$tag-full'),
          );
        }
        await controller.close();
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }

    testWidgets('a shielded payment on $tag names its recipient Shielded', (
      tester,
    ) async {
      await _selectNetwork(network);
      configureCaptureViewport(tester, _viewport, safeArea: true);
      final boundary = GlobalKey();
      final round = productSpendRound('empty-memo');
      await pumpProductReview(
        tester,
        network == 2 ? round : _onMainnet(round),
        vaultName: _vault,
        shortId: _shortId,
        boundary: boundary,
      );
      expect(find.text(ScreenCopy.reviewPayment), findsOneWidget);
      final card = tester.widget<PayeeCard>(find.byType(PayeeCard));
      expect(card.kind, 'Shielded');
      expect(card.transparent, isFalse);
      expect(find.textContaining('old keys'), findsNothing);
      expect(find.textContaining('ost-quantum'), findsNothing);
      await _shot(tester, boundary, 'signing-shielded-payment-$tag');
    });

    testWidgets(
      'a hybrid payment on $tag names its recipient Shielded · Hybrid',
      (tester) async {
        await _selectNetwork(network);
        configureCaptureViewport(tester, _viewport, safeArea: true);
        final boundary = GlobalKey();
        await pumpProductReview(
          tester,
          _hybridPayment(),
          vaultName: _vault,
          shortId: _shortId,
          boundary: boundary,
        );
        expect(find.text(ScreenCopy.reviewPayment), findsOneWidget);
        final card = tester.widget<PayeeCard>(find.byType(PayeeCard));
        expect(card.kind, 'Shielded · Hybrid');
        // A hybrid recipient is shielded: the shielded sign, no warning ink.
        expect(card.transparent, isFalse);
        expect(find.textContaining('Hybrid PQ shielded'), findsNothing);
        final address = _hybridAddress();
        expect(address.length, network == 2 ? 2626 : 2622);
        expect(find.byType(AmountHero).hitTestable(), findsOneWidget);
        // Folded, the card is as tall as a standard shielded address, so the
        // amount and the fee stay on the first screen. Testnet's Network row
        // leaves the total one short scroll below the dock at this size.
        await _expectFolded(tester, address, [
          'Tx fee',
          if (network == 1) 'Total leaving',
        ]);
        final page = tester
            .state<ScrollableState>(
              find
                  .ancestor(
                    of: find.byType(PayeeCard),
                    matching: find.byType(Scrollable),
                  )
                  .first,
            )
            .position;
        expect(page.maxScrollExtent, lessThan(200));
        await _shot(tester, boundary, 'signing-hybrid-payment-$tag');
        await _expectUnfolds(
          tester,
          address,
          () => _shot(tester, boundary, 'signing-hybrid-payment-$tag-full'),
        );
      },
    );
  }

  // Standard transparent funds keep their titles; post-quantum transparent
  // funds are named in full, so the two never share one.
  for (final (name, title) in [
    ('send', 'Send from post-quantum transparent funds'),
    ('external_ironwood', 'Send from post-quantum transparent funds'),
    ('move_in', 'Move to post-quantum transparent funds'),
    ('move_out', 'Withdraw from post-quantum transparent funds'),
    ('shielding', 'Withdraw from post-quantum transparent funds'),
    ('move_in_external', 'Send from transparent funds'),
    ('mixed', 'Send from mixed funds'),
  ]) {
    testWidgets('$name is titled "$title"', (tester) async {
      configureCaptureViewport(tester, _viewport, safeArea: true);
      await pumpProductReview(tester, coinRoundCapture(name));
      expect(find.text(title), findsOneWidget);
      for (final retired in ['Legacy', 'post-quantum funds']) {
        expect(find.textContaining(retired), findsNothing, reason: retired);
      }
      List<(String, bool)> cards() => [
        for (final card in tester.widgetList<PayeeCard>(
          find.byType(PayeeCard, skipOffstage: false),
        ))
          (card.kind, card.transparent),
      ];
      Iterable<(String?, bool)> tags() => tester
          .widgetList<PoolBadge>(
            find.descendant(
              of: find.byType(ReviewPoolFlow),
              matching: find.byType(PoolBadge),
            ),
          )
          .map((badge) => (badge.label, badge.shielded));
      switch (name) {
        case 'send':
          // A standard transparent recipient, then the claimed own address.
          expect(cards(), [
            ('Transparent', true),
            (ScreenCopy.paymentToOwnAddress, true),
          ]);
          expect(
            find.text(ScreenCopy.postQuantumFundsPaymentNote),
            findsOneWidget,
          );
        case 'external_ironwood':
          expect(cards(), [('Shielded', false)]);
        case 'move_in_external':
          expect(cards(), [('Transparent · Post-quantum', true)]);
        case 'move_in':
          // Said once and in view, with nothing to expand.
          final note = find.widgetWithText(
            Note,
            'These funds will be public on chain.',
          );
          expect(note, findsOneWidget);
          expect(find.textContaining('higher fee'), findsNothing);
          expect(
            find.text(
              'Vault checks that payments to your own post-quantum transparent addresses use your keys when you sign.',
            ),
            findsOneWidget,
          );
        case 'move_out':
          expect(tags(), [
            ('Transparent · Post-quantum', false),
            ('Transparent', false),
          ]);
      }
    });
  }
}
