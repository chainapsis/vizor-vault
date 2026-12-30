import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart';

import '../../../app/app_privacy_host.dart';
import '../../../app/privacy_cover_controller.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/tokens.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/haptics.dart';
import '../../../core/design/motion/shaker.dart';
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/widgets/edge_fade.dart';
import '../../../core/design/widgets/pressable.dart';
import '../../../core/design/widgets/vault_sheet.dart';
import '../../../core/design/widgets/result_badge.dart';
import '../../../core/design/widgets/result_scaffold.dart';
import '../../../core/design/widgets/secret_text_field.dart';
import '../../../core/design/widgets/step_progress.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/vault_window_layout.dart';
import '../../../core/native/credential_operation_contract.dart';
import '../../../core/native/native_client.dart';
import '../../../core/native/secret_payload.dart';
import '../../settings/state/vault_keyboard_preference.dart';
import '../../wallet/widgets/vault_keyboard.dart';
import '../../wallet/widgets/vault_keyboard_presence.dart';
import '../model/recovery_dictionary.dart';
import '../native/recovery_client.dart';
import '../native/recovery_input_client.dart';
import '../state/recovery_input_draft.dart';
import '../state/setup_flow_controller.dart';
import '../widgets/recovery_word_stack.dart';
import '../widgets/setup_commit_action.dart';
import '../widgets/recovery_entered_words_sheet.dart';
import '../../../core/l10n/vault_l10n.dart';

/// Transient recovery input under the app-wide privacy cover. No words return
/// from native, and the final submission leaves only constant public paint.
class RecoveryInputScreen extends StatefulWidget {
  const RecoveryInputScreen({
    super.key,
    required this.flow,
    required this.frame,
    required this.onBack,
    this.client,
    this.vaultKeyboard,
    this.registerRetirement,
    this.registerProgress,
  });

  final SetupFlowController flow;
  final SetupFlowSnapshot frame;
  final VoidCallback? onBack;
  final RecoveryInputClient? client;
  final VaultKeyboardPreference? vaultKeyboard;
  final VoidCallback Function(VoidCallback)? registerRetirement;
  final VoidCallback Function(bool Function())? registerProgress;

  @override
  State<RecoveryInputScreen> createState() => _RecoveryInputScreenState();
}

/// Reads the live owner only during paint; no word String or outgoing Text
/// widget remains when submission synchronously retires that owner.
class _CompletedWordCard extends StatelessWidget {
  const _CompletedWordCard({required this.draft});
  final RecoveryInputDraft draft;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Container(
      key: const ValueKey('vault.recovery.input.completedCard'),
      height: 68,
      padding: const EdgeInsets.fromLTRB(20, 8, 18, 8),
      decoration: ShapeDecoration(
        color: context.colors.surface,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(20),
        ),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 30,
            child: Text(
              '24',
              style: context.type.headline.copyWith(
                fontSize: 18,
                height: 22 / 18,
                fontWeight: FontWeight.w700,
                color: context.colors.inkTertiary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: CustomPaint(
              size: const Size(double.infinity, 28),
              painter: _CompletedWordPainter(
                draft,
                context.type.word.copyWith(
                  fontSize: 22,
                  height: 28 / 22,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -.3,
                  color: context.colors.ink,
                ),
                MediaQuery.textScalerOf(context),
              ),
            ),
          ),
          Icon(VaultIcons.check, size: 26, color: context.colors.ok),
        ],
      ),
    ),
  );
}

class _CompletedWordPainter extends CustomPainter {
  _CompletedWordPainter(this.draft, this.style, this.scaler)
    : super(repaint: draft);
  final RecoveryInputDraft draft;
  final TextStyle style;
  final TextScaler scaler;

  @override
  void paint(Canvas canvas, Size size) {
    if (draft.retired || !draft.complete) return;
    final painter = TextPainter(
      text: TextSpan(text: draft.wordAt(23), style: style),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      maxLines: 1,
    )..layout(maxWidth: size.width);
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    painter.paint(canvas, Offset(0, (size.height - painter.height) / 2));
    canvas.restore();
    painter.dispose();
  }

  @override
  bool shouldRepaint(_CompletedWordPainter oldDelegate) =>
      draft != oldDelegate.draft ||
      style != oldDelegate.style ||
      scaler != oldDelegate.scaler;
}

class _RecoveryInputScreenState extends State<RecoveryInputScreen>
    with WidgetsBindingObserver {
  late final _client = widget.client ?? PlatformRecoveryInputClient();
  RecoveryInputDraft _draft = RecoveryInputDraft();
  final _focus = FocusNode(debugLabel: 'RecoveryWord');
  RecoveryInputBinding? _binding;
  CredentialToken? _token;
  // The submitted indices and capability until native replies. Retirement
  // erases them without waiting for a reply that may never arrive.
  RecoveryWordsPayload? _inFlightPayload;
  CredentialToken? _inFlightToken;
  int? _selectionEpochAtAdmission;
  VoidCallback? _unregister;
  VoidCallback? _unregisterProgress;
  PrivacyCoverController? _privacy;
  var _started = false;
  var _retired = false;
  var _submitted = false;
  var _inactive = const {
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
    AppLifecycleState.detached,
  }.contains(WidgetsBinding.instance.lifecycleState);
  var _invalidWords = false;
  var _viewEntered = false;
  var _resumeAnnouncementPending = false;
  // A transient-cover refusal of the first admission waits for return. One
  // immediate retry covers a refusal whose cover Dart already saw lift.
  var _admissionPaused = false;
  var _admissionRetried = false;
  var _shake = 0;
  ModalRoute<int>? _enteredRoute;
  final _keyboardOwner = Object();
  VaultKeyboardPresence? _keyboard;
  VaultKeyboardPreference? _keyboardPref;
  bool? _builtIn;
  bool _leavingVaultKeyboard = false;
  bool _reduced = false;
  bool _routeCurrent = true;

  // The fixed stack/status/review group needs 186pt. Only its heading
  // clearance shrinks on short viewports; prefix/count changes never move it.
  static double _headingClearance(double height) =>
      (height - 186).clamp(0.0, 40.0);

  bool get _awaitingPreference =>
      _keyboard != null &&
      _keyboardPref != null &&
      _token != null &&
      _builtIn == null;
  bool get _current =>
      mounted && !_retired && widget.flow.ownsRestoreInput(widget.frame);
  bool get _editable =>
      _current && !_submitted && _token != null && !_awaitingPreference;
  bool get _concealed => _inactive || _privacy?.covered == true;
  bool get _interactive => _editable && !_concealed && !_leavingVaultKeyboard;
  bool get _wantsVaultKeyboard =>
      _keyboard != null &&
      _builtIn == true &&
      !_leavingVaultKeyboard &&
      _routeCurrent &&
      _interactive &&
      !_viewEntered &&
      !_draft.complete &&
      !_invalidWords &&
      _focus.hasFocus;

  void _syncKeyboard() {
    if (!mounted) return;
    final keyboard = _keyboard;
    if (keyboard == null) return;
    if (_wantsVaultKeyboard) {
      keyboard.show(
        _keyboardOwner,
        VaultKeyboardClient(
          mode: VaultKeyboardMode.bip39Word,
          onKey: _typeRecoveryKey,
          onDelete: _deleteRecoveryKey,
          onSystemKeyboard: _useSystemKeyboard,
          onSubmit: _acceptWord,
          submitLabel: _draft.count == 23 ? l10n.done : l10n.next,
          submitHighlighted: _draft.canAcceptTypedWord,
          suggestions: _draft.suggestions,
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

  /// Preserves already-entered words and clears only the active word prefix
  /// before handing off to the system keyboard.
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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _focus.addListener(_focusChanged);
    widget.flow.addListener(_flowChanged);
    _unregister = widget.registerRetirement?.call(_retire);
    _unregisterProgress = widget.registerProgress?.call(() => _draft.count > 0);
  }

  @override
  void didUpdateWidget(RecoveryInputScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.flow, widget.flow)) {
      oldWidget.flow.removeListener(_flowChanged);
      widget.flow.addListener(_flowChanged);
      // This element is rebuilding; the old sheet must not be dirtied mid-build.
      _retire(notify: false);
    }
  }

  void _flowChanged() {
    if (mounted && !_current) _retire();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _keyboard = VaultKeyboardScope.maybeOf(context);
    _keyboardPref =
        widget.vaultKeyboard ?? VaultKeyboardScope.preferenceOf(context);
    _reduced = VaultMotion.reduced(context);
    final routeCurrent = ModalRoute.of(context)?.isCurrent ?? true;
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
    }
    if (!_started && privacy?.covered != true) {
      _started = true;
      unawaited(_begin());
    }
  }

  void _privacyChanged() {
    if (!_current) return;
    final current = _privacy?.current;
    final retired =
        _selectionEpochAtAdmission != null &&
        current != null &&
        current.selectionEpoch != _selectionEpochAtAdmission;
    if (_started &&
        (retired ||
            const {
              PrivacyState.lockUnconfirmed,
              PrivacyState.unavailable,
            }.contains(current?.state))) {
      _retire();
      unawaited(widget.flow.cancel());
    } else if (_started && _privacy?.covered == true) {
      _conceal();
    } else if (!_started && _privacy?.covered == false) {
      _started = true;
      unawaited(_begin());
    } else if (!_concealed) {
      setState(() {});
      _restoreFocus();
      _resumeAdmission();
    }
  }

  void _conceal() {
    _keyboard?.hide(_keyboardOwner, move: false);
    _admissionRetried = false;
    if (_editable) _resumeAnnouncementPending = true;
    _viewEntered = false;
    _dismissEntered();
    _focus.unfocus();
    if (mounted) setState(() {});
  }

  void _restoreFocus() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_interactive) return;
      if (_interactive && !_draft.complete && !_viewEntered) {
        _focus.requestFocus();
      }
      if (_resumeAnnouncementPending) {
        _resumeAnnouncementPending = false;
        _announce(l10n.continueEnteringYourSecretPassphrase);
      }
    });
  }

  Future<void> _begin() async {
    _selectionEpochAtAdmission = _privacy?.current?.selectionEpoch;
    final binding = RecoveryInputBinding.forFrame(widget.frame);
    _binding = binding;
    try {
      final token = await _client.begin(binding);
      if (!_current || !identical(_binding, binding)) {
        token.dispose();
        await _client.cancel(binding);
        return;
      }
      _keyboard?.position.removeListener(_vaultKeyboardMoved);
      _keyboardPref?.prepareForPrompt();
      setState(() {
        _leavingVaultKeyboard = false;
        _builtIn = null;
        _token = token;
      });
      _restoreFocus();
    } on NativeFailure catch (failure) {
      if (!_current) return;
      if (failure.code == 'vault_inactive' &&
          identical(_binding, binding) &&
          (_concealed || !_admissionRetried)) {
        // Native refused under transient cover before issuing a capability.
        _binding = null;
        _admissionPaused = true;
        if (!_concealed) _admissionRetried = true;
        _resumeAdmission();
        return;
      }
      _retire();
      await widget.flow.failRestoreInput(widget.frame, failure);
    }
  }

  void _resumeAdmission() {
    if (!_admissionPaused || !_current || _concealed) return;
    _admissionPaused = false;
    unawaited(_begin());
  }

  void _retire({bool notify = true}) {
    if (_retired) return;
    _retired = true;
    _keyboard?.hide(_keyboardOwner, move: false);
    _resumeAnnouncementPending = false;
    _viewEntered = false;
    _draft.retire(notify: notify);
    _dismissEntered();
    _focus.unfocus();
    _token?.dispose();
    _token = null;
    _eraseInFlight();
    final binding = _binding;
    _binding = null;
    if (binding != null && !_submitted) {
      // The setup flow's cancellation owns the terminal cleanup verdict.
      unawaited(_client.cancel(binding).catchError((Object _) {}));
    }
    if (mounted && notify) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_current) {
      _retire();
      return;
    }
    if (state == AppLifecycleState.inactive) {
      _inactive = true;
      _conceal();
    } else if (state == AppLifecycleState.resumed) {
      setState(() => _inactive = false);
      _restoreFocus();
      _resumeAdmission();
    } else {
      _retire();
      unawaited(widget.flow.cancel());
    }
  }

  void _acceptWord() {
    if (!_interactive) return;
    if (_draft.acceptTypedWord()) {
      _wordAccepted();
    } else {
      _announce(l10n.chooseAMatchingWordOrKeep);
      if (!VaultMotion.reduced(context)) setState(() => _shake++);
    }
  }

  void _wordAccepted() {
    Haptics.tick();
    _announce(
      _draft.complete
          ? l10n.word24AcceptedAll24Words
          : l10n.wordAccepted(_draft.count),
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
  }

  Future<void> _showEntered() async {
    if (!_interactive || _viewEntered || _draft.count == 0) return;
    setState(() => _viewEntered = true);
    _keyboard?.hide(_keyboardOwner, move: false);
    _focus.unfocus();
    final position = await showVaultSheetRoute<int>(
      context,
      privateSurface: context.colors.canvas,
      enableDrag: false,
      builder: (sheetContext) {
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
              onClose: () => Navigator.of(sheetContext).pop(),
              onEdit: (position) => Navigator.of(sheetContext).pop(position),
            );
          },
        );
      },
    );
    _enteredRoute = null;
    if (!_current) return;
    setState(() => _viewEntered = false);
    if (position != null && _interactive) _draft.editFrom(position);
    _restoreFocus();
  }

  Future<void> _submit() async {
    final token = _token;
    final binding = _binding;
    if (!_interactive || !_draft.complete || token == null || binding == null) {
      return;
    }
    if (!widget.flow.beginRestoreSubmission(widget.frame)) return;
    final payload = _inFlightPayload = _draft.takePayload();
    _inFlightToken = token;
    _focus.unfocus();
    setState(() {
      _submitted = true;
      _viewEntered = false;
      _token = null;
    });
    var paused = false;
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
        _announce(l10n.theseWordsDontFormAValid);
      }
      // Accepted input waits on the setup owner's existing terminal exchange.
    } on NativeFailure catch (failure) {
      if (_current &&
          identical(_binding, binding) &&
          failure.code == 'vault_inactive') {
        // Native refused under transient cover before its token check, so the
        // same capability is still live. Return the words to the input owner.
        paused = true;
        _pauseSubmission(token, payload);
      } else if (_current) {
        _retire();
        await widget.flow.failRestoreInput(widget.frame, failure);
      }
    } finally {
      if (identical(_inFlightPayload, payload)) {
        _inFlightPayload = null;
        _inFlightToken = null;
      }
      if (!paused) {
        token.dispose();
        payload.dispose();
      }
    }
  }

  void _eraseInFlight() {
    _inFlightPayload?.dispose();
    _inFlightToken?.dispose();
    _inFlightPayload = null;
    _inFlightToken = null;
  }

  /// Nothing resubmits automatically; Continue needs a fresh tap after return.
  void _pauseSubmission(CredentialToken token, RecoveryWordsPayload payload) {
    widget.flow.rejectRestoreSubmission(widget.frame);
    final retired = _draft;
    setState(() {
      _draft = RecoveryInputDraft.restore(payload);
      _token = token;
      _submitted = false;
    });
    retired.dispose();
    if (_concealed) {
      _resumeAnnouncementPending = true;
    } else {
      _restoreFocus();
    }
  }

  void _restart() {
    if (!_current || _concealed || !_invalidWords) return;
    _keyboard?.position.removeListener(_vaultKeyboardMoved);
    _draft.dispose();
    setState(() {
      _leavingVaultKeyboard = false;
      _builtIn = null;
      _draft = RecoveryInputDraft();
      _invalidWords = false;
    });
    unawaited(_begin());
  }

  @override
  void dispose() {
    _keyboard?.position.removeListener(_vaultKeyboardMoved);
    _keyboard?.hide(_keyboardOwner, move: false);
    widget.flow.removeListener(_flowChanged);
    _unregister?.call();
    _unregisterProgress?.call();
    _privacy?.removeListener(_privacyChanged);
    WidgetsBinding.instance.removeObserver(this);
    // Do not schedule paint from a departing element.
    _retired = true;
    _dismissEntered();
    _token?.dispose();
    _eraseInFlight();
    final binding = _binding;
    if (binding != null && !_submitted) {
      unawaited(_client.cancel(binding).catchError((Object _) {}));
    }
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
          final wasAwaiting = _awaitingPreference;
          if (!pref.busy && _token != null) {
            _builtIn ??= pref.useVaultKeyboard;
          }
          if (wasAwaiting && !_awaitingPreference) {
            _restoreFocus();
          }
          return _buildRecovery(context, useVaultKeyboard: _builtIn == true);
        },
      );
    }
    return _buildRecovery(context, useVaultKeyboard: false);
  }

  Widget _buildRecovery(
    BuildContext context, {
    required bool useVaultKeyboard,
  }) => ListenableBuilder(
    listenable: _draft,
    builder: (context, _) {
      if (_invalidWords) {
        if (_keyboard != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) => _syncKeyboard());
        }
        final result = ResultScaffold(
          hero: const ResultBadge(tone: ResultTone.warn),
          title: l10n.theseWordsDontWork,
          detail: l10n.aWordMayBeWrongOr,
          announceTitle: false,
          progress: SetupStage.backup.at(1),
          showBack: widget.onBack != null,
          onBack: widget.onBack,
          handlesSystemBack: false,
          actions: [
            VaultButton(
              identifier: 'vault.recovery.input.restart',
              label: l10n.startOver,
              onPressed: _current && !_concealed ? _restart : null,
            ),
          ],
        );
        return VaultTaskFrame(
          backgroundColor: context.colors.canvas,
          // Keep the bar, restart action and a line of guidance visible.
          minimum: VaultTaskMinimum.withContent(context, 22),
          child: result,
        );
      }
      final count = _submitted ? 24 : _draft.count;
      final complete = _submitted || _draft.complete;
      final enabled = _interactive && !_viewEntered;
      final suggestions = enabled && !complete
          ? _draft.suggestions
          : const <int>[];
      final dockedSuggestions = useVaultKeyboard && _keyboard != null;

      final live =
          !_retired &&
          !_draft.retired &&
          !_awaitingPreference &&
          (_token != null || complete);
      final reduced = VaultMotion.reduced(context);
      final next = VaultButton(
        identifier: 'vault.recovery.input.continue',
        label: l10n.continueAction,
        // Exact/unique input is accepted by the keyboard or its candidate.
        // Native's empty/invalid Continue remains disabled.
        onPressed: null,
      );
      final page = StepScaffold(
        progress: SetupStage.backup.at(.08 + .92 * count / 24),
        onBack: _submitted ? null : widget.onBack,
        showBack: !_submitted && widget.onBack != null,
        handlesSystemBack: false,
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
                        Semantics(
                          header: true,
                          child: BalancedText(
                            l10n.enterYourSecretPassphrase,
                            textAlign: TextAlign.center,
                            style: context.type.title.copyWith(
                              color: context.colors.ink,
                            ),
                          ),
                        ),
                        if (!compact) ...[
                          const SizedBox(height: 10),
                          BalancedText(
                            l10n.enterYour24WordsInOrder,
                            textAlign: TextAlign.center,
                            style: context.type.body.copyWith(
                              color: context.colors.inkSecondary,
                            ),
                          ),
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
                              box.maxHeight - _headingClearance(box.maxHeight),
                            ),
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              // Keep the same public geometry after retirement. No
                              // outgoing editor or last-word paint survives submit.
                              if (live)
                                Visibility(
                                  visible: !_viewEntered && !_concealed,
                                  maintainSize: true,
                                  maintainState: true,
                                  maintainAnimation: true,
                                  child: Shaker(
                                    trigger: _shake,
                                    child: Semantics(
                                      container: true,
                                      explicitChildNodes: true,
                                      label: l10n.wordOf24(
                                        complete ? 24 : count + 1,
                                      ),
                                      child: RecoveryWordStack(
                                        key: ObjectKey(_draft),
                                        position: complete ? 24 : count + 1,
                                        focus: _focus,
                                        error: _draft.invalidPrefix,
                                        child: complete
                                            ? _CompletedWordCard(draft: _draft)
                                            : TapRegion(
                                                groupId: VaultKeyboardPresence
                                                    .tapGroup,
                                                onTapUpOutside: useVaultKeyboard
                                                    ? (_) {
                                                        if (_focus.hasFocus) {
                                                          _dismissKeyboard();
                                                        }
                                                      }
                                                    : null,
                                                child: VaultSecretTextField(
                                                  key: ValueKey(_draft.prefix),
                                                  label: l10n.wordNumber(
                                                    count + 1,
                                                  ),
                                                  recoveryPosition: count + 1,
                                                  showPasswordSuggestions:
                                                      false,
                                                  showKeyboardDismissAction:
                                                      false,
                                                  useVaultKeyboard:
                                                      useVaultKeyboard,
                                                  identifier: 'vault.recovery.input.word',
                                                  semanticLabel:
                                                      l10n.recoveryWordInput,
                                                  controller: _draft.prefix,
                                                  focusNode: _focus,
                                                  enabled:
                                                      _editable &&
                                                      !_invalidWords &&
                                                      !_leavingVaultKeyboard,
                                                  error: _draft.invalidPrefix,
                                                  textInputAction:
                                                      TextInputAction.next,
                                                  onSubmitted: _acceptWord,
                                                  onEmptyBackspace:
                                                      enabled && count > 0
                                                      ? _draft.previous
                                                      : null,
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
                                key: const ValueKey(
                                  'vault.recovery.input.status',
                                ),
                                height: 24,
                                child: Center(
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: _invalidWords
                                        ? null
                                        : live && _draft.invalidPrefix
                                        ? Text(
                                            l10n.chooseAMatchingWordOrKeep,
                                            style: context.type.body.copyWith(
                                              color: context.colors.danger,
                                            ),
                                          )
                                        : complete
                                        ? Text(
                                            l10n.all24WordsEntered,
                                            style: context.type.body.copyWith(
                                              color: context.colors.ok,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          )
                                        : null,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 4),
                              SizedBox(
                                key: const ValueKey(
                                  'vault.recovery.input.reviewRow',
                                ),
                                height: 44,
                                child: Center(
                                  child: live && count > 0
                                      ? Pressable(
                                          identifier: 'vault.recovery.input.viewEntered',
                                          semanticLabel: l10n.viewEnteredWords,
                                          onPressed: enabled
                                              ? () => unawaited(_showEntered())
                                              : null,
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 12,
                                              vertical: 10,
                                            ),
                                            child: Text(
                                              l10n.viewEntered,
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
                          ),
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
          SizedBox(
            key: const ValueKey('vault.recovery.input.actionSlot'),
            height: 54,
            child: !dockedSuggestions && suggestions.isNotEmpty
                ? ShaderMask(
                    key: const ValueKey(
                      'vault.recovery.input.suggestionViewport',
                    ),
                    blendMode: BlendMode.dstIn,
                    shaderCallback: (rect) {
                      final edge = (24 / rect.width).clamp(0.0, .5);
                      return LinearGradient(
                        colors: const [
                          Color(0x00ffffff),
                          Color(0xffffffff),
                          Color(0xffffffff),
                          Color(0x00ffffff),
                        ],
                        stops: [0, edge, 1 - edge, 1],
                      ).createShader(rect);
                    },
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      child: Row(
                        children: [
                          for (final (slot, index) in suggestions.indexed) ...[
                            if (slot > 0) const SizedBox(width: 8),
                            Semantics(
                              identifier:
                                  'vault.recovery.input.suggestion.$slot',
                              label: l10n.wordSuggestion(slot + 1),
                              button: true,
                              enabled: true,
                              onTap: () => _chooseSuggestion(slot, index),
                              excludeSemantics: true,
                              child: Pressable(
                                onPressed: () => _chooseSuggestion(slot, index),
                                builder: (context, pressed) => Container(
                                  height: 44,
                                  alignment: Alignment.center,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                  ),
                                  decoration: ShapeDecoration(
                                    color: suggestions.length == 1
                                        ? pressed
                                              ? context.colors.primaryPressed
                                              : context.colors.primary
                                        : pressed
                                        ? context.colors.surfacePressed
                                        : context.colors.surface,
                                    shape: const StadiumBorder(),
                                    shadows: VaultShadows.raised(
                                      context.colors,
                                    ),
                                  ),
                                  child: Text(
                                    recoveryDictionary[index],
                                    style: context.type.word.copyWith(
                                      color: suggestions.length == 1
                                          ? pressed
                                                ? context
                                                      .colors
                                                      .onPrimaryPressed
                                                : context.colors.onPrimary
                                          : context.colors.ink,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  )
                : Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: Row(
                      children: [
                        AnimatedContainer(
                          duration: reduced ? Duration.zero : VaultMotion.base,
                          curve: VaultMotion.easeOut,
                          width: live && count > 0 ? 62 : 0,
                          height: 54,
                          clipBehavior: Clip.hardEdge,
                          decoration: const BoxDecoration(),
                          child: OverflowBox(
                            alignment: Alignment.centerLeft,
                            minWidth: 54,
                            maxWidth: 54,
                            child: AnimatedScale(
                              scale: live && count > 0 ? 1 : .9,
                              duration: reduced
                                  ? Duration.zero
                                  : VaultMotion.base,
                              child: AnimatedOpacity(
                                opacity: live && count > 0 ? 1 : 0,
                                duration: reduced
                                    ? Duration.zero
                                    : VaultMotion.quick,
                                child: Pressable(
                                  identifier: 'vault.recovery.input.previous',
                                  semanticLabel: l10n.previousWord,
                                  onPressed: enabled && count > 0
                                      ? () {
                                          _draft.previous();
                                          _focus.requestFocus();
                                        }
                                      : null,
                                  builder: (context, pressed) => Container(
                                    width: 54,
                                    height: 54,
                                    decoration: BoxDecoration(
                                      color: pressed
                                          ? context.colors.surfacePressed
                                          : context.colors.surfaceSunken,
                                      shape: BoxShape.circle,
                                    ),
                                    child: Icon(
                                      VaultIcons.backAndroid,
                                      size: 24,
                                      color: context.colors.ink,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        Expanded(
                          child: complete
                              ? SetupCommitAction.restore(
                                  busy: _submitted,
                                  onPressed: enabled
                                      ? () => unawaited(_submit())
                                      : null,
                                )
                              : next,
                        ),
                      ],
                    ),
                  ),
          ),
        ],
      );
      if (_keyboard != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _syncKeyboard());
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
        // The word stack scrolls between the heading and the fixed action slot.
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
