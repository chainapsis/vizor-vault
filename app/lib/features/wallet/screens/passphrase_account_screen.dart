import 'dart:async';

import '../../../core/design/theme/design_tokens.dart' show VaultMotion;

import '../../../core/design/theme/tokens.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/badge_note.dart';
import '../../../core/copy/shell_copy.dart';

import 'dart:typed_data';

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import '../../../app/app_privacy_host.dart';
import '../../../app/privacy_cover_controller.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/motion/vault_motion.dart';
import '../../../core/design/widgets/secret_text_field.dart';
import '../../../core/design/widgets/retired_secret_field.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/vault_window_layout.dart';
import '../../../core/native/credential_operation_contract.dart';
import '../../../core/native/secret_payload.dart';
import '../../settings/state/vault_keyboard_preference.dart';
import '../native/passphrase_account_contract.dart';
import '../state/passphrase_account_route_controller.dart';
import '../widgets/vault_keyboard.dart';
import '../widgets/vault_keyboard_presence.dart';

class PassphraseAccountScreen extends StatefulWidget {
  const PassphraseAccountScreen({
    super.key,
    required this.controller,
    this.vaultKeyboard,
  });
  final PassphraseAccountRouteController controller;
  final VaultKeyboardPreference? vaultKeyboard;
  @override
  State<PassphraseAccountScreen> createState() =>
      _PassphraseAccountScreenState();

  static Widget frame(
    BuildContext context,
    PassphraseAccountRouteController controller,
    List<Widget> fields, {
    VoidCallback? submit,
    bool warning = false,
    bool tooLong = false,
  }) => _PassphraseAccountScreenState.frame(
    context,
    controller,
    fields,
    submit: submit,
    warning: warning,
    tooLong: tooLong,
  );
}

class _PassphraseAccountScreenState extends State<PassphraseAccountScreen>
    with WidgetsBindingObserver {
  PrivacyCoverController? _privacy;
  _PassphraseAccountInputs? _inputs;
  int? _selectionEpochAtAdmission;
  bool _firstEntry = true;
  bool _inactive =
      (WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed) !=
      AppLifecycleState.resumed;
  bool get _covered => _inactive || _privacy?.covered == true;
  FocusNode? _resumeFocus;
  int _submittedLength = 0, _submittedConfirmationLength = 0;
  final _keyboardOwner = Object();
  VaultKeyboardPresence? _keyboard;
  VaultKeyboardPreference? _keyboardPref;
  int? _preparedRevision;
  bool? _builtIn;
  bool _leavingVaultKeyboard = false;
  bool _reduced = false;
  bool _routeCurrent = true;
  bool _focusedConfirmation = false;

  bool get _awaitingPreference =>
      _keyboard != null &&
      _keyboardPref != null &&
      _inputs != null &&
      _builtIn == null;
  bool get _editing =>
      widget.controller.inputEnabled &&
      !_awaitingPreference &&
      _inputs != null &&
      !_inputs!.retired;
  bool get _hasFieldFocus {
    final inputs = _inputs;
    return inputs != null &&
        (inputs.firstFocus.hasFocus || inputs.confirmationFocus.hasFocus);
  }

  bool get _wantsVaultKeyboard =>
      _keyboard != null &&
      _builtIn == true &&
      !_leavingVaultKeyboard &&
      _routeCurrent &&
      _editing &&
      !_covered &&
      _hasFieldFocus;

  void _syncKeyboard() {
    if (!mounted) return;
    final keyboard = _keyboard;
    if (keyboard == null) return;
    if (_wantsVaultKeyboard) {
      keyboard.show(
        _keyboardOwner,
        VaultKeyboardClient(
          mode: VaultKeyboardMode.full,
          allowSpace: true,
          onKey: _type,
          onDelete: () => _type(null),
          onSystemKeyboard: _useSystemKeyboard,
          onDismiss: _dismissKeyboard,
        ),
        move: !_reduced,
        route: ModalRoute.of(context),
      );
    } else {
      keyboard.hide(
        _keyboardOwner,
        move: !_reduced && !_covered && _routeCurrent,
      );
    }
  }

  void _dismissKeyboard() {
    final inputs = _inputs;
    if (!mounted || inputs == null) return;
    inputs.firstFocus.unfocus();
    inputs.confirmationFocus.unfocus();
  }

  void _type(int? code) {
    final inputs = _inputs;
    if (!mounted || !_wantsVaultKeyboard || inputs == null || inputs.retired) {
      return;
    }
    final second =
        inputs.confirmationFocus.hasFocus ||
        (!inputs.firstFocus.hasFocus && _focusedConfirmation);
    final field = second ? inputs.confirmation : inputs.first;
    if (!field.editPassword(code)) return;
    unawaited(HapticFeedback.selectionClick());
  }

  void _useSystemKeyboard() {
    final inputs = _inputs;
    final keyboard = _keyboard;
    if (!mounted ||
        !_wantsVaultKeyboard ||
        inputs == null ||
        keyboard == null) {
      return;
    }
    inputs.first.clear();
    inputs.confirmation.clear();
    inputs.firstFocus.unfocus();
    inputs.confirmationFocus.unfocus();
    _focusedConfirmation = false;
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
    final inputs = _inputs;
    inputs?.first.clear();
    inputs?.confirmation.clear();
    inputs?.firstFocus.unfocus();
    inputs?.confirmationFocus.unfocus();
    _focusedConfirmation = false;
    setState(() {
      _leavingVaultKeyboard = false;
      _builtIn = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final current = _inputs;
      if (mounted &&
          !_covered &&
          !_leavingVaultKeyboard &&
          current != null &&
          !current.retired) {
        current.firstFocus.requestFocus();
      }
    });
  }

  void _focusChanged() {
    final inputs = _inputs;
    if (inputs == null) return;
    if (inputs.confirmationFocus.hasFocus) {
      _focusedConfirmation = true;
    } else if (inputs.firstFocus.hasFocus) {
      _focusedConfirmation = false;
    }
    _syncKeyboard();
    if (_reduced && mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.controller.addListener(_routeChanged);
  }

  @override
  void didUpdateWidget(PassphraseAccountScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.vaultKeyboard, widget.vaultKeyboard)) {
      _keyboardPref =
          widget.vaultKeyboard ?? VaultKeyboardScope.preferenceOf(context);
      _preparePromptIfNeeded();
    }
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.removeListener(_routeChanged);
      _dropInputs();
      _submittedLength = _submittedConfirmationLength = 0;
      widget.controller.addListener(_routeChanged);
      _syncInputs();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _keyboard = VaultKeyboardScope.maybeOf(context);
    _keyboardPref =
        widget.vaultKeyboard ?? VaultKeyboardScope.preferenceOf(context);
    _preparePromptIfNeeded();
    _reduced = VaultMotion.reduced(context);
    final routeCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    if (routeCurrent != _routeCurrent) {
      _routeCurrent = routeCurrent;
      if (!_routeCurrent) {
        _keyboard?.hide(_keyboardOwner, move: false);
      }
    }
    final privacy = AppPrivacyScope.maybeOf(context);
    if (!identical(privacy, _privacy)) {
      _privacy?.removeListener(_privacyChanged);
      _privacy = privacy;
      privacy?.addListener(_privacyChanged);
    }
    _privacyChanged();
  }

  void _privacyChanged() {
    final inputs = _inputs;
    final cover = _privacy?.current;
    final revokedByCover =
        _privacy?.covered == true &&
        cover != null &&
        (cover.state != PrivacyState.open ||
            (_selectionEpochAtAdmission != null &&
                cover.selectionEpoch != _selectionEpochAtAdmission));
    if (revokedByCover) {
      _keyboard?.hide(_keyboardOwner, move: false);
      _clearMasks();
      _resumeFocus = null;
      inputs?.retire();
      widget.controller.clearForPrivacy();
    } else if (_covered) {
      _keyboard?.hide(_keyboardOwner, move: false);
      if (inputs != null && !inputs.retired) {
        _resumeFocus ??= inputs.confirmationFocus.hasFocus
            ? inputs.confirmationFocus
            : inputs.firstFocus;
        inputs.pendingFocus?.cancel();
        inputs.firstFocus.unfocus();
        inputs.confirmationFocus.unfocus();
      }
    } else {
      if (_privacy != null) widget.controller.admit();
      _syncInputs();
      final focus = _resumeFocus;
      _resumeFocus = null;
      if (focus != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              !_covered &&
              !_leavingVaultKeyboard &&
              identical(inputs, _inputs) &&
              widget.controller.inputEnabled &&
              inputs?.retired == false) {
            focus.requestFocus();
          }
        });
      }
    }
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _inactive = state != AppLifecycleState.resumed;
    if (state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive) {
      _privacyChanged();
      return;
    }
    // Actual backgrounding retires the draft immediately so resuming within
    // the base wallet grace period cannot reveal or submit previously typed
    // bytes.
    _clearMasks();
    _resumeFocus = null;
    _inputs?.retire();
    widget.controller.clearForPrivacy();
    _privacyChanged();
  }

  void _clearMasks() {
    if (_submittedLength == 0 && _submittedConfirmationLength == 0) return;
    _submittedLength = _submittedConfirmationLength = 0;
    if (mounted) setState(() {});
  }

  void _routeChanged() {
    _syncInputs();
    if (mounted) setState(() {});
  }

  void _preparePromptIfNeeded() {
    final inputs = _inputs;
    final pref = _keyboardPref;
    if (inputs == null ||
        inputs.retired ||
        pref == null ||
        _preparedRevision == inputs.revision) {
      return;
    }
    _preparedRevision = inputs.revision;
    _keyboard?.position.removeListener(_vaultKeyboardMoved);
    _leavingVaultKeyboard = false;
    _builtIn = null;
    pref.prepareForPrompt();
  }

  void _syncInputs() {
    final controller = widget.controller;
    if (controller.inputEnabled && _covered) {
      // Preserve only the existing admission. A retry arriving behind the
      // cover must wait for safe foreground before mounting a new editor.
      if (_inputs?.revision != controller.revision) _dropInputs();
      _submittedLength = _submittedConfirmationLength = 0;
      return;
    }
    if (!controller.inputEnabled) {
      _dropInputs();
    } else if (_inputs == null || _inputs!.revision != controller.revision) {
      _dropInputs();
      _selectionEpochAtAdmission = _privacy?.current?.selectionEpoch;
      final inputs = _PassphraseAccountInputs(controller.revision);
      inputs.firstFocus.addListener(_focusChanged);
      inputs.confirmationFocus.addListener(_focusChanged);
      _focusedConfirmation = false;
      _inputs = inputs;
      _preparePromptIfNeeded();
      inputs.unregister = controller.registerInputRetirement(
        inputs.revision,
        inputs.retire,
      );
      final initial = _firstEntry;
      _firstEntry = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || inputs.retired) return;
        void focus() {
          if (mounted &&
              !inputs.confirmationFocus.hasFocus &&
              !_covered &&
              !_leavingVaultKeyboard &&
              !_awaitingPreference &&
              identical(inputs, _inputs) &&
              !inputs.retired &&
              controller.inputEnabled) {
            inputs.firstFocus.requestFocus();
          }
        }

        if (initial && !MediaQuery.disableAnimationsOf(context)) {
          inputs.pendingFocus = Timer(VaultMotion.settle, focus);
        } else {
          focus();
        }
      });
    }
    if (!controller.submissionPending) {
      _submittedLength = _submittedConfirmationLength = 0;
    }
  }

  void _dropInputs() {
    if (_inputs != null) {
      _keyboard?.hide(
        _keyboardOwner,
        move: !_reduced && !_covered && _routeCurrent,
      );
    }
    _keyboard?.position.removeListener(_vaultKeyboardMoved);
    _leavingVaultKeyboard = false;
    _builtIn = null;
    _preparedRevision = null;
    _resumeFocus = null;
    _selectionEpochAtAdmission = null;
    _focusedConfirmation = false;
    final inputs = _inputs;
    _inputs = null;
    if (inputs != null) {
      inputs.firstFocus.removeListener(_focusChanged);
      inputs.confirmationFocus.removeListener(_focusChanged);
      inputs.dispose();
    }
  }

  void _submit() {
    final inputs = _inputs;
    if (_covered ||
        inputs == null ||
        !widget.controller.inputEnabled ||
        !inputs.canSubmit) {
      return;
    }
    // UI-only bounded counts survive the synchronous input erasure. No entered
    // text is moved to the route controller or kept in the checking frame.
    _submittedLength = inputs.first.length;
    _submittedConfirmationLength = inputs.confirmation.length;
    Uint8List? first, second;
    try {
      first = inputs.first.takeBytes();
      second = inputs.confirmation.takeBytes();
      final payload = PassphraseAccountPayload(first, second);
      first = second = null;
      unawaited(widget.controller.submit(payload));
    } catch (_) {
      _clearMasks();
      rethrow;
    } finally {
      first?.fillRange(0, first.length, 0);
      second?.fillRange(0, second.length, 0);
    }
  }

  @override
  void dispose() {
    _keyboard?.position.removeListener(_vaultKeyboardMoved);
    _keyboard?.hide(
      _keyboardOwner,
      move: !_reduced && !_covered && _routeCurrent,
    );
    WidgetsBinding.instance.removeObserver(this);
    widget.controller.removeListener(_routeChanged);
    _privacy?.removeListener(_privacyChanged);
    _submittedLength = _submittedConfirmationLength = 0;
    _dropInputs();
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
          if (!pref.busy && _inputs != null) {
            _builtIn ??= pref.useVaultKeyboard;
          }
          if (wasAwaiting && !_awaitingPreference) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              final inputs = _inputs;
              if (mounted &&
                  !_covered &&
                  !_awaitingPreference &&
                  inputs != null &&
                  !inputs.retired &&
                  inputs.pendingFocus?.isActive != true &&
                  !inputs.firstFocus.hasFocus &&
                  !inputs.confirmationFocus.hasFocus &&
                  widget.controller.inputEnabled) {
                inputs.firstFocus.requestFocus();
              }
            });
          }
          return _buildContent(context, useVaultKeyboard: _builtIn == true);
        },
      );
    }
    return _buildContent(context, useVaultKeyboard: false);
  }

  Widget _buildContent(BuildContext context, {required bool useVaultKeyboard}) {
    final inputs = _inputs;
    final editing = _editing;
    Widget wrapField(Widget child, {bool dismissOutside = false}) => TapRegion(
      groupId: VaultKeyboardPresence.tapGroup,
      onTapUpOutside: dismissOutside && useVaultKeyboard
          ? (_) {
              if (_hasFieldFocus) _dismissKeyboard();
            }
          : null,
      child: child,
    );
    final page = frame(
      context,
      widget.controller,
      [
        if (editing)
          StepFieldReveal(
            focus: inputs!.firstFocus,
            child: wrapField(
              VaultSecretTextField(
                key: ValueKey((inputs.revision, 'primary')),
                label: 'Passphrase',
                identifier: 'vault.passphraseAccount.primary',
                showPasswordSuggestions: false,
                showKeyboardDismissAction: !useVaultKeyboard,
                useVaultKeyboard: useVaultKeyboard,
                controller: inputs.first,
                enabled: !_covered && !_leavingVaultKeyboard,
                focusNode: inputs.firstFocus,
                textInputAction: TextInputAction.next,
                onSubmitted: inputs.confirmationFocus.requestFocus,
              ),
              dismissOutside: true,
            ),
          )
        else
          VaultRetiredSecretField(
            label: 'Passphrase',
            obscuredLength: _submittedLength,
          ),
        const SizedBox(height: 10),
        if (editing)
          StepFieldReveal(
            focus: inputs!.confirmationFocus,
            child: wrapField(
              VaultSecretTextField(
                key: ValueKey((inputs.revision, 'confirmation')),
                label: 'Confirm passphrase',
                identifier: 'vault.passphraseAccount.confirmation',
                showPasswordSuggestions: false,
                showKeyboardDismissAction: !useVaultKeyboard,
                useVaultKeyboard: useVaultKeyboard,
                controller: inputs.confirmation,
                enabled: !_covered && !_leavingVaultKeyboard,
                focusNode: inputs.confirmationFocus,
                onSubmitted: _submit,
              ),
            ),
          )
        else
          VaultRetiredSecretField(
            label: 'Confirm passphrase',
            obscuredLength: _submittedConfirmationLength,
          ),
      ],
      inputs: editing ? inputs : null,
      submit: editing && !_covered && !_leavingVaultKeyboard ? _submit : null,
    );
    if (_keyboard != null) {
      return VaultKeyboardLayout(
        signing: false,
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
      // Keep the bar, Open dock and one scrollable field above the keyboard.
      minimum: VaultTaskMinimum.withContent(context, 76),
      child: page,
    );
  }

  static Widget frame(
    BuildContext context,
    PassphraseAccountRouteController controller,
    List<Widget> fields, {
    _PassphraseAccountInputs? inputs,
    VoidCallback? submit,
    bool warning = false,
    bool tooLong = false,
  }) {
    final checking = controller.phase == PassphraseAccountPhase.checking;
    Widget listen(Widget Function() build) => inputs == null
        ? build()
        : ListenableBuilder(
            listenable: inputs.changes,
            builder: (_, _) => build(),
          );
    Widget status() {
      final limit = inputs == null
          ? tooLong
          : !inputs.first.passphraseAccountWithinLimit ||
                !inputs.confirmation.passphraseAccountWithinLimit;
      final message = limit
          ? 'This passphrase is too long. Enter a shorter one.'
          : switch (controller.feedback) {
              PassphraseAccountFeedback.none => null,
              PassphraseAccountFeedback.mismatch =>
                'The entries do not match. Enter the passphrase again.',
              PassphraseAccountFeedback.invalid =>
                'This passphrase cannot be used. Enter it again.',
              PassphraseAccountFeedback.limit =>
                'This passphrase is too long. Enter a shorter one.',
            };
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (inputs?.first.hasSpaceWarning ?? warning) ...[
            const SizedBox(height: 12),
            Text(
              'The passphrase has a space at the start or end, or two spaces in a row. Spaces are part of the passphrase.',
              style: context.type.callout,
            ),
          ],
          VaultBodyReveal(
            identity: message ?? false,
            child: message == null
                ? const SizedBox.shrink()
                : Column(
                    children: [
                      const SizedBox(height: 12),
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          message,
                          style: context.type.callout.copyWith(
                            color: context.colors.danger,
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
        ],
      );
    }

    return Semantics(
      identifier: 'vault.screen.passphrase_account',
      container: true,
      explicitChildNodes: true,
      child: StepScaffold(
        handlesSystemBack: false,
        navigationTitle: ShellCopy.closePassphraseWallet,
        onBack: () => unawaited(controller.cancel()),
        backFenced: checking,
        content: [
          Text(
            'Not saved on this phone. Spaces and letter case matter—a typo opens a different empty account.',
            style: context.type.body.copyWith(
              color: context.colors.inkSecondary,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 28),
          ...fields,
          const SizedBox(height: VaultSpace.lg),
          const BadgeNote(
            icon: VaultIcons.timer,
            text: 'Leaving the app or opening system controls locks this account and returns you to your main account. Auto-lock applies, capped at 15 seconds.',
          ),
          listen(status),
        ],
        actions: [
          listen(
            () => VaultButton(
              identifier: 'vault.passphraseAccount.submit',
              label: checking && !controller.cancelling
                  ? 'Unlocking…'
                  : 'Unlock',
              onPressed: (inputs?.canSubmit ?? true) ? submit : null,
            ),
          ),
        ],
      ),
    );
  }
}

/// The admitted field slots, replaced on every retry while the page stays put.
class _PassphraseAccountInputs {
  _PassphraseAccountInputs(this.revision);
  final int revision;
  late final changes = Listenable.merge([first, confirmation]);
  final first = VaultPasswordController.passphraseAccount();
  final confirmation = VaultPasswordController.passphraseAccount();
  final firstFocus = FocusNode(), confirmationFocus = FocusNode();
  VoidCallback? unregister;
  Timer? pendingFocus;
  bool retired = false;
  bool get canSubmit =>
      !retired &&
      !first.isEmpty &&
      !confirmation.isEmpty &&
      !first.isComposing &&
      !confirmation.isComposing &&
      first.passphraseAccountWithinLimit &&
      confirmation.passphraseAccountWithinLimit &&
      first.matches(confirmation);
  void retire() {
    if (retired) return;
    retired = true;
    pendingFocus?.cancel();
    first.retire();
    confirmation.retire();
    firstFocus.unfocus();
    confirmationFocus.unfocus();
  }

  void dispose() {
    unregister?.call();
    retire();
    first.dispose();
    confirmation.dispose();
    firstFocus.dispose();
    confirmationFocus.dispose();
  }
}
