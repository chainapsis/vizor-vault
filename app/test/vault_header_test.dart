import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/design_tokens.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';

import 'support/vault_icon_finders.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (size, scale, brightness) in [
    (const Size(390, 844), 1.0, Brightness.light),
    (const Size(390, 844), 1.0, Brightness.dark),
    (const Size(375, 812), 1.05, Brightness.light),
    (const Size(320, 740), 2.0, Brightness.light),
    (const Size(320, 740), 2.0, Brightness.dark),
  ]) {
    testWidgets(
      'task header aligns with page and keeps close trailing at $size/$scale/$brightness',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

        var closeCount = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness),
            home: Builder(
              builder: (context) => Scaffold(
                appBar: vaultAppBar(
                  context,
                  title: const Text(
                    'Check receive address',
                    key: ValueKey('task-title'),
                  ),
                  trailing: IconButton(
                    key: const ValueKey('close-action'),
                    tooltip: 'Close address check',
                    onPressed: () => closeCount += 1,
                    icon: const VaultIcon(VaultGlyph.close),
                  ),
                ),
                body: const VaultPage(
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox.square(
                      key: ValueKey('body-start'),
                      dimension: 1,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        expect(tester.takeException(), isNull);
        expect(find.byTooltip('Close address check'), findsOneWidget);
        expect(findVaultIcon(VaultGlyph.back), findsNothing);

        final title = tester.getRect(find.byKey(const ValueKey('task-title')));
        final body = tester.getRect(find.byKey(const ValueKey('body-start')));
        final close = tester.getRect(
          find.byKey(const ValueKey('close-action')),
        );
        const expectedInset = 16.0;

        expect(body.left, closeTo(expectedInset, 0.1));
        expect(title.left, greaterThanOrEqualTo(expectedInset));
        expect(tester.widget<AppBar>(find.byType(AppBar)).centerTitle, isTrue);
        final header = tester.widget<AppBar>(find.byType(AppBar));
        final text = tester.widget<Text>(
          find.byKey(const ValueKey('task-title')),
        );
        expect(header.toolbarHeight, greaterThanOrEqualTo(52));
        expect(text.style?.fontFamily, 'Roboto');
        expect(text.style?.fontSize, 17);
        expect(text.style?.height, 22 / 17);
        expect(text.style?.fontWeight, FontWeight.w600);
        expect(text.style?.letterSpacing, -.41);
        expect(text.softWrap, isTrue);
        expect(text.maxLines, isNull);
        expect(
          title.height,
          lessThanOrEqualTo(header.toolbarHeight! - 12 + .1),
        );
        expect(text.data, 'Check receive address');
        expect(title.center.dx, closeTo(size.width / 2, .1));
        expect(title.right, lessThanOrEqualTo(close.left));
        expect(close.width, greaterThanOrEqualTo(VaultSizing.iconTarget));
        expect(close.height, greaterThanOrEqualTo(VaultSizing.iconTarget));
        expect(close.center.dx, greaterThan(size.width / 2));
        expect(close.right, lessThanOrEqualTo(size.width));

        await tester.tap(find.byKey(const ValueKey('close-action')));
        expect(closeCount, 1);
      },
    );
  }

  for (final (size, scale, brightness) in [
    (const Size(390, 844), 1.0, Brightness.light),
    (const Size(320, 740), 2.0, Brightness.dark),
  ]) {
    testWidgets(
      'back header centers title without overlap at $size/$scale/$brightness',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

        var backCount = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness),
            home: Builder(
              builder: (context) => Scaffold(
                appBar: vaultAppBar(
                  context,
                  title: const Text('Security', key: ValueKey('back-title')),
                  leading: IconButton(
                    key: const ValueKey('back-action'),
                    tooltip: 'Back',
                    onPressed: () => backCount += 1,
                    icon: const VaultIcon(VaultGlyph.back),
                  ),
                ),
              ),
            ),
          ),
        );

        expect(tester.takeException(), isNull);
        expect(find.byTooltip('Back'), findsOneWidget);
        expect(findVaultIcon(VaultGlyph.close), findsNothing);

        final title = tester.getRect(find.byKey(const ValueKey('back-title')));
        final back = tester.getRect(find.byKey(const ValueKey('back-action')));
        expect(title.center.dx, closeTo(size.width / 2, 0.1));
        expect(title.left, greaterThanOrEqualTo(back.right));
        expect(back.width, greaterThanOrEqualTo(VaultSizing.iconTarget));
        expect(back.height, greaterThanOrEqualTo(VaultSizing.iconTarget));

        await tester.tap(find.byKey(const ValueKey('back-action')));
        expect(backCount, 1);
      },
    );
  }
}
