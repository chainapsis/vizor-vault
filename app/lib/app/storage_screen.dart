part of 'product_shell.dart';

class StorageScreen extends StatelessWidget {
  const StorageScreen({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final loading = controller.stage == AppStage.loading;
    final problem = controller.storageProblem;
    if (loading) {
      if (controller.preparingExplicitLock) {
        // AppPrivacyHost owns the one animated, opaque empty PIN surface.
        return Scaffold(
          backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        );
      }
      // Cover native biometric admission and preparation without an input form.
      // The platform launch screen keeps its existing native release rules.
      return const WalletEntryPublicScreen(
        state: WalletEntryPublicState.waiting,
      );
    }
    final recoveryPrimary = problem.requiresRestart || !problem.canInspect;
    final transientEntry =
        problem.isPasscodeCaptureRefusal ||
        problem.isPasscodeScreenshotRefusal ||
        problem.isPasscodeInactiveRefusal ||
        problem.isEntryExpired ||
        problem.isEntryCancelled;
    final explained =
        transientEntry ||
        problem.kind == VaultProblemKind.networkMismatch ||
        (problem.kind == VaultProblemKind.inconsistent &&
            problem.inspectionCode == VaultInspectionCode.iosMarkerMissing);
    final support = explained ? null : VaultProblemDetails.content(problem);
    final full = controller.showStorageFull;
    // A capacity notice must not hide a separate custody or cleanup fault.
    final explainFull = full && problem.requiresRestart;
    final result = VaultResult(
      variant: explainFull
          ? VaultResultVariant.retry
          : recoveryPrimary || (!explained && support != null)
          ? VaultResultVariant.recoveryBlocked
          : VaultResultVariant.retry,
      handlesSystemBack: false,
      title: explainFull ? ShellCopy.storageFullTitle : problem.title,
      detail: explainFull ? ShellCopy.storageFullBody : problem.description,
      supplement: full && !explainFull
          ? Text(
              '${ShellCopy.storageFullTitle}${vaultLanguage.sentenceEnd}${ShellCopy.storageFullBody}',
              textAlign: TextAlign.center,
            )
          : null,
      supportDetails: support,
      primaryAction: VaultResultAction(
        key: const ValueKey('storage-primary-action-dock'),
        label: recoveryPrimary
            ? ShellCopy.reviewRecoverySteps
            : problem.isEntryExpired || problem.isEntryCancelled
            ? ScreenCopy.retryWalletPasscode
            : ShellCopy.checkAgain,
        identifier: recoveryPrimary
            ? VaultSemanticIds.recoverySteps
            : VaultSemanticIds.settingsRecheck,
        onPressed: recoveryPrimary
            ? controller.canOpenRecoveryGuide
                  ? controller.openRecoveryGuide
                  : null
            : controller.busy
            ? null
            : controller.inspectStorage,
      ),
      secondaryActions: [
        if (!recoveryPrimary && !transientEntry)
          VaultResultAction(
            label: ShellCopy.reviewRecoverySteps,
            identifier: VaultSemanticIds.recoverySteps,
            onPressed: controller.canOpenRecoveryGuide
                ? controller.openRecoveryGuide
                : null,
          ),
      ],
    );
    // StorageScreen also supplies the inert background during phrase access.
    if (controller.stage != AppStage.storageBlocked) return result;
    return VaultTaskFrame(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      // Reserve room for the bar, support link, actions and a line of guidance.
      minimum: VaultTaskMinimum.withContent(
        context,
        22,
        fixedHeight:
            VaultTaskMinimum.barAndDock +
            (support == null ? 0 : 56) +
            (recoveryPrimary || transientEntry ? 0 : 56),
      ),
      child: result,
    );
  }
}
