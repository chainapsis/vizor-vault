import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_identity.dart';

import 'support/design_capture.dart' show loadCaptureFonts;

void main() {
  setUpAll(loadCaptureFonts);
  for (final brightness in Brightness.values) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('identity fits $brightness at $scale text scale', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(320, 740);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness),
            home: Scaffold(
              body: MediaQuery(
                data: MediaQueryData(
                  size: const Size(320, 740),
                  textScaler: TextScaler.linear(scale),
                ),
                child: const Padding(
                  padding: EdgeInsets.all(16),
                  child: VaultIdentityScope(
                    name: 'Vault',
                    shortId: '3BBB E910',
                    child: VaultIdentityValue(fallbackName: 'Unused alias'),
                  ),
                ),
              ),
            ),
          ),
        );
        expect(find.text('Vault'), findsOneWidget);
        expect(find.text('3BBB E910'), findsOneWidget);
        expect(find.text('Unused alias'), findsNothing);
        expect(find.text('Hidden vault'), findsNothing);
        final value = tester.widget<Text>(find.text('Vault'));
        expect(value.style!.fontSize, 16);
        expect(value.style!.height, 22 / 16);
        expect(value.style!.fontWeight, FontWeight.w500);
        if (scale == 2) {
          expect(
            tester.getTopLeft(find.text('Vault')).dx,
            tester.getTopLeft(find.text('3BBB E910')).dx,
          );
        } else {
          expect(
            tester.getTopRight(find.text('Vault')).dx,
            tester.getTopRight(find.text('3BBB E910')).dx,
          );
        }
        expect(tester.takeException(), isNull);
      });
    }
  }
}
