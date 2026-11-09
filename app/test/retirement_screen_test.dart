import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/retirement_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/vault_components.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/retirement_screen.dart';
import 'package:vault/ui/task_components.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/custody_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/vault_semantic_finders.dart';
import 'support/vault_icon_finders.dart';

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
    testWidgets(
      'plum removal mark keeps the fixed slide fill in ${brightness.name}',
      (t) async {
        final signer = VaultController(CustodyObservationNative());
        final app = AppController(
          signer,
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: 'android-strongbox',
          ),
          passphraseService: PassphraseFake(),
          retirementService: RecordingRetirementService(),
        );
        addTearDown(() {
          app.dispose();
          signer.dispose();
        });
        await app.refreshInventory();
        app.openRetirement();
        expect(app.stage, AppStage.retirement);
        await t.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness),
            home: RetirementScreen(
              controller: app,
              accountName: AccountDisplayName.defaultAccount0,
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(
          t.widget<VaultIcon>(findVaultIcon(VaultGlyph.trash)).color,
          brightness == Brightness.dark
              ? const Color(0xFFC48AD4)
              : const Color(0xFF772E89),
        );
        final track = t.widget<DecoratedBox>(
          find.byKey(const ValueKey('slide-to-approve-control')),
        );
        expect(
          (track.decoration as BoxDecoration).color,
          const Color(0xFF772E89),
        );
        expect(find.text('Remove this wallet?'), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
  }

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
          final signer = VaultController(CustodyObservationNative());
          final service = RecordingRetirementService();
          final app = AppController(
            signer,
            passphraseService: PassphraseFake(),
            retirementService: service,
            networkService: RemovalNetworkService(),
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
          app.selectSection(AppSection.settings);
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
                of: find.byType(SettingsScreen),
                matching: find.byType(Scrollable),
              ),
            );
            await tester.ensureVisible(
              vaultControl(VaultSemanticIds.retirementEntry),
            );
            await tester.pumpAndSettle();
            await tester.tap(vaultControl(VaultSemanticIds.retirementEntry));
            await tester.pumpAndSettle();
            expect(find.text('Remove this wallet?'), findsOneWidget);
            expect(find.bySemanticsLabel('Keep wallet'), findsOneWidget);
            expect(find.byType(CheckboxListTile), findsNothing);
            final dock = find.byKey(
              const ValueKey('retirement-primary-action-dock'),
            );
            expect(
              tester.getRect(dock).bottom,
              lessThanOrEqualTo(compact ? 720 : 844),
            );
            expect(
              find.bySemanticsLabel('Slide to remove').hitTestable(),
              findsOneWidget,
            );
            expect(tester.takeException(), isNull);
            if (const bool.fromEnvironment('UIUX_ROUND2_CAPTURE')) {
              final rendered =
                  boundary.currentContext!.findRenderObject()
                      as RenderRepaintBoundary;
              await tester.runAsync(() async {
                final image = await rendered.toImage();
                final bytes = await image.toByteData(
                  format: ui.ImageByteFormat.png,
                );
                image.dispose();
                const directory = String.fromEnvironment(
                  'VAULT_CAPTURE_DIRECTORY',
                  defaultValue: '../artifacts/flutter-retirement',
                );
                final output = File(
                  '$directory/retirement-${brightness.name}-${compact ? 'narrow-large-text' : 'phone'}.png',
                );
                await output.parent.create(recursive: true);
                await output.writeAsBytes(bytes!.buffer.asUint8List());
              });
            }
            final receipt = Completer<RetirementStatus>();
            service.onLaunch = (_) => receipt.future;
            tester.semantics.tap(
              vaultSemanticsControl(VaultSemanticIds.retirementApprove),
            );
            await tester.pump();
            expect(service.launches, hasLength(1));
            expect(app.retirementBusy, isTrue);
            expect(find.text('Removing wallet…'), findsOneWidget);
            expect(find.text('Remove this wallet?'), findsNothing);
            expect(vaultControl(VaultSemanticIds.actionClose), findsOneWidget);
            expect(
              vaultControlAncestor<VaultButton>(
                VaultSemanticIds.actionPageClose,
              ),
              findsNothing,
            );
            expect(find.text('Close'), findsNothing);
            expect(
              tester
                  .widget<LinearProgressIndicator>(
                    find.byType(LinearProgressIndicator),
                  )
                  .color,
              tester.element(find.byType(RetirementScreen)).plumForeground,
            );
            final progressContext = tester.element(
              find.byType(LinearProgressIndicator),
            );
            final track = ProgressIndicatorTheme.of(progressContext)
                .linearTrackColor;
            expect(track, progressContext.raisedSurface);
            expect(track, isNot(progressContext.seal));
            receipt.complete(RetirementStatus.cancelled);
            await tester.pumpAndSettle();
            expect(find.text('Removal cancelled'), findsOneWidget);
            expect(
              find.text('Your wallet remains on this phone.'),
              findsOneWidget,
            );
            expect(
              find.ancestor(
                of: find.text('Removal cancelled'),
                matching: find.byType(VaultSurface),
              ),
              findsOneWidget,
            );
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
