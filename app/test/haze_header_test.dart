import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/design_tokens.dart';
import 'package:seal/ui/haze_components.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (size, scale, brightness) in [
    (const Size(390, 844), 1.0, Brightness.light),
    (const Size(390, 844), 1.0, Brightness.dark),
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
              builder:
                  (context) => Scaffold(
                    appBar: hazeAppBar(
                      context,
                      title: const Text(
                        'Check receive address',
                        key: ValueKey('task-title'),
                      ),
                      trailing: IconButton(
                        key: const ValueKey('close-action'),
                        tooltip: 'Close address check',
                        onPressed: () => closeCount += 1,
                        icon: const Icon(Icons.close),
                      ),
                    ),
                    body: const HazePage(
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
        expect(find.byIcon(Icons.arrow_back), findsNothing);

        final title = tester.getRect(find.byKey(const ValueKey('task-title')));
        final body = tester.getRect(find.byKey(const ValueKey('body-start')));
        final close = tester.getRect(
          find.byKey(const ValueKey('close-action')),
        );
        final expectedInset =
            size.width < HazeSizing.compactWidth
                ? HazeSpacing.compactInset
                : HazeSpacing.lg;

        expect(title.left, closeTo(body.left, 0.1));
        expect(title.left, closeTo(expectedInset, 0.1));
        expect(title.right, lessThanOrEqualTo(close.left));
        expect(close.width, greaterThanOrEqualTo(HazeSizing.iconTarget));
        expect(close.height, greaterThanOrEqualTo(HazeSizing.iconTarget));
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
              builder:
                  (context) => Scaffold(
                    appBar: hazeAppBar(
                      context,
                      title: const Text(
                        'Security',
                        key: ValueKey('back-title'),
                      ),
                      leading: IconButton(
                        key: const ValueKey('back-action'),
                        tooltip: 'Back',
                        onPressed: () => backCount += 1,
                        icon: const Icon(Icons.arrow_back),
                      ),
                    ),
                  ),
            ),
          ),
        );

        expect(tester.takeException(), isNull);
        expect(find.byTooltip('Back'), findsOneWidget);
        expect(find.byIcon(Icons.close), findsNothing);

        final title = tester.getRect(find.byKey(const ValueKey('back-title')));
        final back = tester.getRect(find.byKey(const ValueKey('back-action')));
        expect(title.center.dx, closeTo(size.width / 2, 0.1));
        expect(title.left, greaterThanOrEqualTo(back.right));
        expect(back.width, greaterThanOrEqualTo(HazeSizing.iconTarget));
        expect(back.height, greaterThanOrEqualTo(HazeSizing.iconTarget));

        await tester.tap(find.byKey(const ValueKey('back-action')));
        expect(backCount, 1);
      },
    );
  }
}
