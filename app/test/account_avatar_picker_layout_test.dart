import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_avatar.dart';
import 'package:vault/ui/account_avatar_controller.dart';
import 'package:vault/ui/account_avatar_picker.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/design_tokens.dart';

import 'support/account_avatar_fakes.dart';
import 'support/uiux_round1_capture.dart';

void main() {
  setUpAll(loadCaptureFonts);
  for (final view in const [
    (name: '375-light', size: Size(375, 812), scale: 1.0, dark: false),
    (name: '375-dark', size: Size(375, 812), scale: 1.0, dark: true),
    (name: '320-text200', size: Size(320, 568), scale: 2.0, dark: false),
  ]) {
    testWidgets('image-only avatar sheet remains usable ${view.name}', (
      tester,
    ) async {
      final brightness = view.dark ? Brightness.dark : Brightness.light;
      configureCaptureViewport(tester, (
        name: view.name,
        size: view.size,
        textScale: view.scale,
        brightness: brightness,
      ), safeArea: true);
      final store = MemoryAvatarStore()..stored = AccountAvatar.profile06;
      final controller = AccountAvatarController(store, canUse: () => true);
      addTearDown(controller.dispose);
      await controller.load();
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildAppTheme(brightness),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  key: const ValueKey('avatar-layout-open'),
                  onPressed: () =>
                      showAccountAvatarSheet(context, controller: controller),
                  child: const Text('Edit'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('avatar-layout-open')));
      await tester.pumpAndSettle();
      final preview = find.byKey(const ValueKey('avatar-preview'));
      expect(
        tester.widget<AccountAvatarImage>(preview).avatar,
        AccountAvatar.profile06,
      );
      expect(tester.getSize(preview), const Size.square(72));
      expect(find.text('Profile 01'), findsNothing);
      for (final avatar in AccountAvatar.values) {
        expect(find.bySemanticsLabel(avatar.label), findsOneWidget);
        expect(
          tester.getSize(find.byKey(ValueKey('avatar-choice-${avatar.id}'))),
          const Size.square(56),
        );
      }
      final firstTop = tester
          .getTopLeft(find.byKey(const ValueKey('avatar-choice-01')))
          .dy;
      for (final id in ['02', '03', '04']) {
        expect(
          tester.getTopLeft(find.byKey(ValueKey('avatar-choice-$id'))).dy,
          closeTo(firstTop, .1),
        );
      }
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('avatar-choice-05'))).dy,
        greaterThan(firstTop),
      );
      final surface = tester.widget<Material>(
        find.byKey(const ValueKey('avatar-sheet-surface')),
      );
      expect(
        (surface.shape! as RoundedRectangleBorder).borderRadius,
        BorderRadius.circular(HazeRadii.surface),
      );
      final save = find.byKey(const ValueKey('avatar-save'));
      final cancel = find.byKey(const ValueKey('avatar-cancel'));
      await tester.ensureVisible(save);
      await tester.pumpAndSettle();
      expect(save.hitTestable(), findsOneWidget);
      expect(cancel.hitTestable(), findsOneWidget);
      expect(tester.getRect(save).top, closeTo(tester.getRect(cancel).top, .1));
      expect(
        tester.getRect(save).bottom,
        lessThanOrEqualTo(view.size.height - 34),
      );
      final theme = Theme.of(tester.element(save));
      expect(
        theme.filledButtonTheme.style!.shape!.resolve({}),
        isA<StadiumBorder>(),
      );
      expect(
        theme.textButtonTheme.style!.shape!.resolve({}),
        isA<StadiumBorder>(),
      );
      expect(tester.takeException(), isNull);

      const output = String.fromEnvironment('F3C_AVATAR_CAPTURE_DIR');
      if (output.isNotEmpty) {
        await precacheVisibleImages(tester);
        final render = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(boundary),
        );
        await tester.runAsync(() async {
          final image = await render.toImage();
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          image.dispose();
          final file = File('$output/${view.name}.png');
          await file.parent.create(recursive: true);
          await file.writeAsBytes(data!.buffer.asUint8List());
        });
      }
      for (final avatar in AccountAvatar.values) {
        final choice = find.byKey(ValueKey('avatar-choice-${avatar.id}'));
        await tester.ensureVisible(choice);
        await tester.pumpAndSettle();
        await tester.tap(choice);
        await tester.pump();
        expect(tester.widget<AccountAvatarImage>(preview).avatar, avatar);
        expect(controller.value, AccountAvatar.profile06);
      }
      await tester.ensureVisible(cancel);
      await tester.tap(cancel);
      await tester.pumpAndSettle();
      expect(store.saves, 0);
      expect(controller.value, AccountAvatar.profile06);
      expect(find.byType(AccountAvatarPicker), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
