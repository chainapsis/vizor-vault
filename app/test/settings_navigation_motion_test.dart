import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/design_capture.dart';
import 'support/settings_pixels.dart';
import 'support/vault_semantic_finders.dart';

const _captureDirectory = String.fromEnvironment(
  'VAULT_SETTINGS_MOTION_CAPTURE',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });

  for (final reduced in [false, true]) {
    testWidgets(
      'Settings staggers only from Home and stays still on return, reduced=$reduced',
      (tester) async {
        tester.view.physicalSize = const Size(375, 812);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(
              Brightness.light,
              platform: TargetPlatform.iOS,
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
              child: child!,
            ),
            home: ProductShell(controller: rig.app),
          ),
        );
        await tester.pumpAndSettle();

        double opacity(Finder target) {
          var result = 1.0;
          tester.element(target).visitAncestorElements((element) {
            if (element.widget case FadeTransition(opacity: final animation)) {
              result *= animation.value;
            }
            return true;
          });
          return result;
        }

        Future<void> checkEntry(Finder first, Finder later) async {
          await tester.pump();
          final x = tester.getCenter(first).dx;
          await tester.pump(const Duration(milliseconds: 32));
          expect(opacity(first), reduced ? 1 : inExclusiveRange(0, 1));
          expect(opacity(later), reduced ? 1 : 0);
          expect(opacity(vaultControl(VaultSemanticIds.actionBack)), 1);
          await tester.pumpAndSettle();
          expect(tester.getCenter(first).dx, x);
          expect(opacity(later), 1);
        }

        final connect = vaultControl(VaultSemanticIds.settingsConnectWallet);
        for (var visit = 0; visit < 2; visit++) {
          if (visit > 0) {
            rig.app.selectSection(AppSection.home);
            await tester.pumpAndSettle();
          }
          await rig.app.openSettings();
          await checkEntry(
            vaultControl(VaultSemanticIds.settingsName),
            connect,
          );
        }
        await tester.tap(connect);
        await checkEntry(
          find.text('Go to Import account › Connect Vizor Vault.'),
          vaultControl(VaultSemanticIds.accountExportPostQuantum),
        );
        await tester.tap(vaultControl(VaultSemanticIds.actionBack));
        await tester.pump();
        await tester.pump();
        expect(opacity(connect), 1);
        await tester.pumpAndSettle();

        final remove = vaultControl(VaultSemanticIds.retirementEntry);
        await tester.ensureVisible(remove);
        await tester.pumpAndSettle();
        final restingY = tester.getCenter(remove).dy;
        for (final swipe in [false, true]) {
          await tester.tap(remove);
          await tester.pumpAndSettle();
          expect(rig.app.stage, AppStage.retirement);
          if (swipe) {
            final drag = await tester.startGesture(const Offset(2, 360));
            await drag.moveBy(const Offset(160, 0));
            await tester.pump();
            if (!reduced) {
              expect(
                find.descendant(
                  of: find.byType(SettingsScreen),
                  matching: find.text('Main'),
                ),
                findsOneWidget,
              );
              expect(opacity(remove), 1);
              expect(tester.getCenter(remove).dy, restingY);
            }
            await drag.up();
          } else {
            await tester.tap(vaultControl(VaultSemanticIds.retirementKeep));
          }
          for (var frame = 0; frame < 32; frame++) {
            await tester.pump(
              frame == 0 ? Duration.zero : const Duration(milliseconds: 16),
            );
            expect(opacity(remove), 1);
            expect(tester.getCenter(remove).dy, restingY);
          }
          expect(rig.app.stage, AppStage.shell);
          expect(rig.app.section, AppSection.settings);
          await tester.pumpAndSettle();
        }
      },
    );
  }

  testWidgets(
    'Unlock method return does not resume a parked row press animation',
    (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      rig.app.selectSection(AppSection.settings);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light, platform: TargetPlatform.iOS),
          home: ProductShell(controller: rig.app),
        ),
      );
      await tester.pumpAndSettle();
      final row = vaultControl(VaultSemanticIds.settingsUnlockMethod);
      await Scrollable.ensureVisible(tester.element(row), alignment: .5);
      await tester.pumpAndSettle();
      Color rowColor() => tester
          .widgetList<DecoratedBox>(
            find.descendant(of: row, matching: find.byType(DecoratedBox)),
          )
          .map((box) => (box.decoration as BoxDecoration).color)
          .whereType<Color>()
          .first;
      final resting = rowColor();
      final pointer = await tester.startGesture(tester.getCenter(row));
      await tester.pumpAndSettle();
      expect(
        rowColor(),
        isNot(resting),
        reason: 'The real pointer hold must paint the pressed row first',
      );
      await pointer.up();
      await tester.pumpAndSettle();
      final biometrics = vaultControl(VaultSemanticIds.settingsBiometrics);
      await tester.ensureVisible(biometrics);
      await tester.tap(biometrics);
      await tester.pumpAndSettle();
      await tester.tap(vaultControl(VaultSemanticIds.actionBack).last);
      for (final elapsed in [0, 16, 32, 64, 120]) {
        await tester.pump(Duration(milliseconds: elapsed));
        expect(
          rowColor(),
          resting,
          reason: 'No released press may flash on return at ${elapsed}ms',
        );
      }
    },
  );

  for (final page in [
    ('about', VaultSemanticIds.settingsOfflineUpdate),
    ('unlock', VaultSemanticIds.settingsUnlockMethod),
  ]) {
    testWidgets(
      'Settings ${page.$1} keeps navigation paint through entry and return',
      (tester) async {
        tester.view.physicalSize = const Size(375, 812);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        final boundary = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(
              Brightness.light,
              platform: TargetPlatform.iOS,
            ),
            home: RepaintBoundary(
              key: boundary,
              child: ProductShell(controller: rig.app),
            ),
          ),
        );
        await tester.pumpAndSettle();
        rig.app.selectSection(AppSection.settings);
        await tester.pumpAndSettle();
        final entry = vaultControl(page.$2);
        await Scrollable.ensureVisible(tester.element(entry), alignment: .5);
        await tester.pumpAndSettle();
        final observations = <Map<String, Object?>>[];
        // Compare the pinned bar and the first 12pt of scrolled content.
        Future<List<int>> header() async {
          final pixels = await settingsPixels(tester, boundary);
          return pixels.sublist(0, 375 * (52 + 12) * 4);
        }

        final restingHeader = await header();
        Future<void> record(String phase) async {
          var elapsed = 0;
          for (final milliseconds in [0, 16, 32, 64, 96, 160, 240, 360]) {
            await tester.pump(Duration(milliseconds: milliseconds - elapsed));
            elapsed = milliseconds;
            final back = vaultControl(VaultSemanticIds.actionBack).last;
            var opacity = 1.0;
            tester.element(back).visitAncestorElements((element) {
              if (element.widget case Opacity(opacity: final value)) {
                opacity *= value;
              } else if (element.widget case FadeTransition(
                opacity: final fade,
              )) {
                opacity *= fade.value;
              }
              return true;
            });
            double? contentOpacity;
            if (phase == 'return') {
              if (milliseconds == 0) {
                expect(await header(), orderedEquals(restingHeader));
              }
              contentOpacity = 1;
              tester
                  .element(vaultControl(VaultSemanticIds.settingsName))
                  .visitAncestorElements((element) {
                    if (element.widget case Opacity(opacity: final value)) {
                      contentOpacity = contentOpacity! * value;
                    } else if (element.widget case FadeTransition(
                      opacity: final fade,
                    )) {
                      contentOpacity = contentOpacity! * fade.value;
                    }
                    return true;
                  });
            }
            observations.add({
              'phase': phase,
              'milliseconds': milliseconds,
              'backOpacity': opacity,
              'backRect': tester.getRect(back).toString(),
              'contentOpacity': contentOpacity,
            });
            if (_captureDirectory.isNotEmpty) {
              await tester.runAsync(() async {
                final render =
                    boundary.currentContext!.findRenderObject()!
                        as RenderRepaintBoundary;
                final image = await render.toImage(pixelRatio: 1);
                final bytes = await image.toByteData(
                  format: ui.ImageByteFormat.png,
                );
                image.dispose();
                final file = File(
                  '$_captureDirectory/${page.$1}-$phase-$milliseconds.png',
                );
                await file.parent.create(recursive: true);
                await file.writeAsBytes(bytes!.buffer.asUint8List());
              });
            }
          }
        }

        await tester.tap(entry);
        await record('entry');
        await tester.pumpAndSettle();
        await tester.tap(vaultControl(VaultSemanticIds.actionBack).last);
        await record('return');
        if (_captureDirectory.isNotEmpty) {
          await tester.runAsync(
            () async => File('$_captureDirectory/${page.$1}.json')
                .writeAsString(
                  const JsonEncoder.withIndent('  ').convert(observations),
                ),
          );
        }
        expect(tester.takeException(), isNull);
        expect(
          observations.every((frame) => frame['backOpacity'] == 1.0),
          isTrue,
          reason: 'The navigation control must remain painted while page content enters.',
        );
        expect(
          observations
              .where((frame) => frame['phase'] == 'return')
              .every((frame) => frame['contentOpacity'] == 1.0),
          isTrue,
          reason: 'Returning to Settings must not replay the initial content Reveal.',
        );
      },
    );
  }
}
