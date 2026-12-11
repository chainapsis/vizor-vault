import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/qr/qr_lifetime.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/account/screens/account_screen.dart';
import 'package:vizor_vault/features/recovery/native/phrase_view_client.dart';
import 'package:vizor_vault/features/recovery/screens/phrase_screen.dart';
import 'package:vizor_vault/features/recovery/screens/word_display_screen.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/word_display_actor.dart';
import 'support/current_account_display_fixture.dart';

void main() {
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final state in [AppLifecycleState.hidden, AppLifecycleState.paused]) {
      for (final displayingQr in [false, true]) {
        testWidgets(
          '${platform.name} $state closes account ${displayingQr ? 'QR' : 'confirmation'} within grace',
          (tester) async {
            final rig = RetirementRig(waitForHiddenFrame: () async {});
            addTearDown(rig.dispose);
            final display = AccountDisplay.fromNative(
              currentAccountDisplayFixture(),
              lifetime: const UntimedQrLifetime(),
            );
            addTearDown(display.close);
            rig.account.onReveal = () async => display;
            await rig.app.refreshInventory();
            rig.app.openAccountReveal();
            if (displayingQr) {
              rig.app.acknowledgeAccount(true);
              await rig.app.revealAccount();
            }
            await tester.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(Brightness.light, platform: platform),
                home: ProductShell(controller: rig.app),
              ),
            );
            await tester.pumpAndSettle();
            expect(find.byType(AccountScreen), findsOneWidget);
            expect(
              rig.app.accountDisplay,
              displayingQr ? same(display) : isNull,
            );
            final context = rig.vault.sessions.current!.context;
            final reads = rig.account.reveals.length;
            rig.app.onLifecycle(state);
            await tester.pumpAndSettle();
            expect(find.byType(AccountScreen), findsNothing);
            expect(rig.app.accountDisplay, isNull);
            if (displayingQr) {
              expect(display.isClosed, isTrue);
              expect(rig.account.cancellations, rig.account.reveals);
            }
            expect(rig.vault.sessions.current!.context, context);
            expect(rig.vault.walletLocks, 0);
            rig.app.onLifecycle(AppLifecycleState.resumed);
            await tester.pumpAndSettle();
            expect(find.byType(AccountScreen), findsNothing);
            expect(rig.account.reveals, hasLength(reads));
          },
        );
      }
      for (final displayingWords in [false, true]) {
        testWidgets(
          '${platform.name} $state closes phrase ${displayingWords ? 'words' : 'confirmation'} within grace',
          (tester) async {
            final rig = RetirementRig();
            final words = WordDisplayActor();
            final authorization = Completer<PhraseOutcome>();
            addTearDown(() async {
              if (!authorization.isCompleted) {
                authorization.complete(PhraseOutcome.cancelled);
              }
              await rig.dispose();
              await words.dispose();
            });
            rig.phrase.onLaunch = () => displayingWords
                ? Future.value(PhraseOutcome.readAuthorized)
                : authorization.future;
            rig.phrase.onCancel = () async {
              if (!authorization.isCompleted) {
                authorization.complete(PhraseOutcome.cancelled);
              }
              await words.cancel();
            };
            await rig.app.refreshInventory();
            rig.app.selectSection(AppSection.settings);
            rig.app.openPhraseView();
            await tester.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(Brightness.light, platform: platform),
                home: ProductShell(controller: rig.app, wordClient: words),
              ),
            );
            await tester.pumpAndSettle();
            expect(find.byType(PhraseScreen), findsOneWidget);
            expect(
              find.byType(WordDisplayScreen),
              displayingWords ? findsOneWidget : findsNothing,
            );
            final borrowed = words.delivered;
            expect(rig.phrase.launches, hasLength(1));
            final context = rig.vault.sessions.current!.context;

            rig.app.onLifecycle(state);
            await tester.pumpAndSettle();
            expect(find.byType(PhraseScreen), findsNothing);
            expect(find.byType(WordDisplayScreen), findsNothing);
            if (borrowed != null) expect(borrowed.disposed, isTrue);
            // The word owner and route may join the same idempotent exact cancellation.
            expect(rig.phrase.cancellations, isNotEmpty);
            expect(
              rig.phrase.cancellations.toSet(),
              rig.phrase.launches.toSet(),
            );
            expect(rig.vault.sessions.current!.context, context);
            expect(rig.vault.walletLocks, 0);

            rig.app.onLifecycle(AppLifecycleState.resumed);
            await tester.pumpAndSettle();
            expect(rig.app.stage, AppStage.shell);
            expect(find.byType(PhraseScreen), findsNothing);
            expect(find.byType(WordDisplayScreen), findsNothing);
            expect(rig.phrase.launches, hasLength(1));
          },
        );
      }
    }
  }
}
