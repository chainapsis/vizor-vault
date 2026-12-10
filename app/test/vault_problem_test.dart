import 'package:vizor_vault/core/copy/model_copy.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/app/storage/vault_problem.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';

void main() {
  setUpAll(loadCaptureFonts);
  test(
    'markerless iOS custody explains the previous installation and next step',
    () {
      const problem = VaultProblem.observation(
        VaultProblemKind.inconsistent,
        inspectionCode: VaultInspectionCode.iosMarkerMissing,
      );
      expect(problem.title, 'Wallet data from a previous installation remains');
      expect(
        problem.description,
        contains('If you have your secret passphrase'),
      );
      expect(
        problem.description,
        contains('remove the wallet from this phone and start again'),
      );
      expect(problem.canInspect, isTrue);
    },
  );

  test('other inconsistent records retain the existing diagnosis', () {
    const problem = VaultProblem.observation(
      VaultProblemKind.inconsistent,
      inspectionCode: VaultInspectionCode.iosPolicyMismatch,
    );
    expect(problem.title, 'Wallet records do not match');
    expect(problem.description, isNot(contains('previous installation')));
  });

  test('process storage faults require restart without changing admission', () {
    const restart = VaultProblem.observation(
      VaultProblemKind.unavailable,
      inspectionCode: VaultInspectionCode.channelStorage,
    );
    const recoverable = VaultProblem.observation(VaultProblemKind.unavailable);
    expect(restart.requiresRestart, isTrue);
    expect(restart.canInspect, isTrue);
    expect(recoverable.requiresRestart, isFalse);
  });

  for (final viewport in captureViewports) {
    testWidgets('previous installation removal guidance ${viewport.name}', (
      tester,
    ) async {
      configureCaptureViewport(tester, viewport, safeArea: true);
      final signer = VaultController(CustodyObservationNative());
      final vault = MemoryVaultService()
        ..onInventory = () async => VaultInventory.fromNative({
          'version': 1,
          'state': 'inconsistent',
          'inspectionCode': 'IOS-M03',
          'recoveryEligible': false,
        });
      final app = AppController(
        signer,
        vaultService: vault,

        passphraseService: PassphraseFake(sessions: vault.sessions),
        retirementService: RecordingRetirementService(),
        networkService: RemovalNetworkService(),
      );
      addTearDown(() {
        app.dispose();
        signer.dispose();
      });
      await app.refreshInventory();
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            theme: buildAppTheme(viewport.brightness),
            debugShowCheckedModeBanner: false,
            home: ProductShell(controller: app),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Wallet data from a previous installation remains'),
        findsOneWidget,
      );
      expect(find.text('Remove vault from this phone'), findsNothing);
      expect(find.text('Review recovery steps'), findsOneWidget);
      expect(find.text('Create wallet'), findsNothing);
      expect(find.text('IOS-M03'), findsNothing);
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'previous-installation-custody',
        viewport: viewport,
        primaryControls: ['Check again', 'Review recovery steps'],
      );
    });
  }
}
