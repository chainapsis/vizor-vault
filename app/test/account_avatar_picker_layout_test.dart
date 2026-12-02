import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/state/account_avatar_controller.dart';
import 'package:vizor_vault/features/wallet/screens/account_avatar_picker.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/design_tokens.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart';

import 'support/account_avatar_fakes.dart';
import 'support/visual_capture_helpers.dart';

void main() {
  setUpAll(loadCaptureFonts);
  testWidgets('opening the picker warms each grid image at display DPR', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetDevicePixelRatio);
    final cache = PaintingBinding.instance.imageCache;
    cache.clear();
    cache.clearLiveImages();
    final store = MemoryAvatarStore()..stored = AccountAvatar.profile06;
    final controller = AccountAvatarController(store, canUse: () => true);
    addTearDown(controller.dispose);
    await controller.load();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              key: const ValueKey('avatar-warm-open'),
              onPressed: () =>
                  showAccountAvatarSheet(context, controller: controller),
              child: const Text('Edit'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('avatar-warm-open')));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      while (cache.pendingImageCount != 0) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
    });
    await tester.pump();
    final configuration = createLocalImageConfiguration(
      tester.element(find.byType(AccountAvatarPicker)),
    );
    for (final avatar in AccountAvatar.values) {
      for (final pixels in [156]) {
        final provider = ResizeImage(
          AssetImage(avatar.assetPath),
          width: pixels,
          height: pixels,
        );
        final key = await provider.obtainKey(configuration);
        final status = cache.statusForKey(key);
        expect(
          status.keepAlive || status.live,
          isTrue,
          reason: '${avatar.id} at $pixels must already be decoded',
        );
        expect(status.pending, isFalse);
      }
    }
    expect(store.saves, 0);
    expect(tester.takeException(), isNull);
  });
  for (final view in const [
    (name: '390-light', size: Size(390, 844), scale: 1.0, dark: false),
    (name: '390-dark', size: Size(390, 844), scale: 1.0, dark: true),
    (name: '320-text200', size: Size(320, 740), scale: 2.0, dark: false),
    (name: '320-text200-dark', size: Size(320, 740), scale: 2.0, dark: true),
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
              body: SafeArea(
                child: Builder(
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
        ),
      );
      await tester.tap(find.byKey(const ValueKey('avatar-layout-open')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('avatar-preview')), findsNothing);
      expect(find.text('Profile image'), findsOneWidget);
      final close = tester.getRect(find.byKey(const ValueKey('avatar-cancel')));
      expect(close.right, view.size.width - VaultSheetTokens.closeEnd);
      expect(close.size, const Size.square(48));
      expect(find.text('Profile 01'), findsNothing);
      for (final avatar in AccountAvatar.values) {
        expect(find.bySemanticsLabel(avatar.label), findsOneWidget);
        expect(
          tester.getSize(find.byKey(ValueKey('avatar-choice-${avatar.id}'))),
          const Size.square(VaultSheetTokens.avatarSize),
        );
      }
      final firstTop = tester
          .getTopLeft(find.byKey(const ValueKey('avatar-choice-01')))
          .dy;
      final columns = view.size.width >= 375 ? 5 : 4;
      for (var i = 2; i <= columns; i++) {
        expect(
          tester
              .getTopLeft(
                find.byKey(
                  ValueKey('avatar-choice-${i.toString().padLeft(2, '0')}'),
                ),
              )
              .dy,
          closeTo(firstTop, .1),
        );
      }
      expect(
        tester
            .getTopLeft(
              find.byKey(
                ValueKey(
                  'avatar-choice-${(columns + 1).toString().padLeft(2, '0')}',
                ),
              ),
            )
            .dy,
        greaterThan(firstTop),
      );
      final surface = tester.widget<Material>(
        find.byKey(const ValueKey('avatar-sheet-surface')),
      );
      final card = tester.getRect(
        find.byKey(const ValueKey('avatar-sheet-surface')),
      );
      expect(card.left, 0);
      expect(card.right, view.size.width);
      expect(card.bottom, view.size.height);
      expect(card.top, greaterThanOrEqualTo(47 + 72));
      expect(
        (surface.shape! as RoundedSuperellipseBorder).borderRadius,
        const BorderRadius.vertical(
          top: Radius.circular(VaultSheetTokens.radius),
        ),
      );
      final save = find.byKey(const ValueKey('avatar-save'));
      final cancel = find.byKey(const ValueKey('avatar-cancel'));
      await tester.ensureVisible(save);
      await tester.pumpAndSettle();
      expect(save.hitTestable(), findsOneWidget);
      expect(cancel.hitTestable(), findsOneWidget);
      expect(tester.getRect(cancel).bottom, lessThan(tester.getRect(save).top));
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
        expect(
          find.byWidgetPredicate(
            (w) =>
                w is Semantics &&
                w.properties.label == avatar.label &&
                w.properties.selected == true,
          ),
          findsOneWidget,
        );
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

  testWidgets('a never-chosen image marks the one Home shows, without a save', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      final store = MemoryAvatarStore();
      final controller = AccountAvatarController(store, canUse: () => true);
      addTearDown(controller.dispose);
      await controller.load();
      expect(controller.available, isTrue);
      expect(controller.value, isNull);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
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
      );
      await tester.tap(find.byKey(const ValueKey('avatar-layout-open')));
      await tester.pumpAndSettle();
      bool selected(AccountAvatar avatar) =>
          tester
              .getSemantics(find.bySemanticsLabel(avatar.label))
              .flagsCollection
              .isSelected ==
          ui.Tristate.isTrue;
      expect(selected(AccountAvatar.profile01), isTrue);
      expect(AccountAvatar.values.where(selected), [AccountAvatar.profile01]);
      expect(
        tester
            .widget<VaultButton>(find.byKey(const ValueKey('avatar-save')))
            .onPressed,
        isNull,
        reason: 'Showing the current image is not a pending change.',
      );
      await tester.tap(find.byKey(const ValueKey('avatar-choice-04')));
      await tester.pump();
      expect(AccountAvatar.values.where(selected), [AccountAvatar.profile04]);
      expect(store.saves, 0);
    } finally {
      semantics.dispose();
    }
  });
  testWidgets(
    'retry marks the stored avatar rather than a default after read recovery',
    (t) async {
      final semantics = t.ensureSemantics();
      try {
        final store = MemoryAvatarStore()
          ..onLoad = () async => throw const NativeFailure('vault_busy');
        final c = AccountAvatarController(store, canUse: () => true);
        addTearDown(c.dispose);
        await c.load();
        expect(c.available, isFalse);
        await t.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: Scaffold(
              body: AccountAvatarPicker(controller: c, onFinished: (_) {}),
            ),
          ),
        );
        store.onLoad = () async => AccountAvatar.profile04;
        await t.tap(find.text('Try again'));
        await t.pumpAndSettle();
        expect(c.value, AccountAvatar.profile04);
        bool selected(AccountAvatar avatar) =>
            t
                .getSemantics(find.bySemanticsLabel(avatar.label))
                .flagsCollection
                .isSelected ==
            ui.Tristate.isTrue;
        expect(AccountAvatar.values.where(selected), [AccountAvatar.profile04]);
        expect(
          t
              .widget<VaultButton>(find.byKey(const ValueKey('avatar-save')))
              .onPressed,
          isNull,
        );
        expect(store.saves, 0);
      } finally {
        semantics.dispose();
      }
    },
  );
}
