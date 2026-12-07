import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../app/app_controller.dart';
import '../../../app/storage/vault_problem_details.dart';
import '../../../core/copy/app_copy.dart';
import '../../../core/copy/app_messages.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/result_badge.dart';
import '../../../core/design/widgets/result_scaffold.dart';
import '../../../core/design/widgets/slide_to_approve.dart';
import '../../../core/design/widgets/vault_button.dart' as foundation;
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/widgets/vault_toast_notice.dart';

class PhraseScreen extends StatefulWidget {
  const PhraseScreen({super.key, required this.controller});
  final AppController controller;

  @override
  State<PhraseScreen> createState() => _PhraseScreenState();
}

class _PhraseScreenState extends State<PhraseScreen> {
  int _attempt = 0;
  AppController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          controller.phraseMessage == null &&
          controller.storageProblem.primaryPhraseCode == null) {
        unawaited(_approve());
      }
    });
  }

  Future<void> _approve() async {
    if (controller.busy || !controller.canViewRecoveryWords) return;
    controller.acknowledgePhrase(true);
    await controller.launchPhraseView();
    if (mounted) setState(() => _attempt++);
  }

  @override
  Widget build(BuildContext context) {
    final message = controller.phraseMessage;
    final failure =
        controller.storageProblem.primaryPhraseCode != null ||
        (!controller.phraseBusy &&
            message != null &&
            !isVaultToastCode(message));
    if (failure) {
      // The generic active-app fallback does not explain an attached native
      // failure diagnostic. Keep that sanitized cause available for support.
      final diagnostic = controller.storageProblem.primaryPhraseDiagnostic;
      final unclear =
          message == null ||
          message == AppMessage.phraseIncompleteStorage ||
          (message == AppMessage.phraseIncompleteActive &&
              diagnostic != null &&
              diagnostic.reason != 'inactive');
      final support = unclear
          ? VaultProblemDetails.content(controller.storageProblem)
          : null;
      final canApprove = !controller.busy && controller.canViewRecoveryWords;
      return Semantics(
        identifier: VaultSemanticIds.screenPhrase,
        container: true,
        child: ResultScaffold(
          hero: const ResultBadge(tone: ResultTone.warn),
          title: ScreenCopy.viewingStopped,
          detail: message == null
              ? ScreenCopy.retryWhileAppActive
              : AppCopy.message(message),
          handlesSystemBack: false,
          actions: [
            if (support != null) ResultSupportAction(support: support),
            if (message == AppMessage.phraseScreenshotExposure)
              ResultAction(
                label: ScreenCopy.recoveryWordsMayBeExposed,
                onPressed: controller.busy
                    ? null
                    : controller.reviewRecoveryWordExposure,
              ),
            if (canApprove)
              SlideToApprove(
                binding: 'phrase-retry-$_attempt',
                label: ScreenCopy.slideToViewWords,
                compactLabel: ScreenCopy.viewWords,
                presentationLabel: ScreenCopy.slideToView,
                tone: ApprovalTone.neutral,
                foundationAppearance: true,
                semanticsIdentifier: VaultSemanticIds.phraseApprove,
                onCompleted: () => unawaited(_approve()),
              ),
            if (canApprove)
              ResultAction(
                label: ScreenCopy.close,
                identifier: VaultSemanticIds.phraseClose,
                onPressed: controller.closePhraseView,
              )
            else
              foundation.VaultButton(
                label: ScreenCopy.close,
                identifier: VaultSemanticIds.phraseClose,
                onPressed: controller.closePhraseView,
              ),
          ],
        ),
      );
    }
    return Semantics(
      identifier: VaultSemanticIds.screenPhrase,
      container: true,
      child: StepScaffold(
        title: ScreenCopy.recoveryWords,
        subtitle: controller.homeConnectionBlocked
            ? ScreenCopy.connectedToNetwork
            : null,
        close: true,
        closeIdentifier: VaultSemanticIds.phraseClose,
        onClose: controller.closePhraseView,
        handlesSystemBack: false,
        body: const SizedBox.shrink(),
      ),
    );
  }
}
