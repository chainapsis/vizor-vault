import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart';

import '../../../app/app_privacy_host.dart';
import '../../../app/privacy_cover_controller.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/vault_window_layout.dart';
import '../../../core/design/widgets/step_progress.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/native/native_client.dart';
import '../../../core/native/credential_operation_contract.dart';
import '../../../core/native/word_display_contract.dart';
import '../../../core/native/quiz_display_contract.dart';
import '../../setup/native/recovery_client.dart';
import '../../setup/state/setup_flow_controller.dart';
import '../../setup/screens/setup_backup_screens.dart';
import '../state/word_display_controller.dart';
import '../widgets/word_display_surface.dart';

/// Renders a read-only display without word semantics or outgoing snapshots.
class WordDisplayScreen extends StatelessWidget {
  const WordDisplayScreen({
    super.key,
    this.surfaceKey,
    required this.controller,
    required this.onClose,
    this.onContinue,
    this.preparing,
  });
  const WordDisplayScreen.concealed({
    super.key,
    this.surfaceKey,
    required this.onClose,
    this.onContinue,
  }) : controller = null,
       preparing = null;
  final Key? surfaceKey;
  final WordDisplayController? controller;
  final VoidCallback? onClose;
  final VoidCallback? onContinue;
  final Widget? preparing;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([controller]),
    builder: (context, _) {
      final current = controller?.words;
      final hasPublished = controller == null || controller!.hasPublished;
      final words = current?.disposed == false ? current : null;
      if (words == null && !hasPublished && preparing != null) {
        return preparing!;
      }
      final surface = WordDisplaySurface(
        key: surfaceKey,
        words: words,
        onClose: onClose,
        onPrimary: words == null ? null : onContinue,
      );
      // Preparation owns its frame. Keep the card in one pane across concealment.
      return VaultTaskFrame(
        backgroundColor: context.colors.canvas,
        minimum: VaultTaskMinimum.withContent(context, 54),
        child: surface,
      );
    },
  );
}

class SetupWordDisplayScreen extends StatefulWidget {
  const SetupWordDisplayScreen({
    super.key,
    this.surfaceKey,
    required this.client,
    required this.flow,
    required this.frame,
    this.registerWordRetirement,
    this.onBack,
  });
  final Key? surfaceKey;
  final WordDisplayClient client;
  final SetupFlowController flow;
  final SetupFlowSnapshot frame;
  final VoidCallback Function(VoidCallback)? registerWordRetirement;
  final VoidCallback? onBack;
  @override
  State<SetupWordDisplayScreen> createState() => _SetupWordDisplayScreenState();
}

class _SetupWordDisplayScreenState extends State<SetupWordDisplayScreen>
    with WidgetsBindingObserver {
  VoidCallback? _unregisterWords;
  bool _resumePending = false;
  bool _continuing = false;
  bool _resuming = false;
  bool _retryResume = false;
  bool _started = false;
  bool _announcementQueued = false;
  PrivacyCoverController? _privacy;
  StreamSubscription<PrivacyCover>? _privacyResume;
  late final _words = WordDisplayController(
    widget.client,
    WordDisplayRequest.setup(
      widget.frame.id,
      widget.frame.generation,
      widget.frame.revision!,
    ),
    cancelNative: () => widget.flow.cancelWordDisplay(widget.frame),
    beforeFailureCleanup: (failure) =>
        widget.flow.recordWordDisplayFailure(widget.frame, failure),
    isCurrent: () =>
        mounted && identical(widget.flow.publicFrame, widget.frame),
    onPublished: () {
      widget.flow.wordsPublished(widget.frame);
      _announceResume();
    },
  );
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _privacyResume = widget.client.privacyCovers.listen((_) {
      unawaited(_resumeDisplay());
    });
    _unregisterWords = widget.registerWordRetirement?.call(_words.retire);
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
    if (!mounted || _privacy?.covered == true) return;
    if (!_started &&
        (WidgetsBinding.instance.lifecycleState == null ||
            WidgetsBinding.instance.lifecycleState ==
                AppLifecycleState.resumed)) {
      _started = true;
      unawaited(_run());
    }
    unawaited(_resumeDisplay());
    _announceResume();
  }

  void _announceResume() {
    if (!mounted || _announcementQueued || _words.words?.disposed != false) {
      return;
    }
    _announcementQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _announcementQueued = false;
      if (!mounted ||
          _privacy?.covered == true ||
          _words.words?.disposed != false ||
          (WidgetsBinding.instance.lifecycleState != null &&
              WidgetsBinding.instance.lifecycleState !=
                  AppLifecycleState.resumed) ||
          !widget.flow.takeResumedDisplayAnnouncement(widget.frame)) {
        return;
      }
      unawaited(
        SemanticsService.sendAnnouncement(
          View.of(context),
          'Your secret passphrase is shown again.',
          Directionality.of(context),
        ),
      );
    });
  }

  Future<void> _run() async {
    try {
      final end = await _words.run();
      if (end.reason == WordDisplayEnd.suspended) {
        _resumePending = true;
        _resumeDisplay();
      } else if (end.reason != WordDisplayEnd.continued) {
        await widget.flow.cancelWordDisplay(widget.frame);
      }
    } on NativeFailure catch (failure) {
      await widget.flow.failWordDisplay(widget.frame, failure);
    }
  }

  Future<void> _resumeDisplay() async {
    if (!mounted ||
        !_resumePending ||
        _continuing ||
        _privacy?.covered == true ||
        (WidgetsBinding.instance.lifecycleState != null &&
            WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.resumed)) {
      return;
    }
    if (_resuming) {
      _retryResume = true;
      return;
    }
    _resuming = true;
    try {
      if (await widget.flow.resumeDisplay(widget.frame)) _resumePending = false;
    } finally {
      _resuming = false;
      if (_retryResume) {
        _retryResume = false;
        unawaited(_resumeDisplay());
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _privacyChanged();
    } else if (state != AppLifecycleState.inactive) {
      _resumePending = false;
      if (!_started) {
        _started = true;
        unawaited(_words.close());
      }
    }
  }

  Future<void> _continue() async {
    if (_continuing) return;
    setState(() => _continuing = true);
    try {
      final suspended = await widget.flow.startQuiz(widget.frame, () async {
        final client = widget.client;
        if (client is! QuizDisplayClient) {
          throw const NativeFailure('recovery_unavailable');
        }
        await _words.releaseForQuiz(client);
      });
      if (suspended) _resumePending = true;
    } finally {
      if (mounted) setState(() => _continuing = false);
      if (widget.flow.ownsWordDisplay(widget.frame) &&
          (_resumePending || _words.suspended)) {
        _resumePending = true;
        _resumeDisplay();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _privacy?.removeListener(_privacyChanged);
    unawaited(_privacyResume?.cancel());
    _unregisterWords?.call();
    _words.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_continuing && _words.words == null) {
      // Only the shared progress bar survives the native handoff.
      return VaultTaskFrame(
        backgroundColor: context.colors.canvas,
        minimum: VaultTaskMinimum.withContent(context, 54),
        child: StepScaffold(
          progress: SetupStage.backup.at(.08),
          handlesSystemBack: false,
          showBack: false,
        ),
      );
    }
    return _wordPage();
  }

  Widget _wordPage() => WordDisplayScreen(
    surfaceKey: widget.surfaceKey,
    controller: _words,
    onClose: widget.flow.canGoBack
        ? widget.onBack ?? () => unawaited(_words.close())
        : null,
    onContinue: _continue,
    preparing:
        widget.flow.wordPreparationPhase == SetupFlowPhase.backupExhausted
        ? const SetupBackupExhaustedScreen(onShowWords: null)
        : SetupBackupIntroductionScreen(
            surfaceKey: widget.surfaceKey,
            onShowWords: null,
            onBack: null,
          ),
  );
}
