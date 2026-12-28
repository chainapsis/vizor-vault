import 'support/credential_terminal_fixture.dart';

import 'package:vizor_vault/core/copy/vault_copy.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/retirement_diagnostic.dart';
import 'package:vizor_vault/features/wallet/native/retirement_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/wallet/screens/retirement_screen.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart'
    show VaultSupportDetails;
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';

const diagnostic = {
  'version': 1,
  'phase': 'retirement-keychain-delete',
  'osStatus': -25308,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('fixed phases and raw signed/unsigned statuses are bounded', () {
    for (final phase in RetirementDiagnostic.phases) {
      expect(
        RetirementDiagnostic.tryParse({'version': 1, 'phase': phase})?.phase,
        phase,
      );
    }
    expect(RetirementDiagnostic.tryParse(diagnostic)?.osStatus, -25308);
    expect(
      RetirementDiagnostic.tryParse({
        'version': 1,
        'phase': 'retirement-final-inventory',
        'osStatus': 0,
      })?.osStatus,
      0,
    );
    expect(
      RetirementDiagnostic.tryParse({
        'version': 1,
        'phase': 'retirement-viewing-invalidate',
        'nativeStatus': 4294967295,
      })?.nativeStatus,
      4294967295,
    );
    for (final invalid in <Object?>[
      null,
      {},
      {...diagnostic, 'version': 1.0},
      {...diagnostic, 'version': true},
      {...diagnostic, 'phase': 'provider-private'},
      {...diagnostic, 'message': 'private'},
      {...diagnostic, 'osStatus': '-25308'},
      {...diagnostic, 'osStatus': false},
      {...diagnostic, 'osStatus': -2147483649},
      {...diagnostic, 'osStatus': 2147483648},
      {...diagnostic, 'osStatus': null},
      {...diagnostic, 'nativeStatus': 2},
      {...diagnostic, 'phase': 'retirement-dismissal'},
      {'version': 1, 'phase': 'retirement-network-reset', 'nativeStatus': -1},
      {
        'version': 1,
        'phase': 'retirement-network-reset',
        'nativeStatus': 4294967296,
      },
      {'version': 1, 'phase': 'retirement-network-reset', 'nativeStatus': 2.0},
    ]) {
      expect(
        RetirementDiagnostic.tryParse(invalid),
        isNull,
        reason: '$invalid',
      );
    }
  });

  test(
    'only allowed removal errors carry typed details, never provider text',
    () async {
      const channel = MethodChannel('com.keplr.vizor.vault/native');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => mockCredentialMethods(messenger, channel, null));
      final service = PlatformRetirementClient(
        credentialOperations: const TerminalCredentialRunner(),
      );
      for (final code in [
        'vault_storage',
        'vault_cancelled',
        'vault_busy',
        'provider-private',
      ]) {
        mockCredentialMethods(
          messenger,
          channel,
          (_) async => throw PlatformException(
            code: code,
            message: 'must not be shown',
            details: diagnostic,
          ),
        );
        await expectLater(
          service.launch('ab' * 32),
          throwsA(
            isA<NativeFailure>().having(
              (e) => e.retirementDiagnostic?.osStatus,
              'status',
              const {'vault_storage', 'vault_cancelled'}.contains(code)
                  ? -25308
                  : null,
            ),
          ),
        );
      }
      mockCredentialMethods(
        messenger,
        channel,
        (_) async => throw PlatformException(
          code: 'vault_storage',
          details: {...diagnostic, 'payload': 'must not be shown'},
        ),
      );
      await expectLater(
        service.launch('ab' * 32),
        throwsA(
          isA<NativeFailure>().having(
            (e) => e.retirementDiagnostic,
            'expanded details',
            isNull,
          ),
        ),
      );
    },
  );

  testWidgets(
    'diagnosed native cancellation preserves custody and shows support cause without a storage fault',
    (tester) async {
      final signer = VaultController(CustodyObservationNative());
      final retirement = RecordingRetirementService();
      final app = AppController(
        signer,
        passphraseService: PassphraseFake(),
        retirementService: retirement,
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
      app.openRetirement();
      retirement.onLaunch = (_) => Future.error(
        NativeFailure(
          'vault_cancelled',
          retirementDiagnostic: RetirementDiagnostic.tryParse({
            'version': 1,
            'phase': 'retirement-cancel-presentation',
          }),
        ),
      );
      await app.launchRetirement();
      expect(retirement.cancellations, isEmpty);
      expect(
        AppCopy.optional(app.retirementMessage),
        contains('Removal cancelled.'),
      );
      expect(app.canLaunchRetirement, isTrue);
      expect(app.inventory?.state, VaultState.locked);
      expect(app.custodyFault, isNull);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: RetirementScreen(
            controller: app,
            accountName: AccountDisplayName.fromLocalInput('Travel vault'),
          ),
        ),
      );
      expect(
        find.text(
          'This removes Travel vault from this phone. Keep its secret passphrase to restore it.',
        ),
        findsOneWidget,
      );
      expect(
        find.text('Removal phase: retirement-cancel-presentation'),
        findsNothing,
      );
      await tester.ensureVisible(
        vaultControl(VaultSemanticIds.reviewSupportDetails),
      );
      await tester.tap(vaultControl(VaultSemanticIds.reviewSupportDetails));
      await tester.pumpAndSettle();
      expect(
        find.text('Removal phase: retirement-cancel-presentation'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'first failure survives replay and is visible only in support details',
    (tester) async {
      final signer = VaultController(CustodyObservationNative());
      final retirement = RecordingRetirementService();
      final app = AppController(
        signer,
        passphraseService: PassphraseFake(),
        retirementService: retirement,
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
      app.openRetirement();
      retirement.onLaunch = (_) => Future.error(
        NativeFailure(
          'vault_storage',
          retirementDiagnostic: RetirementDiagnostic.tryParse(diagnostic),
        ),
      );
      retirement.onCancel = (_) => Future.error(
        NativeFailure(
          'vault_storage',
          retirementDiagnostic: RetirementDiagnostic.tryParse({
            'version': 1,
            'phase': 'retirement-witness-close',
          }),
        ),
      );
      await app.launchRetirement();
      expect(app.retirementDiagnostic?.osStatus, -25308);
      expect(
        app.storageProblem.retirementDiagnostic?.phase,
        'retirement-keychain-delete',
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: RetirementScreen(
            controller: app,
            accountName: app.accountDisplayName,
          ),
        ),
      );
      expect(find.byType(VaultSupportDetails), findsOneWidget);
      expect(
        find.bySemanticsIdentifier(VaultSemanticIds.actionClose),
        findsOneWidget,
      );
      expect(
        find.bySemanticsIdentifier(VaultSemanticIds.actionPageClose),
        findsNothing,
      );
      expect(
        find.text('Removal phase: retirement-keychain-delete'),
        findsNothing,
      );
      await tester.ensureVisible(
        vaultControl(VaultSemanticIds.reviewSupportDetails),
      );
      await tester.tap(vaultControl(VaultSemanticIds.reviewSupportDetails));
      await tester.pumpAndSettle();
      expect(
        find.text('Removal phase: retirement-keychain-delete'),
        findsOneWidget,
      );
      expect(find.text('Keychain OSStatus: -25308'), findsOneWidget);
      expect(find.text('Native status: 2'), findsNothing);
      expect(app.canLaunchRetirement, isFalse);
      expect(app.canCheckRetirement, isFalse);
      expect(
        AppCopy.optional(app.retirementMessage),
        contains('This removal step could not be closed safely'),
      );
      expect(tester.takeException(), isNull);
    },
  );
}
