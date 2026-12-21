import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/core/native/custody_fault.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/storage/vault_problem.dart';

import 'retirement_controller_test.dart' show RetirementRig, settle;
import 'support/design_capture.dart' show loadCaptureFonts;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  late RetirementRig rig;
  setUp(() async {
    rig = RetirementRig();
    await rig.app.refreshInventory();
  });
  tearDown(() => rig.dispose());

  Future<void> enterOrigin(String origin) async {
    if (origin == 'settings') {
      rig.app.selectSection(AppSection.settings);
    } else if (origin == 'storage') {
      rig.vault.state = VaultState.inconsistent;
      rig.vault.profile = null;
      await rig.app.refreshInventory();
      expect(rig.app.stage, AppStage.storageBlocked);
    }
  }

  void expectOrigin(String origin) {
    expect(
      rig.app.stage,
      origin == 'storage' ? AppStage.storageBlocked : AppStage.shell,
    );
    expect(
      rig.app.section,
      origin == 'settings' ? AppSection.settings : AppSection.home,
    );
  }

  for (final origin in ['home', 'settings', 'storage']) {
    for (final removalFirst in [true, false]) {
      for (final systemBack in [false, true]) {
        test('$origin repeated guidance/removal links exit to origin '
            'removalFirst=$removalFirst systemBack=$systemBack', () async {
          await enterOrigin(origin);
          final reads = rig.vault.inspections;
          final authentications = rig.vault.authenticatedInspections;
          if (removalFirst) {
            rig.app.openRetirement();
          } else {
            rig.app.openRecoveryGuide();
          }
          final problem = rig.app.guideProblem;
          for (var repeat = 0; repeat < 3; repeat++) {
            if (removalFirst) {
              expect(rig.app.stage, AppStage.retirement);
              rig.app.openRecoveryGuide(topic: RecoveryTopic.phraseExposure);
              expect(rig.app.stage, AppStage.recoveryGuide);
              rig.app.openRetirement();
              await settle();
              expect(rig.app.stage, AppStage.retirement);
            } else {
              expect(rig.app.stage, AppStage.recoveryGuide);
              rig.app.openRetirement();
              expect(rig.app.stage, AppStage.retirement);
              rig.app.openRecoveryGuide(topic: RecoveryTopic.phraseExposure);
              await settle();
              expect(rig.app.stage, AppStage.recoveryGuide);
              expect(rig.app.recoveryTopic, RecoveryTopic.phraseExposure);
              expect(rig.app.guideProblem, same(problem));
              expect(rig.app.guideFromStorage, origin == 'storage');
            }
          }
          if (systemBack) {
            await rig.app.goBack();
          } else if (removalFirst) {
            await rig.app.closeRetirement();
          } else {
            await rig.app.closeRecoveryGuide();
          }
          expectOrigin(origin);
          expect(rig.retirement.launches, isEmpty);
          expect(rig.vault.inspections, reads);
          expect(rig.vault.authenticatedInspections, authentications);
        });
      }
    }
  }

  test(
    'a late custody fault wins when a cross-link unwinds to removal',
    () async {
      final read = Completer<AccountDisplay>();
      rig.account.onReveal = () => read.future;
      rig.app.openAccountReveal();
      rig.app.acknowledgeAccount(true);
      final reveal = rig.app.revealAccount();
      await settle();
      await rig.app.closeAccountReveal();
      rig.app.openRetirement();
      rig.app.openRecoveryGuide(topic: RecoveryTopic.phraseExposure);
      read.completeError(const CustodyFault.corrupt());
      await reveal;
      rig.app.openRetirement();
      await settle();
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(rig.app.custodyFault?.kind, CustodyFaultKind.corrupt);
      expect(rig.app.canLaunchRetirement, isFalse);
      expect(rig.retirement.launches, isEmpty);
    },
  );
}
