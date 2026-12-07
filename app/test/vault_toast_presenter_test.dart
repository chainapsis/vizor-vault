import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_toast_presenter.dart';
import 'package:vizor_vault/core/copy/app_copy.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_toast.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/toast_timing_client.dart';
import 'package:vizor_vault/features/recovery/screens/phrase_screen.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/design_capture.dart';

const _toast = ValueKey('vault-toast-card');

class _Timing implements ToastTimingClient {
  int calls = 0;
  @override
  Future<Duration> recommendedDuration() async {
    calls++;
    return const Duration(seconds: 4);
  }
}

Widget _host(RetirementRig rig, _Timing timing) => MaterialApp(
  theme: buildAppTheme(Brightness.light),
  home: ListenableBuilder(
    listenable: rig.app,
    builder: (context, _) {
      final app = rig.app;
      return VaultToastHost(
        key: ValueKey(app.walletPresentationEpoch),
        enabled:
            app.hasLockedVault &&
            app.hasViewingContext &&
            app.stage == AppStage.shell,
        nativeCovered: app.nativePresentationCovered,
        contextToken: (app.section, app.stage),
        timingClient: timing,
        child: VaultToastPresenter(
          controller: app,
          child: app.stage == AppStage.phraseView
              ? PhraseScreen(
                  controller: app,
                  accountName: app.accountDisplayName,
                  preparing: const Scaffold(body: Text('Public shell')),
                )
              : const Scaffold(
                  body: Column(
                    children: [
                      VaultToastAnchor(
                        child: SizedBox(height: 100, width: double.infinity),
                      ),
                      Text('Public shell'),
                    ],
                  ),
                ),
        ),
      );
    },
  ),
);

Future<void> _paint(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  setUpAll(loadCaptureFonts);

  Future<RetirementRig> prepare(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final rig = RetirementRig();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await rig.dispose();
    });
    await rig.app.refreshInventory();
    rig.app.selectSection(AppSection.settings);
    return rig;
  }

  testWidgets(
    'ProductShell retires a toast when Settings opens retirement in the same route',
    (tester) async {
      final rig = await prepare(tester);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: rig.app),
        ),
      );
      rig.vault.onConfigureBiometrics = () async =>
          throw const NativeFailure('vault_expired');
      await rig.app.configureVaultBiometrics();
      await _paint(tester);
      expect(find.byKey(_toast), findsOneWidget);
      expect(rig.app.canOpenRetirement, isTrue);
      final route = ModalRoute.of(tester.element(find.byKey(_toast)));
      rig.app.openRetirement();
      await _paint(tester);
      expect(rig.app.stage, AppStage.retirement);
      expect(rig.app.section, AppSection.settings);
      expect(
        ModalRoute.of(tester.element(find.byType(VaultToastPresenter))),
        same(route),
      );
      expect(find.byKey(_toast), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'phrase completion stays quiet through a slow native inventory observation',
    (tester) async {
      final rig = await prepare(tester);
      final timing = _Timing();
      await tester.pumpWidget(_host(rig, timing));
      final observation = Completer<VaultInventory>();
      var reads = 0;
      rig.vault.onInventory = () {
        reads++;
        return observation.future;
      };
      rig.app.openPhraseView();
      rig.app.acknowledgePhrase(true);
      final viewing = rig.app.launchPhraseView();
      await _paint(tester);
      expect(reads, 1);
      expect(rig.app.phraseMessage, isNull);
      expect(rig.app.inventoryBusy, isTrue);
      expect(find.byKey(_toast), findsNothing);
      expect(timing.calls, 0);
      observation.complete(
        VaultInventory.fromNative({
          'version': 1,
          'state': 'locked',
          'profile': 'android-strongbox',
          'recoveryEligible': true,
        }),
      );
      await viewing;
      await _paint(tester);
      expect(rig.app.stage, AppStage.shell);
      expect(rig.app.section, AppSection.settings);
      expect(rig.app.inventoryBusy, isFalse);
      expect(find.text('Secret passphrase hidden.'), findsNothing);
      expect(timing.calls, 0);
      rig.app.selectSection(AppSection.settings);
      await _paint(tester);
      expect(timing.calls, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('native hidden-vault opening stays quiet after native cover', (
    tester,
  ) async {
    final rig = await prepare(tester);
    final timing = _Timing();
    await tester.pumpWidget(_host(rig, timing));
    final returned = Completer<PassphraseOutcome>();
    rig.passphrase.onLaunch = () => returned.future;
    final opening = rig.app.openPassphraseWallet();
    await tester.pump();
    expect(rig.app.nativePresentationCovered, isTrue);
    expect(find.byKey(_toast), findsNothing);
    rig.passphrase.selected = WalletContextKind.passphrase;
    returned.complete(PassphraseOutcome.opened);
    await opening;
    await _paint(tester);
    expect(rig.app.passphraseMessage, isNull);
    expect(find.text('Hidden vault opened.'), findsNothing);
    expect(timing.calls, 0);
    rig.app.selectSection(AppSection.settings);
    await _paint(tester);
    expect(timing.calls, 0);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(_toast), findsNothing);
    rig.app.selectSection(AppSection.settings);
    await _paint(tester);
    expect(find.byKey(_toast), findsNothing);
    expect(rig.app.passphraseMessage, isNull);
  });

  for (final failure in <String?>[null, 'vault_cancelled', 'vault_denied']) {
    testWidgets('deliberate hidden-vault cancellation is quiet $failure', (
      tester,
    ) async {
      final rig = await prepare(tester);
      final timing = _Timing();
      await tester.pumpWidget(_host(rig, timing));
      final returned = Completer<PassphraseOutcome>();
      var contextReads = 0;
      rig.passphrase.onContext = () async {
        contextReads++;
        return rig.passphrase.selected;
      };
      rig.passphrase.onLaunch = () => returned.future;
      final opening = rig.app.openPassphraseWallet();
      await _paint(tester);
      expect(rig.app.nativePresentationCovered, isTrue);
      expect(find.byKey(_toast), findsNothing);
      if (failure == null) {
        returned.complete(PassphraseOutcome.cancelled);
      } else {
        returned.completeError(NativeFailure(failure));
      }
      await opening;
      await _paint(tester);
      expect(rig.app.hasPassphraseWallet, isFalse);
      expect(rig.app.passphraseMessage, isNull);
      expect(rig.app.nativePresentationCovered, isFalse);
      expect(find.byKey(_toast), findsNothing);
      expect(find.text('Opening cancelled.'), findsNothing);
      expect(timing.calls, 0);
      if (failure == null) expect(contextReads, greaterThan(0));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('phrase return stays quiet and unsafe retry stays inline', (
    tester,
  ) async {
    final rig = await prepare(tester);
    final timing = _Timing();
    await tester.pumpWidget(_host(rig, timing));
    rig.app.openPhraseView();
    rig.app.acknowledgePhrase(true);
    await rig.app.launchPhraseView();
    await _paint(tester);
    expect(rig.phrase.launches, hasLength(1));
    expect(rig.app.stage, AppStage.shell);
    expect(rig.app.section, AppSection.settings);
    expect(rig.app.phraseMessage, isNull);
    expect(find.text('Secret passphrase hidden.'), findsNothing);
    expect(timing.calls, 0);
    rig.app.selectSection(AppSection.settings);
    await _paint(tester);
    expect(timing.calls, 0);

    rig.phrase.onLaunch = () async =>
        throw const NativeFailure('vault_recovery_screenshot_exposure');
    rig.app.openPhraseView();
    rig.app.acknowledgePhrase(true);
    await rig.app.launchPhraseView();
    await _paint(tester);
    expect(rig.app.phraseMessage, AppMessage.phraseScreenshotExposure);
    expect(find.byType(PhraseScreen), findsOneWidget);
    expect(find.byKey(_toast), findsNothing);
    expect(find.text('Secret passphrase hidden.'), findsNothing);
    expect(
      find.descendant(
        of: find.byType(PhraseScreen),
        matching: find.text(
          AppCopy.message(AppMessage.phraseScreenshotExposure),
        ),
      ),
      findsWidgets,
    );
    expect(timing.calls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('repeated native error after a null reset emits again', (
    tester,
  ) async {
    final rig = await prepare(tester);
    final timing = _Timing();
    await tester.pumpWidget(_host(rig, timing));
    rig.vault.onConfigureBiometrics = () async =>
        throw const NativeFailure('vault_expired');
    for (var attempt = 1; attempt <= 2; attempt++) {
      await rig.app.configureVaultBiometrics();
      await _paint(tester);
      expect(
        rig.app.walletSecurityMessage,
        AppMessage.vaultBiometricsChangeFailed,
      );
      expect(
        find.text(AppCopy.message(AppMessage.vaultBiometricsChangeFailed)),
        findsOneWidget,
      );
      expect(timing.calls, attempt);
      rig.app.selectSection(AppSection.settings);
      await _paint(tester);
      expect(timing.calls, attempt);
    }
    expect(rig.app.stage, AppStage.shell);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'native credential change still presents completion after native cover',
    (tester) async {
      final rig = await prepare(tester);
      final timing = _Timing();
      await tester.pumpWidget(_host(rig, timing));
      final returned = Completer<PasscodeChangeOutcome>();
      rig.vault.onChangePasscode = (_) => returned.future;
      final changing = rig.app.changeVaultCredential();
      await tester.pump();
      expect(rig.app.nativePresentationCovered, isTrue);
      expect(find.byKey(_toast), findsNothing);
      returned.complete(PasscodeChangeOutcome.changed);
      await changing;
      await _paint(tester);
      expect(rig.app.walletSecurityMessage, AppMessage.vaultCredentialChanged);
      expect(find.text('Vault unlock credential changed.'), findsOneWidget);
      expect(timing.calls, 1);
      rig.app.selectSection(AppSection.settings);
      await _paint(tester);
      expect(timing.calls, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'mount does not replay stale completion and lock retires feedback',
    (tester) async {
      final rig = await prepare(tester);
      rig.vault.onChangePasscode = (_) async => PasscodeChangeOutcome.changed;
      await rig.app.changeVaultCredential();
      await rig.app.openPassphraseWallet();
      final timing = _Timing();
      await tester.pumpWidget(_host(rig, timing));
      await _paint(tester);
      expect(rig.app.passphraseMessage, isNull);
      expect(rig.app.walletSecurityMessage, AppMessage.vaultCredentialChanged);
      expect(find.byKey(_toast), findsNothing);
      expect(timing.calls, 0);
      await rig.app.closePassphraseWallet();
      await _paint(tester);
      expect(rig.app.passphraseMessage, isNull);
      expect(find.text('Hidden vault closed.'), findsNothing);
      expect(find.byKey(_toast), findsNothing);
      expect(timing.calls, 0);
      rig.vault.onConfigureBiometrics = () async =>
          throw const NativeFailure('vault_expired');
      await rig.app.configureVaultBiometrics();
      await _paint(tester);
      expect(find.byKey(_toast), findsOneWidget);
      expect(timing.calls, 1);
      await rig.app.lockWallet();
      await _paint(tester);
      expect(rig.vault.walletLocks, 1);
      expect(find.byKey(_toast), findsNothing);
      await rig.app.refreshInventory();
      await _paint(tester);
      expect(find.byKey(_toast), findsNothing);
      expect(timing.calls, 1);
      expect(tester.takeException(), isNull);
    },
  );
}
