import 'package:flutter/material.dart';

import 'vault_problem.dart';

/// Fixed support codes stay separate from the explanation and recovery steps.
class VaultProblemDetails extends StatelessWidget {
  const VaultProblemDetails({required this.problem, super.key});

  final VaultProblem problem;

  @override
  Widget build(BuildContext context) {
    final code = problem.inspectionCode;
    if (code == null ||
        problem.kind == VaultProblemKind.authenticationRequired) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 24),
      child: ExpansionTile(
        key: ValueKey(code),
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: 12),
        expandedAlignment: AlignmentDirectional.centerStart,
        title: const Text('Details for support'),
        children: [Text('Storage inspection code: ${code.wireId}')],
      ),
    );
  }
}
