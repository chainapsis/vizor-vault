import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/retirement_service.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/ui/action_dock.dart';
import 'package:seal/ui/app_controller.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/product_shell.dart';
import 'package:seal/ui/seal_controller.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/retirement_fakes.dart';

void main() {
  setUpAll(() async {
    final geist = FontLoader('Geist')
      ..addFont(rootBundle.load('assets/fonts/Geist-Regular.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Geist-Medium.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Geist-Bold.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Geist-SemiBold.ttf'));
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await Future.wait([geist.load(), icons.load()]);
  });
  for (final brightness in Brightness.values) {
    for (final compact in [false, true]) {
      testWidgets(
        'retirement native handoff in ${brightness.name}, compact=$compact',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = compact
              ? const Size(320, 720)
              : const Size(390, 844);
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.view.resetPhysicalSize);
          final signer = SealController(CustodyObservationNative());
          final service = RecordingRetirementService();
          final app = AppController(
            signer,
            retirementService: service,
            vaultService: MemoryVaultService(
              state: VaultState.locked,
              profile: 'android-strongbox',
            ),
          );
          addTearDown(() {
            app.dispose();
            signer.dispose();
          });
          await app.refreshInventory();
          app.selectSection(AppSection.security);
          final boundary = GlobalKey();
          final semantics = tester.ensureSemantics();
          try {
            await tester.pumpWidget(
              RepaintBoundary(
                key: boundary,
                child: MaterialApp(
                  debugShowCheckedModeBanner: false,
                  theme: buildAppTheme(brightness),
                  builder: (context, child) => MediaQuery(
                    data: MediaQuery.of(
                      context,
                    ).copyWith(textScaler: TextScaler.linear(compact ? 2 : 1)),
                    child: child!,
                  ),
                  home: ProductShell(controller: app),
                ),
              ),
            );
            await tester.pumpAndSettle();
            await tester.scrollUntilVisible(
              find.text('Remove wallet from this phone'),
              200,
              scrollable: find.descendant(
                of: find.byType(SecurityScreen),
                matching: find.byType(Scrollable),
              ),
            );
            await tester.pumpAndSettle();
            await tester.ensureVisible(
              find.widgetWithText(TextButton, 'Remove wallet from this phone'),
            );
            await tester.pumpAndSettle();
            await tester.tap(find.text('Remove wallet from this phone'));
            await tester.pumpAndSettle();
            expect(find.text('Keep access before removal'), findsOneWidget);
            for (final edge in [
              'Keep access before removal',
              'Remove wallet',
            ]) {
              expect(
                tester.getTopLeft(find.text(edge)).dx,
                closeTo(compact ? 20 : 24, 1),
                reason: '$edge starts on the shared page inset',
              );
            }
            expect(find.byTooltip('Keep wallet'), findsOneWidget);
            expect(find.byType(CheckboxListTile), findsNothing);
            final dock = find.byKey(
              const ValueKey('retirement-primary-action-dock'),
            );
            final dockButtons = find.descendant(
              of: dock,
              matching: find.bySubtype<ButtonStyleButton>(),
            );
            final keepWallet = find.widgetWithText(TextButton, 'Keep wallet');
            if (compact) {
              // Large text: the dock holds only the primary.
              expect(dockButtons, findsOneWidget);
              expect(
                find.descendant(of: dock, matching: find.text('Keep wallet')),
                findsNothing,
              );
              await tester.scrollUntilVisible(keepWallet, 200);
              await tester.pumpAndSettle();
              expect(
                find.ancestor(
                  of: keepWallet,
                  matching: find.byType(Scrollable),
                ),
                findsOneWidget,
              );
              expect(
                find.ancestor(
                  of: keepWallet,
                  matching: find.byType(HazeActionDock),
                ),
                findsNothing,
              );
            } else {
              expect(dockButtons, findsNWidgets(2));
              expect(
                find.ancestor(
                  of: keepWallet,
                  matching: find.byType(HazeActionDock),
                ),
                findsOneWidget,
              );
              expect(
                find.ancestor(
                  of: keepWallet,
                  matching: find.byType(Scrollable),
                ),
                findsNothing,
              );
              final primaryRect = tester.getRect(
                find.widgetWithText(
                  FilledButton,
                  'Review removal on this phone',
                ),
              );
              final keepRect = tester.getRect(keepWallet);
              expect(keepRect.top, greaterThanOrEqualTo(primaryRect.bottom));
              expect(keepRect.width, closeTo(primaryRect.width, 0.5));
              expect(keepRect.height, greaterThanOrEqualTo(48));
              expect(keepWallet.hitTestable(), findsOneWidget);
            }
            expect(
              tester.widget<TextButton>(keepWallet).onPressed,
              app.closeRetirement,
            );
            expect(
              find.widgetWithText(FilledButton, 'Remove wallet'),
              findsNothing,
            );
            expect(tester.takeException(), isNull);
            final rendered =
                boundary.currentContext!.findRenderObject()
                    as RenderRepaintBoundary;
            await tester.runAsync(() async {
              final image = await rendered.toImage();
              final bytes = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              image.dispose();
              final output = File(
                '../artifacts/flutter-retirement/${brightness.name}-${compact ? 'narrow-large-text' : 'phone'}.png',
              );
              await output.parent.create(recursive: true);
              await output.writeAsBytes(bytes!.buffer.asUint8List());
            });
            final receipt = Completer<RetirementStatus>();
            service.onLaunch = (_) => receipt.future;
            await tester.scrollUntilVisible(
              find.text('Review removal on this phone'),
              180,
            );
            await tester.ensureVisible(
              find.widgetWithText(FilledButton, 'Review removal on this phone'),
            );
            await tester.pumpAndSettle();
            await tester.tap(find.text('Review removal on this phone'));
            await tester.pump();
            expect(service.launches, hasLength(1));
            expect(app.retirementBusy, isTrue);
            expect(find.byTooltip('Close removal'), findsNothing);
            expect(find.byTooltip('Keep wallet'), findsNothing);
            expect(find.text('Keep wallet'), findsNothing);
            expect(find.text('Checking removal status'), findsOneWidget);
            expect(
              tester
                  .widget<FilledButton>(
                    find.widgetWithText(
                      FilledButton,
                      'Checking removal status',
                    ),
                  )
                  .onPressed,
              isNull,
            );
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: 'removal-pending',
              viewport: (
                name: '${compact ? '320-200' : '390'}-${brightness.name}',
                size: tester.view.physicalSize,
                textScale: compact ? 2 : 1,
                brightness: brightness,
              ),
              primaryControls: const [],
              evidence: const {'fixture': 'public synthetic pending removal'},
            );
            receipt.complete(RetirementStatus.cancelled);
            await tester.pumpAndSettle();
            expect(app.custodyFault, isNull);
            expect(app.inventory!.state, VaultState.locked);
            expect(tester.takeException(), isNull);
          } finally {
            semantics.dispose();
          }
        },
      );
    }
  }
}
