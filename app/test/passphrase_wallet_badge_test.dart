import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/wallet/widgets/passphrase_wallet_badge.dart';

import 'support/design_capture.dart' show loadCaptureFonts;

void main() {
  setUpAll(loadCaptureFonts);
  for (final brightness in Brightness.values) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('badge fits $brightness at $scale text scale', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(320, 740);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness),
            home: Scaffold(
              body: MediaQuery(
                data: MediaQueryData(textScaler: TextScaler.linear(scale)),
                child: const Align(
                  alignment: Alignment.topLeft,
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [Text('Account 0'), PassphraseWalletBadge()],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        expect(find.text('Hidden vault'), findsOneWidget);
        expect(
          tester.getSize(find.byType(PassphraseWalletBadge)).height,
          scale == 1 ? 24 : greaterThan(24),
        );
        expect(tester.takeException(), isNull);
        final box = tester.widget<Container>(
          find.descendant(
            of: find.byType(PassphraseWalletBadge),
            matching: find.byType(Container),
          ),
        );
        final decoration = box.decoration! as BoxDecoration;
        expect(
          decoration.color,
          brightness == Brightness.dark
              ? AppColors.darkBase
              : AppColors.lightBase,
        );
        expect(
          (decoration.border! as Border).top.color,
          brightness == Brightness.dark
              ? AppColors.darkBorder
              : AppColors.lightBorder,
        );
        final text = tester.widget<Text>(find.text('Hidden vault'));
        expect(
          text.style!.color,
          brightness == Brightness.dark
              ? AppColors.lightGround
              : AppColors.lightHeading,
        );
      });
    }
  }
}
