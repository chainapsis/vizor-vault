import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/native/native_client.dart';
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
    this.vaultLabel,
    this.showBiometricReminder = false,
    this.preparing,
  });
  const WordDisplayScreen.concealed({
    super.key,
    this.surfaceKey,
    required this.onClose,
    this.onContinue,
    this.vaultLabel,
    this.showBiometricReminder = false,
  }) : controller = null,
       preparing = null;
  final Key? surfaceKey;
  final WordDisplayController? controller;
  final VoidCallback? onClose;
  final VoidCallback? onContinue;
  final String? vaultLabel;
  final bool showBiometricReminder;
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
      return WordDisplaySurface(
        key: surfaceKey,
        words: words,
        onClose: onClose,
        onPrimary: onContinue == null
            ? onClose
            : words == null
            ? null
            : onContinue,
        setup: onContinue != null,
        vaultLabel: vaultLabel,
        showBiometricReminder: showBiometricReminder,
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

class _SetupWordDisplayScreenState extends State<SetupWordDisplayScreen> {
  VoidCallback? _unregisterWords;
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
    onPublished: () => widget.flow.wordsPublished(widget.frame),
  );
  @override
  void initState() {
    super.initState();
    _unregisterWords = widget.registerWordRetirement?.call(_words.retire);
    unawaited(_run());
  }

  Future<void> _run() async {
    try {
      final end = await _words.run();
      if (end.reason != WordDisplayEnd.continued) {
        await widget.flow.cancelWordDisplay(widget.frame);
      }
    } on NativeFailure catch (failure) {
      await widget.flow.failWordDisplay(widget.frame, failure);
    }
  }

  void _continue() {
    unawaited(
      widget.flow.startQuiz(widget.frame, () async {
        final client = widget.client;
        if (client is! QuizDisplayClient) {
          throw const NativeFailure('recovery_unavailable');
        }
        await _words.releaseForQuiz(client);
      }),
    );
  }

  @override
  void dispose() {
    _unregisterWords?.call();
    _words.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => WordDisplayScreen(
    surfaceKey: widget.surfaceKey,
    controller: _words,
    onClose: widget.flow.canGoBack
        ? widget.onBack ?? () => unawaited(_words.close())
        : null,
    onContinue: _continue,
    showBiometricReminder: widget.flow.biometricReminder,
    preparing:
        widget.flow.wordPreparationPhase == SetupFlowPhase.backupExhausted
        ? const SetupBackupExhaustedScreen(onShowWords: null)
        : SetupBackupIntroductionScreen(
            surfaceKey: widget.surfaceKey,
            onShowWords: null,
            onBack: null,
            showBiometricReminder: widget.flow.biometricReminder,
          ),
  );
}
