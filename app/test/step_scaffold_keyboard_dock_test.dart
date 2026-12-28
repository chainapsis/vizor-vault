import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/widgets/vault_text_action.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_inset_motion.dart';

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final safeBottom in [0.0, 24.0, 48.0]) {
      for (final withDock in [false, true]) {
        testWidgets(
          '$platform scroll ending clears navigation: safe=$safeBottom dock=$withDock',
          (tester) async {
            tester.view.devicePixelRatio = 1;
            tester.view.physicalSize = const Size(375, 812);
            tester.view.padding = FakeViewPadding(top: 50, bottom: safeBottom);
            tester.view.viewPadding = FakeViewPadding(
              top: 50,
              bottom: safeBottom,
            );
            addTearDown(tester.view.reset);
            const lastContent = ValueKey('last-content');
            await tester.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(Brightness.light, platform: platform),
                home: StepScaffold(
                  title: 'Settings',
                  animateContent: false,
                  content: const [
                    SizedBox(height: 1000),
                    SizedBox(key: lastContent, height: 48),
                  ],
                  actions: [
                    if (withDock) VaultButton(label: 'Done', onPressed: () {}),
                  ],
                ),
              ),
            );
            await tester.pumpAndSettle();
            final scroll = tester.state<ScrollableState>(
              find.byType(Scrollable).first,
            );
            scroll.position.jumpTo(scroll.position.maxScrollExtent);
            await tester.pump();
            final viewport = tester.getRect(find.byType(SingleChildScrollView));
            final expected =
                !withDock &&
                    platform == TargetPlatform.android &&
                    safeBottom == 48
                ? 64.0
                : 40.0;
            expect(
              viewport.bottom - tester.getRect(find.byKey(lastContent)).bottom,
              expected,
            );
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }

  for (final (platform, safeBottom, height) in [
    (TargetPlatform.iOS, 34.0, 812.0),
    (TargetPlatform.android, 0.0, 812.0),
    (TargetPlatform.android, 24.0, 812.0),
    (TargetPlatform.android, 48.0, 812.0),
    (TargetPlatform.android, 24.0, 640.0),
    (TargetPlatform.android, 48.0, 640.0),
  ]) {
    for (final secondary in [false, true]) {
      for (final scale in [1.0, 2.0]) {
        testWidgets(
          '$platform dock follows IME: height=$height safe=$safeBottom secondary=$secondary scale=$scale',
          (tester) async {
            tester.view.devicePixelRatio = 1;
            tester.view.physicalSize = Size(375, height);
            tester.view.padding = FakeViewPadding(top: 50, bottom: safeBottom);
            tester.view.viewPadding = FakeViewPadding(
              top: 50,
              bottom: safeBottom,
            );
            tester.platformDispatcher.textScaleFactorTestValue = scale;
            addTearDown(() {
              tester.view.reset();
              tester.platformDispatcher.clearTextScaleFactorTestValue();
            });
            const primary = ValueKey('primary');
            const last = ValueKey('last');
            await tester.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(Brightness.light, platform: platform),
                builder: (context, child) => KeyboardInsetScope(
                  progress: KeyboardInsetMotion.retarget(
                    currentInset: 0,
                    endInset: 340,
                  ).progressAt(MediaQuery.viewInsetsOf(context).bottom),
                  child: child!,
                ),
                home: StepScaffold(
                  title: 'Enter your password',
                  showBack: false,
                  animateContent: false,
                  content: const [Text('Public input placeholder')],
                  actions: [
                    VaultButton(
                      key: secondary ? primary : last,
                      label: 'Unlock',
                      onPressed: () {},
                    ),
                    if (secondary)
                      VaultTextAction(
                        key: last,
                        label: 'Use a 6-digit PIN',
                        onPressed: () {},
                      ),
                  ],
                ),
              ),
            );
            await tester.pumpAndSettle();
            final resting = tester.getRect(find.byKey(last));
            final clearance = platform == TargetPlatform.android
                ? safeBottom + 16
                : safeBottom;
            expect(resting.bottom, height - clearance);
            expect(resting.width, 327);
            if (scale == 1) {
              final scroll = tester.state<ScrollableState>(
                find.byType(Scrollable).first,
              );
              expect(scroll.position.maxScrollExtent, 0);
            }
            tester.view.padding = const FakeViewPadding(top: 50);
            tester.view.viewInsets = const FakeViewPadding(bottom: 340);
            await tester.pumpAndSettle();
            final raised = tester.getRect(find.byKey(last));
            expect(raised.bottom, height - 340 - 12);
            expect(raised.width, resting.width);
            tester.view.viewInsets = const FakeViewPadding();
            tester.view.padding = FakeViewPadding(top: 50, bottom: safeBottom);
            await tester.pumpAndSettle();
            expect(tester.getRect(find.byKey(last)), resting);
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }
}
