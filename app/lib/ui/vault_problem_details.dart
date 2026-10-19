import 'package:flutter/material.dart';

import 'vault_problem.dart';

/// Fixed support codes stay separate from the explanation and recovery steps.
class VaultProblemDetails extends StatelessWidget {
  const VaultProblemDetails({required this.problem, super.key});

  final VaultProblem problem;

  @override
  Widget build(BuildContext context) {
    final code = problem.inspectionCode;
    final primaryCode = problem.primaryPhraseCode;
    final primaryDiagnostic = problem.primaryPhraseDiagnostic;
    final inventoryDiagnostic = problem.inventoryDiagnostic;
    if ((code == null &&
            primaryCode == null &&
            primaryDiagnostic == null &&
            inventoryDiagnostic == null) ||
        problem.kind == VaultProblemKind.authenticationRequired) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 24),
      child: ExpansionTile(
        key: ValueKey((
          code,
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
