import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../app/app_privacy_host.dart';
import '../../../app/privacy_cover_controller.dart';
import '../../../core/native/native_client.dart';
import '../../../core/native/credential_operation_contract.dart';
import '../../../core/native/word_display_contract.dart';
import '../native/phrase_view_client.dart';
import '../state/word_display_controller.dart';
import 'word_display_screen.dart';

import '../../wallet/state/account_display_name_controller.dart';
import '../../../app/app_controller.dart';
import '../../../app/storage/vault_problem_details.dart';
import '../../../core/copy/app_copy.dart';
import '../../../core/copy/model_copy.dart';
import '../../../core/copy/app_messages.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/vault_result.dart';
import '../../../core/design/widgets/vault_window_layout.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/widgets/vault_toast_notice.dart';

class PhraseScreen extends StatefulWidget {
  const PhraseScreen({
    super.key,
    this.surfaceKey,
    required this.controller,
    required this.accountName,
    required this.preparing,
    this.wordClient,
    this.registerWordRetirement,
  });
  final Key? surfaceKey;
  final AppController controller;
  final AccountDisplayName accountName;
  final Widget preparing;
  final WordDisplayClient? wordClient;
  final VoidCallback Function(VoidCallback)? registerWordRetirement;

  @override
  State<PhraseScreen> createState() => _PhraseScreenState();
}

class _PhraseScreenState extends State<PhraseScreen>
    with WidgetsBindingObserver {
  WordDisplayController? _words;
  VoidCallback? _unregisterWords;
  PrivacyCoverController? _privacy;
  Completer<bool>? _readReady;
  bool Function()? _readIsCurrent;
  bool _initialApprovalPending = true;
  bool _approvalQueued = false;
  AppController get controller => widget.controller;
  bool get _admitted =>
      mounted &&
      controller.isActive &&
      _privacy?.covered != true &&
      (WidgetsBinding.instance.lifecycleState == null ||
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final privacy = AppPrivacyScope.maybeOf(context);
    if (!identical(privacy, _privacy)) {
      _privacy?.removeListener(_privacyChanged);
      _privacy = privacy;
      privacy?.addListener(_privacyChanged);
    }
    _privacyChanged();
  }

  void _privacyChanged() {
    if (_readReady != null &&
        (_readIsCurrent?.call() != true ||
            const {
              PrivacyState.lockUnconfirmed,
              PrivacyState.unavailable,
            }.contains(_privacy?.current?.state))) {
      _completeRead(false);
    }
    if (!_admitted) return;
    _completeRead(true);
    if (!_initialApprovalPending || _approvalQueued) return;
    _approvalQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _approvalQueued = false;
      if (_admitted &&
          controller.phraseMessage == null &&
          controller.storageProblem.primaryPhraseCode == null) {
        _initialApprovalPending = false;
        unawaited(_approve());
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _privacyChanged();
    } else if (state != AppLifecycleState.inactive) {
      _completeRead(false);
    }
  }

  void _completeRead(bool admitted) {
    final ready = _readReady;
    if (ready != null && !ready.isCompleted) ready.complete(admitted);
  }

  Future<void> _approve() async {
    if (!_admitted || controller.busy || !controller.canViewRecoveryWords) {
      return;
    }
    controller.acknowledgePhrase(true);
    await controller.launchPhraseView(viewAuthorized: _viewAuthorized);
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
    while (!_admitted) {
      final ready = _readReady = Completer<bool>();
      _readIsCurrent = isCurrent;
      final admitted = await ready.future;
      if (identical(_readReady, ready)) {
        _readReady = null;
        _readIsCurrent = null;
      }
      if (!admitted || !mounted || !isCurrent()) {
        try {
          await cancel();
        } catch (_) {
          throw const WordDisplayTerminationFailure('vault_storage', true);
        }
        throw const NativeFailure('vault_phrase_interrupted');
      }
    }
    final words = WordDisplayController(
      client,
      WordDisplayRequest.phrase(id),
      cancelNative: cancel,
      isCurrent: () => mounted && controller.isActive && isCurrent(),
      onPublished: () => controller.phraseWordsPublished(id),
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
    WidgetsBinding.instance.removeObserver(this);
    _privacy?.removeListener(_privacyChanged);
    _completeRead(false);
    _unregisterWords?.call();
    _words?.dispose();
    _words = null;
    super.dispose();
  }

  Widget _stoppedFrame(BuildContext context, VaultResult result) {
    // Reserve the bar, actions, optional support link and a line of guidance.
    final extra =
        result.secondaryActions.isNotEmpty || result.supportDetails != null;
    return VaultTaskFrame(
      backgroundColor: context.colors.canvas,
      minimum: VaultTaskMinimum.withContent(
        context,
        22,
        fixedHeight: VaultTaskMinimum.barAndDock + (extra ? 56 : 0),
      ),
      child: Semantics(
        identifier: VaultSemanticIds.screenPhrase,
        container: true,
        child: result,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_words case final words?) {
      return WordDisplayScreen(
        surfaceKey: widget.surfaceKey,
        controller: words,
        vaultLabel: widget.accountName.signingLabel,
        onClose: () => unawaited(words.close()),
        preparing: widget.preparing,
      );
    }
    final message = controller.phraseMessage;
    if (message == AppMessage.phraseInterrupted && !controller.phraseBusy) {
      return _stoppedFrame(
        context,
        VaultResult(
          variant: VaultResultVariant.closeOnly,
          title: ScreenCopy.viewingStopped,
          detail: AppCopy.message(AppMessage.phraseInterrupted),
          handlesSystemBack: false,
          primaryAction: VaultResultAction(
            label: ScreenCopy.viewWords,
            identifier: VaultSemanticIds.phraseApprove,
            onPressed: controller.canViewRecoveryWords
                ? () => unawaited(_approve())
                : null,
          ),
          secondaryActions: [
            VaultResultAction(
              label: ScreenCopy.close,
              identifier: VaultSemanticIds.phraseClose,
              onPressed: controller.closePhraseView,
            ),
          ],
        ),
      );
    }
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
      return _stoppedFrame(
        context,
        VaultResult(
          variant: VaultResultVariant.closeOnly,
          title: ScreenCopy.viewingStopped,
          detail: message == null
              ? ScreenCopy.retryWhileAppActive
              : AppCopy.message(message),
          handlesSystemBack: false,
          supportDetails: support,
          primaryAction: VaultResultAction(
            label: ScreenCopy.close,
            identifier: VaultSemanticIds.phraseClose,
            onPressed: controller.closePhraseView,
          ),
        ),
      );
    }
    return Semantics(
      identifier: VaultSemanticIds.screenPhrase,
      container: true,
      child: widget.preparing,
    );
  }
}
