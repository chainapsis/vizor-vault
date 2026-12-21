import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';

import 'support/address_layout_expectations.dart';
import 'support/design_capture.dart' show loadCaptureFonts;
import 'support/independent_adapter_fixtures.dart';
import 'support/product_review_harness.dart';

Map<String, dynamic> _ordinaryCapture() {
  final capture = independentReviewCapture('ordinary-send-review.json');
  final original = jsonEncode(capture);
  addTearDown(() {
    expect(jsonEncode(capture) == original, isTrue);
    expect(
      jsonEncode(independentReviewCapture('ordinary-send-review.json')) ==
          original,
      isTrue,
    );
  });
  return capture;
}

void main() {
  setUpAll(loadCaptureFonts);
  test(
    'historical address-layout payment fixture keeps provenance and is refused',
    () {
      final capture = _ordinaryCapture();
      NativeSigningRoundReview.fromNative(
        capture,
        expectedBinding: capture['review_binding'] as String,
      );
      const filename = 'signing_round_schema2_review.json';
      final file = File('../fixtures/app/$filename');
      final source = file.readAsStringSync();
      final provenance = jsonDecode(
        File('../fixtures/app/signing_round_schema2_review.provenance.json')
            .readAsStringSync(),
      ) as Map<String, dynamic>;
      final publication = jsonDecode(
        File('../fixtures/app/wire-compaction-provenance.json')
            .readAsStringSync(),
      ) as Map<String, dynamic>;
      final projection = (publication['files'] as List).cast<Map>().singleWhere(
        (entry) => entry['path'] == 'app/test/fixtures/$filename',
      );
      final checksum = Process.runSync('python3', [
        '-c',
        'import hashlib,pathlib,sys; print(hashlib.sha256(pathlib.Path(sys.argv[1]).read_bytes()).hexdigest())',
        file.path,
      ]);
      const expected =
          '21d2bf8efdc2ecb23bc43312eca1ed764189abda5e3be08409570d490695c55b';
      expect(checksum.exitCode, 0);
      expect((checksum.stdout as String).trim(), expected);
      expect(provenance['sha256'], expected);
      expect(provenance['source'], 'wire-compaction-provenance.json');
      expect(provenance['publicFixturesOnly'], isTrue);
      expect(publication['publicFixturesOnly'], isTrue);
      expect(publication['factsEdited'], isFalse);
      expect(projection['sha256'], expected);
      expect(projection['bytes'], file.lengthSync());
      final historical = jsonDecode(source) as Map<String, dynamic>;
      expect(historical['schema_version'], 2);
      expect(
        () => NativeSigningRoundReview.fromNative(
          historical,
          expectedBinding: historical['review_binding'] as String,
        ),
        throwsFormatException,
      );
      expect(file.readAsStringSync(), source);
    },
  );

  const publicAddress =
      'u1abcdefghijkmnpqrstuvwxyz23456789ABCDEFGHJKLMNPQRSTUVWXYZ';
  for (final width in [272.0, 342.0]) {
    for (final scale in [1.0, 2.0]) {
      for (final direction in TextDirection.values) {
        testWidgets(
          'a whole address wraps as one string with one reading order $width/$scale/$direction',
          (tester) async {
            final semantics = tester.ensureSemantics();
            try {
              await tester.pumpWidget(
                MaterialApp(
                  theme: buildAppTheme(Brightness.light),
                  home: Directionality(
                    textDirection: direction,
                    child: MediaQuery(
                      data: MediaQueryData(
                        textScaler: TextScaler.linear(scale),
                      ),
                      child: Scaffold(
                        body: Align(
                          alignment: Alignment.topLeft,
                          child: SizedBox(
                            width: width,
                            child: const SingleChildScrollView(
                              child: AddressBlock(publicAddress),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
              await tester.pumpAndSettle();
              expectAddressLayout(tester, find.byType(AddressBlock));
              expect(tester.takeException(), isNull);
            } finally {
              semantics.dispose();
            }
          },
        );
        testWidgets(
          'actual payment recipient shows the whole address as one string $width/$scale/$direction',
          (tester) async {
            final semantics = tester.ensureSemantics();
            try {
              final source = _ordinaryCapture();
              final binding = source['review_binding'] as String;
              final review = NativeSigningRoundReview.fromNative(
                source,
                expectedBinding: binding,
              );
              expect(review.operationId, source['operation_id']);
              expect(review.requestDigest, source['request_digest']);
              expect(review.reviewBinding, binding);
              expect(review.network, SpendNetwork.mainnet);
              expect(review.members.single.ordinal, 0);
              tester.view
                ..physicalSize = Size(width + 48, 1200)
                ..devicePixelRatio = 1;
              tester.platformDispatcher.textScaleFactorTestValue = scale;
              addTearDown(tester.view.reset);
              addTearDown(
                tester.platformDispatcher.clearTextScaleFactorTestValue,
              );
              await pumpProductReview(tester, source, direction: direction);
              await tester.pumpAndSettle();
              final payee = find.byType(PayeeCard);
              expect(payee, findsOneWidget);
              final address = find.descendant(
                of: payee,
                matching: find.byType(AddressBlock),
              );
              await tester.ensureVisible(address);
              await tester.pumpAndSettle();
              expectAddressLayout(tester, address);
              expect(tester.takeException(), isNull);
            } finally {
              semantics.dispose();
            }
          },
        );
      }
    }
  }
}
