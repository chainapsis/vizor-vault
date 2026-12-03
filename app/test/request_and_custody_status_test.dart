import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/core/design/appearance/app_appearance_client.dart';
import 'package:vizor_vault/core/native/app_version_client.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/appearance/app_appearance_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/features/signing/state/request_phase.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';
import 'package:vizor_vault/features/signing/screens/shared_request_screen.dart';
import 'package:vizor_vault/features/signing/review/spend_review_body.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart';
import 'package:vizor_vault/core/design/widgets/result_scaffold.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/custody_fakes.dart';

import 'support/visual_capture_helpers.dart';
import 'support/passphrase_fakes.dart';
import 'support/phrase_fakes.dart';
import 'support/request_fakes.dart';
import 'support/vault_semantic_finders.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/spend_review_fixtures.dart';

Map<String, dynamic> _mainnetMemberReview() {
  final round = jsonDecode(
    File('../fixtures/app/signing_round_schema2_review.json')
        .readAsStringSync(),
  ) as Map<String, dynamic>;
  return Map<String, dynamic>.from(
    ((round['content'] as Map)['members'] as List).first['review'] as Map,
  );
}

const _phoneViewports = <CaptureViewport>[
  (
    name: '390x844-light',
    size: Size(390, 844),
    textScale: 1,
    brightness: Brightness.light,
  ),
  (
    name: '390x844-dark',
    size: Size(390, 844),
    textScale: 1,
    brightness: Brightness.dark,
  ),
];

typedef _Rig = ({AppController app, VaultController signer});

var _catalogNetwork = 1;
var _catalogNetworkEpoch = 2;

Future<void> _selectCatalogNetwork(int network) async {
  _catalogNetwork = network;
  _catalogNetworkEpoch++;
  await verifyNativeSignerNetwork();
}

final class _CatalogAppearanceStore implements AppAppearanceClient {
  _CatalogAppearanceStore(this.value);

  AppAppearance value;

  @override
  Future<AppAppearance> read() async => value;

  @override
  Future<void> write(AppAppearance next) async => value = next;
}

final class _CatalogAppearanceHost extends StatefulWidget {
  const _CatalogAppearanceHost({required this.brightness, required this.child});

  final Brightness brightness;
  final Widget child;

  @override
  State<_CatalogAppearanceHost> createState() => _CatalogAppearanceHostState();
}

final class _CatalogAppearanceHostState extends State<_CatalogAppearanceHost> {
  late final AppAppearanceController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AppAppearanceController(
      _CatalogAppearanceStore(
        widget.brightness == Brightness.dark
            ? AppAppearance.dark
            : AppAppearance.light,
      ),
    );
    unawaited(_controller.load());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      AppAppearanceScope(controller: _controller, child: widget.child);
}

Future<Object?> _catalogMetadataCall(MethodCall call) async {
  if (call.method == 'appVersion') {
    return {
      'version': 1,
      'name': '0.1.0',
      'build': '2026102085',
      'supportedNetworkUpgrade': 'public upgrade',
    };
  }
  if (call.method == 'oneTimeAddressVerificationRead') {
    return {'version': 1, 'enabled': false};
  }
  if (call.method == 'qrAutoCloseRead') {
    return {
      'version': 1,
      'enabled': false,
      'revision': 1,
      'retryRequired': false,
    };
  }
  if (call.method == 'networkState' && call.arguments == null) {
    return {
      'version': 1,
      'network': _catalogNetwork,
      'epoch': _catalogNetworkEpoch,
    };
  }
  throw MissingPluginException();
}

final class _PresentationEffects implements QrPresentationClient {
  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async {}

  @override
  Future<void> end(String id) async {}
}

Future<_Rig> _codedProblemRig(String inspectionCode) async {
  final signer = VaultController(CustodyObservationNative());
  final vault = MemoryVaultService()
    ..onInventory = () async => VaultInventory.fromNative({
      'version': 1,
      'state': 'unavailable',
      'recoveryEligible': false,
      'inspectionCode': inspectionCode,
    });
  final app = AppController(
    signer,
    passphraseService: PassphraseFake(),
    vaultService: vault,
  );
  await app.refreshInventory();
  return (app: app, signer: signer);
}

Widget _frame(
  CaptureViewport viewport,
  GlobalKey boundary,
  Widget child, {
  TargetPlatform? platform,
}) => RepaintBoundary(
  key: boundary,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: buildAppTheme(viewport.brightness).copyWith(platform: platform),
    home: _CatalogAppearanceHost(brightness: viewport.brightness, child: child),
  ),
);

Widget _reviewFrame(
  CaptureViewport viewport,
  GlobalKey boundary, {
  required String title,
  required Widget body,
}) => _frame(
  viewport,
  boundary,
  Scaffold(
    appBar: AppBar(title: Text(title)),
    body: SingleChildScrollView(padding: const EdgeInsets.all(24), child: body),
  ),
);

Widget _longAmountDetailsFrame(CaptureViewport viewport, GlobalKey boundary) =>
    _reviewFrame(
      viewport,
      boundary,
      title: 'Review migration',
      body: VaultDetailsRow(
        label: 'Transaction details',
        semanticsIdentifier: VaultSemanticIds.reviewTransactionDetails,
        child: SpendReviewBody(
          review: spendReviewFixture('migration-full-precision'),
          accountName: AccountDisplayName.defaultAccount0,
        ),
      ),
    );

Future<Widget> _remainingRequestsFrame(
  WidgetTester tester,
  CaptureViewport viewport,
  GlobalKey boundary, {
  void Function(Future<void> Function())? bindCleanup,
}) async {
  await _selectCatalogNetwork(1);
  late final RecordingSharedSpendService service;
  service = RecordingSharedSpendService(
    review: _mainnetMemberReview(),
    canonicalRound: true,
    autoClose: false,
    roundReviewBuilder: (id) => {
      ...service.defaultRoundReview(id),
      'roundCount': 2,
      'final_round': false,
    },
  )..installChannel();
  final signer = VaultController(CustodyObservationNative());
  final app = AppController(
    signer,
    vaultService: MemoryVaultService(
      state: VaultState.locked,
      profile: RecoveryProfile.androidStrongBox.wireId,
    ),
    passphraseService: PassphraseFake(),
    sharedSpendService: service,
    requestCameraService: RequestCamera(),
    waitForHiddenFrame: Future<void>.value,
  );
  var disposed = false;
  Future<void> cleanup() async {
    if (disposed) return;
    disposed = true;
    await app.requests.close(terminal: true);
    app.dispose();
    signer.dispose();
    await service.dispose();
  }

  addTearDown(cleanup);
  bindCleanup?.call(cleanup);
  await app.refreshInventory();
  await app.openRequestReview();
  service.emitScanReady(app.requests.operationId!);
  await tester.runAsync(() async {
    for (var i = 0; i < 8; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  });
  await app.requests.approve();
  expect(app.requests.phase, RequestPhase.responded);
  final frame =
      (jsonDecode(
            File('../fixtures/native-vault/response-display.json')
                .readAsStringSync(),
          ) as Map)['frames'][0]
          as Map;
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(AppVersionClient.channel, (call) async {
        final args = Map<String, dynamic>.from(call.arguments as Map);
        return switch (call.method) {
          'beginQrPresentation' => {
            'version': 1,
            'id': args['id'],
            'status': 'active',
          },
          'endQrPresentation' => {
            'version': 1,
            'id': args['id'],
            'status': 'ended',
          },
          'sharedSpendResponseFrame' => {
            'version': 1,
            'id': args['id'],
            'displayId': args['displayId'],
            'index': args['index'],
            'count': 2,
            'size': frame['size'],
            'modules': Uint8List.fromList(
              (frame['modules'] as String).codeUnits,
            ),
          },
          'concealSharedSpendResponse' => {
            'version': 1,
            'id': args['id'],
            'status': 'hidden',
          },
          'terminateSigningOperation' || 'acknowledgeSharedSpendHidden' => {
            'version': 1,
            'id': args['id'],
            'status': 'closed',
          },
          _ => throw StateError('Unexpected capture method ${call.method}'),
        };
      });
  return _frame(viewport, boundary, ProductShell(controller: app));
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  setUp(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          AppVersionClient.channel,
          _catalogMetadataCall,
        ),
  );
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(AppVersionClient.channel, null),
  );

  testWidgets(
    'a round with remaining requests retains its response until exit confirmation',
    (tester) async {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _selectCatalogNetwork(1);
      configureCaptureViewport(tester, _phoneViewports.first, safeArea: true);
      late Future<void> Function() cleanup;
      await tester.pumpWidget(
        await _remainingRequestsFrame(
          tester,
          _phoneViewports.first,
          GlobalKey(),
          bindCleanup: (value) => cleanup = value,
        ),
      );
      await tester.pumpAndSettle();
      final requests = tester
          .widget<ProductShell>(find.byType(ProductShell))
          .controller
          .requests;
      expect(
        requests.phase,
        RequestPhase.responded,
        reason:
            '${requests.responseFailureBoundary?.name}/${requests.responseFailureCode}/${requests.message?.code.name}',
      );
      expect(find.text('Show to Vizor Wallet'), findsOneWidget);
      await tester.tap(vaultControl(VaultSemanticIds.actionClose));
      await tester.pumpAndSettle();
      expect(find.text('Cancel remaining requests?'), findsOneWidget);
      expect(vaultControl(VaultSemanticIds.requestKeepSigning), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(cleanup);
      expect(requests.hasOwner, isFalse);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            AppVersionClient.channel,
            _catalogMetadataCall,
          );
    },
  );

  testWidgets('cancelled request presents the recovery actions', (
    tester,
  ) async {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final service = RecordingSharedSpendService(autoClose: false)
      ..onStart = (_) async => throw const NativeFailure('cancelled');
    service.installChannel();
    final controller = SharedRequestController(
      service,
      camera: RequestCamera(),
      waitForHiddenFrame: Future<void>.value,
    );
    addTearDown(() async {
      controller.dispose();
      await service.dispose();
    });
    await controller.start();
    await tester.pumpWidget(
      _frame(
        _phoneViewports.first,
        GlobalKey(),
        SharedRequestScreen(
          controller: controller,
          accountName: AccountDisplayName.defaultAccount0,
          presentationService: _PresentationEffects(),
          onExit: () async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Request cancelled'), findsOneWidget);
    expect(
      find.text(
        'This request was stopped. Start a new scan when you are ready.',
      ),
      findsNothing,
    );
    expect(find.text('Try again'), findsOneWidget);
    expect(find.text('Close request'), findsOneWidget);
    expect(find.text('Restart Vizor Vault'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final id in ['recovery-expired', 'vault-problem-network-mismatch']) {
    testWidgets('support actions match the explained cause for $id', (
      tester,
    ) async {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      late final _Rig rig;
      if (id == 'vault-problem-network-mismatch') {
        rig = await _codedProblemRig('APP-I09');
      } else {
        final signer = VaultController(CustodyObservationNative());
        final phrase = RecordingPhraseService()
          ..onLaunch = () async => throw const NativeFailure('vault_expired');
        final app = AppController(
          signer,
          phraseService: phrase,
          passphraseService: PassphraseFake(),
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: RecoveryProfile.androidStrongBox.wireId,
          ),
        );
        await app.refreshInventory();
        app.openPhraseView();
        app.acknowledgePhrase(true);
        await app.launchPhraseView();
        rig = (app: app, signer: signer);
      }
      addTearDown(() {
        rig.app.dispose();
        rig.signer.dispose();
      });
      await tester.pumpWidget(
        _frame(
          _phoneViewports.first,
          GlobalKey(),
          ProductShell(controller: rig.app),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(
          id == 'recovery-expired'
              ? 'Viewing stopped'
              : 'Signing network mismatch',
        ),
        findsOneWidget,
      );
      expect(
        find.byType(
          id == 'recovery-expired' ? VaultStatusPanel : ResultScaffold,
        ),
        findsOneWidget,
      );
      expect(
        find.text('Details for support'),
        id == 'recovery-expired' ? findsOneWidget : findsNothing,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('long verified amount is visible in transaction details', (
    tester,
  ) async {
    configureCaptureViewport(tester, _phoneViewports.first, safeArea: true);
    await tester.pumpWidget(
      _longAmountDetailsFrame(_phoneViewports.first, GlobalKey()),
    );
    await tester.pumpAndSettle();
    final details = vaultControl(VaultSemanticIds.reviewTransactionDetails);
    await tester.ensureVisible(details);
    await tester.tap(details);
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(
      find.textContaining('142.22500001', findRichText: true),
      findsWidgets,
    );
    expect(tester.takeException(), isNull);
  });
}
