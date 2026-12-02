import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/badge_note.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:vizor_vault/core/design/widgets/warn_mark.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart'
    show CloseButtonRound;
import 'package:vizor_vault/core/qr/widgets/qr_frame_player.dart';
import 'package:vizor_vault/core/design/widgets/settings_toggle.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/design_capture.dart';
import 'support/vault_icon_finders.dart';

void main() {
  setUpAll(loadCaptureFonts);

  testWidgets('secondary and primary actions share the 56px minimum', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              VaultButton(label: 'Try again', onPressed: () {}),
              const SizedBox(height: 8),
              VaultButton(
                label: 'Close request',
                kind: VaultButtonKind.secondary,
                onPressed: () {},
              ),
            ],
          ),
        ),
      ),
    );
    final primary = tester.getRect(
      find.ancestor(
        of: find.text('Try again'),
        matching: find.byType(FilledButton),
      ),
    );
    final secondary = tester.getRect(
      find.ancestor(
        of: find.text('Close request'),
        matching: find.byType(FilledButton),
      ),
    );
    expect(primary.height, 56);
    expect(secondary.height, primary.height);
    expect(secondary.top - primary.bottom, 8);
  });

  for (final brightness in Brightness.values) {
    testWidgets('$brightness off toggle keeps thumb contrast and geometry', (
      tester,
    ) async {
      final theme = buildAppTheme(brightness);
      final dark = brightness == Brightness.dark;
      final expectedTrack = dark
          ? const Color(0xFF3D4242)
          : const Color(0xFFEBEBEB);
      for (final enabled in [true, false]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Center(
                child: VaultToggle(
                  value: false,
                  onChanged: enabled ? (_) {} : null,
                ),
              ),
            ),
          ),
        );
        final trackFinder = find.byKey(const ValueKey('settings-toggle-track'));
        final thumbFinder = find.byKey(const ValueKey('settings-toggle-thumb'));
        final track =
            tester.widget<DecoratedBox>(trackFinder).decoration
                as BoxDecoration;
        final thumb =
            tester.widget<Container>(thumbFinder).decoration! as BoxDecoration;
        expect(track.color, expectedTrack);
        expect(track.border!.top.color, expectedTrack);
        expect(track.border!.top.width, 1);
        expect(thumb.color, Colors.white);
        if (dark) {
          expect(thumb.border, isNull);
        } else {
          expect(thumb.border!.top.color, const Color(0xFF858686));
          expect(thumb.border!.top.width, 1);
        }
        final boundary = dark ? thumb.color! : thumb.border!.top.color;
        final lighter = boundary.computeLuminance();
        final darker = expectedTrack.computeLuminance();
        final ratio = lighter > darker
            ? (lighter + .05) / (darker + .05)
            : (darker + .05) / (lighter + .05);
        expect(
          ratio,
          greaterThanOrEqualTo(3),
          reason: 'The approved thumb boundary identifies the off control',
        );
        expect(tester.getSize(trackFinder), const Size(64, 28));
        expect(tester.getSize(thumbFinder), const Size(40, 24));
        expect(
          tester.getRect(thumbFinder).left - tester.getRect(trackFinder).left,
          2,
        );
        expect(tester.getSize(find.byType(VaultToggle)), const Size(64, 48));
      }
    });

    testWidgets('$brightness toggle focus and committed on paint stay intact', (
      tester,
    ) async {
      final strategy = FocusManager.instance.highlightStrategy;
      FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.alwaysTraditional;
      final semantics = tester.ensureSemantics();
      try {
        var committed = false;
        final requests = <bool>[];
        late StateSetter update;
        final theme = buildAppTheme(brightness);
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Center(
                child: StatefulBuilder(
                  builder: (context, state) {
                    update = state;
                    return VaultToggle(
                      value: committed,
                      onChanged: requests.add,
                    );
                  },
                ),
              ),
            ),
          ),
        );
        final trackFinder = find.byKey(const ValueKey('settings-toggle-track'));
        final thumbFinder = find.byKey(const ValueKey('settings-toggle-thumb'));
        BoxDecoration track() =>
            tester.widget<DecoratedBox>(trackFinder).decoration
                as BoxDecoration;
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(track().border!.top.color, theme.colorScheme.onSurface);
        expect(track().border!.top.width, 2);
        final off = track().color;
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pump();
        expect(requests, [true]);
        expect(
          track().color,
          off,
          reason: 'A request cannot change committed paint',
        );
        update(() => committed = true);
        await tester.pumpAndSettle();
        expect(
          track().color,
          brightness == Brightness.dark ? AppColors.darkSeal : AppColors.accent,
        );
        final thumb =
            tester.widget<Container>(thumbFinder).decoration! as BoxDecoration;
        expect(thumb.border!.top.color, theme.colorScheme.outline);
        expect(thumb.border!.top.width, 1);
        expect(
          tester.getRect(trackFinder).right - tester.getRect(thumbFinder).right,
          2,
        );
        expect(tester.getSize(thumbFinder), const Size(40, 24));
      } finally {
        semantics.dispose();
        FocusManager.instance.highlightStrategy = strategy;
      }
    });
  }

  testWidgets(
    'stacked settings values start below labels and center trailing art',
    (tester) async {
      for (final (width, scale) in [(279.0, 1.0), (288.0, 2.0)]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: width,
                    child: VaultListRow(
                      label: 'Profile image',
                      value: 'Profile 06',
                      valueLayoutReferences: const [
                        'Profile 06',
                        'Choose a profile image',
                      ],
                      trailing: const SizedBox(
                        key: ValueKey('profile-art'),
                        width: 32,
                        height: 32,
                      ),
                      onTap: () {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        final label = tester.getRect(find.text('Profile image'));
        final value = tester.getRect(find.text('Profile 06'));
        final row = tester.getRect(find.byType(VaultListRow));
        expect(value.left, label.left);
        expect(value.top, label.bottom + 4);
        expect(
          tester.widget<Text>(find.text('Profile 06')).textAlign,
          TextAlign.start,
        );
        expect(
          tester.getRect(find.byKey(const ValueKey('profile-art'))).center.dy,
          row.center.dy,
        );
        expect(
          tester.getRect(find.byKey(const ValueKey('vault-chevron'))).center.dy,
          row.center.dy,
        );
        expect(find.text('Choose a profile image'), findsNothing);
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'settings rows reserve the trailing slot only for trailing content',
    (tester) async {
      var activations = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 320,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const VaultListRow(
                      key: ValueKey('version-row'),
                      label: 'Version',
                      value: '0.1.0 (2026102086)',
                    ),
                    const VaultListRow(
                      key: ValueKey('upgrade-row'),
                      label: 'Supported network upgrade',
                      value: 'NU7',
                      showChevron: true,
                    ),
                    VaultListRow(
                      key: const ValueKey('focus-row'),
                      label: 'Network',
                      value: 'Mainnet',
                      onTap: () => activations++,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      final versionRow = tester.getRect(
        find.byKey(const ValueKey('version-row')),
      );
      final versionValue = tester.getRect(find.text('0.1.0 (2026102086)'));
      expect(versionValue.right, versionRow.right);

      final upgradeRow = tester.getRect(
        find.byKey(const ValueKey('upgrade-row')),
      );
      final upgradeChevron = tester.getRect(
        find.descendant(
          of: find.byKey(const ValueKey('upgrade-row')),
          matching: find.byKey(const ValueKey('vault-chevron')),
        ),
      );
      expect(upgradeChevron.right, upgradeRow.right);
      expect(
        upgradeChevron.left,
        greaterThan(tester.getRect(find.text('NU7')).right),
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(activations, 1);
      expect(tester.takeException(), isNull);
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'first middle last share board press gaps and fade $brightness',
      (t) async {
        final taps = <int>[];
        final boundary = GlobalKey();
        await t.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness),
            home: Scaffold(
              body: Center(
                child: RepaintBoundary(
                  key: boundary,
                  child: SizedBox(
                    width: 300,
                    child: VaultSurface(
                      key: const ValueKey('settings-card'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 4,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (var i = 0; i < 3; i++)
                            VaultListRow(
                              label: 'Row $i',
                              value: 'Value $i',
                              onTap: () => taps.add(i),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        Future<List<int>> pixel(int x, int y) async =>
            (await t.runAsync(() async {
              final render =
                  boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary;
              final image = await render.toImage(pixelRatio: 1);
              final bytes = await image.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              );
              final result = [
                for (var c = 0; c < 4; c++)
                  bytes!.getUint8((y * image.width + x) * 4 + c),
              ];
              image.dispose();
              return result;
            }))!;
        final card = t.getRect(find.byKey(const ValueKey('settings-card')));
        for (var i = 0; i < 3; i++) {
          final row = find.widgetWithText(VaultListRow, 'Row $i');
          final ink = find.descendant(of: row, matching: find.byType(InkWell));
          final rect = t.getRect(ink);
          final y = (rect.top - card.top).round();
          expect(t.getRect(find.text('Row $i')).left, card.left + 16);
          final gapBefore = await pixel(150, y + 1);
          final centerBefore = await pixel(150, y + 4);
          final edgeBefore = await pixel(2, y + 20);
          final insideBefore = await pixel(10, y + 20);
          final gesture = await t.startGesture(rect.center);
          await t.pump(const Duration(milliseconds: 100));
          await t.pump(const Duration(milliseconds: 150));
          expect(await pixel(150, y + 1), gapBefore);
          expect(await pixel(2, y + 20), edgeBefore);
          expect(await pixel(150, y + 4), isNot(centerBefore));
          expect(await pixel(10, y + 20), isNot(insideBefore));
          await gesture.up();
          await t.pump();
          await t.pump(const Duration(milliseconds: 150));
          expect(await pixel(150, y + 4), centerBefore);
        }
        expect(taps, [0, 1, 2]);
        expect(t.takeException(), isNull);
      },
    );
  }
  testWidgets('toggle row preserves one change callback per activation', (
    t,
  ) async {
    var changes = 0;
    await t.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: VaultSurface(
            child: VaultToggleTile(
              title: const Text('Option'),
              value: false,
              onChanged: (_) => changes++,
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('Option'));
    await t.pumpAndSettle();
    expect(changes, 1);
    await t.tap(find.byType(VaultToggle));
    await t.pumpAndSettle();
    expect(changes, 2);
    expect(t.takeException(), isNull);
  });

  testWidgets('shared card rows use the approved type and color roles', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: Column(
            children: [
              const VaultFactRow(label: 'Account', value: 'Account 0'),
              VaultListRow(
                label: 'Details',
                value: 'Secure chip',
                onTap: () {},
              ),
              VaultListRow(
                label: 'Transaction details',
                reviewNavigation: true,
                onTap: () {},
              ),
            ],
          ),
        ),
      ),
    );

    final account = tester.widget<Text>(find.text('Account'));
    final accountValue = tester.widget<Text>(find.text('Account\u00A00'));
    final details = tester.widget<Text>(find.text('Details'));
    final detailsValue = tester.widget<Text>(find.text('Secure chip'));
    expect(account.style!.fontSize, 17);
    expect(account.style!.color, AppColors.lightHeading);
    expect(accountValue.style!.fontSize, 16);
    expect(accountValue.style!.fontWeight, FontWeight.w400);
    expect(accountValue.style!.color, AppColors.lightSecondary);
    expect(details.style!.fontSize, 16);
    expect(details.style!.fontWeight, FontWeight.w400);
    expect(details.style!.color, AppColors.lightHeading);
    expect(detailsValue.style!.fontSize, 16);
    expect(detailsValue.style!.color, AppColors.lightSecondary);
    final transaction = tester.widget<Text>(find.text('Transaction details'));
    expect(transaction.style!.fontSize, 16);
    expect(transaction.style!.height, 22 / 16);
    expect(transaction.style!.fontWeight, FontWeight.w500);
    expect(
      tester.getSize(find.byKey(const ValueKey('vault-chevron')).first),
      const Size.square(16),
    );
    expect(tester.takeException(), isNull);
  });

  for (final brightness in Brightness.values) {
    testWidgets('$brightness caution and request facts use approved roles', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(brightness),
          home: const Scaffold(
            body: Column(
              children: [
                VaultCautionBanner(text: 'Keep this offline.'),
                VaultCautionCard(text: 'Read this warning.'),
                VaultRequestFactRow(label: 'Account', value: 'Account 0'),
              ],
            ),
          ),
        ),
      );
      final dark = brightness == Brightness.dark;
      final decoration =
          tester
                  .widget<DecoratedBox>(
                    find.byKey(const ValueKey('vault-caution-banner')),
                  )
                  .decoration
              as BoxDecoration;
      expect(
        decoration.color,
        dark ? const Color(0xFF3A2E12) : const Color(0xFFFBF1D6),
      );
      expect(decoration.borderRadius, BorderRadius.circular(16));
      final cautionCard = find.byKey(const ValueKey('vault-caution-banner'));
      expect(
        tester
            .widget<Padding>(
              find.descendant(of: cautionCard, matching: find.byType(Padding)),
            )
            .padding,
        const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      );
      final cautionIcon = tester.widget<VaultIcon>(
        find.descendant(
          of: cautionCard,
          matching: findVaultIcon(VaultGlyph.warning),
        ),
      );
      expect(cautionIcon.size, 20);
      expect(
        cautionIcon.color,
        dark ? const Color(0xFFEFC66E) : const Color(0xFF845B15),
      );
      final caution = tester.widget<Text>(find.text('Keep this offline.'));
      expect(caution.style!.fontSize, 16);
      expect(caution.style!.height, 21 / 16);
      expect(caution.style!.fontWeight, FontWeight.w500);
      expect(
        caution.style!.color,
        dark ? const Color(0xFFEFC66E) : const Color(0xFF845B15),
      );
      // A page warning is the dashed note with the warning mark on its edge.
      final pageCaution = find.byKey(const ValueKey('vault-caution-card'));
      expect(
        find.descendant(of: pageCaution, matching: find.byType(BadgeNote)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: pageCaution, matching: find.byType(WarnMark)),
        findsOneWidget,
      );
      final labelFinder = find.text('Account');
      final valueFinder = find.text('Account\u00a00');
      final label = tester.widget<Text>(labelFinder);
      final value = tester.widget<Text>(valueFinder);
      expect(label.maxLines, isNull);
      expect(label.softWrap, isNot(isFalse));
      expect(label.style!.fontSize, 16);
      expect(label.style!.fontWeight, FontWeight.w400);
      expect(
        label.style!.color,
        dark ? AppColors.darkSecondary : AppColors.lightSecondary,
      );
      expect(value.style!.fontSize, 16);
      expect(value.style!.fontWeight, FontWeight.w500);
      expect(
        value.style!.color,
        dark ? AppColors.darkHeading : AppColors.lightHeading,
      );
      expect(
        tester.getRect(labelFinder).right,
        lessThan(tester.getRect(valueFinder).left),
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('screen close is raised while selected toggles use crimson', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: Column(
            children: [
              VaultCloseButton(
                onPressed: () {},
                label: 'Close',
                identifier: 'test.close',
              ),
              VaultToggle(value: true, onChanged: (_) {}),
            ],
          ),
        ),
      ),
    );

    final close = find.byType(CloseButtonRound);
    expect(tester.getSize(close), const Size.square(48));
    final surface = tester.widget<Container>(
      find.descendant(of: close, matching: find.byType(Container)),
    );
    expect(
      tester.getSize(
        find.descendant(of: close, matching: find.byType(Container)),
      ),
      const Size.square(40),
    );
    final closeDecoration = surface.decoration! as BoxDecoration;
    expect(closeDecoration.color, AppColors.lightBase);
    expect(closeDecoration.shape, BoxShape.circle);
    expect(closeDecoration.boxShadow, isNotEmpty);
    final track = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey('settings-toggle-track')),
    );
    final decoration = track.decoration as BoxDecoration;
    expect(decoration.color, AppColors.accent);
    expect(decoration.border!.top.color, AppColors.accent);
    expect(tester.takeException(), isNull);
  });

  for (final brightness in Brightness.values) {
    testWidgets('$brightness plum destructive row keeps readable foreground', (
      t,
    ) async {
      final expected = brightness == Brightness.dark
          ? const Color(0xFFC48AD4)
          : const Color(0xFF772E89);
      var taps = 0;
      await t.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(brightness),
          home: Scaffold(
            body: VaultListRow(
              label: 'Remove vault from this phone',
              destructive: true,
              onTap: () => taps++,
            ),
          ),
        ),
      );
      final label = find.text('Remove vault from this phone');
      expect(t.widget<Text>(label).style!.color, expected);
      final context = t.element(label);
      expect(context.plumForeground, expected);
      final theme = Theme.of(context);
      for (final background in [
        theme.scaffoldBackgroundColor,
        theme.colorScheme.surface,
        theme.colorScheme.surfaceContainerHighest,
      ]) {
        final a = expected.computeLuminance(),
            b = background.computeLuminance();
        expect(
          ((a > b ? a : b) + .05) / ((a > b ? b : a) + .05),
          greaterThanOrEqualTo(4.5),
        );
      }
      await t.tap(label);
      expect(taps, 1);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('image-only settings value remains available to accessibility', (
    t,
  ) async {
    final semantics = t.ensureSemantics();
    try {
      await t.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: VaultListRow(
              label: 'Profile image',
              semanticsIdentifier: VaultSemanticIds.settingsProfileImage,
              semanticsValue: 'Profile 06',
              trailing: const Icon(Icons.account_circle),
              onTap: () {},
            ),
          ),
        ),
      );
      expect(find.text('Profile 06'), findsNothing);
      expect(
        t
            .getSemantics(vaultControl(VaultSemanticIds.settingsProfileImage))
            .getSemanticsData()
            .value,
        'Profile 06',
      );
      expect(t.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });

  for (final viewport in captureViewports) {
    for (final long in [false, true]) {
      testWidgets(
        'settings values follow responsive alignment ${viewport.name} long=$long',
        (tester) async {
          configureCaptureViewport(tester, viewport, safeArea: true);
          final boundary = GlobalKey();
          final name = long
              ? 'My offline wallet kept at home for the whole family'
              : 'Account 0';
          var taps = 0;
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(viewport.brightness),
              home: RepaintBoundary(
                key: boundary,
                child: Scaffold(
                  appBar: AppBar(title: const Text('Settings')),
                  body: SafeArea(
                    child: VaultPage(
                      child: ListView(
                        children: [
                          VaultListRow(
                            key: const ValueKey('name-row'),
                            label: 'Name',
                            value: name,
                            onTap: () => taps++,
                          ),
                          VaultListRow(
                            key: const ValueKey('protection-row'),
                            label: 'Protection',
                            value: 'Secure chip',
                            onTap: () {},
                          ),
                          const VaultListRow(
                            label: 'Network',
                            value: 'Zcash testnet',
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final edges = [name, 'Secure chip', 'Zcash testnet'].map((s) {
            final rect = tester.getRect(find.text(s));
            return viewport.textScale > 1 ? rect.left : rect.right;
          }).toList();
          expect(edges[0], closeTo(edges[1], .1));
          if (viewport.textScale > 1) {
            expect(edges[1], closeTo(edges[2], .1));
          } else {
            expect(edges[2], closeTo(edges[1] + 24, .1));
            expect(
              edges[2],
              closeTo(
                tester
                    .getRect(find.widgetWithText(VaultListRow, 'Network'))
                    .right,
                .1,
              ),
            );
          }
          final chevrons = find.byKey(const ValueKey('vault-chevron'));
          expect(
            tester.getRect(chevrons.first).right,
            tester.getRect(chevrons.last).right,
          );
          expect(tester.getRect(chevrons.first).left, greaterThan(edges[0]));
          expect(find.text(name), findsOneWidget);
          await tester.tap(find.byKey(const ValueKey('name-row')));
          expect(taps, 1);
          expect(tester.takeException(), isNull);
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: long ? 'settings-long-values' : 'settings-short-values',
            viewport: viewport,
            primaryControls: const ['Name', 'Protection'],
            evidence: {
              'valueEdgesAligned': true,
              'valueAlignment': viewport.textScale > 1
                  ? 'start, stacked'
                  : 'end, inline',
              'chevronEdgesAligned': true,
            },
          );
        },
      );
    }
  }

  testWidgets('scan progress uses six-point rounded track and fill ends', (
    tester,
  ) async {
    configureCaptureViewport(tester, captureViewports[1]);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: const Scaffold(
          body: Column(
            children: [
              VaultScanViewport(
                camera: SizedBox.shrink(),
                message: 'Scan Request',
                progress: .5,
              ),
              VaultDirectionLabel(VaultDirection.toWalletApp),
            ],
          ),
        ),
      ),
    );
    final linear = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(linear.minHeight, 6);
    expect(linear.borderRadius, BorderRadius.circular(3));
    expect(tester.getSize(find.byType(LinearProgressIndicator)).height, 6);
    expect(linear.value, .5);
    final direction = tester.widget<Text>(find.text('TO YOUR WALLET APP'));
    expect(direction.style!.fontSize, 13);
    expect(tester.takeException(), isNull);
  });

  for (final viewport in captureViewports) {
    for (final scene in ['decision', 'status', 'scan', 'qr', 'settings']) {
      testWidgets('shared $scene ${viewport.name}', (tester) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        final boundary = GlobalKey();
        var approved = 0;
        var cancelled = 0;
        final body = switch (scene) {
          'decision' => const Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              VaultScopeLine(
                labels: ['Account 0', 'Zcash testnet', 'Viewing access'],
                cautionLabels: {'Zcash testnet'},
              ),
              SizedBox(height: 24),
              Text('Share viewing access', style: TextStyle(fontSize: 22)),
              SizedBox(height: 12),
              Text(
                'Your wallet app will see this account’s activity and balances. It can’t sign or spend.',
              ),
            ],
          ),
          'status' => VaultStatusPanel(
            icon: VaultGlyph.lock,
            title: 'Your wallet could not be opened',
            message: 'Unlock this phone and try again.',
            primary: VaultButton(
              label: 'Unlock wallet',
              semanticsIdentifier: VaultSemanticIds.settingsRecheck,
              onPressed: () => approved++,
            ),
            secondary: VaultButton(
              label: 'Trouble unlocking?',
              kind: VaultButtonKind.secondary,
              semanticsIdentifier: VaultSemanticIds.recoverySteps,
              onPressed: () => cancelled++,
            ),
            supportDetails: const Text('Fixed public test diagnostic'),
          ),
          'scan' => const VaultScanViewport(
            camera: ColoredBox(color: Colors.black),
            message: 'Keep the QR in view until every part is received.',
            progress: 0.5,
          ),
          'qr' => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 280, child: VaultQrPlate()),
              const SizedBox(height: 12),
              QrPlaybackControls(
                part: 'Part 1 of 2',
                playing: true,
                onTogglePlaying: () {},
                onNext: () {},
              ),
            ],
          ),
          _ => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const VaultScopeLine(
                labels: ['Account 0', 'Zcash testnet'],
                cautionLabels: {'Zcash testnet'},
              ),
              const SizedBox(height: 24),
              VaultListRow(label: 'Name', value: 'Account 0', onTap: () {}),
              const VaultListRow(label: 'Network', value: 'Zcash testnet'),
              const VaultDetailsRow(
                label: 'Protection details',
                child: Text('Public protection observation'),
              ),
              VaultListRow(
                label: 'Remove vault',
                destructive: true,
                onTap: () {},
              ),
            ],
          ),
        };
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(viewport.brightness),
              home: Scaffold(
                appBar: AppBar(title: const Text('Shared components')),
                body: SafeArea(
                  child: VaultPage(
                    child: scene == 'decision'
                        ? SizedBox.expand(
                            child: SingleChildScrollView(child: body),
                          )
                        : body,
                  ),
                ),
                bottomNavigationBar: scene == 'decision'
                    ? ReviewApprovalDock(
                        binding: 'public-fixture-decision',
                        label: 'Slide to show QR',
                        cancelLabel: 'Cancel',
                        tone: ApprovalTone.neutral,
                        onCompleted: () => approved++,
                        onCancel: () => cancelled++,
                      )
                    : null,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(approved, 0);
        expect(cancelled, 0);
        if (scene == 'status') {
          final heading = tester.getRect(find.byType(VaultStatusBlock));
          final panel = tester.getRect(find.byType(VaultStatusPanel));
          expect(heading.width, closeTo(panel.width.clamp(0, 310), 1));
          expect(heading.center.dx, closeTo(panel.center.dx, 1));
          expect(heading.top, lessThanOrEqualTo(viewport.size.height * 0.2));
          expect(find.text('Unlock this phone and try again.'), findsOneWidget);
          expect(find.text('Fixed public test diagnostic'), findsNothing);
        }
        if (scene == 'decision') {
          final dock = find.byType(ReviewApprovalDock);
          expect(
            tester.getRect(dock).bottom,
            lessThanOrEqualTo(viewport.size.height),
          );
          expect(
            tester.getSize(find.byKey(const ValueKey('review-cancel-request'))),
            const Size(48, 48),
          );
        }
        if (scene != 'status' ||
            const bool.fromEnvironment('UIUX_ROUND2_CAPTURE')) {
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'foundation-$scene',
            viewport: viewport,
            primaryControls: scene == 'decision' ? ['Slide to show QR'] : [],
            evidence: const {
              'scope': 'shared components only; not screen acceptance',
            },
          );
        }
        if (scene == 'status') {
          for (final identifier in [
            VaultSemanticIds.settingsRecheck,
            VaultSemanticIds.recoverySteps,
          ]) {
            await tester.scrollUntilVisible(vaultControl(identifier), 120);
            await tester.pumpAndSettle();
            await tester.tap(vaultControl(identifier));
          }
          expect(approved, 1);
          expect(cancelled, 1);
          await tester.scrollUntilVisible(
            vaultControl(VaultSemanticIds.reviewSupportDetails),
            120,
          );
          await tester.pumpAndSettle();
          await tester.tap(vaultControl(VaultSemanticIds.reviewSupportDetails));
          await tester.pumpAndSettle();
          expect(find.text('Fixed public test diagnostic'), findsOneWidget);
          await tester.tap(
            find.descendant(
              of: find.byType(BottomSheet),
              matching: vaultControl(VaultSemanticIds.actionClose),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('Fixed public test diagnostic'), findsNothing);
          expect(tester.takeException(), isNull);
        }
      });
    }
  }

  testWidgets('compact status viewports center without shrinking content', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 560);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const primary = VaultButton(
      label: 'Unlock wallet',
      semanticsIdentifier: VaultSemanticIds.settingsRecheck,
      onPressed: null,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: VaultPage(
            child: VaultStatusPanel(
              icon: VaultGlyph.lock,
              title: 'Unlock your wallet',
              message: 'Enter this vault’s PIN or password',
              primary: primary,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.byType(VaultStatusBlock)).dy,
      greaterThan(112),
    );
    expect(tester.getRect(find.byType(VaultButton)).bottom, lessThan(560));
    expect(tester.widget<VaultButton>(find.byType(VaultButton)), same(primary));
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    expect(vaultControl(VaultSemanticIds.settingsRecheck), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'opt-in status centers in its usable body and long text scrolls',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPadding);
      const bodyKey = ValueKey('usable-status-body');
      const contentKey = ValueKey('short-status-content');
      Future<void> pump(double height) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: Scaffold(
              appBar: AppBar(title: const Text('Status')),
              body: SafeArea(
                child: SizedBox.expand(
                  key: bodyKey,
                  child: VaultShortStatusLayout(
                    child: SizedBox(key: contentKey, height: height),
                  ),
                ),
              ),
              bottomNavigationBar: const SafeArea(
                child: SizedBox(height: 72, child: Text('Fixed dock')),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await pump(200);
      final usable = tester.getRect(find.byKey(bodyKey));
      final dock = tester.getRect(find.text('Fixed dock'));
      expect(
        tester.getRect(find.byKey(contentKey)).center.dy,
        usable.center.dy,
      );
      final scroll = tester.state<ScrollableState>(find.byType(Scrollable));
      expect(scroll.position.maxScrollExtent, 0);
      await pump(1200);
      expect(scroll.position.maxScrollExtent, greaterThan(0));
      expect(tester.getRect(find.byKey(contentKey)).top, usable.top);
      await tester.drag(
        find.byType(SingleChildScrollView),
        const Offset(0, -900),
      );
      await tester.pumpAndSettle();
      expect(scroll.position.pixels, greaterThan(0));
      expect(tester.getRect(find.text('Fixed dock')), dock);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('details stay off the body and open in a dismissible sheet', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: const Scaffold(
          body: VaultDetailsRow(
            label: 'Details for support',
            semanticsIdentifier: VaultSemanticIds.reviewSupportDetails,
            child: Text('Public support code TEST-01'),
          ),
        ),
      ),
    );
    expect(find.text('Public support code TEST-01'), findsNothing);
    await tester.tap(vaultControl(VaultSemanticIds.reviewSupportDetails));
    await tester.pumpAndSettle();
    expect(find.text('Public support code TEST-01'), findsOneWidget);
    await tester.tap(vaultControl(VaultSemanticIds.actionClose));
    await tester.pumpAndSettle();
    expect(find.text('Public support code TEST-01'), findsNothing);
  });

  testWidgets('preparing and ready QR plates occupy the same square', (
    tester,
  ) async {
    Widget subject(Widget? child) => MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 240,
            height: 240,
            child: VaultQrPlate(child: child),
          ),
        ),
      ),
    );
    await tester.pumpWidget(subject(null));
    final preparing = tester.getRect(find.byType(VaultQrPlate));
    await tester.pumpWidget(subject(const ColoredBox(color: Colors.black)));
    final ready = tester.getRect(find.byType(VaultQrPlate));
    expect(ready, preparing);
    expect(ready.size, const Size(240, 240));
    expect(find.text('Preparing QR…'), findsNothing);
  });

  for (final brightness in Brightness.values) {
    test(
      '$brightness small text and destructive text preserve readability',
      () {
        final theme = buildAppTheme(brightness);
        expect(theme.textTheme.bodySmall!.fontSize, greaterThanOrEqualTo(13));
        expect(theme.textTheme.labelSmall!.fontSize, greaterThanOrEqualTo(13));
        final a = theme.colorScheme.onError.computeLuminance();
        final b = theme.colorScheme.error.computeLuminance();
        expect(
          ((a > b ? a : b) + 0.05) / ((a > b ? b : a) + 0.05),
          greaterThanOrEqualTo(4.5),
        );
      },
    );
  }

  testWidgets('changing a decision label cancels an in-progress gesture', (
    tester,
  ) async {
    var approvals = 0;
    Widget subject(String label) => MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 300,
          child: SlideToApprove(
            binding: 'same-owner',
            label: label,
            tone: ApprovalTone.neutral,
            onCompleted: () => approvals++,
          ),
        ),
      ),
    );
    await tester.pumpWidget(subject('Slide to show QR'));
    final knob = find.byKey(const ValueKey('slide-to-approve-knob'));
    final track = find.byKey(const ValueKey('slide-to-approve-control'));
    final gesture = await tester.startGesture(tester.getCenter(knob));
    await gesture.moveTo(
      tester.getRect(track).centerRight - const Offset(28, 0),
    );
    await tester.pumpWidget(subject('Slide to view secret passphrase'));
    await gesture.up();
    await tester.pump();
    expect(approvals, 0);
    final fresh = await tester.startGesture(tester.getCenter(knob));
    await fresh.moveTo(tester.getRect(track).centerRight - const Offset(28, 0));
    await fresh.up();
    await tester.pump();
    expect(approvals, 1);
  });
}
