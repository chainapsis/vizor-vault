import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/native/custody_fault.dart';
import 'package:vizor_vault/core/native/native_support_diagnostic.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/core/native/retirement_diagnostic.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/storage/vault_problem.dart';
import 'package:vizor_vault/app/storage/vault_problem_details.dart';

NativeSupportDiagnostic diagnostic({
  String phase = 'signing-protected-read',
  String reason = 'auth-failed',
  String? statusField,
  int? status,
}) => NativeSupportDiagnostic.fromNative({
  'version': 1,
  'phase': phase,
  'reason': reason,
  ?statusField: status,
});

Future<void> openDetails(WidgetTester tester, VaultProblem problem) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: Scaffold(
        body: SingleChildScrollView(
          child: VaultProblemDetails(problem: problem),
        ),
      ),
    ),
  );
  expect(find.text('Support code'), findsNothing);
  expect(find.textContaining('status:'), findsNothing);
  await tester.tap(find.text('Details for support'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('support details include current version and network', (
    tester,
  ) async {
    const channel = MethodChannel('com.keplr.vizor.vault/native');
    final epoch = signerNetworkState.epoch + 1;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (call) async => switch (call.method) {
        'appVersion' => {
          'version': 1,
          'name': '0.1.0',
          'build': '2026102084',
          'supportedNetworkUpgrade': 'NU7',
        },
        'networkState' => {'version': 1, 'network': 1, 'epoch': epoch},
        _ => throw MissingPluginException(),
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    await verifyNativeSignerNetwork();

    await openDetails(
      tester,
      VaultProblem.observation(
        VaultProblemKind.corrupt,
        entryInspectionDiagnostic: diagnostic(),
      ),
    );
    expect(find.text('0.1.0 (2026102084)'), findsOneWidget);
    expect(find.text('Mainnet'), findsOneWidget);
    expect(find.text('Network'), findsOneWidget);
    expect(find.text('App version'), findsOneWidget);
  });

  for (final (phase, reason, field, value, label) in [
    (
      'signing-protected-read',
      'auth-failed',
      'osStatus',
      -25293,
      'Keychain OSStatus',
    ),
    ('signing-round-finish', 'storage', 'nativeStatus', 9, 'Native status'),
    (
      'android-decrypt-final',
      'authentication-tag',
      'keystoreStatus',
      7,
      'Keystore status',
    ),
  ]) {
    NativeSupportDiagnostic copy([int? status]) => diagnostic(
      phase: phase,
      reason: reason,
      statusField: field,
      status: status ?? value,
    );
    testWidgets('identical aliases share one $field diagnostic group', (
      tester,
    ) async {
      final first = copy();
      final entry = copy();
      expect(identical(first, entry), isFalse);
      await openDetails(
        tester,
        VaultProblem.custody(
          CustodyFaultKind.corrupt,
          custodyFault: CustodyFault.corrupt(diagnostic: first),
          entryInspectionDiagnostic: entry,
          inventoryDiagnostic: copy(),
        ),
      );
      expect(find.text('Diagnostic: $phase / $reason'), findsOneWidget);
      expect(find.textContaining('inspection diagnostic:'), findsNothing);
      expect(find.text('$label: $value'), findsOneWidget);
    });
    testWidgets('different $field values retain complete groups', (
      tester,
    ) async {
      await openDetails(
        tester,
        VaultProblem.custody(
          CustodyFaultKind.corrupt,
          custodyFault: CustodyFault.corrupt(diagnostic: copy()),
          entryInspectionDiagnostic: copy(value + 1),
        ),
      );
      expect(find.text('Diagnostic: $phase / $reason'), findsOneWidget);
      expect(
        find.text('Vault inspection diagnostic: $phase / $reason'),
        findsOneWidget,
      );
      expect(find.text('$label: $value'), findsOneWidget);
      expect(find.text('$label: ${value + 1}'), findsOneWidget);
    });
  }

  testWidgets('identical diagnostics without statuses appear once', (
    tester,
  ) async {
    await openDetails(
      tester,
      VaultProblem.observation(
        VaultProblemKind.corrupt,
        entryInspectionDiagnostic: diagnostic(),
        inventoryDiagnostic: diagnostic(),
      ),
    );
    expect(
      find.text(
        'Vault inspection diagnostic: signing-protected-read / auth-failed',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Storage inspection diagnostic:'), findsNothing);
  });

  testWidgets('an absent status is distinct from numeric zero', (tester) async {
    await openDetails(
      tester,
      VaultProblem.observation(
        VaultProblemKind.corrupt,
        entryInspectionDiagnostic: diagnostic(phase: 'signing-round-finish'),
        inventoryDiagnostic: diagnostic(
          phase: 'signing-round-finish',
          statusField: 'nativeStatus',
          status: 0,
        ),
      ),
    );
    expect(
      find.text(
        'Vault inspection diagnostic: signing-round-finish / auth-failed',
      ),
      findsOneWidget,
    );
    expect(
      find.text(
        'Storage inspection diagnostic: signing-round-finish / auth-failed',
      ),
      findsOneWidget,
    );
    expect(find.text('Native status: 0'), findsOneWidget);
  });

  for (final (phase, reason) in [
    ('signing-round-approve', 'storage'),
    ('signing-round-finish', 'invalid-input'),
  ]) {
    testWidgets('distinct $phase / $reason survives a later duplicate', (
      tester,
    ) async {
      NativeSupportDiagnostic original() => diagnostic(
        phase: 'signing-round-finish',
        reason: 'storage',
        statusField: 'nativeStatus',
        status: 9,
      );
      await openDetails(
        tester,
        VaultProblem.custody(
          CustodyFaultKind.corrupt,
          custodyFault: CustodyFault.corrupt(diagnostic: original()),
          entryInspectionDiagnostic: diagnostic(
            phase: phase,
            reason: reason,
            statusField: 'nativeStatus',
            status: 9,
          ),
          inventoryDiagnostic: original(),
        ),
      );
      expect(
        find.text('Diagnostic: signing-round-finish / storage'),
        findsOneWidget,
      );
      expect(
        find.text('Vault inspection diagnostic: $phase / $reason'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Storage inspection diagnostic:'),
        findsNothing,
      );
      expect(find.text('Native status: 9'), findsNWidgets(2));
    });
  }

  testWidgets('distinct codes survive an identical diagnostic', (tester) async {
    await openDetails(
      tester,
      VaultProblem.custody(
        CustodyFaultKind.corrupt,
        custodyFault: CustodyFault.corrupt(diagnostic: diagnostic()),
        entryInspectionCode: 'vault_storage',
        entryInspectionDiagnostic: diagnostic(),
        primaryPhraseCode: 'vault_denied',
        inspectionCode: VaultInspectionCode.channelUnavailable,
      ),
    );
    for (final code in [
      'vault_custody_corrupt',
      'vault_storage',
      'vault_denied',
      VaultInspectionCode.channelUnavailable.wireId,
    ]) {
      expect(find.text(code), findsOneWidget);
    }
    expect(
      find.text('Diagnostic: signing-protected-read / auth-failed'),
      findsOneWidget,
    );
    expect(find.textContaining('Vault inspection diagnostic:'), findsNothing);
  });

  testWidgets('removal keeps its own status after alias deduplication', (
    tester,
  ) async {
    NativeSupportDiagnostic copy() =>
        diagnostic(statusField: 'osStatus', status: -25293);
    await openDetails(
      tester,
      VaultProblem.custody(
        CustodyFaultKind.corrupt,
        custodyFault: CustodyFault.corrupt(diagnostic: copy()),
        entryInspectionDiagnostic: copy(),
        inventoryDiagnostic: copy(),
        retirementDiagnostic: RetirementDiagnostic.tryParse({
          'version': 1,
          'phase': 'retirement-keychain-delete',
          'osStatus': -25293,
        }),
      ),
    );
    expect(
      find.text('Diagnostic: signing-protected-read / auth-failed'),
      findsOneWidget,
    );
    expect(
      find.text('Removal phase: retirement-keychain-delete'),
      findsOneWidget,
    );
    expect(find.text('Keychain OSStatus: -25293'), findsNWidgets(2));
  });

  testWidgets('phrase diagnostic retains its separate operation context', (
    tester,
  ) async {
    await openDetails(
      tester,
      VaultProblem.observation(
        VaultProblemKind.corrupt,
        primaryPhraseDiagnostic: diagnostic(),
        inventoryDiagnostic: diagnostic(),
      ),
    );
    expect(
      find.text('Phrase diagnostic: signing-protected-read / auth-failed'),
      findsOneWidget,
    );
    expect(
      find.text(
        'Storage inspection diagnostic: signing-protected-read / auth-failed',
      ),
      findsOneWidget,
    );
  });
}
