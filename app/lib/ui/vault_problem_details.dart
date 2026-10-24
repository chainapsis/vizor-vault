import 'package:flutter/material.dart';

import 'vault_problem.dart';
import 'task_components.dart';

/// Fixed support codes stay separate from the explanation and recovery steps.
class VaultProblemDetails extends StatelessWidget {
  const VaultProblemDetails({required this.problem, super.key});

  final VaultProblem problem;

  @override
  Widget build(BuildContext context) {
    final details = content(problem);
    return details == null
        ? const SizedBox.shrink()
        : HazeDetailsRow(label: 'Details for support', child: details);
  }

  static Widget? content(VaultProblem problem) {
    final code = problem.inspectionCode;
    final entryCode = problem.entryInspectionCode;
    final entryDiagnostic = problem.entryInspectionDiagnostic;
    final primaryCode = problem.primaryPhraseCode;
    final primaryDiagnostic = problem.primaryPhraseDiagnostic;
    final inventoryDiagnostic = problem.inventoryDiagnostic;
    final retirementDiagnostic = problem.retirementDiagnostic;
    if ((code == null &&
            entryCode == null &&
            entryDiagnostic == null &&
            primaryCode == null &&
            primaryDiagnostic == null &&
            inventoryDiagnostic == null &&
            retirementDiagnostic == null) ||
        (problem.kind == VaultProblemKind.authenticationRequired &&
            entryCode == null &&
            entryDiagnostic == null)) {
      return null;
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (problem.requiresRestart)
          const Text(
            'Checking wallet access does not show recovery words or sign a transaction.',
          ),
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
        if (retirementDiagnostic != null) ...[
          Text('Removal phase: ${retirementDiagnostic.phase}'),
          if (retirementDiagnostic.osStatus case final status?)
            Text('Keychain OSStatus: $status'),
          if (retirementDiagnostic.nativeStatus case final status?)
            Text('Native status: $status'),
        ],
      ],
    );
  }
}
