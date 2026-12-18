import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/review/review_format.dart' show formatZat;
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';

import 'support/design_capture.dart';

void main() {
  setUpAll(loadCaptureFonts);

  for (final requestFacts in [false, true]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        '$brightness compact consent facts fill width and start together request=$requestFacts',
        (tester) async {
          final semantics = tester.ensureSemantics();
          try {
            await tester.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(brightness),
                home: MediaQuery(
                  data: const MediaQueryData(textScaler: TextScaler.linear(2)),
                  child: Scaffold(
                    body: Center(
                      child: SizedBox(
                        key: const ValueKey('consent-facts'),
                        width: 256, // 320 minus page and consent-card insets.
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: requestFacts
                              ? const [
                                  VaultRequestFactRow(
                                    label: 'Account',
                                    value: 'Account 0',
                                  ),
                                  VaultRequestFactRow(
                                    label: 'Network',
                                    value: 'Mainnet',
                                  ),
                                ]
                              : const [
                                  VaultFactRow(
                                    label: 'Account',
                                    value: 'Account 0',
                                    semanticsIdentifier: 'test-account-fact',
                                  ),
                                  VaultFactRow(
                                    label: 'Network',
                                    value: 'Mainnet',
                                    semanticsIdentifier: 'test-network-fact',
                                  ),
                                ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
            final left = tester
                .getRect(find.byKey(const ValueKey('consent-facts')))
                .left;
            for (final (label, value, id) in [
              ('Account', 'Account\u00a00', 'test-account-fact'),
              ('Network', 'Mainnet', 'test-network-fact'),
            ]) {
              final labelRect = tester.getRect(find.text(label));
              final valueRect = tester.getRect(find.text(value));
              expect(labelRect.left, left);
              expect(valueRect.left, left);
              expect(valueRect.top, labelRect.bottom + 4);
              expect(valueRect.width, 256);
              if (!requestFacts) {
                expect(find.bySemanticsIdentifier(id), findsOneWidget);
              }
              final merged = find.descendant(
                of: find.widgetWithText(
                  requestFacts ? VaultRequestFactRow : VaultFactRow,
                  label,
                ),
                matching: find.byType(MergeSemantics),
              );
              final node = tester.getSemantics(merged).getSemanticsData();
              expect(node.label, contains(label));
              expect(node.label, contains(value));
            }
            expect(tester.takeException(), isNull);
          } finally {
            semantics.dispose();
          }
        },
      );
    }
  }

  const vectors = <int, String>{
    0: '0',
    1: '0.00000001',
    10: '0.0000001',
    20000: '0.0002',
    1250000: '0.0125',
    100000000: '1',
    100000010: '1.0000001',
    123456789: '1.23456789',
    2100000000000000: '21000000',
  };

  test('amounts keep every digit without trailing zeros', () {
    for (final MapEntry(key: amount, value: expected) in vectors.entries) {
      expect(formatZat(amount), '$expected TAZ', reason: '$amount zat');
    }
    expect(() => formatZat(-1), throwsFormatException);
  });

  testWidgets('network amounts use TAZ or ZEC', (tester) async {
    const channel = MethodChannel('com.keplr.vizor.vault/native');
    var network = 1;
    var epoch = signerNetworkState.epoch + 1;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      expect(call.method, 'networkState');
      return {'version': 1, 'network': network, 'epoch': epoch};
    });
    addTearDown(() async {
      network = 2;
      epoch++;
      await verifyNativeSignerNetwork();
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      );
    });
    expect(signerNetworkState.network, 2);
    expect(formatZat(20000), '0.0002 TAZ');
    expect(ScreenCopy.zecSuffix, ' TAZ');
    expect(ScreenCopy.sendAmountVerb('0.0002'), 'send 0.0002 TAZ');

    await verifyNativeSignerNetwork();
    expect(formatZat(20000), '0.0002 ZEC');
    expect(ScreenCopy.zecSuffix, ' ZEC');
    expect(ScreenCopy.sendAmountVerb('0.0002'), 'send 0.0002 ZEC');
  });
}
