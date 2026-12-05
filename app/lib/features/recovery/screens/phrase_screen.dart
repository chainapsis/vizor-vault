import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/native/native_client.dart';
import '../../../core/native/word_display_contract.dart';
import '../native/phrase_view_client.dart';
import '../state/word_display_controller.dart';
import 'word_display_screen.dart';

import '../../wallet/state/account_display_name_controller.dart';
import '../../../app/app_controller.dart';
import '../../../app/storage/vault_problem_details.dart';
import '../../../core/copy/app_copy.dart';
import '../../../core/copy/app_messages.dart';
import '../../../core/copy/model_copy.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/widgets/reveal_consent.dart';
import '../../../core/design/widgets/result_badge.dart';
import '../../../core/design/widgets/result_scaffold.dart';
import '../../../core/design/widgets/slide_to_approve.dart';
import '../../../core/design/widgets/vault_button.dart' as foundation;
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/widgets/vault_toast_notice.dart';

class PhraseScreen extends StatefulWidget {
  const PhraseScreen({
    super.key,
    required this.controller,
    required this.accountName,
    this.wordClient,
    this.registerWordRetirement,
  });
  final AppController controller;
  final AccountDisplayName accountName;
  final WordDisplayClient? wordClient;
  final VoidCallback Function(VoidCallback)? registerWordRetirement;

  @override
  State<PhraseScreen> createState() => _PhraseScreenState();
}

class _PhraseScreenState extends State<PhraseScreen> {
  int _attempt = 0;
  WordDisplayController? _words;
  VoidCallback? _unregisterWords;
  AppController get controller => widget.controller;

  Future<void> _approve() async {
    if (controller.busy || !controller.canViewRecoveryWords) return;
    controller.acknowledgePhrase(true);
    await controller.launchPhraseView(viewAuthorized: _viewAuthorized);
    if (mounted) setState(() => _attempt++);
  }

  Future<PhraseOutcome> _viewAuthorized(
    String id,
    Future<void> Function() cancel,
    bool Function() isCurrent,
  ) async {
    final client = widget.wordClient;
    if (!mounted || client == null || !isCurrent()) {
      throw const NativeFailure('phrase_unavailable');
    }
    final words = WordDisplayController(
      client,
      WordDisplayRequest.phrase(id),
      cancelNative: cancel,
      isCurrent: () => mounted && isCurrent(),
    );
    setState(() => _words = words);
    _unregisterWords = widget.registerWordRetirement?.call(words.retire);
    try {
      final end = await words.run();
      return end.reason == WordDisplayEnd.closed
          ? PhraseOutcome.closed
          : PhraseOutcome.cancelled;
    } finally {
      _unregisterWords?.call();
      _unregisterWords = null;
      words.dispose();
      if (mounted && identical(_words, words)) setState(() => _words = null);
    }
  }

  @override
  void dispose() {
    _unregisterWords?.call();
    _words?.dispose();
    _words = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_words case final words?) {
      return WordDisplayScreen(
        controller: words,
        vaultLabel: widget.accountName.signingLabel,
        onClose: () => unawaited(words.close()),
      );
    }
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
    return RevealConsent(
      title: ScreenCopy.recoveryWords,
      heading: ScreenCopy.recoveryWords,
      presentation: RevealConsentPresentation.recoveryWords,
      warning: ScreenCopy.recoveryWordsConsent,
      scopeLabels: [widget.accountName.signingLabel, ScreenCopy.recoveryBackup],
      binding: 'phrase-reveal',
      label: ScreenCopy.slideToViewWords,
      compactLabel: ScreenCopy.viewWords,
      cancelLabel: ScreenCopy.closePhraseViewing,
      enabled: !controller.busy && controller.canViewRecoveryWords,
      onApproved: _approve,
      onCancel: controller.closePhraseView,
      details: const Text(ScreenCopy.phraseViewingDetails),
      status: message != null && !isVaultToastCode(message)
          ? Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Semantics(
                  liveRegion: true,
                  child: Text(AppCopy.message(message)),
                ),
                if (message == AppMessage.phraseScreenshotExposure)
                  TextButton(
                    onPressed: controller.busy
                        ? null
                        : controller.reviewRecoveryWordExposure,
                    child: const Text(ScreenCopy.recoveryWordsMayBeExposed),
                  ),
              ],
            )
          : controller.phraseBusy
          ? const Text(ScreenCopy.finishPhraseViewing)
          : null,
      supportDetails: VaultProblemDetails(problem: controller.storageProblem),
      screenSemanticsIdentifier: VaultSemanticIds.screenPhrase,
      approvalSemanticsIdentifier: VaultSemanticIds.phraseApprove,
      cancelSemanticsIdentifier: VaultSemanticIds.phraseClose,
      detailsSemanticsIdentifier: VaultSemanticIds.reviewDetails,
    );
  }
}
