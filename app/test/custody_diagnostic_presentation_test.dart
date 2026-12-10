import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/native/custody_fault.dart';
import 'package:vizor_vault/core/native/native_support_diagnostic.dart';
import 'package:vizor_vault/app/storage/vault_problem.dart';
import 'package:vizor_vault/app/storage/vault_problem_details.dart';

void main() {
  for (final (raw, expectedStatus) in <(Map<String, Object>, String)>[
    (
      {
        'version': 1,
        'phase': 'signing-protected-read',
        'reason': 'decode',
        'osStatus': -26275,
      },
      'Keychain OSStatus: -26275',
    ),
    (
      {
        'version': 1,
        'phase': 'signing-custody-validate',
        'reason': 'storage',
        'nativeStatus': 9,
      },
      'Native status: 9',
    ),
    (
      {
        'version': 1,
        'phase': 'android-decrypt-final',
        'reason': 'authentication-tag',
        'keystoreStatus': 7,
      },
      'Keystore status: 7',
    ),
  ]) {
    testWidgets(
      'custody support keeps typed status $expectedStatus collapsed',
      (tester) async {
        final diagnostic = NativeSupportDiagnostic.fromNative(raw);
        final fault = CustodyFault.corrupt(diagnostic: diagnostic);
        final problem = VaultProblem.custody(fault.kind, custodyFault: fault);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: Scaffold(body: VaultProblemDetails(problem: problem)),
          ),
        );
        expect(find.text('Code: vault_custody_corrupt'), findsNothing);
        expect(find.text(expectedStatus), findsNothing);
        await tester.tap(find.text('Details for support'));
        await tester.pumpAndSettle();
        expect(find.text('Code: vault_custody_corrupt'), findsOneWidget);
        expect(
          find.text('Diagnostic: ${diagnostic.phase} / ${diagnostic.reason}'),
          findsOneWidget,
        );
        expect(find.text(expectedStatus), findsOneWidget);
        expect(problem.canInspect, isFalse);
      },
    );
  }

  test(
    'cleanup remains primary while retaining the selected custody fault',
    () {
      const fault = CustodyFault.missing();
      const problem = VaultProblem.cleanup(custodyFault: fault);
      expect(problem.kind, VaultProblemKind.cleanupUncertain);
      expect(problem.canInspect, isFalse);
      expect(problem.custodyFault, same(fault));
      expect(VaultProblemDetails.content(problem), isNotNull);
    },
  );

  testWidgets('one failure code is not repeated by its originating operation', (
    tester,
  ) async {
    const fault = CustodyFault.corrupt();
    const problem = VaultProblem.custody(
      CustodyFaultKind.corrupt,
      custodyFault: fault,
      primaryPhraseCode: 'vault_custody_corrupt',
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(body: VaultProblemDetails(problem: problem)),
      ),
    );
    await tester.tap(find.text('Details for support'));
    await tester.pumpAndSettle();
    expect(find.text('Code: vault_custody_corrupt'), findsOneWidget);
  });
}
