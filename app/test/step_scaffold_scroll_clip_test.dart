import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';

Future<Uint8List> _headerPixels(
  WidgetTester tester,
  GlobalKey boundary,
  double bottom,
) async => (await tester.runAsync(() async {
  final image =
      await (boundary.currentContext!.findRenderObject()!
              as RenderRepaintBoundary)
          .toImage(pixelRatio: 1);
  try {
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    return Uint8List.fromList(
      bytes!.buffer.asUint8List(0, image.width * bottom.ceil() * 4),
    );
  } finally {
    image.dispose();
  }
}))!;

void main() {
  for (final title in [
    'Scan with Vizor Wallet',
    'Security log',
    'Ask before signing',
  ]) {
    for (final scale in [1.0, 2.0]) {
      for (final brightness in Brightness.values) {
        testWidgets(
          '$title header stays clear while content scrolls at $scale ${brightness.name}',
          (tester) async {
            tester.view.physicalSize = const Size(375, 812);
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.reset);
            final boundary = GlobalKey();
            final block = GlobalKey();
            final last = GlobalKey();
            final done = GlobalKey();
            final foreground = brightness == Brightness.light
                ? const Color(0xFF000000)
                : const Color(0xFFFFFFFF);
            await tester.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(brightness, platform: TargetPlatform.iOS),
                home: MediaQuery(
                  data: MediaQueryData(
                    size: const Size(375, 812),
                    padding: const EdgeInsets.only(top: 44, bottom: 34),
                    textScaler: TextScaler.linear(scale),
                  ),
                  child: RepaintBoundary(
                    key: boundary,
                    child: ScrollConfiguration(
                      behavior: const ScrollBehavior().copyWith(
                        physics: const ClampingScrollPhysics(),
                      ),
                      child: StepScaffold(
                        navigationTitle: title == 'Ask before signing'
                            ? null
                            : title,
                        title: title == 'Ask before signing' ? title : null,
                        animateContent: false,
                        showBack: false,
                        content: [
                          SizedBox(
                            key: block,
                            height: 1600,
                            width: double.infinity,
                            child: ColoredBox(color: foreground),
                          ),
                          TextButton(
                            key: last,
                            onPressed: () {},
                            child: const Text('Last detail'),
                          ),
                        ],
                        actions: [
                          VaultButton(
                            key: done,
                            label: 'Done',
                            onPressed: () {},
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            final titleRect = tester.getRect(find.text(title));
            final dockRect = tester.getRect(find.byKey(done));
            final before = await _headerPixels(
              tester,
              boundary,
              titleRect.bottom + 6,
            );
            final scroll = tester
                .state<ScrollableState>(find.byType(Scrollable))
                .position;
            final extent = scroll.maxScrollExtent;
            expect(extent, greaterThan(0));
            await tester.dragFrom(const Offset(187, 400), const Offset(0, 120));
            await tester.pumpAndSettle();
            expect(scroll.pixels, 0, reason: 'retain QR top-bound clamping');
            await tester.dragFrom(
              const Offset(187, 500),
              const Offset(0, -240),
            );
            await tester.pumpAndSettle();
            expect(scroll.pixels, greaterThan(0));
            expect(
              tester.getTopLeft(find.byKey(block)).dy,
              lessThan(titleRect.top),
            );
            expect(
              listEquals(
                await _headerPixels(tester, boundary, titleRect.bottom + 6),
                before,
              ),
              isTrue,
              reason:
                  'scrolling content must not paint behind the pinned title',
            );
            expect(tester.getRect(find.text(title)), titleRect);
            expect(tester.getRect(find.byKey(done)), dockRect);
            scroll.jumpTo(extent);
            await tester.pumpAndSettle();
            expect(find.byKey(last).hitTestable(), findsOneWidget);
            expect(
              tester.getRect(find.byKey(last)).bottom,
              lessThan(dockRect.top),
            );
            await tester.dragFrom(
              const Offset(187, 400),
              const Offset(0, -120),
            );
            await tester.pumpAndSettle();
            expect(
              scroll.pixels,
              extent,
              reason: 'retain QR bottom-bound clamping',
            );
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }
}
