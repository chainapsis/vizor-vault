import 'package:vizor_vault/core/design/widgets/vault_identity.dart';

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:vizor_vault/features/signing/review/current_review_parts.dart';
import 'package:vizor_vault/features/signing/review/signing_intent_review.dart';
import 'package:vizor_vault/features/signing/review/spend_review_body.dart';
import 'package:vizor_vault/features/signing/review/review_presentation.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';

import 'support/address_layout_expectations.dart';
import 'support/design_capture.dart' show loadCaptureFonts;
import 'support/independent_adapter_fixtures.dart';
import 'support/spend_review_fixtures.dart';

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
  const fours = [
    'u1ab',
    'cdef',
    'ghij',
    'kmnp',
    'qrst',
    'uvwx',
    'yz23',
    '4567',
    '89AB',
    'CDEF',
    'GHJK',
    'LMNP',
    'QRST',
    'UVWX',
    'YZ',
  ];
  const prefixed = [
    'u1',
    'abcd',
    'efgh',
    'ijkm',
    'npqr',
    'stuv',
    'wxyz',
    '2345',
    '6789',
    'ABCD',
    'EFGH',
    'JKLM',
    'NPQR',
    'STUV',
    'WXYZ',
  ];
  for (final width in [272.0, 342.0]) {
    for (final scale in [1.0, 2.0]) {
      for (final direction in TextDirection.values) {
        for (final kind in ['shared', 'current', 'ordinary']) {
          testWidgets(
            'address groups preserve columns boundaries and one reading order $kind/$width/$scale/$direction',
            (tester) async {
              final semantics = tester.ensureSemantics();
              try {
                final widget = switch (kind) {
                  'shared' => const AddressBlock(publicAddress),
                  'current' => const CurrentAddressBlock(publicAddress),
                  _ => VaultChunkedValue(
                    publicAddress,
                    semanticsLabel: ScreenCopy.fullAddress(publicAddress),
                  ),
                };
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
                              child: SingleChildScrollView(child: widget),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
                await tester.pumpAndSettle();
                expectAddressLayout(
                  tester,
                  find.byType(VaultChunkedValue),
                  groups: kind == 'shared' ? fours : prefixed,
                  aligned: kind != 'ordinary',
                );
                expect(tester.takeException(), isNull);
              } finally {
                semantics.dispose();
              }
            },
          );
        }
        testWidgets(
          'actual payment recipient keeps aligned address groups $width/$scale/$direction',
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
                            child: SingleChildScrollView(
                              child: VaultIdentityScope(
                                name: 'Vault 1',
                                shortId: null,
                                child: SigningIntentReview(
                                  amountZat: review.presentation.headlineZat,
                                  action: ScreenCopy.youSend,
                                  accountName:
                                      AccountDisplayName.defaultAccount0,
                                  roundReview: review,
                                  onOpenDetails: (_) {},
                                  detailsContent: const SizedBox.shrink(),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
              await tester.pumpAndSettle();
              final payee = find.byType(PayeeCard);
              expect(payee, findsOneWidget);
              final address = find.descendant(
                of: payee,
                matching: find.byType(VaultChunkedValue),
              );
              final value = tester.widget<VaultChunkedValue>(address).value;
              await tester.ensureVisible(address);
              await tester.pumpAndSettle();
              expectAddressLayout(
                tester,
                address,
                groups: reviewAddressGroups(value),
              );
              expect(tester.takeException(), isNull);
            } finally {
              semantics.dispose();
            }
          },
        );
      }
    }
  }

  for (final width in [272.0, 342.0]) {
    for (final scale in [1.0, 2.0]) {
      for (final direction in TextDirection.values) {
        testWidgets(
          'actual payment details retain ordinary address groups $width/$scale/$direction',
          (tester) async {
            final semantics = tester.ensureSemantics();
            try {
              final review = spendReviewFixture('ordinary');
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
                            child: SingleChildScrollView(
                              child: SpendReviewBody(
                                review: review,
                                retainedZat: syntheticRetainedZat(review),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
              await tester.pumpAndSettle();
              final outputAddresses = review.outputs
                  .map((output) => output.address)
                  .toSet();
              final addresses = find.byWidgetPredicate(
                (widget) =>
                    widget is VaultChunkedValue &&
                    outputAddresses.contains(widget.value),
              );
              expect(addresses, findsWidgets);
              for (final element in addresses.evaluate().toList()) {
                final finder = find.byWidget(element.widget);
                final value = tester.widget<VaultChunkedValue>(finder).value;
                await tester.ensureVisible(finder);
                await tester.pumpAndSettle();
                expectAddressLayout(
                  tester,
                  finder,
                  groups: currentReviewAddressGroups(value),
                  aligned: false,
                );
              }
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
