import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'vault_semantic_finders.dart';

import 'dart:async';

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
  await launchRecoveryThroughLock(app, RecoveryMode.restore);
}

/// Supplies the public UI actions in controller-only tests; native authority is
/// still admitted, acknowledged, continued and drained through the real seam.
Future<void> launchRecoveryThroughLock(
  AppController app,
  RecoveryMode mode,
) async {
  final flow = app.setupFlow;
  final issued = <SetupFlowSnapshot>{};
  void advance() {
    final frame = flow.publicFrame;
    if (frame == null || !issued.add(frame)) return;
    unawaited(() async {
      await flow.acknowledgeFrame(frame);
      if (identical(flow.publicFrame, frame)) await flow.continueFlow();
    }());
  }

  flow.addListener(advance);
  try {
    final running = app.launchRecovery(mode);
    advance();
    await running;
  } finally {
    flow.removeListener(advance);
  }
}

/// Widget actors still tap the real public Continue; no native choice bypass.
Future<void> continueSetupLockThroughUi(WidgetTester tester) async {
  await tester.pumpAndSettle();
  if (vaultControl(VaultSemanticIds.screenSetupLock).evaluate().isEmpty) return;
  await tester.tap(vaultControl(VaultSemanticIds.setupLockContinue));
  await tester.pumpAndSettle();
}
