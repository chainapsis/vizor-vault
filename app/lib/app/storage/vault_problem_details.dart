import 'package:material_ui/material_ui.dart';

import '../../core/native/app_version_client.dart';
import '../../core/native/native_support_diagnostic.dart';
import '../../core/wallet/signer_network_client.dart';
import '../../core/copy/screen_copy.dart';
import '../../core/copy/shell_copy.dart';
import '../../core/design/theme/design_tokens.dart';
import '../../core/design/widgets/vault_components.dart';
import 'vault_problem.dart';
import '../../core/design/widgets/task_components.dart';
import '../../core/design/accessibility/vault_semantic_ids.dart';

/// Fixed support codes stay separate from the explanation and recovery steps.
class VaultProblemDetails extends StatelessWidget {
  const VaultProblemDetails({required this.problem, super.key});

  final VaultProblem problem;

  @override
  Widget build(BuildContext context) {
    final details = content(problem);
    return details == null
        ? const SizedBox.shrink()
        : VaultSurface(
            padding: const EdgeInsets.symmetric(horizontal: VaultSpacing.md),
            child: VaultDetailsRow(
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
    final custody = problem.custodyFault;
    final custodyDiagnostic = custody?.diagnostic;
    if ((code == null &&
        entryCode == null &&
        entryDiagnostic == null &&
        primaryCode == null &&
        primaryDiagnostic == null &&
        inventoryDiagnostic == null &&
        retirementDiagnostic == null &&
        custody == null)) {
      return null;
    }
    final diagnostics = <(String, String, int?, int?, int?)>{};
    bool firstDiagnostic(NativeSupportDiagnostic? diagnostic) =>
        diagnostic != null &&
        diagnostics.add((
          diagnostic.phase,
          diagnostic.reason,
          diagnostic.osStatus,
          diagnostic.nativeStatus,
          diagnostic.keystoreStatus,
        ));
    final showCustodyDiagnostic = firstDiagnostic(custodyDiagnostic);
    final showEntryDiagnostic = firstDiagnostic(entryDiagnostic);
    final showInventoryDiagnostic = firstDiagnostic(inventoryDiagnostic);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (problem.requiresRestart)
          const Text(ScreenCopy.walletAccessCheckLimit),
        if (custody != null) Text(ScreenCopy.supportCode(custody.code)),
        if (custodyDiagnostic != null && showCustodyDiagnostic) ...[
          Text(
            ShellCopy.diagnostic(
              custodyDiagnostic.phase,
              custodyDiagnostic.reason,
            ),
          ),
          ..._statusDetails(custodyDiagnostic),
        ],
        if (entryCode != null && entryCode != custody?.code)
          Text(ScreenCopy.vaultInspectionError(entryCode)),
        if (entryDiagnostic != null && showEntryDiagnostic) ...[
          Text(
            ScreenCopy.vaultInspectionDiagnostic(
              entryDiagnostic.phase,
              entryDiagnostic.reason,
            ),
          ),
          ..._statusDetails(entryDiagnostic),
        ],
        if (primaryCode != null &&
            primaryCode != custody?.code &&
            primaryCode != entryCode)
          Text(ScreenCopy.phraseErrorCode(primaryCode)),
        if (primaryDiagnostic != null) ...[
          Text(
            ScreenCopy.phraseDiagnostic(
              primaryDiagnostic.phase,
              primaryDiagnostic.reason,
            ),
          ),
          ..._statusDetails(primaryDiagnostic),
        ],
        if (inventoryDiagnostic != null && showInventoryDiagnostic) ...[
          Text(
            ScreenCopy.storageInspectionDiagnostic(
              inventoryDiagnostic.phase,
              inventoryDiagnostic.reason,
            ),
          ),
          ..._statusDetails(inventoryDiagnostic),
        ],
        if (code != null &&
            !{custody?.code, entryCode, primaryCode}.contains(code.wireId))
          Text(ScreenCopy.supportCode(code.wireId)),
        if (retirementDiagnostic != null) ...[
          Text(ScreenCopy.removalPhase(retirementDiagnostic.phase)),
          if (retirementDiagnostic.osStatus case final status?)
            Text(ScreenCopy.keychainStatus(status)),
          if (retirementDiagnostic.nativeStatus case final status?)
            Text(ScreenCopy.nativeStatus(status)),
        ],
        const VaultSupportEnvironmentDetails(),
      ],
    );
  }

  static List<Widget> _statusDetails(NativeSupportDiagnostic diagnostic) => [
    if (diagnostic.osStatus case final status?)
      Text(ScreenCopy.keychainStatus(status)),
    if (diagnostic.nativeStatus case final status?)
      Text(ScreenCopy.nativeStatus(status)),
    if (diagnostic.keystoreStatus case final status?)
      Text(ScreenCopy.keystoreStatus(status)),
  ];
}

/// App version and selected network, for a support photo of any details sheet.
class VaultSupportEnvironmentDetails extends StatefulWidget {
  const VaultSupportEnvironmentDetails({super.key});

  @override
  State<VaultSupportEnvironmentDetails> createState() =>
      _VaultSupportEnvironmentDetailsState();
}

class _VaultSupportEnvironmentDetailsState
    extends State<VaultSupportEnvironmentDetails> {
  late final Future<AppVersionMetadata?> _version = AppVersionClient().read();

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      FutureBuilder<AppVersionMetadata?>(
        future: _version,
        builder: (context, snapshot) => switch (snapshot.data) {
          final value? => Text(
            ScreenCopy.supportVersion('${value.name} (${value.build})'),
          ),
          null => const SizedBox.shrink(),
        },
      ),
      Text(
        ScreenCopy.supportNetwork(
          kSignerNetwork == 'testnet' ? 'Testnet' : 'Mainnet',
        ),
      ),
    ],
  );
}
