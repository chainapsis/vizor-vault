import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import '../../../app/app_controller.dart';
import '../../../app/app_privacy_host.dart';
import '../../../app/privacy_cover_controller.dart';
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/haptics.dart';
import '../../../core/design/motion/shaker.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/widgets/edge_fade.dart';
import '../../../core/design/widgets/pressable.dart';
import '../../../core/design/widgets/result_badge.dart';
import '../../../core/design/widgets/result_scaffold.dart';
import '../../../core/design/widgets/secret_text_field.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/task_components.dart'
    show showVaultDetailsSheet;
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/vault_sheet.dart';
import '../../../core/design/widgets/vault_text_link.dart';
import '../../../core/design/widgets/vault_window_layout.dart';
import '../../../core/native/credential_operation_contract.dart';
import '../../../core/native/native_client.dart';
import '../../../core/native/secret_payload.dart';
import '../../setup/widgets/recovery_word_controls.dart';
import '../../setup/state/recovery_input_draft.dart';
import '../../setup/widgets/recovery_entered_words_sheet.dart';
import '../../setup/widgets/recovery_word_stack.dart';
import '../../wallet/widgets/vault_keyboard.dart';
import '../../wallet/widgets/vault_keyboard_presence.dart';
import '../native/recovery_check_client.dart';
import '../state/vault_keyboard_preference.dart';

/// Stateless offline drill that checks 24 entered BIP-39 words against the
/// active base vault's seed fingerprint without decrypting or revealing stored
/// custody material. All entered words are erased immediately on exit, cancel,
/// vault lock, or background.
class RecoveryCheckScreen extends StatefulWidget {
  const RecoveryCheckScreen({
    super.key,
    required this.controller,
    this.client,
    this.vaultKeyboard,
  });

  final AppController controller;
  final RecoveryCheckClient? client;
  final VaultKeyboardPreference? vaultKeyboard;

  @override
  State<RecoveryCheckScreen> createState() => _RecoveryCheckScreenState();
}

class _RecoveryCheckScreenState extends State<RecoveryCheckScreen>
    with WidgetsBindingObserver {
  late final _client = widget.client ?? PlatformRecoveryCheckClient();
  late final int _epoch;
  RecoveryInputDraft _draft = RecoveryInputDraft();
  final _focus = FocusNode(debugLabel: 'RecoveryCheckWord');
  RecoveryWordsPayload? _inFlightPayload;
  int? _selectionEpochAtEntry;
  PrivacyCoverController? _privacy;
  final _keyboardOwner = Object();
  VaultKeyboardPresence? _keyboard;
  VaultKeyboardPreference? _keyboardPref;
  bool? _builtIn;
  bool _leavingVaultKeyboard = false;
  bool _reduced = false;
  bool _routeCurrent = true;
  bool _retired = false;
  bool _submitting = false;
  bool _closing = false;
  bool _viewEntered = false;
  bool _invalidWords = false;
  bool _confirmingExit = false;
  String? _errorText;
  RecoveryCheckOutcome? _outcome;
  int _shake = 0;
  ModalRoute<int>? _enteredRoute;
  BuildContext? _exitPromptContext;
  bool _inactive = const {
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
    AppLifecycleState.detached,
  }.contains(WidgetsBinding.instance.lifecycleState);

  static double _headingClearance(double height) =>
      (height - 186).clamp(0.0, 40.0);

  bool get _hasResult =>
      _outcome == RecoveryCheckOutcome.matched ||
      _outcome == RecoveryCheckOutcome.mismatch;

  bool get _current =>
      mounted &&
      !_retired &&
      widget.controller.hasLockedVault &&
      widget.controller.hasViewingContext &&
      !widget.controller.hasPassphraseWallet &&
      widget.controller.walletPresentationEpoch == _epoch;

  bool get _awaitingPreference =>
      _keyboard != null && _keyboardPref != null && _builtIn == null;

  bool get _concealed => _inactive || _privacy?.covered == true;

  bool get _editable =>
      _current && !_submitting && !_hasResult && !_awaitingPreference;

  bool get _interactive => _editable && !_concealed && !_leavingVaultKeyboard;

  bool get _wantsVaultKeyboard =>
      _keyboard != null &&
      _builtIn == true &&
      !_leavingVaultKeyboard &&
      _routeCurrent &&
      _interactive &&
      !_viewEntered &&
      !_draft.complete &&
      _focus.hasFocus;

  @override
  void initState() {
    super.initState();
    _epoch = widget.controller.walletPresentationEpoch;
    WidgetsBinding.instance.addObserver(this);
    _focus.addListener(_focusChanged);
    widget.controller.addListener(_controllerChanged);
    _draft.addListener(_draftChanged);
  }

  @override
  void didUpdateWidget(RecoveryCheckScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.removeListener(_controllerChanged);
      widget.controller.addListener(_controllerChanged);
      _retireAndClose(notify: false);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _keyboard = VaultKeyboardScope.maybeOf(context);
    final pref =
        widget.vaultKeyboard ?? VaultKeyboardScope.preferenceOf(context);
    if (!identical(pref, _keyboardPref)) {
      _keyboardPref = pref;
      pref?.prepareForPrompt();
    }
    _reduced = VaultMotion.reduced(context);
    final sheetVisible = VaultSheetActivity.visibleOf(context);
    final routeCurrent =
        (ModalRoute.of(context)?.isCurrent ?? true) && !sheetVisible;
    if (routeCurrent != _routeCurrent) {
      _routeCurrent = routeCurrent;
      if (!_routeCurrent) {
        _keyboard?.hide(_keyboardOwner, move: false);
      } else {
        _restoreFocus();
      }
    }
    final privacy = AppPrivacyScope.maybeOf(context);
    if (privacy != _privacy) {
      _privacy?.removeListener(_privacyChanged);
      _privacy = privacy;
      privacy?.addListener(_privacyChanged);
      _selectionEpochAtEntry ??= privacy?.current?.selectionEpoch;
    }
  }

  void _controllerChanged() {
    if (!mounted || _retired) return;
    if (!_current) {
      _retireAndClose();
    }
  }

  void _draftChanged() {
    if (!_invalidWords && _errorText == null) return;
    if (!_draft.complete && mounted) {
      setState(() {
        _invalidWords = false;
        _errorText = null;
      });
    }
  }

  void _privacyChanged() {
    if (!mounted || _retired) return;
    final current = _privacy?.current;
    _selectionEpochAtEntry ??= current?.selectionEpoch;
    final epochChanged =
        _selectionEpochAtEntry != null &&
        current != null &&
        current.selectionEpoch != _selectionEpochAtEntry;
    if (epochChanged ||
        const {
          PrivacyState.empty,
          PrivacyState.locked,
          PrivacyState.lockUnconfirmed,
          PrivacyState.unavailable,
        }.contains(current?.state)) {
      _retireAndClose();
    } else if (_privacy?.covered == true) {
      _conceal();
    } else if (!_concealed) {
      setState(() {});
      _restoreFocus();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted || _retired) return;
    if (state == AppLifecycleState.inactive) {
      _inactive = true;
      _conceal();
    } else if (state == AppLifecycleState.resumed) {
      setState(() => _inactive = false);
      _restoreFocus();
    } else {
      // Background, hidden, or detached: erase immediately and close.
      _retireAndClose();
    }
  }

  void _conceal() {
    if (_submitting) {
      _retireAndClose();
      return;
    }
    _keyboard?.hide(_keyboardOwner, move: false);
    _viewEntered = false;
    _dismissEntered();
    _focus.unfocus();
    if (mounted) setState(() {});
  }

  void _restoreFocus() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_interactive ||
          !_routeCurrent ||
          _draft.complete ||
          _viewEntered ||
          _confirmingExit) {
        return;
      }
      _focus.requestFocus();
    });
  }

  void _syncKeyboard() {
    if (!mounted) return;
    final keyboard = _keyboard;
    if (keyboard == null) return;
    if (_wantsVaultKeyboard) {
      final matches = _draft.matches;
      keyboard.show(
        _keyboardOwner,
        VaultKeyboardClient(
          mode: VaultKeyboardMode.bip39Word,
          onKey: _typeRecoveryKey,
          onDelete: _deleteRecoveryKey,
          onSystemKeyboard: _useSystemKeyboard,
          onSubmit: _acceptWord,
          submitLabel: _draft.count == 23 ? 'Done' : 'Next',
          submitHighlighted: matches.accepted != null,
          suggestions: matches.suggestions,
          onSuggestion: _chooseSuggestion,
        ),
        move: !_reduced,
        route: ModalRoute.of(context),
      );
    } else {
      keyboard.hide(
        _keyboardOwner,
        move:
            !_reduced &&
            !_concealed &&
            !_retired &&
            _routeCurrent &&
            !_viewEntered,
      );
    }
  }

  void _dismissKeyboard() {
    if (!mounted) return;
    _focus.unfocus();
  }

  void _focusChanged() {
    _syncKeyboard();
    if (_reduced && mounted) setState(() {});
  }

  void _typeRecoveryKey(int code) {
    if (!mounted || !_wantsVaultKeyboard) return;
    if (!_draft.prefix.editPassword(code)) return;
    unawaited(HapticFeedback.selectionClick());
  }

  void _deleteRecoveryKey() {
    if (!mounted || !_wantsVaultKeyboard) return;
    if (_draft.prefix.isEmpty) {
      if (_draft.count > 0) {
        _draft.previous();
        unawaited(HapticFeedback.selectionClick());
      }
      return;
    }
    if (!_draft.prefix.editPassword(null)) return;
    unawaited(HapticFeedback.selectionClick());
  }

  void _chooseSuggestion(int slot, int index) {
    if (!_interactive || _viewEntered) return;
    if (_draft.chooseSuggestion(slot, expectedIndex: index)) {
      _wordAccepted();
    }
  }

  void _useSystemKeyboard() {
    final keyboard = _keyboard;
    if (!mounted || !_wantsVaultKeyboard || keyboard == null) return;
    _draft.prefix.clear();
    _focus.unfocus();
    keyboard.position.addListener(_vaultKeyboardMoved);
    setState(() => _leavingVaultKeyboard = true);
    keyboard.hide(_keyboardOwner, move: !_reduced);
    if (_leavingVaultKeyboard && keyboard.position.value == 0) {
      _vaultKeyboardMoved();
    }
  }

  void _vaultKeyboardMoved() {
    final keyboard = _keyboard;
    if (keyboard == null || keyboard.position.value != 0) return;
    keyboard.position.removeListener(_vaultKeyboardMoved);
    if (!mounted) return;
    _draft.prefix.clear();
    _focus.unfocus();
    setState(() {
      _leavingVaultKeyboard = false;
      _builtIn = false;
    });
    _restoreFocus();
  }

  void _acceptWord() {
    if (!_interactive) return;
    if (_draft.acceptTypedWord()) {
      _wordAccepted();
    } else {
      _announce('Choose a matching word or keep typing.');
      if (!VaultMotion.reduced(context)) setState(() => _shake++);
    }
  }

  void _wordAccepted() {
    Haptics.tick();
    _announce(
      _draft.complete
          ? 'Word 24 accepted. All 24 words entered.'
          : 'Word ${_draft.count} accepted.',
    );
    if (_draft.complete) _focus.unfocus();
  }

  void _announce(String message) {
    if (!_current) return;
    unawaited(
      SemanticsService.sendAnnouncement(
        View.of(context),
        message,
        Directionality.of(context),
      ),
    );
  }

  void _dismissEntered() {
    final route = _enteredRoute;
    if (route == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _dismissExitPrompt() {
    final promptContext = _exitPromptContext;
    if (promptContext == null || !promptContext.mounted) return;
    final route = ModalRoute.of(promptContext);
    if (route != null && route.isActive) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (route.isActive) route.navigator?.removeRoute(route);
      });
    }
  }

  Future<void> _showEntered() async {
    if (!_interactive || _viewEntered || _confirmingExit || _draft.count == 0) {
      return;
    }
    setState(() => _viewEntered = true);
    _keyboard?.hide(_keyboardOwner, move: false);
    _focus.unfocus();
    final position = await showVaultSheetRoute<int>(
      context,
      privateSurface: context.colors.canvas,
      enableDrag: false,
      builder: (sheetContext) {
        _enteredRoute = ModalRoute.of<int>(sheetContext);
        if (!_current || _concealed || !_viewEntered) {
          _dismissEntered();
          return const SizedBox.shrink();
        }
        return ListenableBuilder(
          listenable: _draft,
          builder: (context, _) {
            if (!_current || _draft.retired) {
              _dismissEntered();
              return const SizedBox.shrink();
            }
            return RecoveryEnteredWordsSheet(
              draft: _draft,
              onClose: () => Navigator.of(sheetContext).maybePop(),
              onEdit: (position) =>
                  Navigator.of(sheetContext).maybePop(position),
            );
          },
        );
      },
    );
    _enteredRoute = null;
    if (!_current) return;
    setState(() => _viewEntered = false);
    if (position != null && _interactive) {
      _draft.editFrom(position);
    }
    _restoreFocus();
  }

  Future<void> _submit() async {
    if (!_interactive || !_draft.complete || _viewEntered || _confirmingExit) {
      return;
    }
    final payload = _inFlightPayload = _draft.takePayload();
    _focus.unfocus();
    _keyboard?.hide(_keyboardOwner, move: false);
    setState(() {
      _submitting = true;
      _viewEntered = false;
      _invalidWords = false;
      _errorText = null;
    });
    try {
      final result = await _client.verify(payload);
      if (!_current) return;
      if (result == RecoveryCheckOutcome.invalidWords) {
        _restoreInvalidWords(payload);
        _announce("These words don't form a valid secret passphrase.");
        if (mounted && !VaultMotion.reduced(context)) {
          setState(() => _shake++);
        }
      } else {
        setState(() {
          _submitting = false;
          _outcome = result;
        });
      }
    } catch (error) {
      if (!_current) return;
      if (error is NativeFailure &&
          const {
            'vault_inactive',
            'vault_unavailable',
            'vault_cancelled',
            'vault_expired',
            'vault_denied',
          }.contains(error.code)) {
        _retireAndClose();
        return;
      }
      _draft.removeListener(_draftChanged);
      _draft.dispose();
      setState(() {
        _draft = RecoveryInputDraft()..addListener(_draftChanged);
        _submitting = false;
        _errorText = 'Couldn’t check your secret passphrase. Try again.';
      });
      _restoreFocus();
    } finally {
      if (identical(_inFlightPayload, payload)) _inFlightPayload = null;
      payload.dispose();
    }
  }

  void _restoreInvalidWords(RecoveryWordsPayload payload) {
    final retired = _draft;
    retired.removeListener(_draftChanged);
    final restored = RecoveryInputDraft.restore(payload)
      ..addListener(_draftChanged);
    setState(() {
      _draft = restored;
      _submitting = false;
      _invalidWords = true;
      _errorText = null;
    });
    retired.dispose();
  }

  void _restart() {
    if (!_current || _concealed) return;
    _keyboard?.position.removeListener(_vaultKeyboardMoved);
    _draft.removeListener(_draftChanged);
    _draft.dispose();
    _keyboardPref?.prepareForPrompt();
    setState(() {
      _leavingVaultKeyboard = false;
      _builtIn = null;
      _draft = RecoveryInputDraft()..addListener(_draftChanged);
      _outcome = null;
      _invalidWords = false;
      _errorText = null;
    });
    _restoreFocus();
  }

  void _eraseInFlight() {
    _inFlightPayload?.dispose();
    _inFlightPayload = null;
  }

  void _retire({bool notify = true}) {
    if (_retired) return;
    _retired = true;
    _keyboard?.hide(_keyboardOwner, move: false);
    _viewEntered = false;
    _draft.removeListener(_draftChanged);
    _draft.retire(notify: notify);
    _dismissEntered();
    _dismissExitPrompt();
    _focus.unfocus();
    _eraseInFlight();
    if (mounted && notify) setState(() {});
  }

  void _close() {
    if (_closing || !mounted) return;
    _closing = true;
    _retire();
    final route = ModalRoute.of(context);
    if (route != null && route.isActive) {
      if (route.isCurrent) {
        Navigator.of(context).pop();
      } else {
        route.navigator?.removeRoute(route);
      }
    }
  }

  void _retireAndClose({bool notify = true}) {
    _retire(notify: notify);
    if (_closing || !mounted) return;
    _closing = true;
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    if (notify) {
      route.navigator?.removeRoute(route);
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (route.isActive) route.navigator?.removeRoute(route);
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }
  }

  Future<void> _handleBack() async {
    if (!mounted || _closing || _submitting) return;
    if (_hasResult || (_draft.count == 0 && _draft.prefix.isEmpty)) {
      _close();
      return;
    }
    if (_confirmingExit) return;
    _confirmingExit = true;
    _keyboard?.hide(_keyboardOwner, move: false);
    _focus.unfocus();
    try {
      final discard = await showVaultDetailsSheet<bool>(
        context,
        title: 'Discard what you entered?',
        closeLabel: 'Keep going',
        child: Builder(
          builder: (promptContext) {
            _exitPromptContext = promptContext;
            if (!_current) {
              _dismissExitPrompt();
              return const SizedBox.shrink();
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  "The words you entered will be cleared. Your vault won't be changed.",
                ),
                const SizedBox(height: 24),
                VaultButton(
                  label: 'Keep going',
                  identifier: 'vault.recovery_check.discard.keep',
                  onPressed: () => Navigator.of(promptContext).pop(false),
                ),
                const SizedBox(height: VaultSpace.xs),
                VaultIdentifiedSemantics(
                  identifier: 'vault.recovery_check.discard.confirm',
                  child: VaultTextLink(
                    onPressed: () => Navigator.of(promptContext).pop(true),
                    child: const Text('Discard'),
                  ),
                ),
              ],
            );
          },
        ),
      );
      if (mounted && discard == true) {
        _close();
      } else if (_current && !_concealed) {
        _restoreFocus();
      }
    } finally {
      _confirmingExit = false;
      _exitPromptContext = null;
    }
  }

  @override
  void dispose() {
    _keyboard?.position.removeListener(_vaultKeyboardMoved);
    _keyboard?.hide(_keyboardOwner, move: false);
    widget.controller.removeListener(_controllerChanged);
    _privacy?.removeListener(_privacyChanged);
    WidgetsBinding.instance.removeObserver(this);
    _retired = true;
    _dismissEntered();
    _dismissExitPrompt();
    _eraseInFlight();
    _draft.removeListener(_draftChanged);
    _draft.dispose();
    _focus.removeListener(_focusChanged);
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pref = _keyboardPref;
    if (_keyboard != null && pref != null) {
      return ListenableBuilder(
        listenable: pref,
        builder: (context, _) {
          if (!pref.busy && _builtIn == null) {
            _builtIn = pref.useVaultKeyboard;
          }
          return _buildBody(context, useVaultKeyboard: _builtIn == true);
        },
      );
    }
    return _buildBody(context, useVaultKeyboard: false);
  }

  Widget _buildBody(
    BuildContext context, {
    required bool useVaultKeyboard,
  }) => ListenableBuilder(
    listenable: _draft,
    builder: (context, _) {
      if (_retired) return const SizedBox.shrink();
      if (_hasResult) {
        if (_keyboard != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) => _syncKeyboard());
        }
        final matched = _outcome == RecoveryCheckOutcome.matched;
        final result = Semantics(
          identifier: VaultSemanticIds.recoveryCheckResult,
          container: true,
          child: ResultScaffold(
            hero: ResultBadge(tone: matched ? ResultTone.ok : ResultTone.warn),
            title: matched
                ? 'Secret passphrase matches'
                : 'Doesn’t match this vault',
            detail: matched
                ? 'These 24 words match this vault. Keep your backup in a safe place.'
                : 'These 24 words are valid, but they belong to a different vault. Check that you used the right backup.',
            assurance: matched
                ? 'Your words weren’t saved.'
                : 'Your vault was not changed.',
            close: true,
            onClose: _close,
            onBack: _close,
            actions: [
              if (!matched) ...[
                VaultButton(
                  identifier: VaultSemanticIds.recoveryCheckRetry,
                  label: 'Check again',
                  onPressed: _current && !_concealed ? _restart : null,
                ),
                const SizedBox(height: VaultSpace.sm),
                VaultButton.secondary(
                  identifier: VaultSemanticIds.recoveryCheckDone,
                  label: 'Done',
                  onPressed: _close,
                ),
              ] else
                VaultButton(
                  identifier: VaultSemanticIds.recoveryCheckDone,
                  label: 'Done',
                  onPressed: _close,
                ),
            ],
          ),
        );
        return VaultTaskFrame(
          backgroundColor: context.colors.canvas,
          minimum: VaultTaskMinimum.withContent(context, 22),
          child: result,
        );
      }

      final count = _submitting ? 24 : _draft.count;
      final complete = _submitting || _draft.complete;
      final enabled = _interactive && !_viewEntered;
      final dockedSuggestions = useVaultKeyboard && _keyboard != null;
      final live = !_retired && !_draft.retired && !_awaitingPreference;

      final statusChild = _errorText != null
          ? Text(
              _errorText!,
              style: context.type.body.copyWith(color: context.colors.warnInk),
            )
          : _invalidWords
          ? Text(
              'Invalid secret passphrase. Review your words.',
              style: context.type.body.copyWith(color: context.colors.warnInk),
            )
          : live && _draft.invalidPrefix
          ? Text(
              'Choose a matching word or keep typing.',
              style: context.type.body.copyWith(color: context.colors.danger),
            )
          : complete
          ? Text(
              'All 24 words entered.',
              style: context.type.body.copyWith(
                color: context.colors.ok,
                fontWeight: FontWeight.w600,
              ),
            )
          : null;

      final cards = Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (live)
            Visibility(
              visible: !_viewEntered && !_concealed,
              maintainSize: true,
              maintainState: true,
              maintainAnimation: true,
              child: RepaintBoundary(
                child: Shaker(
                  trigger: _shake,
                  child: Semantics(
                    container: true,
                    explicitChildNodes: true,
                    label: 'Word ${complete ? 24 : count + 1} of 24',
                    child: RecoveryWordStack(
                      key: ObjectKey(_draft),
                      position: complete ? 24 : count + 1,
                      focus: _focus,
                      error: _draft.invalidPrefix || _invalidWords,
                      child: complete
                          ? RecoveryCompletedWordCard(
                              draft: _draft,
                              error: _invalidWords,
                            )
                          : TapRegion(
                              groupId: VaultKeyboardPresence.tapGroup,
                              onTapUpOutside: useVaultKeyboard
                                  ? (_) {
                                      if (_focus.hasFocus) {
                                        _dismissKeyboard();
                                      }
                                    }
                                  : null,
                              child: VaultSecretTextField(
                                key: ValueKey(_draft.prefix),
                                label: 'Word ${count + 1}',
                                recoveryPosition: count + 1,
                                showPasswordSuggestions: false,
                                showKeyboardDismissAction: false,
                                useVaultKeyboard: useVaultKeyboard,
                                identifier: 'vault.recovery.input.word',
                                semanticLabel: 'Recovery word input',
                                controller: _draft.prefix,
                                focusNode: _focus,
                                enabled: _editable && !_leavingVaultKeyboard,
                                error: _draft.invalidPrefix,
                                textInputAction: TextInputAction.next,
                                onSubmitted: _acceptWord,
                                onEmptyBackspace: enabled && count > 0
                                    ? _draft.previous
                                    : null,
                              ),
                            ),
                    ),
                  ),
                ),
              ),
            )
          else
            const SizedBox(height: 98),
          const SizedBox(height: 16),
          SizedBox(
            key: const ValueKey('vault.recovery_check.status'),
            height: 24,
            child: Center(
              child: FittedBox(fit: BoxFit.scaleDown, child: statusChild),
            ),
          ),
          const SizedBox(height: 4),
          SizedBox(
            key: const ValueKey('vault.recovery_check.reviewRow'),
            height: 44,
            child: Center(
              child: live && count > 0
                  ? Pressable(
                      identifier: 'vault.recovery.input.viewEntered',
                      semanticLabel: 'View entered words',
                      onPressed: enabled
                          ? () => unawaited(_showEntered())
                          : null,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        child: Text(
                          'View entered',
                          style: context.type.body.copyWith(
                            color: context.colors.ink,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    )
                  : null,
            ),
          ),
        ],
      );

      final heading = Semantics(
        header: true,
        child: BalancedText(
          'Check secret passphrase',
          textAlign: TextAlign.center,
          style: context.type.title.copyWith(color: context.colors.ink),
        ),
      );
      final guidance = BalancedText(
        'Enter your 24 words in order. Your words won’t be saved.',
        textAlign: TextAlign.center,
        style: context.type.body.copyWith(color: context.colors.inkSecondary),
      );

      final page = Semantics(
        identifier: VaultSemanticIds.screenRecoveryCheck,
        container: true,
        child: StepScaffold(
          onBack: () => unawaited(_handleBack()),
          backFenced: _submitting,
          allowEdgeBack: count == 0 && !_submitting,
          animateContent: false,
          dockHorizontalPadding: 0,
          body: LayoutBuilder(
            builder: (context, viewport) {
              final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
              final compact = viewport.maxHeight < 160 + 142 * scale;
              return Column(
                children: [
                  if (viewport.maxHeight >= 150 + 64 * scale)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
                      child: Column(
                        children: [
                          heading,
                          if (!compact) ...[
                            const SizedBox(height: 10),
                            guidance,
                          ],
                        ],
                      ),
                    ),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, box) => EdgeFade.whenScrollable(
                        child: SingleChildScrollView(
                          padding: EdgeInsets.fromLTRB(
                            24,
                            _headingClearance(box.maxHeight),
                            24,
                            0,
                          ),
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              minHeight: math.max(
                                0,
                                box.maxHeight -
                                    _headingClearance(box.maxHeight),
                              ),
                            ),
                            child: cards,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
          actions: [
            RecoveryWordDock(
              key: const ValueKey('vault.recovery_check.actionSlot'),
              draft: _draft,
              focus: _focus,
              live: live,
              complete: complete,
              enabled: enabled,
              count: count,
              dockedSuggestions: dockedSuggestions,
              syncKeyboard: _keyboard == null ? null : _syncKeyboard,
              onSuggestion: _chooseSuggestion,
              action: VaultButton(
                identifier: VaultSemanticIds.recoveryCheckSubmit,
                label: 'Check passphrase',
                busy: _submitting,
                onPressed: complete && enabled
                    ? () => unawaited(_submit())
                    : null,
              ),
            ),
          ],
        ),
      );

      if (_keyboard != null) {
        return VaultKeyboardLayout(
          signing: false,
          mode: VaultKeyboardMode.bip39Word,
          useCompanion: useVaultKeyboard,
          position: !useVaultKeyboard
              ? const AlwaysStoppedAnimation(0)
              : _reduced
              ? AlwaysStoppedAnimation(_wantsVaultKeyboard ? 1 : 0)
              : _keyboard!.position,
          form: page,
        );
      }
      return VaultTaskFrame(
        backgroundColor: context.colors.canvas,
        minimum: VaultTaskMinimum.withContent(
          context,
          54,
          fixedHeight: VaultTaskMinimum.barAndDock + 68 + 22,
        ),
        child: page,
      );
    },
  );
}
