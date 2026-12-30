import 'support/sheet_exit.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/design_tokens.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:vizor_vault/core/design/widgets/vault_sheet.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';

Finder sheetSurface() => find.descendant(
  of: find.byType(VaultFloatingSheet),
  matching: find.byWidgetPredicate(
    (widget) => widget is Material && widget.shape is RoundedSuperellipseBorder,
  ),
);

void main() {
  testWidgets('horizontal iOS edge drag leaves a sheet open for system back', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light, platform: TargetPlatform.iOS),
        home: const Scaffold(body: Text('Home')),
      ),
    );
    final result = showVaultDetailsSheet<void>(
      tester.element(find.text('Home')),
      title: 'Details',
      child: const Text('Sheet body'),
    );
    await tester.pumpAndSettle();
    final start = tester.getTopLeft(sheetSurface()) + const Offset(2, 24);
    await tester.dragFrom(start, const Offset(160, 0));
    await tester.pumpAndSettle();
    expect(find.text('Sheet body'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Sheet body'), findsNothing);
    await result;
  });

  for (final method in ['close', 'action', 'scrim', 'back', 'drag', 'fling']) {
    testWidgets('sheet retains its contents through $method dismissal', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: const Scaffold(body: Text('Home')),
        ),
      );
      var completed = false;
      final result = showVaultSheet<bool>(
        tester.element(find.text('Home')),
        builder: (context, close) => VaultSheetContents(
          title: 'Details',
          onClose: close,
          child: SizedBox(
            height: 260,
            child: Column(
              children: [
                const Text('Sheet body'),
                TextButton(
                  onPressed: () => Navigator.of(context).pop(true),
                  child: const Text('Accept'),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      ModalRoute.of(tester.element(find.text('Sheet body')))!.completed
          .whenComplete(() => completed = true);
      final surface = sheetSurface();
      final start = tester.getTopLeft(surface) + const Offset(120, 12);
      final drag = method == 'drag' || method == 'fling';
      await expectSheetExit(tester, find.text('Sheet body'), () async {
        switch (method) {
          case 'close':
            await tester.tap(vaultControl(VaultSemanticIds.actionClose));
          case 'action':
            await tester.tap(find.text('Accept'));
          case 'scrim':
            await tester.tapAt(const Offset(20, 32));
          case 'back':
            await tester.binding.handlePopRoute();
          case 'drag':
            await tester.dragFrom(start, const Offset(0, 225));
          case 'fling':
            await tester.flingFrom(start, const Offset(0, 90), 1000);
        }
        await tester.pump();
        expect(completed, isFalse);
      }, frames: drag ? const [8, 16, 32, 48] : const [16, 48, 96, 140]);
      expect(completed, isTrue);
      expect(await result, method == 'action' ? isTrue : isNull);
    });
  }

  testWidgets(
    'floating sheet content slides down with its surface until exit',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: const Scaffold(body: Text('Home')),
        ),
      );
      final result = showVaultDetailsSheet<void>(
        tester.element(find.text('Home')),
        title: 'Public details',
        child: const SizedBox(height: 260, child: Text('Public content')),
      );
      await tester.pumpAndSettle();
      final content = find.text('Public content');
      final initial = tester.getTopLeft(content);
      final surface = tester.getTopLeft(sheetSurface());
      await tester.tap(vaultControl(VaultSemanticIds.actionClose));
      await tester.pump();
      await tester.pump(VaultSheetTokens.exit ~/ 2);
      final movement = tester.getTopLeft(sheetSurface()) - surface;
      expect(movement.dy, greaterThan(0));
      expect(
        tester.getTopLeft(content).dy,
        closeTo(initial.dy + movement.dy, .01),
      );
      expect(
        tester.getTopLeft(content).dy,
        lessThan(tester.getSize(find.byType(Scaffold)).height),
      );
      await tester.pumpAndSettle();
      await result;
      expect(content, findsNothing);
    },
  );

  for (final floating in [false, true]) {
    testWidgets(
      'private sheet content retires on the first frame after pop, floating=$floating',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: const Scaffold(body: Text('Home')),
          ),
        );
        final context = tester.element(find.text('Home'));
        final result = floating
            ? showVaultDetailsSheet<void>(
                context,
                title: 'Private details',
                retireOnExit: true,
                child: const Text('Private fixture'),
              )
            : showVaultSheetRoute<void>(
                context,
                privateSurface: Colors.white,
                enableDrag: true,
                builder: (_) => const Text('Private fixture'),
              );
        await tester.pumpAndSettle();
        final content = find.text('Private fixture', skipOffstage: false);
        expect(content, findsOneWidget);
        Navigator.of(tester.element(content)).pop();
        await tester.pump();
        expect(content, findsNothing);
        await tester.pumpAndSettle();
        await result;
      },
    );
  }

  testWidgets(
    'sheet Close keeps its spoken name without a long-press tooltip',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: Scaffold(
              body: VaultFloatingSheet(
                maxHeight: 500,
                child: VaultSheetContents(
                  title: 'Public details',
                  onClose: () {},
                  child: const Text('Public fixture'),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final close = vaultControl(VaultSemanticIds.actionClose);
        final spoken = find.bySemanticsLabel('Close');
        expect(spoken, findsOneWidget);
        expect(
          tester
              .getSemantics(spoken)
              .getSemanticsData()
              .flagsCollection
              .isButton,
          isTrue,
        );
        final pointer = await tester.startGesture(tester.getCenter(close));
        await tester.pump(const Duration(seconds: 1));
        expect(find.byType(Tooltip), findsNothing);
        expect(find.bySemanticsLabel('Close'), findsOneWidget);
        await pointer.cancel();
      } finally {
        semantics.dispose();
      }
    },
  );
  testWidgets(
    'keyboard scroll-mode changes preserve a public draft and focus',
    (t) async {
      t.view.physicalSize = const Size(320, 568);
      t.view.devicePixelRatio = 1;
      t.view.viewPadding = const FakeViewPadding(top: 24, bottom: 34);
      t.view.padding = const FakeViewPadding(top: 24, bottom: 34);
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.view.reset);
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await t.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showVaultDetailsSheet<void>(
                  context,
                  title: 'What this check confirms',
                  child: Column(
                    children: [
                      TextFormField(initialValue: 'Committed name'),
                      for (var i = 0; i < 8; i++) Text('Public detail $i'),
                    ],
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('Open'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextFormField), 'Unsaved public draft');
      final input = t.widget<EditableText>(find.byType(EditableText));
      final controller = input.controller;
      final focus = input.focusNode;
      expect(focus.hasFocus, isTrue);
      for (final keyboard in [280.0, 0.0, 280.0, 0.0]) {
        t.view.viewInsets = FakeViewPadding(bottom: keyboard);
        t.view.padding = FakeViewPadding(
          top: 24,
          bottom: keyboard == 0 ? 34 : 0,
        );
        await t.pumpAndSettle();
        final current = t.widget<EditableText>(find.byType(EditableText));
        expect(current.controller, same(controller));
        expect(current.controller.text, 'Unsaved public draft');
        expect(current.focusNode, same(focus));
        expect(focus.hasFocus, isTrue);
        expect(
          vaultControl(VaultSemanticIds.actionClose).hitTestable(),
          findsOneWidget,
        );
        expect(t.takeException(), isNull);
      }
      for (final size in [const Size(568, 320), const Size(320, 568)]) {
        t.view.physicalSize = size;
        await t.pumpAndSettle();
        final current = t.widget<EditableText>(find.byType(EditableText));
        expect(current.controller, same(controller));
        expect(current.controller.text, 'Unsaved public draft');
        expect(current.focusNode, same(focus));
        expect(focus.hasFocus, isTrue);
        expect(
          vaultControl(VaultSemanticIds.actionClose).hitTestable(),
          findsOneWidget,
        );
        expect(t.getRect(sheetSurface()).left, 16);
        expect(t.getRect(sheetSurface()).right, size.width - 16);
        expect(t.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'hero title stays an accessible route name and preserves body state',
    (t) async {
      t.view.physicalSize = const Size(390, 844);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      var showTitle = true;
      late StateSetter update;
      final semantics = t.ensureSemantics();
      try {
        await t.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: StatefulBuilder(
                  builder: (context, setState) {
                    update = setState;
                    return VaultFloatingSheet(
                      maxHeight: 720,
                      child: VaultSheetContents(
                        title: 'Set this phone offline',
                        showTitle: showTitle,
                        constrainBody: true,
                        onClose: () {},
                        child: const TextField(),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await t.enterText(find.byType(TextField), 'Public draft');
        final original = t.widget<EditableText>(find.byType(EditableText));
        for (final visible in [false, true, false]) {
          update(() => showTitle = visible);
          await t.pumpAndSettle();
          final current = t.widget<EditableText>(find.byType(EditableText));
          expect(current.controller, same(original.controller));
          expect(current.controller.text, 'Public draft');
          expect(current.focusNode, same(original.focusNode));
          expect(current.focusNode.hasFocus, isTrue);
          expect(
            find.text('Set this phone offline'),
            visible ? findsOneWidget : findsNothing,
          );
          if (!visible) {
            final route = find.byWidgetPredicate(
              (widget) =>
                  widget is Semantics &&
                  widget.properties.namesRoute == true &&
                  widget.properties.label == 'Set this phone offline',
            );
            expect(route, findsOneWidget);
            expect(
              t.getSemantics(route).getSemanticsData().label,
              'Set this phone offline',
            );
          }
          expect(
            vaultControl(VaultSemanticIds.actionClose).hitTestable(),
            findsOneWidget,
          );
          expect(t.takeException(), isNull);
        }
      } finally {
        semantics.dispose();
      }
    },
  );

  for (final direction in TextDirection.values) {
    testWidgets('sheet title and Close respect $direction', (t) async {
      t.view.physicalSize = const Size(390, 844);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          builder: (context, child) =>
              Directionality(textDirection: direction, child: child!),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showVaultDetailsSheet<void>(
                  context,
                  title: 'Sheet title',
                  child: const Text('Sheet body'),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('Open'));
      await t.pumpAndSettle();
      final frame = t.getRect(sheetSurface());
      final title = t.getRect(find.text('Sheet title'));
      final body = t.getRect(find.text('Sheet body'));
      final close = t.getRect(vaultControl(VaultSemanticIds.actionClose));
      final circle = t.getRect(
        find.byKey(const ValueKey('vault-sheet-close-circle')),
      );
      expect(title.top, frame.top + 32);
      expect(body.top - title.bottom, 16);
      expect(circle.center, close.center);
      expect(circle.size, const Size.square(40));
      expect(close.size, const Size.square(48));
      if (direction == TextDirection.ltr) {
        expect(title.left, frame.left + 16);
        expect(close.right, frame.right - 8);
        expect(circle.right, frame.right - 12);
        expect(title.right, lessThanOrEqualTo(close.left - 8));
      } else {
        expect(title.right, frame.right - 16);
        expect(close.left, frame.left + 8);
        expect(circle.left, frame.left + 12);
        expect(title.left, greaterThanOrEqualTo(close.right + 8));
      }
      expect(t.takeException(), isNull);
    });
  }

  for (final direction in TextDirection.values) {
    for (final brightness in Brightness.values) {
      for (final scale in [1.0, 2.0]) {
        testWidgets(
          'long sheet title stays complete at 320/$scale/$direction/$brightness',
          (t) async {
            t.view.physicalSize = const Size(320, 740);
            t.view.devicePixelRatio = 1;
            t.platformDispatcher.textScaleFactorTestValue = scale;
            addTearDown(t.view.reset);
            addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
            const title = 'Cancel remaining requests?';
            await t.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(brightness),
                builder: (context, child) =>
                    Directionality(textDirection: direction, child: child!),
                home: Scaffold(
                  body: Builder(
                    builder: (context) => TextButton(
                      onPressed: () => showVaultDetailsSheet<void>(
                        context,
                        title: title,
                        child: Column(
                          children: [
                            for (var i = 0; i < 30; i++) Text('Detail $i'),
                          ],
                        ),
                      ),
                      child: const Text('Open'),
                    ),
                  ),
                ),
              ),
            );
            await t.tap(find.text('Open'));
            await t.pumpAndSettle();
            final heading = find.text(title);
            final titleRect = t.getRect(heading);
            final close = vaultControl(VaultSemanticIds.actionClose);
            final closeRect = t.getRect(close);
            final text = t.renderObject<RenderParagraph>(heading);
            expect(text.didExceedMaxLines, isFalse);
            expect(
              text.getBoxesForSelection(
                const TextSelection(
                  baseOffset: title.length - 1,
                  extentOffset: title.length,
                ),
              ),
              hasLength(1),
            );
            expect(titleRect.height, greaterThan(28 * scale));
            expect(t.getRect(find.text('Detail 0')).top - titleRect.bottom, 16);
            expect(closeRect.size, const Size.square(48));
            if (direction == TextDirection.ltr) {
              expect(titleRect.right, lessThanOrEqualTo(closeRect.left - 8));
            } else {
              expect(titleRect.left, greaterThanOrEqualTo(closeRect.right + 8));
            }
            await t.drag(
              find.byType(SingleChildScrollView),
              const Offset(0, -300),
            );
            await t.pumpAndSettle();
            expect(t.getRect(heading), titleRect);
            expect(t.getRect(close), closeRect);
            expect(t.takeException(), isNull);
          },
        );
      }
    }
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final view in [
      (size: const Size(390, 844), scale: 1.0, keyboard: 0.0, top: 47.0),
      (size: const Size(390, 844), scale: 1.0, keyboard: 260.0, top: 47.0),
      (size: const Size(320, 740), scale: 2.0, keyboard: 0.0, top: 24.0),
      (size: const Size(320, 740), scale: 2.0, keyboard: 260.0, top: 47.0),
    ]) {
      testWidgets(
        'floating sheet keeps fixed close above the keyboard $platform/$view',
        (t) async {
          t.view.physicalSize = view.size;
          t.view.devicePixelRatio = 1;
          t.view.viewPadding = FakeViewPadding(top: view.top, bottom: 34);
          t.view.padding = FakeViewPadding(
            top: view.top,
            bottom: view.keyboard == 0 ? 34 : 0,
          );
          t.view.viewInsets = FakeViewPadding(bottom: view.keyboard);
          t.platformDispatcher.textScaleFactorTestValue = view.scale;
          addTearDown(t.view.reset);
          addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
          bool? result = true;
          await t.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light)
                  .copyWith(platform: platform),
              home: Scaffold(
                body: SafeArea(
                  child: Builder(
                    builder: (context) => TextButton(
                      onPressed: () async {
                        expect(MediaQuery.viewPaddingOf(context).top, 0);
                        result = await showVaultDetailsSheet<bool>(
                          context,
                          title: 'Details',
                          closeLabel: 'Keep signing',
                          child: VaultSurface(
                            child: Column(
                              children: [
                                for (var i = 0; i < 30; i++) Text('Detail $i'),
                              ],
                            ),
                          ),
                        );
                      },
                      child: const Text('Open'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await t.tap(find.text('Open'));
          await t.pumpAndSettle();
          final surface = find.byWidgetPredicate(
            (w) =>
                w is Material &&
                w.shape is RoundedSuperellipseBorder &&
                (w.shape! as RoundedSuperellipseBorder).borderRadius ==
                    const BorderRadius.all(
                      Radius.circular(VaultSheetTokens.radius),
                    ),
          );
          final rect = t.getRect(surface);
          expect(rect.left, 16);
          expect(rect.right, view.size.width - 16);
          final bottomGap = view.keyboard > 0
              ? view.keyboard + 16
              : platform == TargetPlatform.iOS
              ? 34.0
              : 34.0 + 16;
          expect(rect.bottom, view.size.height - bottomGap);
          expect(rect.top, view.top + 72);
          expect(
            t.widget<BottomSheet>(find.byType(BottomSheet)).showDragHandle,
            isFalse,
          );
          expect(
            find.descendant(
              of: find.byType(VaultSurface),
              matching: find.byType(Material),
            ),
            findsNothing,
          );
          final close = vaultControl(VaultSemanticIds.actionClose);
          final closeRect = t.getRect(close);
          expect(closeRect.top, rect.top + VaultSheetTokens.closeTop);
          expect(closeRect.right, rect.right - VaultSheetTokens.closeEnd);
          expect(closeRect.size, const Size.square(48));
          final titleRect = t.getRect(find.text('Details'));
          expect(titleRect.left, rect.left + 16);
          expect(titleRect.right, lessThanOrEqualTo(closeRect.left - 8));
          final topFade = find.byKey(const ValueKey('scroll-top-fade'));
          final bottomFade = find.byKey(const ValueKey('scroll-bottom-fade'));
          expect(t.getSize(topFade).height, 20);
          expect(t.getSize(bottomFade).height, 28);
          final bottomDecoration =
              t.widget<DecoratedBox>(bottomFade).decoration as BoxDecoration;
          final bottomGradient = bottomDecoration.gradient! as LinearGradient;
          expect(
            bottomGradient.colors.last,
            Theme.of(t.element(bottomFade)).scaffoldBackgroundColor,
          );
          await t.drag(
            find.byType(SingleChildScrollView),
            const Offset(0, -500),
          );
          await t.pumpAndSettle();
          expect(t.getRect(close), closeRect);
          expect(t.getRect(find.text('Details')), titleRect);
          await t.tap(close);
          await t.pump();
          expect(find.text('Detail 0'), findsOneWidget);
          await t.pumpAndSettle();
          expect(find.text('Detail 0'), findsNothing);
          expect(result, isNull); // Closing the prompt keeps the current flow.
          expect(t.takeException(), isNull);
        },
      );
    }
  }

  for (final brightness in Brightness.values) {
    for (final view in [
      (size: const Size(390, 844), scale: 1.0),
      (size: const Size(320, 740), scale: 2.0),
    ]) {
      testWidgets(
        'short sheet fits its content ${view.size}/${view.scale}/$brightness',
        (t) async {
          t.view.physicalSize = view.size;
          t.view.devicePixelRatio = 1;
          t.view.viewPadding = const FakeViewPadding(top: 47, bottom: 34);
          t.view.padding = const FakeViewPadding(top: 47, bottom: 34);
          t.platformDispatcher.textScaleFactorTestValue = view.scale;
          addTearDown(t.view.reset);
          addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
          await t.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(brightness),
              home: Scaffold(
                body: Builder(
                  builder: (context) => TextButton(
                    onPressed: () => showVaultDetailsSheet<void>(
                      context,
                      title: 'Details',
                      child: const Text(
                        'Short public detail',
                        key: ValueKey('short-detail'),
                      ),
                    ),
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          );
          await t.tap(find.text('Open'));
          await t.pumpAndSettle();
          final floating = t.getRect(find.byType(VaultFloatingSheet));
          final card = t.getRect(sheetSurface());
          final content = t.getRect(find.byKey(const ValueKey('short-detail')));
          expect(floating.height, lessThan(view.size.height - 47 - 72));
          expect(content.left, card.left + 16);
          expect(content.right, lessThanOrEqualTo(card.right - 16));
          expect(content.bottom, card.bottom - VaultSheetTokens.bottom);
          final scroll = t.state<ScrollableState>(find.byType(Scrollable));
          expect(scroll.position.maxScrollExtent, 0);
          expect(t.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('reduced motion opens the same sheet without an animation', (
    t,
  ) async {
    t.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showVaultDetailsSheet<void>(
                context,
                title: 'Details',
                child: const Text('Public fixture'),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('Open'));
    await t.pump();
    await t.pump();
    final route = ModalRoute.of(t.element(find.byType(VaultSheetContents)))!;
    expect(route.animation!.value, 1);
    await t.tap(vaultControl(VaultSemanticIds.actionClose));
    await t.pumpAndSettle();
    expect(find.byType(VaultSheetContents), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'maxHeightFor does not subscribe Navigator to keyboard viewInsets changes',
    (t) async {
      final media = ValueNotifier<MediaQueryData>(
        const MediaQueryData(
          size: Size(390, 844),
          viewPadding: EdgeInsets.only(top: 47, bottom: 34),
        ),
      );
      addTearDown(media.dispose);
      late BuildContext bodyContext;
      await t.pumpWidget(
        ValueListenableBuilder<MediaQueryData>(
          valueListenable: media,
          builder: (context, data, child) =>
              MediaQuery(data: data, child: child!),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Navigator(
              onGenerateRoute: (_) => PageRouteBuilder<void>(
                pageBuilder: (context, _, _) {
                  bodyContext = context;
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        ),
      );
      expect(
        VaultFloatingSheet.maxHeightFor(bodyContext),
        844 - 47 - VaultSheetTokens.topClearance,
      );
      final navigatorElement = t.element(find.byType(Navigator));
      var navigatorRebuilds = 0;
      debugOnRebuildDirtyWidget = (element, _) {
        if (identical(element, navigatorElement)) navigatorRebuilds++;
      };
      addTearDown(() => debugOnRebuildDirtyWidget = null);
      for (final bottom in [120.0, 260.0, 0.0]) {
        media.value = media.value.copyWith(
          viewInsets: EdgeInsets.only(bottom: bottom),
        );
        await t.pump();
      }
      expect(navigatorRebuilds, 0);
      media.value = media.value.copyWith(size: const Size(390, 800));
      await t.pump();
      expect(navigatorRebuilds, 1);
    },
  );
}
