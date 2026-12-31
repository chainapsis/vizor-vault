part of 'product_shell.dart';

extension _SetupShell on _ProductShellPageState {
  void _begin(RecoveryMode mode) {
    if (mode == RecoveryMode.restore) {
      unawaited(controller.beginRestore());
    } else {
      unawaited(controller.begin());
    }
  }

  /// The exhausted backup page offers only Show my words, so Android Back
  /// matches the absent iOS Back control there.
  bool get _setupBackAvailable =>
      controller.setupFlowCanGoBack &&
      controller.setupFlow.publicFrame?.phase != SetupFlowPhase.backupExhausted;

  Future<bool> _confirmSetupExit(SetupFlowSnapshot frame) async {
    _setupExitFrame = frame;
    final restore = frame.phase == SetupFlowPhase.restoreInput;
    try {
      final discard = await showVaultDetailsSheet<bool>(
        context,
        title: restore ? 'Discard what you entered?' : 'Discard this setup?',
        closeLabel: 'Keep going',
        child: Builder(
          builder: (promptContext) {
            _setupExitPromptContext = promptContext;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  restore
                      ? "You'll need to enter your words again. Your written backup is still good."
                      : "The 24 words you were shown won't open a vault. You'll get new ones next time.",
                ),
                const SizedBox(height: 24),
                VaultButton(
                  label: 'Keep going',
                  identifier: 'vault.setup.discard.keep',
                  onPressed: () => Navigator.of(promptContext).pop(false),
                ),
                const SizedBox(height: VaultSpace.xs),
                VaultIdentifiedSemantics(
                  identifier: 'vault.setup.discard.confirm',
                  child: VaultTextLink(
                    onPressed: () => Navigator.of(promptContext).pop(true),
                    child: Text(restore ? 'Discard' : 'Discard setup'),
                  ),
                ),
              ],
            );
          },
        ),
      );
      return mounted &&
          discard == true &&
          identical(controller.setupFlow.publicFrame, frame) &&
          controller.setupFlowCanGoBack;
    } finally {
      _setupExitFrame = null;
      _setupExitPromptContext = null;
    }
  }

  VoidCallback _registerRestoreProgress(bool Function() hasProgress) {
    _restoreHasProgress = hasProgress;
    return () {
      if (identical(_restoreHasProgress, hasProgress)) {
        _restoreHasProgress = null;
      }
    };
  }

  VoidCallback _registerWordRetirement(VoidCallback retire) {
    _retireWords = retire;
    return () {
      if (identical(_retireWords, retire)) _retireWords = null;
    };
  }

  Widget _setupPublicFrame(SetupFlowSnapshot frame, {bool inert = false}) {
    final flow = controller.setupFlow;
    final back = controller.setupFlowCanGoBack || inert
        ? () => unawaited(_goBack())
        : null;
    VoidCallback? action(SetupBackupAction value) =>
        controller.setupBackupCanAct
        ? () => unawaited(flow.continueBackup(value))
        : null;
    final (identifier, screen) = switch (frame.phase) {
      SetupFlowPhase.lockChoice => (
        VaultSemanticIds.screenSetupLock,
        SetupLockScreen(
          method: flow.method,
          useBiometrics: flow.useBiometrics,
          biometricName: frame.biometricName!,
          biometricAvailability: frame.biometricAvailability!,
          onMethodChanged: flow.selectMethod,
          onUseBiometricsChanged: flow.selectBiometrics,
          shuffle: controller.offersPinShuffle
              ? flow.shuffleChoice ?? controller.pinShuffle.enabled
              : null,
          onShuffleChanged: flow.selectShuffle,
          shuffleError: controller.pinShuffle.error,
          onShuffleRetry: () => unawaited(controller.pinShuffle.load()),
          onContinue: () => unawaited(controller.continueSetupLock()),
          onBack: () => unawaited(_goBack()),
        ),
      ),
      SetupFlowPhase.backupIntroduction => (
        VaultSemanticIds.screenSetupBackupIntroduction,
        SetupBackupIntroductionScreen(
          surfaceKey: _setupWordSurfaceKey,
          onShowWords: action(SetupBackupAction.revealWords),
          onBack: back,
        ),
      ),
      SetupFlowPhase.restoreInput => (
        'vault.recovery.input.screen',
        RecoveryInputScreen(
          key: ValueKey((frame.id, frame.generation, frame.revision)),
          flow: flow,
          frame: frame,
          onBack: back,
          registerRetirement: _registerWordRetirement,
          registerProgress: _registerRestoreProgress,
        ),
      ),
      SetupFlowPhase.backupExhausted => (
        VaultSemanticIds.screenSetupBackupExhausted,
        SetupBackupExhaustedScreen(
          onShowWords: action(SetupBackupAction.showWordsAgain),
        ),
      ),
      SetupFlowPhase.wordsReady => (
        'vault.wordDisplay.setup',
        SetupWordDisplayScreen(
          surfaceKey: _setupWordSurfaceKey,
          key: ValueKey((frame.id, frame.generation, frame.revision)),
          client: widget.wordClient!,
          registerWordRetirement: _registerWordRetirement,
          flow: flow,
          frame: frame,
          onBack: back,
        ),
      ),
      SetupFlowPhase.quizReady => (
        'vault.quizDisplay.setup',
        SetupQuizDisplayScreen(
          key: ValueKey((frame.id, frame.generation, frame.revision)),
          client: widget.wordClient!,
          registerWordRetirement: _registerWordRetirement,
          flow: flow,
          frame: frame,
          onBack: back,
        ),
      ),
      SetupFlowPhase.backupConfirmed || SetupFlowPhase.saving => (
        VaultSemanticIds.screenSetupBackupConfirmed,
        SetupBackupConfirmedScreen(
          saving: frame.phase == SetupFlowPhase.saving,
          onSave: action(SetupBackupAction.save),
          onBack: back,
        ),
      ),
      _ => throw StateError('Not a public setup frame'),
    };
    if (frame.phase == SetupFlowPhase.lockChoice) {
      // Native admission keeps the same public paint. Gate interaction at the
      // screen boundary instead of making its controls look disabled.
      final blocked = inert || !controller.setupLockInteractive;
      return ExcludeSemantics(
        excluding: blocked,
        child: ExcludeFocus(
          excluding: blocked,
          child: IgnorePointer(ignoring: blocked, child: screen),
        ),
      );
    }
    return Semantics(identifier: identifier, child: screen);
  }

  Widget _setupGround() {
    final last = controller.setupFlow.lastPublicFrame;
    final Widget ground;
    if (last != null && controller.stage != AppStage.welcome) {
      ground = _setupPublicFrame(last, inert: true);
    } else if (controller.stage == AppStage.welcome) {
      return _welcome(inert: true);
    } else {
      return _preparation(inert: true);
    }
    return ExcludeSemantics(
      child: ExcludeFocus(child: IgnorePointer(child: ground)),
    );
  }

  Widget _welcome({bool inert = false, bool resetPending = false}) {
    inert = inert || controller.preparingAdditionFromWelcome;
    return ScanPresentationCommit(
      binding: controller.setupInterruptionReceipt,
      onRendered: controller.acknowledgeSetupInterruption,
      child: ExcludeSemantics(
        excluding: inert,
        child: ExcludeFocus(
          excluding: inert,
          child: IgnorePointer(
            ignoring: inert,
            child: WelcomeScreen(
              fromLaunch: widget.fromLaunch,
              onBack: !resetPending && controller.hasWalletAdditionRoute
                  ? () => unawaited(_goBack())
                  : null,
              onCreate: !resetPending && controller.busy && !inert
                  ? null
                  : () => _begin(RecoveryMode.create),
              onRestore: !resetPending && controller.busy && !inert
                  ? null
                  : () => _begin(RecoveryMode.restore),
              resetDelayed: resetPending && controller.recoveryCloseDelayed,
              resetPending: resetPending,
              notice: resetPending || controller.hasWalletAdditionRoute
                  ? null
                  : AppCopy.optional(
                      controller.recoveryMessage ??
                          controller.retirementMessage,
                    ),
              onReviewExposure:
                  controller.recoveryMessage ==
                          AppMessage.recoveryScreenshotExposure &&
                      controller.canOpenRecoveryGuide
                  ? () => unawaited(controller.reviewRecoveryWordExposure())
                  : null,
            ),
          ),
        ),
      ),
    );
  }

  Widget _preparation({bool inert = false}) => ExcludeSemantics(
    excluding: inert,
    child: ExcludeFocus(
      excluding: inert,
      child: IgnorePointer(
        ignoring: inert,
        child: SetupPreparationScreen(
          controller: controller,
          connections: widget.connectionState ?? controller.connections,
          checking: controller.stage == AppStage.protection,
          onBack: () => unawaited(_goBack()),
        ),
      ),
    ),
  );
}
