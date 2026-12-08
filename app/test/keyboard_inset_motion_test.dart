import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_inset_motion.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_toolbar.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';

void main() {
  test(
    'show, hide and reversal follow current OS inset without another clock',
    () {
      final show = KeyboardInsetMotion.retarget(currentInset: 0, endInset: 340);
      expect(show.shownInset, 340);
      for (final t in [0.0, .1, .25, .5, .75, 1.0]) {
        expect(show.progressAt(340 * t), closeTo(t, 1e-12));
      }
      final hide = KeyboardInsetMotion.retarget(
        currentInset: 340,
        endInset: 0,
        previous: show,
      );
      expect(hide.progressAt(170), .5);
      expect(hide.shownInset, 340);
      final reversed = KeyboardInsetMotion.retarget(
        currentInset: 170,
        endInset: 340,
        previous: hide,
      );
      expect(reversed.progressAt(170), .5);
      expect(reversed.progressAt(255), .75);
      expect(reversed.progressAt(340), 1);
      final resized = KeyboardInsetMotion.retarget(
        currentInset: 340,
        endInset: 380,
        previous: show,
      );
      expect(resized.progressAt(360), 1);
      expect(resized.shownInset, 380);
      expect(
        KeyboardInsetMotion.retarget(
          currentInset: 0,
          endInset: 0,
        ).progressAt(0),
        0,
      );
      expect(
        KeyboardInsetMotion.retarget(
          currentInset: 340,
          endInset: 340,
        ).progressAt(340),
        1,
      );
    },
  );

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets(
      '${platform.name} field and footer use one continuous native geometry progress',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        tester.view
          ..physicalSize = const Size(375, 812)
          ..devicePixelRatio = 1
          ..padding = const FakeViewPadding(top: 50, bottom: 34)
          ..viewPadding = const FakeViewPadding(top: 50, bottom: 34);
        const channel = MethodChannel('com.keplr.vizor.vault/keyboard_toolbar');
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          (_) async => null,
        );
        final password = VaultPasswordController();
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          password.dispose();
          tester.view.reset();
          debugDefaultTargetPlatformOverride = null;
        });
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light, platform: platform),
            builder: (_, child) => VaultKeyboardToolbar(child: child!),
            home: StepScaffold(
              title: 'Public geometry fixture',
              content: [
                VaultSecretTextField(
                  label: 'Password',
                  controller: password,
                  enabled: true,
                ),
              ],
              actions: [VaultButton(label: 'Continue', onPressed: () {})],
            ),
          ),
        );
        Future<void> frame(Object? fields) async {
          await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
            channel.name,
            const StandardMethodCodec().encodeMethodCall(
              MethodCall('keyboardFrame', fields),
            ),
            (_) {},
          );
          await tester.pump();
        }

        await frame({'startInset': 0.0, 'endInset': 340.0});
        final restingBottom = platform == TargetPlatform.android ? 46.0 : 34.0;
        for (final t in [0.0, .125, .25, .5, .75, .875, 1.0]) {
          tester.view.viewInsets = FakeViewPadding(bottom: 340 * t);
          await tester.pump();
          expect(
            tester.getSize(find.byType(VaultSecretTextField)).height,
            closeTo(76, .01),
          );
          expect(
            tester.getRect(find.byType(VaultButton)).bottom,
            closeTo(
              812 - 340 * t - (restingBottom + (12 - restingBottom) * t),
              .01,
            ),
          );
        }
        await frame({'startInset': 340.0, 'endInset': 0.0});
        for (final t in [.875, .5, .25, 0.0]) {
          tester.view.viewInsets = FakeViewPadding(bottom: 340 * t);
          await tester.pump();
          expect(
            tester.getSize(find.byType(VaultSecretTextField)).height,
            closeTo(76, .01),
          );
        }
        for (final invalid in <Object?>[
          {'startInset': true, 'endInset': 340.0},
          {'startInset': 0.0, 'endInset': double.nan},
          {'startInset': 0.0, 'endInset': 340.0, 'extra': 0},
        ]) {
          await frame(invalid);
          expect(tester.getSize(find.byType(VaultSecretTextField)).height, 76);
        }
        expect(tester.takeException(), isNull);
      },
    );
  }
}
