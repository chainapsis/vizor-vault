import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/app/app_controller.dart';

/// Follows the newly explicit user steps; it never mutates a route or admission.
Future<void> restoreThroughPreparation(AppController app) async {
  await app.beginRestore();
  if (app.stage != AppStage.checklist) {
    return;
  }
  app.continueSetupIntroduction();
  await app.inspectProtection();
  if (app.stage != AppStage.protection) {
    return;
  }
  await app.launchRecovery(RecoveryMode.restore);
  if (app.setupReadyPending) {
    app.openCompletedVault();
    if (app.setupConnectActive) await app.deferSetupConnection();
  }
}
