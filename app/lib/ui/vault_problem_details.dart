import 'package:flutter/material.dart';

import 'vault_problem.dart';

/// Fixed support codes stay separate from the explanation and recovery steps.
class VaultProblemDetails extends StatelessWidget {
  const VaultProblemDetails({required this.problem, super.key});

  final VaultProblem problem;

  @override
  Widget build(BuildContext context) {
    final code = problem.inspectionCode;
    final entryCode = problem.entryInspectionCode;
    final entryDiagnostic = problem.entryInspectionDiagnostic;
    final primaryCode = problem.primaryPhraseCode;
    final primaryDiagnostic = problem.primaryPhraseDiagnostic;
    final inventoryDiagnostic = problem.inventoryDiagnostic;
    if ((code == null &&
            entryCode == null &&
            entryDiagnostic == null &&
            primaryCode == null &&
            primaryDiagnostic == null &&
            inventoryDiagnostic == null) ||
        (problem.kind == VaultProblemKind.authenticationRequired &&
            entryCode == null &&
            entryDiagnostic == null)) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 24),
      child: ExpansionTile(
        key: ValueKey((
          code,
          entryCode,
          entryDiagnostic?.phase,
          entryDiagnostic?.reason,
          primaryCode,
          primaryDiagnostic?.phase,
          primaryDiagnostic?.reason,
          inventoryDiagnostic?.phase,
          inventoryDiagnostic?.reason,
        )),
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: 12),
        expandedAlignment: AlignmentDirectional.centerStart,
        title: const Text('Details for support'),
        children: [
          if (entryCode != null) Text('Vault inspection error: $entryCode'),
          if (entryDiagnostic != null)
            Text(
              'Vault inspection diagnostic: ${entryDiagnostic.phase} / '
              '${entryDiagnostic.reason}',
            ),
          if (primaryCode != null) Text('Phrase error code: $primaryCode'),
          if (primaryDiagnostic != null)
            Text(
              'Phrase diagnostic: ${primaryDiagnostic.phase} / '
              '${primaryDiagnostic.reason}',
            ),
          if (inventoryDiagnostic != null)
            Text(
              'Storage inspection diagnostic: ${inventoryDiagnostic.phase} / '
              '${inventoryDiagnostic.reason}',
            ),
          if (code != null) Text('Storage inspection code: ${code.wireId}'),
        ],
      ),
    );
  }
}
