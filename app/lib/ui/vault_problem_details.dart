import 'package:flutter/material.dart';

import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'vault_problem.dart';
import 'task_components.dart';
import 'vault_semantic_ids.dart';

/// Fixed support codes stay separate from the explanation and recovery steps.
class VaultProblemDetails extends StatelessWidget {
  const VaultProblemDetails({required this.problem, super.key});

  final VaultProblem problem;

  @override
  Widget build(BuildContext context) {
    final details = content(problem);
    return details == null
        ? const SizedBox.shrink()
        : HazeSurface(
            padding: const EdgeInsets.symmetric(horizontal: HazeSpacing.md),
            child: HazeDetailsRow(
              label: ScreenCopy.detailsForSupport,
              semanticsIdentifier: VaultSemanticIds.reviewSupportDetails,
              child: details,
            ),
          );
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
          const Text(ScreenCopy.walletAccessCheckLimit),
        if (entryCode != null) Text(ScreenCopy.vaultInspectionError(entryCode)),
        if (entryDiagnostic != null)
          Text(
            ScreenCopy.vaultInspectionDiagnostic(
              entryDiagnostic.phase,
              entryDiagnostic.reason,
            ),
          ),
        if (primaryCode != null) Text(ScreenCopy.phraseErrorCode(primaryCode)),
        if (primaryDiagnostic != null)
          Text(
            ScreenCopy.phraseDiagnostic(
              primaryDiagnostic.phase,
              primaryDiagnostic.reason,
            ),
          ),
        if (inventoryDiagnostic != null)
          Text(
            ScreenCopy.storageInspectionDiagnostic(
              inventoryDiagnostic.phase,
              inventoryDiagnostic.reason,
            ),
          ),
        if (code != null) Text(ScreenCopy.supportCode(code.wireId)),
        if (retirementDiagnostic != null) ...[
          Text(ScreenCopy.removalPhase(retirementDiagnostic.phase)),
          if (retirementDiagnostic.osStatus case final status?)
            Text(ScreenCopy.keychainStatus(status)),
          if (retirementDiagnostic.nativeStatus case final status?)
            Text(ScreenCopy.nativeStatus(status)),
        ],
      ],
    );
  }
}
