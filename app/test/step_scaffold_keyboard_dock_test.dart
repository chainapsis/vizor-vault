import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_inset_motion.dart';

void main() {
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final secondary in [false, true]) {
      for (final scale in [1.0, 2.0]) {
        testWidgets(
          '$platform dock follows IME: secondary=$secondary scale=$scale',
          (tester) async {
            tester.view.devicePixelRatio = 1;
            tester.view.physicalSize = const Size(375, 812);
            tester.view.padding = const FakeViewPadding(top: 50, bottom: 34);
            tester.view.viewPadding = const FakeViewPadding(
              top: 50,
              bottom: 34,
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
                      VaultButton.plain(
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
            expect(resting.bottom, 812 - 34);
            expect(resting.width, 327);
            tester.view.padding = const FakeViewPadding(top: 50);
            tester.view.viewInsets = const FakeViewPadding(bottom: 340);
            await tester.pumpAndSettle();
            final raised = tester.getRect(find.byKey(last));
            expect(raised.bottom, 812 - 340 - 12);
            expect(raised.width, resting.width);
            tester.view.viewInsets = const FakeViewPadding();
            tester.view.padding = const FakeViewPadding(top: 50, bottom: 34);
            await tester.pumpAndSettle();
            expect(tester.getRect(find.byKey(last)), resting);
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }
}
