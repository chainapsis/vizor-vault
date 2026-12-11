import 'dart:ui' show Tristate;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';

import 'dart:async';

import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'hidden_vault_notice_test.dart' show mountSettings, tapHiddenVault;
import 'support/vault_semantic_finders.dart';

void main() {
  for (final returnSheet in [false, true]) {
    testWidgets(
      'context sheet retires on background without closing the vault return=$returnSheet',
      (tester) async {
        final rig = await mountSettings(tester, readyProfile: true);
        await tapHiddenVault(tester);
        if (returnSheet) {
          await tapHiddenVault(tester);
        } else {
          final phrase = vaultControl(VaultSemanticIds.phraseEntry);
          await tester.ensureVisible(phrase);
          await tester.tap(phrase);
          await tester.pumpAndSettle();
        }
        expect(
          find.text(
            returnSheet
                ? 'Return to Public vault?'
                : 'Not available in this vault',
          ),
          findsOneWidget,
        );
        rig.app.setActive(false);
        await tester.pumpAndSettle();
        expect(find.text('Return to Public vault?'), findsNothing);
        expect(find.text('Not available in this vault'), findsNothing);
        expect(rig.passphrase.closures, isEmpty);
      },
    );
  }
  testWidgets('a delayed projection cannot paint a successor viewing context', (
    tester,
  ) async {
    var extra = false;
    final delayed = Completer<Object?>();
    final rig = await mountSettings(
      tester,
      readyProfile: true,
      native: (call) async {
        switch (call.method) {
          case 'walletSelectionSession':
            return {'version': 1, 'session': 'ac00000000000000'};
          case 'selectedWalletSummary':
            return {'version': 2, 'number': 1, 'count': 2};
          case 'selectedWalletDisplayIdentity':
            return extra
                ? delayed.future
                : {'version': 2, 'shortId': 'A3B6 9B12', 'avatar': 6};
          default:
            throw MissingPluginException();
        }
      },
    );
    extra = true;
    await tapHiddenVault(tester);
    expect(rig.app.hasPassphraseWallet, isTrue);
    expect(find.text('A3B6 9B12'), findsNothing);
    extra = false;
    await rig.app.closePassphraseWallet();
    await tester.pumpAndSettle();
    expect(rig.app.hasPassphraseWallet, isFalse);
    delayed.complete({'version': 2, 'shortId': '6A6D D350', 'avatar': 2});
    await tester.pumpAndSettle();
    expect(find.text('A3B6 9B12'), findsWidgets);
    expect(find.text('6A6D D350'), findsNothing);
    expect(rig.app.homeAvatar?.id, '06');
  });
  testWidgets(
    'both profiles show their own identity and restricted actions expose neutral semantics',
    (tester) async {
      var extra = false;
      final rig = await mountSettings(
        tester,
        readyProfile: true,
        native: (call) async {
          switch (call.method) {
            case 'walletSelectionSession':
              return {'version': 1, 'session': 'ad00000000000000'};
            case 'selectedWalletSummary':
              return {'version': 2, 'number': 1, 'count': 2};
            case 'selectedWalletDisplayIdentity':
              return {
                'version': 2,
                'shortId': extra ? '6A6D D350' : 'A3B6 9B12',
                'avatar': extra ? 2 : 6,
              };
            default:
              throw MissingPluginException();
          }
        },
      );
      expect(find.text('A3B6 9B12'), findsWidgets);
      expect(rig.app.homeAvatar?.id, '06');
      extra = true;
      await tapHiddenVault(tester);
      expect(find.text('6A6D D350'), findsWidgets);
      expect(find.text('A3B6 9B12'), findsNothing);
      expect(rig.app.homeWalletName, 'Vault');
      expect(rig.app.homeAvatar?.id, '02');
      final semantics = tester.ensureSemantics();
      try {
        for (final id in [
          VaultSemanticIds.settingsName,
          VaultSemanticIds.phraseEntry,
          VaultSemanticIds.settingsUnlockMethod,
          VaultSemanticIds.settingsSigning,
          VaultSemanticIds.settingsSecurityLog,
          VaultSemanticIds.settingsTestnet,
          VaultSemanticIds.retirementEntry,
        ]) {
          final row = vaultControl(id);
          await tester.ensureVisible(row);
          await tester.pumpAndSettle();
          expect(
            tester
                .getSemantics(row)
                .getSemanticsData()
                .flagsCollection
                .isEnabled,
            Tristate.isTrue,
          );
          await tester.tap(row);
          await tester.pumpAndSettle();
          expect(find.text('Not available in this vault'), findsOneWidget);
          expect(find.textContaining('Hidden vault'), findsNothing);
          await tester.tap(find.text('Done'));
          await tester.pumpAndSettle();
        }
      } finally {
        semantics.dispose();
      }
      expect(rig.app.hasPassphraseWallet, isTrue);
      expect(rig.passphrase.closures, isEmpty);
    },
  );
  testWidgets(
    'every vault uses the same extra-word row and ordinary restricted rows',
    (tester) async {
      final rig = await mountSettings(tester, readyProfile: true);
      expect(find.text('Open with extra word'), findsOneWidget);
      expect(find.textContaining('Other vaults stay'), findsNothing);
      await tapHiddenVault(tester);
      expect(rig.app.hasPassphraseWallet, isTrue);
      expect(find.text('Open with extra word'), findsOneWidget);
      expect(find.text('Hidden vault'), findsNothing);
      expect(find.text('Public vault'), findsNothing);
      expect(find.text('Vault'), findsWidgets);
      final phrase = vaultControl(VaultSemanticIds.phraseEntry);
      await tester.ensureVisible(phrase);
      await tester.tap(phrase);
      await tester.pumpAndSettle();
      expect(find.text('Not available in this vault'), findsOneWidget);
      expect(
        find.text("This option can't be used in the current vault."),
        findsOneWidget,
      );
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(rig.app.hasPassphraseWallet, isTrue);
      expect(rig.passphrase.closures, isEmpty);
    },
  );

  testWidgets(
    'return confirmation cancels without closing and returns through existing close',
    (tester) async {
      final rig = await mountSettings(tester, readyProfile: true);
      await tapHiddenVault(tester);
      await tapHiddenVault(tester);
      expect(find.text('Return to Public vault?'), findsOneWidget);
      expect(rig.passphrase.closures, isEmpty);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(rig.app.hasPassphraseWallet, isTrue);
      await tapHiddenVault(tester);
      await tester.tap(find.text('Return'));
      await tester.pumpAndSettle();
      expect(rig.passphrase.closures, hasLength(1));
      expect(rig.app.hasPassphraseWallet, isFalse);
    },
  );
}
