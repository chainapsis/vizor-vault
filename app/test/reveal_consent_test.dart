import 'dart:async';
import 'dart:ui' show SemanticsAction;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/widgets/reveal_consent.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';

Widget _host(Future<void> Function() approve) => MaterialApp(
  theme: buildAppTheme(Brightness.light),
  home: RevealConsent(
    title: 'Secret passphrase',
    heading: 'View in private',
    description: 'Read in private.',
    warning: 'Keep your words secret.',
    scopeLabels: const ['Account 0', 'Zcash testnet', 'Secret passphrase'],
    binding: 'public-fixture',
    label: 'Slide to view secret passphrase',
    cancelLabel: 'Cancel',
    enabled: true,
    onApproved: approve,
    onCancel: () {},
    details: const Text('Public fixture guidance.'),
    approvalSemanticsIdentifier: VaultSemanticIds.phraseApprove,
    cancelSemanticsIdentifier: VaultSemanticIds.phraseClose,
  ),
);

void main() {
  testWidgets('one reveal approval stays consumed until its native return', (
    tester,
  ) async {
    final pending = Completer<void>();
    var approvals = 0;
    await tester.pumpWidget(
      _host(() async {
        approvals++;
        if (approvals == 1) await pending.future;
      }),
    );
    final slide = vaultSemanticsControl(VaultSemanticIds.phraseApprove);
    tester.semantics.tap(slide);
    await tester.pump();
    // A repeated assistive action must remain inert while already consumed.
    tester.semantics.performAction(
      slide,
      SemanticsAction.tap,
      checkForAction: false,
    );
    await tester.pump();
    expect(approvals, 1);
    pending.complete();
    await tester.pumpAndSettle();
    tester.semantics.tap(slide);
    await tester.pumpAndSettle();
    expect(approvals, 2);
  });

  testWidgets('a late native return never updates a detached reveal route', (
    tester,
  ) async {
    final pending = Completer<void>();
    var approvals = 0;
    await tester.pumpWidget(
      _host(() {
        approvals++;
        return pending.future;
      }),
    );
    tester.semantics.tap(vaultSemanticsControl(VaultSemanticIds.phraseApprove));
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    pending.complete();
    await tester.pumpAndSettle();
    expect(approvals, 1);
    expect(tester.takeException(), isNull);
  });
}
