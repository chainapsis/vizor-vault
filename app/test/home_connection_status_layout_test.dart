import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/home/screens/home_content.dart';

import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });
  for (final state in ['blocked', 'dismissed', 'offline']) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('mini Home $state at $scale text stays stable', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        configureCaptureViewport(tester, (
          name: 'mini-light',
          size: const Size(375, 812),
          textScale: scale,
          brightness: Brightness.light,
        ), safeArea: true);
        final blocked = state == 'blocked';
        final online = state != 'offline';
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(
              Brightness.light,
              platform: TargetPlatform.iOS,
            ),
            home: HomeContent(
              name: 'Patient Guardian',
              avatar: const SizedBox.square(dimension: 40),
              animateEntrance: false,
              autoShowWarning: false,
              onSettings: () {},
              onScan: blocked ? null : () {},
              onConnect: blocked ? null : () {},
              onAddress: blocked ? null : () {},
              warning: online ? () {} : null,
              admittedWithRisk: state == 'dismissed',
            ),
          ),
        );
        await tester.pumpAndSettle();
        final scroll = tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position;
        if (scale == 1) {
          expect(scroll.maxScrollExtent, closeTo(0, .01));
          expect(scroll.pixels, 0);
        } else {
          expect(scroll.maxScrollExtent, greaterThan(0));
          await tester.drag(
            find.byType(Scrollable).first,
            const Offset(0, -160),
          );
          await tester.pumpAndSettle();
          final position = scroll.pixels;
          expect(position, greaterThan(0));
          await tester.pump(const Duration(seconds: 1));
          expect(scroll.pixels, position);
        }
        expect(
          find.text(ScreenCopy.connectedToNetwork),
          blocked ? findsOneWidget : findsNothing,
        );
        expect(
          find.text(ScreenCopy.connectedUntilVaultLocks),
          state == 'dismissed' ? findsOneWidget : findsNothing,
        );
        expect(
          vaultControl(VaultSemanticIds.homeConnectionNotice),
          state == 'dismissed' ? findsOneWidget : findsNothing,
        );
        if (state == 'dismissed') {
          const copy = 'Online · Ignored until you lock';
          expect(find.text(copy), findsOneWidget);
          expect(find.bySemanticsLabel(copy), findsOneWidget);
          if (scale == 1) {
            final paragraph = tester.renderObject<RenderParagraph>(
              find.descendant(
                of: find.text(copy),
                matching: find.byType(RichText),
              ),
            );
            expect(
              paragraph
                  .getBoxesForSelection(
                    const TextSelection(
                      baseOffset: 0,
                      extentOffset: copy.length,
                    ),
                  )
                  .map((box) => box.top)
                  .toSet(),
              hasLength(1),
            );
          }
        }
        for (final id in [
          VaultSemanticIds.homeConnectWallet,
          VaultSemanticIds.homeShowMyAddress,
        ]) {
          final tile = vaultControl(id);
          if (scale == 1) {
            expect(tester.getRect(tile).bottom, lessThanOrEqualTo(778));
          }
          if (blocked) {
            final opacity = find.ancestor(
              of: tile,
              matching: find.byWidgetPredicate(
                (widget) => widget is Opacity && widget.opacity == .4,
              ),
            );
            expect(opacity, findsOneWidget);
          }
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        semantics.dispose();
      });
    }
  }
}
