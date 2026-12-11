import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/custody_fault.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart'
    show VaultSurface, VaultPage;
import 'package:vizor_vault/core/design/widgets/result_scaffold.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/app/storage/vault_problem.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/phrase_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/passphrase_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final geist = FontLoader('Geist')
      ..addFont(rootBundle.load('assets/fonts/Geist-Regular.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Geist-SemiBold.ttf'));
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await Future.wait([geist.load(), icons.load()]);
  });

  for (final brightness in Brightness.values) {
    for (final compact in [false, true]) {
      for (final surface in [
        'fault',
        'cleanup',
        'device-guide',
        'exposure-guide',
        'security-guide',
      ]) {
        testWidgets('$surface in ${brightness.name}, compact=$compact', (
          tester,
        ) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = compact
              ? const Size(320, 720)
              : const Size(390, 844);
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.view.resetPhysicalSize);
          final native = CustodyObservationNative();
          final signer = VaultController(native);
          final phrase = RecordingPhraseService();
          final account = RecordingAccountService();
          final request = RecordingSharedSpendService();
          final address = RecordingAddressService();
          final vault = MemoryVaultService(
            state: VaultState.locked,
            profile: 'android-strongbox',
          );
          final app = AppController(
            signer,
            passphraseService: PassphraseFake(sessions: vault.sessions),
            vaultService: vault,

            phraseService: phrase,
            accountService: account,
            sharedSpendService: request,
            addressService: address,
          );
          addTearDown(() async {
            app.dispose();
            signer.dispose();
            await account.privacy.close();
            await address.privacy.close();
          });
          await app.refreshInventory();
          if (surface != 'security-guide') {
            phrase.onLaunch = () => Future.error(
              surface == 'cleanup'
                  ? const NativeFailure('invalid_phrase_result')
                  : const CustodyFault.corrupt(),
            );
            if (surface == 'cleanup') {
              phrase.onCancel = () =>
                  Future.error(const NativeFailure('vault_storage'));
            }
            app.openPhraseView();
            app.acknowledgePhrase(true);
            await app.launchPhraseView();
            expect(app.stage, AppStage.storageBlocked);
          }
          if (surface.endsWith('guide')) {
            if (surface == 'security-guide') {
              app.selectSection(AppSection.settings);
            }
            app.openRecoveryGuide(
              topic: surface == 'device-guide'
                  ? RecoveryTopic.deviceFault
                  : RecoveryTopic.phraseExposure,
            );
          }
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
            expect(find.text(ScreenCopy.nothingWasSigned), findsNothing);
            expect(tester.takeException(), isNull);
            if (surface.endsWith('guide')) {
              expect(find.bySemanticsLabel(ScreenCopy.back), findsOneWidget);
              if (surface == 'security-guide' &&
                  brightness == Brightness.light &&
                  !compact) {
                final pointer = await tester.startGesture(
                  tester.getCenter(vaultControl(VaultSemanticIds.actionBack)),
                );
                await tester.pump(const Duration(seconds: 1));
                expect(find.byType(Tooltip), findsNothing);
                await pointer.cancel();
              }
              expect(
                tester
                    .widget<VaultPage>(find.byType(VaultPage))
                    .horizontalInset,
                16,
              );
              expect(
                tester.widget<AppBar>(find.byType(AppBar)).leadingWidth,
                68,
              );
            } else {
              final result = tester.widget<ResultScaffold>(
                find.byType(ResultScaffold),
              );
              expect(result.actions, isNotEmpty);
              expect(
                tester.getTopLeft(find.byWidget(result.actions.first)).dx,
                24,
              );
            }
            expect(find.text('Check again'), findsNothing);
            if (surface != 'security-guide') {
              expect(
                find.text("Your wallet data didn't pass its check"),
                surface == 'cleanup' ? findsNothing : findsOneWidget,
              );
            }
            if (surface == 'cleanup') {
              expect(
                find.textContaining('Close and reopen this app'),
                findsOneWidget,
              );
            }
            await expectLater(
              tester,
              meetsGuideline(labeledTapTargetGuideline),
            );
            await expectLater(
              tester,
              meetsGuideline(androidTapTargetGuideline),
            );
            if (const bool.fromEnvironment('UIUX_ROUND2_CAPTURE')) {
              final image =
                  boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary;
              await tester.runAsync(() async {
                final raster = await image.toImage();
                final png = await raster.toByteData(
                  format: ui.ImageByteFormat.png,
                );
                final destination = File(
                  '../artifacts/flutter-captures/recovery-$surface-${brightness.name}-${compact ? '320-200' : '390'}.png',
                );
                await destination.parent.create(recursive: true);
                await destination.writeAsBytes(png!.buffer.asUint8List());
                raster.dispose();
              });
            }
            if (surface.endsWith('guide') && !compact) {
              final firstStep = surface == 'device-guide'
                  ? ScreenCopy.keepRecoveryBackupStep
                  : ScreenCopy.freshWalletStep;
              expect(find.text(firstStep), findsOneWidget);
              expect(
                find.bySemanticsLabel(ScreenCopy.numberedStep(1, firstStep)),
                findsOneWidget,
              );
            }
            if (surface == 'exposure-guide') {
              if (!compact) {
                expect(
                  find.text(
                    'Keep your secret passphrase off connected devices',
                  ),
                  findsOneWidget,
                );
                expect(
                  find.text('Review a phone or wallet data problem'),
                  findsOneWidget,
                );
              }
              await tester.scrollUntilVisible(
                vaultControl(VaultSemanticIds.recoveryDetails),
                200,
              );
              await tester.pumpAndSettle();
              await tester.ensureVisible(
                vaultControl(VaultSemanticIds.recoveryDetails),
              );
              await tester.pumpAndSettle();
              expect(
                find.text(ScreenCopy.fullRecoverySteps).hitTestable(),
                findsOneWidget,
              );
              await tester.tap(vaultControl(VaultSemanticIds.recoveryDetails));
              await tester.pumpAndSettle();
              expect(find.byType(BottomSheet), findsOneWidget);
              expect(
                find.descendant(
                  of: find.byType(BottomSheet),
                  matching: find.text(ScreenCopy.fullRecoverySteps),
                ),
                findsOneWidget,
              );
              await tester.scrollUntilVisible(
                find.textContaining('If protected access still works'),
                250,
                scrollable: find.byType(Scrollable).last,
              );
              expect(
                find.textContaining('Otherwise, restore the old wallet'),
                findsOneWidget,
              );
              await tester.tap(vaultControl(VaultSemanticIds.actionClose));
              await tester.pumpAndSettle();
            }
            if (surface == 'device-guide' && !compact) {
              expect(
                find.text('Recover on another offline phone'),
                findsNothing,
              );
              expect(
                find.text(ScreenCopy.keepUntilRestoredVerified),
                findsOneWidget,
              );
              expect(
                find.text('Secret passphrase may be exposed'),
                findsOneWidget,
              );
            }
            if (surface == 'security-guide') {
              final remove = find.text('Remove vault from this phone');
              await tester.scrollUntilVisible(remove, 200);
              await tester.pumpAndSettle();
              expect(find.text('Danger'), findsOneWidget);
              expect(
                find.ancestor(of: remove, matching: find.byType(VaultSurface)),
                findsOneWidget,
              );
            }
            final terminal = vaultControl(
              surface.endsWith('guide')
                  ? (surface == 'security-guide'
                        ? VaultSemanticIds.actionBack
                        : VaultSemanticIds.setupBackToCheck)
                  : VaultSemanticIds.recoverySteps,
            );
            if (surface == 'security-guide') {
              final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
              expect(scaffold.bottomNavigationBar, isNull);
              expect(find.text('Protect a fresh wallet'), findsNothing);
            } else {
              await tester.ensureVisible(terminal);
            }
            await tester.pumpAndSettle();
            expect(terminal.hitTestable(), findsOneWidget);
            if (surface.endsWith('guide')) {
              await tester.tap(terminal);
              await tester.pumpAndSettle();
              expect(
                app.stage,
                surface == 'security-guide'
                    ? AppStage.shell
                    : AppStage.storageBlocked,
              );
            } else {
              await tester.tap(terminal);
              await tester.pumpAndSettle();
              expect(app.stage, AppStage.recoveryGuide);
              if (surface == 'cleanup') {
                expect(
                  find.textContaining('Close and reopen this app'),
                  findsOneWidget,
                );
              }
            }
            expect(
              phrase.launches,
              hasLength(surface == 'security-guide' ? 0 : 1),
            );
            expect(account.reveals, isEmpty);
            expect(request.starts, isEmpty);
            expect(address.starts, isEmpty);
            expect(tester.takeException(), isNull);
          } finally {
            semantics.dispose();
          }
        });
      }
    }
  }
}
