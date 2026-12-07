import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/copy/controller_copy.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/design/widgets/vault_sheet.dart'
    show VaultSheetContents;
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/qr/widgets/lazy_qr_frame_player.dart';
import 'package:vizor_vault/core/native/custody_fault.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/native_support_diagnostic.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/features/home/state/home_attention.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';
import 'package:vizor_vault/features/signing/review/pq_transparent_review.dart';
import 'package:vizor_vault/features/signing/screens/shared_request_screen.dart';
import 'package:vizor_vault/features/signing/state/request_phase.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/shared_spend_fixture_service.dart';

/// The JSON that Rust's public key projection writes.
Map<String, dynamic> _review({int keys = 10}) => {
  'schema_version': 2,
  'profile': 'signing_round_v1',
  'purpose': 'pq_keys',
  'operation_id': '51' * 32,
  'manifest_digest': '52' * 32,
  'round_index': 0,
  'roundCount': 1,
  'first_ordinal': 0,
  'end_ordinal': 1,
  'expected_prefix_digest': null,
  'projected_prefix_digest': '52' * 32,
  'final_round': true,
  'review_binding': '53' * 32,
  'projected_response_geometry': {
    'canonical_bytes': 571,
    'fragment_count': 2,
    'max_qr_side': null,
    'qr_payload_bytes': null,
  },
  'content': <String, dynamic>{
    'members': <dynamic>[
      <String, dynamic>{
        'global_ordinal': 0,
        'review': <String, dynamic>{
          'network': 'testnet',
          'account_commitment': '54' * 32,
          'key_count': keys,
        },
      },
    ],
  },
};

NativeSigningRoundReview _parse(Map<String, dynamic> source) =>
    NativeSigningRoundReview.fromNative(source, expectedBinding: '53' * 32);

Map<String, dynamic> _member(Map<String, dynamic> source) =>
    source['content']['members'][0]['review'] as Map<String, dynamic>;

final class _AllowedCamera implements CameraPermissionClient {
  @override
  Future<bool> requestPermission() async => true;
}

RecordingSharedSpendService _service() => RecordingSharedSpendService(
  canonicalRound: true,
  roundReviewBuilder: (id) => {
    ..._review(),
    'operation_id': id,
    'review_binding': sharedSpendFixtureHandle,
  },
)..installChannel();

/// Two sentences may name money: that none is sent, and that Vizor Wallet will
/// see payments. Nothing else a person reads or hears may, and nothing at all may
/// name a signature.
void _expectKeysOnly(WidgetTester tester, {Finder? within}) {
  Iterable<T> all<T extends Widget>() => within == null
      ? tester.widgetList<T>(find.byType(T))
      : tester.widgetList<T>(
          find.descendant(of: within, matching: find.byType(T)),
        );
  final heard = <String>{
    for (final text in all<Text>())
      text.data ?? text.textSpan?.toPlainText() ?? '',
    for (final text in all<RichText>()) text.text.toPlainText(),
    for (final node in all<Semantics>()) node.properties.label ?? '',
  };
  for (final node in tester.semantics.simulatedAccessibilityTraversal()) {
    final data = node.getSemanticsData();
    heard.addAll([data.label, data.value, data.hint, data.tooltip]);
  }
  expect(heard.where((text) => text.isNotEmpty), isNotEmpty);
  for (final text in heard) {
    final rest = text
        .replaceAll(ScreenCopy.publicKeysAccess, '')
        .replaceAll(ScreenCopy.noFundsSent, '');
    expect(text.toLowerCase(), isNot(contains('sign')));
    expect(
      rest,
      isNot(
        matches(
          RegExp(
            r'\b(pay\w*|send\w*|sent|fees?|amounts?|totals?|zec|taz|funds?|'
            r'recipients?|transactions?|transfer\w*|leaving)\b',
            caseSensitive: false,
          ),
        ),
      ),
    );
  }
}

final class _AccountNameStore implements AccountDisplayNameClient {
  @override
  Future<AccountDisplayName?> load() async => null;
  @override
  Future<void> save(AccountDisplayName name) async {}
  @override
  Future<void> clear() async {}
}

const _keysUnconfirmed =
    'Check your wallet app before sharing public keys again.';
const _paymentUnconfirmed =
    'Check your wallet app before signing this transaction again.';
const _votingUnconfirmed =
    'Check your wallet app before requesting another voting signature.';

NativeFailure _failure(String code, String phase) =>
    NativeFailure(code, diagnostic: _diagnostic(phase));

NativeSupportDiagnostic _diagnostic(String phase) =>
    NativeSupportDiagnostic.fromNative({
      'version': 1,
      'phase': phase,
      'reason': 'native',
    });

final class _Presentation implements QrPresentationClient {
  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async {}
  @override
  Future<void> end(String id) async {}
}

enum _Ending {
  hidden('Signed response unavailable', _paymentUnconfirmed),
  expired('Signed response expired', ScreenCopy.signedResponseExpiredBody),
  frame('Signed response unavailable', _paymentUnconfirmed),
  failed("Couldn't sign this request", ScreenCopy.prepareNewRequest),
  denied('Signing not approved', null),
  custody('Wallet access unavailable', null);

  const _Ending(this.paymentTitle, this.paymentBody);
  final String paymentTitle;
  final String? paymentBody;

  /// What the support details name.
  String? get phase => switch (this) {
    frame => 'response-frame-0',
    custody => 'custody-validate',
    _ => null,
  };

  String get keysTitle => switch (this) {
    hidden || expired || frame => 'Response unavailable',
    failed => 'Request unavailable',
    denied => 'Request not approved',
    custody => paymentTitle,
  };
  String? get keysBody =>
      paymentBody == _paymentUnconfirmed ? _keysUnconfirmed : paymentBody;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  test('a request for public keys is its own kind of review', () {
    final review = _parse(_review());
    expect(review.purpose, NativeSigningRoundPurpose.pqKeys);
    expect(review.pqKeys!.keyCount, 10);
    expect(review.isPayment, isFalse);
    expect(review.isVoting, isFalse);
    expect(review.pqTransparent, isNull);
    expect(review.network, SpendNetwork.testnet);
    expect(review.accountCommitmentHex, '54' * 32);
  });

  test('anything the native projection would not write is refused', () {
    final changes = <String, void Function(Map<String, dynamic>)>{
      'mainnet': (v) => _member(v)['network'] = 'mainnet',
      'no keys': (v) => _member(v)['key_count'] = 0,
      'too many keys': (v) => _member(v)['key_count'] = 11,
      'an unknown field': (v) => _member(v)['extra'] = 1,
      'a missing field': (v) => _member(v).remove('account_commitment'),
      'an amount': (v) => v['content']['total_leaving_zat'] = 0,
      'another member': (v) =>
          (v['content']['members'] as List).add(v['content']['members'][0]),
      'no member': (v) => v['content']['members'] = <Object>[],
      'another ordinal': (v) =>
          v['content']['members'][0]['global_ordinal'] = 1,
      'the purpose of a payment': (v) => v['purpose'] = 'payment',
      'a second round': (v) {
        v['roundCount'] = 2;
        v['final_round'] = false;
      },
      'another binding': (v) => v['review_binding'] = '00' * 32,
    };
    for (final MapEntry(:key, :value) in changes.entries) {
      final source = _review();
      value(source);
      expect(() => _parse(source), throwsFormatException, reason: key);
    }
  });

  testWidgets('the review says what is shared and that nothing is spent', (
    tester,
  ) async {
    Future<void> show(int keys) => tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: PqKeysReview(
              review: _parse(_review(keys: keys)).pqKeys!,
              walletName: 'Public vault',
            ),
          ),
        ),
      ),
    );
    await show(10);
    expect(
      tester
          .widgetList<DetailRow>(find.byType(DetailRow))
          .map((row) => (row.label, row.value)),
      [
        (ScreenCopy.sharingLabel, '10 public keys'),
        (ScreenCopy.walletLabel, 'Public vault'),
        (ScreenCopy.networkLabel, ScreenCopy.zcashTestnet),
      ],
    );
    expect(
      find.text('${ScreenCopy.zcashTestnet} · Experimental'),
      findsOneWidget,
    );
    expect(find.text(ScreenCopy.noFundsSent), findsOneWidget);
    expect(find.text(ScreenCopy.publicKeysAccess), findsOneWidget);
    expect(find.byType(AmountHero), findsNothing);
    expect(find.byType(PayeeCard), findsNothing);
    await show(1);
    expect(find.text('1 public key'), findsOneWidget);
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('no step shows or says a payment at $scale', (tester) async {
      final semantics = tester.ensureSemantics();
      configureCaptureViewport(tester, (
        name: 'narrow',
        size: const Size(320, 740),
        textScale: scale,
        brightness: Brightness.light,
      ), safeArea: true);
      final finishing = Completer<void>();
      final service = _service();
      service.onFinish = (id, binding) async {
        await finishing.future;
        return service.response(id, binding);
      };
      final controller = SharedRequestController(
        service,
        expectedNetwork: SpendNetwork.testnet,
        camera: _AllowedCamera(),
        waitForHiddenFrame: () async {},
      );
      addTearDown(() async {
        if (controller.hasOwner) await controller.close(terminal: true);
        controller.dispose();
        await service.dispose();
      });
      Future<void> frames() async {
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
      }

      await controller.start();
      service.emitScanReady(controller.operationId!);
      await frames();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: SharedRequestScreen(
            controller: controller,
            onExit: () async {},
            presentationService: _Presentation(),
          ),
        ),
      );
      await frames();
      expect(controller.phase, RequestPhase.reviewing);
      expect(find.byType(PqKeysReview), findsOneWidget);
      expect(find.text(ScreenCopy.sharePublicKeys), findsOneWidget);
      expect(find.text(ScreenCopy.slideToShare), findsWidgets);
      expect(
        find.bySemanticsLabel(
          ScreenCopy.slideTo(ScreenCopy.sharePublicKeysVerb),
        ),
        findsOneWidget,
      );
      _expectKeysOnly(tester);

      final approving = controller.approve();
      await frames();
      expect(controller.phase, RequestPhase.authorizing);
      expect(find.text(ScreenCopy.sharingPublicKeys), findsOneWidget);
      _expectKeysOnly(tester);

      finishing.complete();
      await frames();
      await approving;
      await frames();
      expect(controller.response, isNotNull);
      expect(find.text(ScreenCopy.responseInstruction), findsOneWidget);
      expect(
        tester.widget<LazyQrFramePlayer>(find.byType(LazyQrFramePlayer)).label,
        'Response QR',
      );
      _expectKeysOnly(tester);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      semantics.dispose();
    });
  }

  for (final keys in [true, false]) {
    for (final ending in _Ending.values) {
      final kind = keys ? 'key share' : 'payment';
      testWidgets('a $kind that ends early (${ending.name}) is named as one', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        var now = Duration.zero;
        final service = keys
            ? _service()
            : (RecordingSharedSpendService(canonicalRound: true)
                ..installChannel());
        final controller = SharedRequestController(
          service,
          expectedNetwork: SpendNetwork.testnet,
          camera: _AllowedCamera(),
          waitForHiddenFrame: () async {},
          now: () => now,
        );
        addTearDown(() async {
          if (controller.hasOwner) await controller.close(terminal: true);
          controller.dispose();
          await service.dispose();
        });
        Future<void> frames() async {
          for (var i = 0; i < 8; i++) {
            await tester.pump(const Duration(milliseconds: 16));
          }
        }

        await controller.start();
        service.emitScanReady(controller.operationId!);
        await frames();
        expect(controller.phase, RequestPhase.reviewing);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: SharedRequestScreen(
              controller: controller,
              onExit: () async {},
              presentationService: _Presentation(),
            ),
          ),
        );
        await frames();
        Future<void> settle(Future<Object?> ending) async {
          var done = false;
          unawaited(ending.whenComplete(() => done = true));
          for (var i = 0; i < 4 && !done; i++) {
            await frames();
          }
          expect(done, isTrue);
        }

        switch (ending) {
          case _Ending.hidden:
            await settle(controller.approve());
            await settle(controller.finishResponsePresentation());
          case _Ending.expired:
            service.lifetimeOverride = {'kind': 'timed', 'remainingMs': 1000};
            await settle(controller.approve());
            expect(controller.phase, RequestPhase.responded);
            now = const Duration(seconds: 1);
            await tester.pump(const Duration(seconds: 1));
            expect(controller.signedResponseExpired, isTrue);
          case _Ending.frame:
            await settle(controller.approve());
            await settle(
              controller.responsePresentationUnavailable(
                operationId: controller.operationId!,
                displayId: controller.response!.displayId,
                boundary: ResponseFailureBoundary.responseFrame,
                failure: _failure('vault_busy', 'signing-response-frame-0'),
              ),
            );
          case _Ending.failed:
            service.onFinish = (_, _) async =>
                throw _failure('signing_failed', 'signing-round-finish');
            await settle(controller.approve());
          case _Ending.denied:
            service.onFinish = (_, _) async =>
                throw const NativeFailure('denied');
            await settle(controller.approve());
          case _Ending.custody:
            service.onFinish = (_, _) async => throw CustodyFault.missing(
              diagnostic: _diagnostic('signing-custody-validate'),
            );
            await settle(controller.approve());
        }
        await frames();
        await frames();
        expect(
          find.text(keys ? ending.keysTitle : ending.paymentTitle),
          findsOneWidget,
        );
        if (keys ? ending.keysBody : ending.paymentBody case final body?) {
          expect(find.text(body), findsOneWidget);
        }
        if (keys) _expectKeysOnly(tester);
        if (ending.phase case final phase?) {
          await tester.tap(find.text(ScreenCopy.detailsForSupport));
          await tester.pump();
          await tester.pump(const Duration(seconds: 1));
          expect(
            find.text(
              keys ? 'Sharing phase: $phase' : 'Signing phase: signing-$phase',
            ),
            findsOneWidget,
          );
          if (keys) _expectKeysOnly(tester);
        }
        await tester.pumpWidget(const SizedBox.shrink());
        semantics.dispose();
      });
    }
  }

  for (final (kind, message) in [
    ('key share', _keysUnconfirmed),
    ('payment', _paymentUnconfirmed),
    ('vote', _votingUnconfirmed),
  ]) {
    for (final expired in [false, true]) {
      testWidgets('Home says what to do about a $kind that '
          '${expired ? 'expired' : 'was hidden'}', (tester) async {
        final semantics = tester.ensureSemantics();
        final signer = VaultController(CustodyObservationNative());
        late final RecordingSharedSpendService service;
        service = switch (kind) {
          'key share' => _service(),
          'vote' => RecordingSharedSpendService(
            canonicalRound: true,
            roundReviewBuilder: (id) => service.votingRoundReview(id),
          )..installChannel(),
          _ => RecordingSharedSpendService(
            canonicalRound: true,
          )..installChannel(),
        };
        final app = AppController(
          signer,
          passphraseService: PassphraseFake(),
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: 'android-strongbox',
          ),
          sharedSpendService: service,
          requestCameraService: _AllowedCamera(),
          waitForHiddenFrame: () async {},
          accountDisplayNameStore: _AccountNameStore(),
        );
        addTearDown(() async {
          app.dispose();
          signer.dispose();
          await service.dispose();
        });
        await app.refreshInventory();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: ListenableBuilder(
              listenable: app,
              builder: (_, _) => ProductShell(controller: app),
            ),
          ),
        );
        await app.requests.start();
        service.emitScanReady(app.requests.operationId!, remainingMs: 120000);
        await tester.pump();
        expect(app.requests.phase, RequestPhase.reviewing);
        if (kind == 'key share') {
          expect(
            app.credentialContext(CredentialFlow.signing).signing!.kind,
            CredentialSigningKind.publicKeys,
          );
        }

        if (expired) {
          service.lifetimeOverride = {'kind': 'timed', 'remainingMs': 50};
          await tester.runAsync(() async {
            await app.requests.approve();
            await Future<void>.delayed(const Duration(milliseconds: 100));
          });
        } else {
          await tester.runAsync(app.requests.approve);
          await tester.runAsync(app.requests.hideResponse);
        }
        expect(app.requests.hasUnconfirmedResponse, isTrue);
        expect(app.requests.signedResponseExpired, expired);
        final attention = app.pendingHomeAttention!;
        expect(attention.kind, HomeAttentionKind.unconfirmed);
        expect(controllerMessageText(attention.controllerMessage!), message);

        await tester.pumpAndSettle();
        final sheet = find.byType(VaultSheetContents);
        expect(
          find.descendant(of: sheet, matching: find.text(message)),
          findsOneWidget,
        );
        if (kind == 'key share') _expectKeysOnly(tester, within: sheet);
        await tester.runAsync(() => app.requests.close(terminal: true));
        semantics.dispose();
      });
    }
  }
}
