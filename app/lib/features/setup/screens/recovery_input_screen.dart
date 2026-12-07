import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../app/app_privacy_host.dart';
import '../../../app/privacy_cover_controller.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/secret_text_field.dart';
import '../../../core/design/widgets/step_progress.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/task_components.dart' show showVaultSheet;
import '../../../core/native/credential_operation_contract.dart';
import '../../../core/native/native_client.dart';
import '../model/recovery_dictionary.dart';
import '../native/recovery_client.dart';
import '../native/recovery_input_client.dart';
import '../state/recovery_input_draft.dart';
import '../state/setup_flow_controller.dart';
import '../widgets/recovery_word_stack.dart';
import '../widgets/setup_commit_action.dart';
import '../widgets/recovery_entered_words_sheet.dart';

/// Transient recovery input under the app-wide privacy cover. No words return
/// from native, and the final submission leaves only constant public paint.
class RecoveryInputScreen extends StatefulWidget {
  const RecoveryInputScreen({
    super.key,
    required this.flow,
    required this.frame,
    required this.onBack,
    this.client,
    this.registerRetirement,
  });

  final SetupFlowController flow;
  final SetupFlowSnapshot frame;
  final VoidCallback? onBack;
  final RecoveryInputClient? client;
  final VoidCallback Function(VoidCallback)? registerRetirement;

  @override
  State<RecoveryInputScreen> createState() => _RecoveryInputScreenState();
}

class _RecoveryInputScreenState extends State<RecoveryInputScreen>
    with WidgetsBindingObserver {
  late final _client = widget.client ?? PlatformRecoveryInputClient();
  RecoveryInputDraft _draft = RecoveryInputDraft();
  final _focus = FocusNode(debugLabel: 'RecoveryWord');
  RecoveryInputBinding? _binding;
  CredentialToken? _token;
  VoidCallback? _unregister;
  PrivacyCoverController? _privacy;
  var _started = false;
  var _retired = false;
  var _submitted = false;
  var _invalidWords = false;
  var _viewEntered = false;
  ModalRoute<int>? _enteredRoute;

  bool get _current =>
      mounted && !_retired && widget.flow.ownsRestoreInput(widget.frame);
  bool get _editable => _current && !_submitted && _token != null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _unregister = widget.registerRetirement?.call(_retire);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final privacy = AppPrivacyScope.maybeOf(context);
    if (privacy != _privacy) {
      _privacy?.removeListener(_privacyChanged);
      _privacy = privacy;
      privacy?.addListener(_privacyChanged);
    }
    if (!_started && privacy?.covered != true) {
      _started = true;
      unawaited(_begin());
    }
  }

  void _privacyChanged() {
    if (!_current) return;
    if (_privacy?.covered == true && _started) {
      _retire();
      unawaited(widget.flow.cancel());
    } else if (!_started && _privacy?.covered == false) {
      _started = true;
      unawaited(_begin());
    }
  }

  Future<void> _begin() async {
    final binding = RecoveryInputBinding.forFrame(widget.frame);
    _binding = binding;
    try {
      final token = await _client.begin(binding);
      if (!_current || !identical(_binding, binding)) {
        token.dispose();
        await _client.cancel(binding);
        return;
      }
      setState(() => _token = token);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_editable && !_draft.complete && !_viewEntered) {
          _focus.requestFocus();
        }
      });
    } on NativeFailure catch (failure) {
      if (_current) {
        _retire();
        await widget.flow.failRestoreInput(widget.frame, failure);
      }
    }
  }

  void _retire() {
    if (_retired) return;
    _retired = true;
    _viewEntered = false;
    _draft.retire();
    _dismissEntered();
    _focus.unfocus();
    _token?.dispose();
    _token = null;
    final binding = _binding;
    _binding = null;
    if (binding != null && !_submitted) {
      // The setup flow's cancellation owns the terminal cleanup verdict.
      unawaited(_client.cancel(binding).catchError((Object _) {}));
    }
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed || !_current) return;
    _retire();
    unawaited(widget.flow.cancel());
  }

  void _acceptWord() {
    if (!_editable) return;
    if (_draft.acceptTypedWord() && _draft.complete) _focus.unfocus();
  }

  void _dismissEntered() {
    final route = _enteredRoute;
    if (route == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
  }

  Future<void> _showEntered() async {
    if (!_editable || _viewEntered || _draft.count == 0) return;
    _focus.unfocus();
    setState(() => _viewEntered = true);
    final position = await showVaultSheet<int>(
      context,
      builder: (sheetContext, close) {
        _enteredRoute = ModalRoute.of<int>(sheetContext);
        return ListenableBuilder(
          listenable: _draft,
          builder: (context, _) {
            if (!_current || _draft.retired) {
              _dismissEntered();
              return const SizedBox.shrink();
            }
            return RecoveryEnteredWordsSheet(
              draft: _draft,
              onClose: close,
              onEdit: (position) => Navigator.of(sheetContext).pop(position),
            );
          },
        );
      },
    );
    _enteredRoute = null;
    if (!_current) return;
    setState(() => _viewEntered = false);
    if (position != null && _editable) _draft.editFrom(position);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_editable && !_draft.complete) _focus.requestFocus();
    });
  }

  Future<void> _submit() async {
    final token = _token;
    final binding = _binding;
    if (!_editable || !_draft.complete || token == null || binding == null) {
      return;
    }
    if (!widget.flow.beginRestoreSubmission(widget.frame)) return;
    final payload = _draft.takePayload();
    _focus.unfocus();
    setState(() {
      _submitted = true;
      _viewEntered = false;
      _token = null;
    });
    try {
      final result = await _client.submit(binding, token, payload);
      if (!_current || !identical(_binding, binding)) return;
      if (result == RecoveryInputSubmit.invalidWords) {
        widget.flow.rejectRestoreSubmission(widget.frame);
        setState(() {
          _submitted = false;
          _invalidWords = true;
          _binding = null;
        });
      }
      // Accepted input waits on the setup owner's existing terminal exchange.
    } on NativeFailure catch (failure) {
      if (_current) {
        _retire();
        await widget.flow.failRestoreInput(widget.frame, failure);
      }
    } finally {
      token.dispose();
      payload.dispose();
    }
  }

  void _restart() {
    if (!_current || !_invalidWords) return;
    _draft.dispose();
    setState(() {
      _draft = RecoveryInputDraft();
      _invalidWords = false;
    });
    unawaited(_begin());
  }

  @override
  void dispose() {
    _unregister?.call();
    _privacy?.removeListener(_privacyChanged);
    WidgetsBinding.instance.removeObserver(this);
    // Do not schedule paint from a departing element.
    _retired = true;
    _dismissEntered();
    _token?.dispose();
    final binding = _binding;
    if (binding != null && !_submitted) {
      unawaited(_client.cancel(binding).catchError((Object _) {}));
    }
    _draft.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _draft,
    builder: (context, _) {
      final count = _submitted || _invalidWords ? 24 : _draft.count;
      final complete = _submitted || _invalidWords || _draft.complete;
      final enabled = _editable && !_invalidWords && !_viewEntered;
      final suggestions = enabled && !complete
          ? _draft.suggestions
          : const <int>[];
      void choose(int slot, int index) {
        if (!_editable || _viewEntered) return;
        if (_draft.chooseSuggestion(slot, expectedIndex: index) &&
            _draft.complete) {
          _focus.unfocus();
        }
      }

      final next = VaultButton(
        identifier: 'vault.recovery.input.continue',
        label: 'Continue',
        // Exact/unique input is accepted by the keyboard or its candidate.
        // Native's empty/invalid Continue remains disabled.
        onPressed: null,
      );
      return StepScaffold(
        progress: SetupStage.backup.at(count / 24),
        title: 'Enter your secret passphrase',
        titleStyle: context.type.title2,
        subtitle: 'Enter your 24 words in order.',
        onBack: _submitted ? null : widget.onBack,
        showBack: !_submitted && widget.onBack != null,
        handlesSystemBack: false,
        animateContent: false,
        content: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_invalidWords)
                    Text(
                      "These words don't form a valid secret passphrase.",
                      textAlign: TextAlign.center,
                      style: context.type.callout.copyWith(
                        color: context.colors.danger,
                      ),
                    )
                  else if (!_retired)
                    Offstage(
                      offstage: _viewEntered,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (complete)
                            Text(
                              'All 24 words entered.',
                              textAlign: TextAlign.center,
                              style: context.type.callout,
                            )
                          else if (!_draft.retired)
                            Semantics(
                              container: true,
                              explicitChildNodes: true,
                              label: 'Word ${count + 1} of 24',
                              child: RecoveryWordStack(
                                key: ObjectKey(_draft),
                                position: count + 1,
                                focus: _focus,
                                error: _draft.invalidPrefix,
                                child: VaultSecretTextField(
                                  key: ObjectKey(_draft.prefix),
                                  label: 'Word ${count + 1}',
                                  recoveryPosition: count + 1,
                                  showKeyboardAccessories: false,
                                  identifier: 'vault.recovery.input.word',
                                  semanticLabel: 'Recovery word input',
                                  controller: _draft.prefix,
                                  focusNode: _focus,
                                  enabled: _editable && !_invalidWords,
                                  error: _draft.invalidPrefix,
                                  textInputAction: TextInputAction.next,
                                  onSubmitted: _acceptWord,
                                  onEmptyBackspace: enabled && count > 0
                                      ? _draft.previous
                                      : null,
                                ),
                              ),
                            ),
                          if (_draft.invalidPrefix) ...[
                            const SizedBox(height: 8),
                            Text(
                              'Choose a matching word or keep typing.',
                              textAlign: TextAlign.center,
                              style: context.type.footnote.copyWith(
                                color: context.colors.danger,
                              ),
                            ),
                          ],
                        ],
                      ),
                    )
                  else
                    Text('Recovery input closed', style: context.type.body),
                  if (_editable && !_invalidWords && count > 0) ...[
                    const SizedBox(height: 16),
                    VaultButton.plain(
                      identifier: 'vault.recovery.input.viewEntered',
                      label: 'View entered',
                      onPressed: !_viewEntered
                          ? () => unawaited(_showEntered())
                          : null,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
        actions: [
          if (_invalidWords)
            VaultButton(
              identifier: 'vault.recovery.input.restart',
              label: 'Start over',
              onPressed: _current ? _restart : null,
            )
          else if (suggestions.isNotEmpty)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final (slot, index) in suggestions.indexed) ...[
                    if (slot > 0) const SizedBox(width: 8),
                    Semantics(
                      identifier: 'vault.recovery.input.suggestion.$slot',
                      label: 'Word suggestion ${slot + 1}',
                      button: true,
                      enabled: true,
                      onTap: () => choose(slot, index),
                      excludeSemantics: true,
                      child: VaultButton.secondary(
                        label: recoveryDictionary[index],
                        expand: false,
                        onPressed: () => choose(slot, index),
                      ),
                    ),
                  ],
                ],
              ),
            )
          else if (complete)
            Column(
              children: [
                if (enabled && count > 0)
                  VaultButton.plain(
                    identifier: 'vault.recovery.input.previous',
                    label: 'Previous word',
                    onPressed: () {
                      _draft.previous();
                      _focus.requestFocus();
                    },
                  ),
                SetupCommitAction.restore(
                  busy: _submitted,
                  onPressed: enabled ? () => unawaited(_submit()) : null,
                ),
              ],
            )
          else
            Row(
              children: [
                if (enabled && count > 0) ...[
                  Expanded(
                    child: VaultButton.plain(
                      identifier: 'vault.recovery.input.previous',
                      label: 'Previous word',
                      onPressed: () {
                        _draft.previous();
                        _focus.requestFocus();
                      },
                    ),
                  ),
                  const SizedBox(width: 12),
                ],
                Expanded(flex: 3, child: next),
              ],
            ),
        ],
      );
    },
  );
}
