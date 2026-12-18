// Every review layout, shown by the product request screen and dock.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/features/signing/review/payment_collection_review.dart';
import 'package:vizor_vault/features/signing/review/signing_intent_review.dart';
import 'package:vizor_vault/features/signing/review/special_request_review.dart';

import 'support/design_capture.dart';
import 'support/independent_adapter_fixtures.dart';
import 'support/independent_native_review_fixtures.dart';
import 'support/sapling_payment_display_fixtures.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/signing_round_display_fixtures.dart';
import 'support/vault_semantic_finders.dart';
import 'support/product_review_harness.dart';

typedef _Build = Map<String, dynamic> Function(
  RecordingSharedSpendService service,
  String id,
);

Map<String, _Build> _cases() => {
  for (final path in independentNativeReviewPaths)
    'rust-${path.replaceAll('/', '-').replaceAll('.json', '')}': (_, _) =>
        independentNativeReview(path).review,
  for (final file in Directory(
    '../fixtures/review-display',
  ).listSync().whereType<File>())
    if ((jsonDecode(file.readAsStringSync()) as Map)['review'] != null)
      'rust-${file.uri.pathSegments.last.replaceAll('.json', '')}': (_, _) =>
          (jsonDecode(file.readAsStringSync()) as Map)['review']
              as Map<String, dynamic>,
  for (final name in const [
    'send',
    'external_ironwood',
    'batch_send',
    'mixed_recipients',
    'mixed',
    'send_and_shield',
    'move_out_send',
    'move_in',
    'move_in_external',
    'move_out',
    'shielding',
    'batch_shielding',
    'linked_tex',
  ])
    'coin-${name.replaceAll('_', '-')}': (_, _) => coinRoundCapture(name),
  'rust-batch-two-sends': (_, _) =>
      independentReviewCapture('batch-review.json'),
  'built-vote': (service, id) => service.votingRoundReview(id),
  'built-shielding-two': (service, id) =>
      shieldingRoundMembersForDisplay(service.defaultRoundReview(id), count: 2),
  'built-internal-move-two': (service, id) =>
      internalMoveRoundMembersForDisplay(
        service.defaultRoundReview(id),
        count: 2,
      ),
  'built-sapling-payments': (_, _) => saplingCollectionForDisplay(batch: false),
};

String _body(WidgetTester tester) => [
  if (find.byType(SpecialRequestReview).evaluate().isNotEmpty)
    'SpecialRequestReview',
  if (find.byType(PaymentCollectionReview).evaluate().isNotEmpty)
    'PaymentCollectionReview',
  if (find.byType(SigningIntentReview).evaluate().isNotEmpty)
    'SigningIntentReview',
].join('+');

List<String> _texts(WidgetTester tester) => [
  for (final text in tester.widgetList<Text>(
    find.descendant(
      of: find.byType(Scaffold).last,
      matching: find.byType(Text),
    ),
  ))
    text.data ?? text.textSpan?.toPlainText() ?? '',
];

Future<void> _capture(
  WidgetTester tester,
  GlobalKey boundary,
  String name,
  Brightness brightness,
  Map<String, Object?> evidence,
) async {
  // Grow the page until nothing scrolls, so the whole review is visible.
  var height = 844.0;
  tester.view.physicalSize = Size(390, height);
  await tester.pumpAndSettle();
  for (var pass = 0; pass < 4; pass++) {
    final extra = tester
        .stateList<ScrollableState>(find.byType(Scrollable))
        .where((s) => s.position.axis == Axis.vertical)
        .map((s) => s.position.maxScrollExtent)
        .fold<double>(0, (a, b) => a > b ? a : b);
    if (extra <= 0) break;
    height = (height + extra).ceilToDouble();
    tester.view.physicalSize = Size(390, height);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }
  await captureDesignSurface(
    tester,
    boundaryKey: boundary,
    scenario: name,
    viewport: (
      name: '390-${brightness.name}',
      size: Size(390, height),
      textScale: 1,
      brightness: brightness,
    ),
    primaryControls: const [],
    evidence: evidence,
  );
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );
  for (final brightness in [Brightness.light, Brightness.dark]) {
    for (final MapEntry(key: name, value: build) in _cases().entries) {
      testWidgets('$name ${brightness.name}', (tester) async {
        final fixture = RecordingSharedSpendService(canonicalRound: true);
        final source = build(fixture, '00' * 32);
        final boundary = GlobalKey();
        configureCaptureViewport(tester, (
          name: '390-${brightness.name}',
          size: const Size(390, 844),
          textScale: 1,
          brightness: brightness,
        ), safeArea: true);
        final (:round, controller: _, service: _) = await pumpProductReview(
          tester,
          source,
          brightness: brightness,
          boundary: boundary,
        );
        expect(find.byType(ReviewApprovalDock), findsOneWidget);
        final body = _body(tester);
        expect(body, isNotEmpty);
        await _capture(tester, boundary, name, brightness, {
          'body': body,
          'memberCount': round.memberCount,
          'network': round.network.name,
          'texts': _texts(tester),
        });
        // A batch also opens one page per transaction.
        if (body == 'PaymentCollectionReview' &&
            find.textContaining('Transaction 1').evaluate().isNotEmpty) {
          for (var index = 0; index < round.memberCount; index++) {
            await tester.tap(
              vaultControl(VaultSemanticIds.reviewOutputSummary(index)),
            );
            await tester.pumpAndSettle();
            expect(find.byType(SigningIntentReview), findsOneWidget);
            await _capture(
              tester,
              boundary,
              '$name-tx${index + 1}',
              brightness,
              {
                'body': 'SigningIntentReview (transaction page)',
                'texts': _texts(tester),
              },
            );
            await tester.tap(find.text('Back to summary'));
            await tester.pumpAndSettle();
          }
        }
      });
    }
  }
}
