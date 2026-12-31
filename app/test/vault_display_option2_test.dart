import 'support/sheet_exit.dart';
import 'support/wallet_display_lookup_fake.dart';

import 'package:flutter/rendering.dart';

import 'dart:ui' show Tristate;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/vault_icons.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';

import 'dart:async';

import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';

import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'hidden_vault_notice_test.dart' show mountSettings, tapHiddenVault;
import 'support/vault_semantic_finders.dart';
import 'support/connection_state_fake.dart';
import 'support/design_capture.dart';

import 'package:vizor_vault/core/copy/screen_copy.dart';

void main() {
  setUpAll(loadCaptureFonts);
  Future<Object?> summary(MethodCall call) async => switch (call.method) {
    'walletSelectionSession' => {
      'version': 1,
      'session': WalletSelectionController.latest ?? 'ab00000000000000',
    },
    'selectedWalletSummary' => {'version': 2, 'number': 1, 'count': 2},
    'selectedWalletDisplayIdentity' => const DisplayProjectionFixture(
      shortId: 'A3B6 9B12',
      name: 'Calm Owl',
      avatar: 6,
    ).wire,
    _ => throw MissingPluginException(),
  };
  for (final (hidden, brightness) in [
    (false, Brightness.light),
    (true, Brightness.light),
    (true, Brightness.dark),
  ]) {
    testWidgets('connected Settings capture hidden=$hidden $brightness', (
      tester,
    ) async {
      final viewport = (
        name: '390-${brightness.name}',
        size: const Size(390, 844),
        textScale: 1.0,
        brightness: brightness,
      );
      configureCaptureViewport(tester, viewport, safeArea: true);
      final service = ConnectionFake();
      final connections = ConnectionStateController(service)
        ..onLifecycle(AppLifecycleState.resumed);
      addTearDown(connections.dispose);
      await connections.refresh();
      final boundary = GlobalKey();
      var extra = false;
      final rig = await mountSettings(
        tester,
        captureKey: boundary,
        readyProfile: true,
        profileName: 'Daily spending',
        brightness: brightness,
        connections: connections,
        native: (call) async {
          if (call.method == 'walletSelectionSession') {
            return {'version': 1, 'session': 'aa00000000000000'};
          }
          if (call.method == 'selectedWalletDisplayIdentity') {
            return DisplayProjectionFixture(
              shortId: extra ? '6A6D D350' : 'A3B6 9B12',
              name: 'Calm Owl',
              avatar: extra ? 2 : 6,
            ).wire;
          }
          return summary(call);
        },
      );
      if (hidden) {
        extra = true;
        await tapHiddenVault(tester);
      }
      service.result = const ConnectionObservation(
        support: ConnectionSupport.observed,
        airplaneMode: ConnectionSetting.off,
        wifi: ConnectionSetting.on,
        bluetooth: ConnectionSetting.off,
        locationServices: ConnectionSetting.off,
        usbDebugging: UsbDebuggingSetting.unknown,
      );
      await connections.refresh();
      await tester.pumpAndSettle();
      final hints = <String, String?>{};
      for (final id in [VaultSemanticIds.passphraseEntry]) {
        final row = vaultControl(id);
        final properties = tester.widget<Semantics>(row).properties;
        expect(properties.enabled, isFalse);
        expect(properties.hint, ScreenCopy.connectedToNetwork);
        hints[id] = properties.hint;
        expect(
          find.descendant(
            of: row,
            matching: find.byWidgetPredicate(
              (w) => w is AnimatedOpacity && w.opacity == .4,
            ),
          ),
          findsOneWidget,
        );
      }
      await Scrollable.ensureVisible(
        tester.element(vaultControl(VaultSemanticIds.settingsUnlockMethod)),
        alignment: .3,
      );
      await tester.pumpAndSettle();
      expect(rig.app.homeWalletName, hidden ? 'Calm Owl' : 'Daily spending');
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: '${hidden ? 'B' : 'A'}-settings-connected',
        viewport: viewport,
        primaryControls: const [],
        evidence: {
          'connection': 'wifi on; public synthetic observation',
          'disabledHints': hints,
          'publicFixture': true,
        },
      );
    });
  }
  for (final name in ['Vault 1', 'Daily spending', 'Account 0']) {
    testWidgets('B uses its native persona under A named $name', (
      tester,
    ) async {
      final rig = await mountSettings(
        tester,
        readyProfile: true,
        profileName: name == 'Vault 1' ? null : name,
        native: summary,
      );
      expect(rig.app.homeWalletName, name == 'Vault 1' ? 'Calm Owl' : name);
      await tapHiddenVault(tester);
      expect(rig.app.homeWalletName, 'Calm Owl');
      expect(find.text('Calm Owl'), findsWidgets);
      expect(find.text('Vault 1'), findsNothing);
      expect(
        find.descendant(
          of: vaultControl(VaultSemanticIds.settingsName),
          matching: find.text('Vault'),
        ),
        findsNothing,
      );
      expect(find.text('Daily spending'), findsNothing);
      if (name == 'Account 0') {
        expect(rig.app.returnVaultName, 'Account 0');
        await tapHiddenVault(tester);
        expect(find.text('Return to Account 0?'), findsOneWidget);
      }
    });
  }
  for (final password in [false, true]) {
    testWidgets(
      'A and B share the unlock icon but only A displays its value password=$password',
      (tester) async {
        final rig = await mountSettings(
          tester,
          readyProfile: true,
          usesPassword: password,
          native: summary,
        );
        final rows = [
          VaultSemanticIds.passphraseEntry,
          VaultSemanticIds.settingsUnlockMethod,
          VaultSemanticIds.settingsSigning,
          VaultSemanticIds.settingsSecurityLog,
          VaultSemanticIds.settingsTestnet,
          VaultSemanticIds.retirementEntry,
        ];
        List<Object?> structure(String id) {
          final row = vaultControl(id);
          final data = tester.widget<Semantics>(row).properties;
          return [
            tester
                .widgetList<Icon>(
                  find.descendant(of: row, matching: find.byType(Icon)),
                )
                .map((w) => w.icon)
                .toList(),
            tester
                .widgetList<Text>(
                  find.descendant(of: row, matching: find.byType(Text)),
                )
                .map((w) => w.data)
                .toList(),
            data.enabled,
            data.toggled,
            data.hint,
          ];
        }

        final before = {for (final id in rows) id: structure(id)};
        final expected = password ? VaultIcons.password : VaultIcons.pin;
        expect(
          (before[VaultSemanticIds.settingsUnlockMethod]!.first as List),
          contains(expected),
        );
        final unlock = before[VaultSemanticIds.settingsUnlockMethod]!;
        expect(unlock[1], ['Unlock method', password ? 'Password' : 'PIN']);
        await tapHiddenVault(tester);
        for (final id in rows) {
          final expectedRow = [...before[id]!];
          if (id == VaultSemanticIds.settingsUnlockMethod ||
              id == VaultSemanticIds.settingsSigning) {
            final title = id == VaultSemanticIds.settingsUnlockMethod
                ? 'Unlock method'
                : 'Ask before signing';
            expectedRow[1] = [title];
            expect(tester.getSemantics(vaultControl(id)).label, title);
          }
          expect(structure(id), expectedRow, reason: id);
        }
        expect(rig.app.canManageWalletSecurity, isFalse);
        expect(rig.vault.unlockSettingsReads, greaterThan(1));
      },
    );
  }
  testWidgets(
    'connected A and B use identical dimmed secret and passphrase-account rows',
    (tester) async {
      final service = ConnectionFake();
      final connections = ConnectionStateController(service)
        ..onLifecycle(AppLifecycleState.resumed);
      addTearDown(connections.dispose);
      await connections.refresh();
      final rig = await mountSettings(
        tester,
        readyProfile: true,
        connections: connections,
        native: summary,
      );
      service.result = const ConnectionObservation(
        support: ConnectionSupport.observed,
        airplaneMode: ConnectionSetting.off,
        wifi: ConnectionSetting.on,
        bluetooth: ConnectionSetting.off,
        locationServices: ConnectionSetting.off,
        usbDebugging: UsbDebuggingSetting.unknown,
      );
      await connections.refresh();
      await tester.pumpAndSettle();
      final before = <String, SemanticsProperties>{};
      for (final id in [VaultSemanticIds.passphraseEntry]) {
        before[id] = tester.widget<Semantics>(vaultControl(id)).properties;
      }
      service.result = quietConnections;
      await connections.refresh();
      await tester.pumpAndSettle();
      await tapHiddenVault(tester);
      service.result = const ConnectionObservation(
        support: ConnectionSupport.observed,
        airplaneMode: ConnectionSetting.off,
        wifi: ConnectionSetting.on,
        bluetooth: ConnectionSetting.off,
        locationServices: ConnectionSetting.off,
        usbDebugging: UsbDebuggingSetting.unknown,
      );
      await connections.refresh();
      await tester.pumpAndSettle();
      for (final id in before.keys) {
        final row = vaultControl(id);
        final data = tester.widget<Semantics>(row).properties;
        expect(data.enabled, before[id]!.enabled, reason: id);
        expect(data.hint, before[id]!.hint, reason: id);
        expect(
          find.descendant(
            of: row,
            matching: find.byWidgetPredicate(
              (w) => w is AnimatedOpacity && w.opacity == .4,
            ),
          ),
          findsOneWidget,
        );
        await tester.ensureVisible(row);
        await tester.tap(row);
        await tester.pumpAndSettle();
        expect(find.text('Not available in this vault'), findsNothing);
        expect(find.text('Return to Public vault?'), findsNothing);
        expect(find.byType(BottomSheet), findsOneWidget);
        await tester.tap(vaultControl(VaultSemanticIds.actionClose).last);
        await tester.pumpAndSettle();
      }
      expect(rig.passphrase.launches, hasLength(1));
      expect(rig.passphrase.closures, isEmpty);
    },
  );
  for (final returnSheet in [false, true]) {
    testWidgets(
      'context sheet retires on background without closing the vault return=$returnSheet',
      (tester) async {
        final rig = await mountSettings(
          tester,
          readyProfile: true,
          native: summary,
        );
        await tapHiddenVault(tester);
        if (returnSheet) {
          await tapHiddenVault(tester);
        } else {
          final phrase = vaultControl(VaultSemanticIds.settingsUnlockMethod);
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
                ? await delayed.future
                : DisplayProjectionFixture(
                    shortId: 'A3B6 9B12',
                    avatar: 6,
                    name: 'Public vault',
                  ).wire;
          default:
            throw MissingPluginException();
        }
      },
    );
    extra = true;
    await tapHiddenVault(tester);
    expect(rig.app.hasPassphraseWallet, isTrue);
    expect(rig.app.hasViewingContext, isFalse);
    expect(rig.app.canOpenAccountReveal, isFalse);
    expect(find.text('A3B6 9B12'), findsNothing);
    extra = false;
    // Native retirement supplies a successor while the old projection waits.
    rig.passphrase.selected = WalletContextKind.base;
    delayed.complete(
      DisplayProjectionFixture(
        shortId: '6A6D D350',
        avatar: 2,
        name: 'Moonlit Envoy',
      ).wire,
    );
    await tester.pumpAndSettle();
    await rig.app.refreshInventory();
    await tester.pumpAndSettle();
    expect(rig.app.hasPassphraseWallet, isFalse);
    expect(find.text('A3B6 9B12'), findsWidgets);
    expect(find.text('6A6D D350'), findsNothing);
    expect(rig.app.walletDisplayIdentity?.name, 'Public vault');
    expect(find.text('Moonlit Envoy'), findsNothing);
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
              return DisplayProjectionFixture(
                shortId: extra ? '6A6D D350' : 'A3B6 9B12',
                name: 'Calm Owl',
                avatar: extra ? 2 : 6,
              ).wire;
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
      expect(rig.app.homeWalletName, 'Calm Owl');
      expect(rig.app.homeAvatar?.id, '02');
      final semantics = tester.ensureSemantics();
      try {
        // Security log is not restricted: B opens its own in-memory log.
        for (final id in [
          VaultSemanticIds.settingsName,
          VaultSemanticIds.settingsUnlockMethod,
          VaultSemanticIds.settingsSigning,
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
    'every vault uses the same passphrase-account row and ordinary restricted rows',
    (tester) async {
      final rig = await mountSettings(
        tester,
        readyProfile: true,
        native: summary,
      );
      expect(find.text('Passphrase account'), findsOneWidget);
      expect(find.textContaining('Other vaults stay'), findsNothing);
      await tapHiddenVault(tester);
      expect(rig.app.hasPassphraseWallet, isTrue);
      expect(find.text('Passphrase account'), findsOneWidget);
      expect(find.text('Hidden vault'), findsNothing);
      expect(find.text('Public vault'), findsNothing);
      expect(find.text('Vault'), findsWidgets);
      final phrase = vaultControl(VaultSemanticIds.settingsUnlockMethod);
      await tester.ensureVisible(phrase);
      await tester.tap(phrase);
      await tester.pumpAndSettle();
      expect(find.text('Not available in this vault'), findsOneWidget);
      expect(
        find.text("This option can't be used in the current vault."),
        findsOneWidget,
      );
      await expectSheetExit(
        tester,
        find.text('Not available in this vault'),
        () => tester.tap(find.text('Done')),
      );
      await tester.pumpAndSettle();
      expect(rig.app.hasPassphraseWallet, isTrue);
      expect(rig.passphrase.closures, isEmpty);
    },
  );

  testWidgets(
    'return confirmation cancels without closing and returns through existing close',
    (tester) async {
      final rig = await mountSettings(
        tester,
        readyProfile: true,
        native: summary,
      );
      await tapHiddenVault(tester);
      await tapHiddenVault(tester);
      expect(find.text('Return to Public vault?'), findsOneWidget);
      expect(rig.passphrase.closures, isEmpty);
      await expectSheetExit(
        tester,
        find.text('Return to Public vault?'),
        () => tester.tap(find.text('Cancel')),
      );
      await tester.pumpAndSettle();
      expect(rig.app.hasPassphraseWallet, isTrue);
      await tapHiddenVault(tester);
      await expectSheetExit(
        tester,
        find.text('Return to Public vault?'),
        () => tester.tap(find.text('Return')),
      );
      await tester.pumpAndSettle();
      expect(rig.passphrase.closures, hasLength(1));
      expect(rig.app.hasPassphraseWallet, isFalse);
    },
  );
}
