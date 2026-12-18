import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_identity.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';
import 'package:vizor_vault/features/signing/screens/shared_request_screen.dart';
import 'package:vizor_vault/features/signing/state/request_phase.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';

import 'shared_spend_fixture_service.dart';
import 'spend_review_fixtures.dart';
import 'synthetic_round_amounts.dart';
import 'vault_semantic_finders.dart';

final class _Camera implements CameraPermissionClient {
  @override
  Future<bool> requestPermission() async => true;
}

final class _Presentation implements QrPresentationClient {
  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async {}
  @override
  Future<void> end(String id) async {}
}

/// A review on the screen the product shows it on.
typedef ProductReview = ({
  SharedRequestController controller,
  RecordingSharedSpendService service,
  NativeSigningRoundReview round,
});

/// Shows [source], a round review as native returns it, through the product
/// request controller, screen and approval dock.
///
/// Reviews and docks mounted by hand can show layouts the product never does.
Future<ProductReview> pumpProductReview(
  WidgetTester tester,
  Map<String, dynamic> source, {
  Brightness brightness = Brightness.light,
  TextDirection? direction,
  String vaultName = 'Vault 1',
  String? shortId,
  String? walletName,
  AccountDisplayName accountName = AccountDisplayName.defaultAccount0,
  bool isPassphraseWallet = false,
  Widget? connectionWarning,
  GlobalKey? boundary,
}) async {
  final service = RecordingSharedSpendService(
    canonicalRound: true,
    mirrorAmounts: false,
    roundReviewBuilder: (id) => {
      ...jsonDecode(jsonEncode(source)) as Map<String, dynamic>,
      'operation_id': id,
    },
  )..installChannel();
  final controller = SharedRequestController(
    service,
    expectedNetwork: source['network'] == 'mainnet'
        ? SpendNetwork.mainnet
        : SpendNetwork.testnet,
    waitForHiddenFrame: () async {},
    camera: _Camera(),
  );
  addTearDown(() async {
    if (controller.hasOwner) await controller.close(terminal: true);
    controller.dispose();
    await service.dispose();
  });
  await controller.start();
  service.emitScanReady(controller.operationId!);
  await tester.pump();
  await tester.pump();
  expect(controller.phase, RequestPhase.reviewing);
  final screen = SharedRequestScreen(
    controller: controller,
    accountName: accountName,
    walletName: walletName ?? vaultName,
    isPassphraseWallet: isPassphraseWallet,
    connectionWarning: connectionWarning,
    presentationService: _Presentation(),
    onExit: () async {},
  );
  await tester.pumpWidget(
    RepaintBoundary(
      key: boundary ?? UniqueKey(),
      child: MaterialApp(
        key: UniqueKey(),
        debugShowCheckedModeBanner: false,
        theme: buildAppTheme(brightness),
        home: VaultIdentityScope(
          name: vaultName,
          shortId: shortId,
          child: direction == null
              ? screen
              : Directionality(textDirection: direction, child: screen),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (
    controller: controller,
    service: service,
    round: (controller.review! as SharedRoundReviewReady).review,
  );
}

/// Opens the details page from the review's own entry.
Future<void> openProductReviewDetails(WidgetTester tester) async {
  final details = vaultControl(VaultSemanticIds.reviewTransactionDetails);
  await Scrollable.ensureVisible(tester.element(details), alignment: .5);
  await tester.pumpAndSettle();
  await tester.tap(details);
  await tester.pumpAndSettle();
}

/// A one-member round for a synthetic scenario of [spendReviewFields].
Map<String, dynamic> productSpendRound(String scenario) =>
    productRoundFromFields(spendReviewFields(scenario));

/// A one-member round for hand-built member [fields], as native encodes them.
Map<String, dynamic> productRoundFromFields(Map<String, dynamic> fields) =>
    signingRoundReviewFixture('ab' * 32, nativeSpendFields(fields));

/// Encodes normalized [fields] the way native JSON carries them.
Map<String, dynamic> nativeSpendFields(Map<String, dynamic> fields) {
  Object? encode(Object? value) => switch (value) {
    final List list when list.isNotEmpty && list.every((byte) => byte is int) =>
      list
          .cast<int>()
          .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
          .join(),
    final List list => list.map(encode).toList(),
    final Map map => {
      for (final entry in map.entries)
        switch (entry.key) {
          'receiver' => 'receiver_hex',
          'memo' => 'memo_hex',
          final key => key as String,
        }: encode(
          entry.value,
        ),
    },
    _ => value,
  };

  return withSyntheticRoundAmounts({
    for (final entry in fields.entries) entry.key: encode(entry.value),
    'scope': {'kind': 'single'},
    'review_hash': '07' * 32,
  });
}
