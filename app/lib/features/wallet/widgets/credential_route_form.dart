import 'dart:async';
import 'dart:math' as math;

import 'vault_keyboard.dart';
import 'vault_keyboard_presence.dart';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/motion/shaker.dart';
import '../../../core/design/haptics.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/keyboard_inset_motion.dart';
import '../../../core/design/widgets/pressable.dart';
import '../../../core/design/widgets/secret_text_field.dart';
import '../../../core/design/widgets/retired_secret_field.dart';
import '../../../core/design/widgets/step_progress.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/vault_logo.dart';
import '../../../core/design/widgets/vault_window_layout.dart';
import '../../../core/native/secret_payload.dart';
import '../../../core/native/credential_operation_contract.dart';
import '../state/credential_route_controller.dart';
import '../state/credential_form_state.dart';
import 'credential_heading_layout.dart';
import 'pin_entry_widgets.dart';
import 'credential_pin_layout.dart';
import 'credential_scroll_controller.dart';

part 'credential_form_content.dart';
part 'credential_form_page.dart';
part 'credential_method_motion.dart';
part 'credential_password_geometry.dart';

typedef CredentialHeadingFit = ({double gaps, double overlap, double logo});

const _restingFit = (gaps: 0.0, overlap: 0.0, logo: 0.0);

CredentialHeadingFit _lerpFit(
  CredentialHeadingFit a,
  CredentialHeadingFit b,
  double t,
) => (
  gaps: a.gaps + (b.gaps - a.gaps) * t,
  logo: a.logo + (b.logo - a.logo) * t,
  overlap: a.overlap + (b.overlap - a.overlap) * t,
);

typedef _PasswordSpacing = ({
  double headingInset,
  double headingGap,
  double rulePadding,
});

/// The one mounted form owns current input; route state owns no credential.
class CredentialRouteForm extends StatefulWidget {
  const CredentialRouteForm({
    super.key,
    required this.controller,
    required this.frame,
    this.markKey,
    this.titleKey,
    this.registerShape,
    this.methodOrigin,
    this.settlePinKeypad = false,
  });

  final CredentialRouteController controller;
  final CredentialFormState frame;

  /// A wrong PIN replaced a visible keypad, so its new order settles into view.
  final bool settlePinKeypad;
  final CredentialMethodShape? methodOrigin;
  final GlobalKey? markKey, titleKey;
  final VoidCallback Function(CredentialMethodShape Function())? registerShape;

  @override
  State<CredentialRouteForm> createState() => _CredentialRouteFormState();
}

class _CredentialRouteFormState extends State<CredentialRouteForm>
    with SingleTickerProviderStateMixin {
  _MethodMotion? _motion;
  final _instruction = GlobalKey();
  late final _unlockInstruction = _incoming(
    _UnlockInstruction(
      key: _instruction,
      password: frame.method == CredentialMethod.password,
    ),
  );
  final _dots = GlobalKey();
  final _keypad = GlobalKey();
  final _switcher = GlobalKey();
  final _submit = GlobalKey();

  Widget _incoming(Widget child, {bool keypad = false}) =>
      _motion?.move(child, keypad: keypad) ?? child;

  void _finishEntrance() => _motion?.finish();

  @override
  void didUpdateWidget(CredentialRouteForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.methodOrigin == null) {
      _pinFit = _restingFit;
      _finishEntrance();
    }
  }

  Uint8List? _pin = Uint8List(6);
  int _count = 0;
  int _submittedPinCount = 0;
  int _submittedPasswordLength = 0, _submittedConfirmationLength = 0;
  late int _concealmentGeneration;
  final _password = VaultPasswordController();
  final _confirmation = VaultPasswordController();
  final _primaryFocus = FocusNode(debugLabel: 'CredentialPrimary');
  final _confirmationFocus = FocusNode(debugLabel: 'CredentialConfirmation');
  final _primaryField = GlobalKey();
  final _confirmationField = GlobalKey();
  final _passwordTitle = GlobalKey();
  final _passwordMessage = GlobalKey();
  final _passwordScroll = CredentialScrollController();
  // Keep the same scroll position when the live password form moves between
  // the local editor pane and the system IME, or pins its setup heading.
  final _passwordViewport = GlobalKey();
  final _pageKey = GlobalKey();
  VoidCallback? _unregisterShape;
  GlobalKey? _focusedPasswordField;
  double _lastProgress = 0;
  double _restOffset = 0;
  double _anchorProgress = 0;
  double _anchorOffset = 0;
  int _scrollDirection = 0;
  bool _revealRequested = true;
  bool _edited = false;
  bool _setupHeadingPinned = true;
  late _PasswordSpacing _pairedCurrentSpacing, _pairedEndpointSpacing;
  bool _pairedSeenKeyboard = false;
  bool _pairedHadFeedback = false, _pairedRetainingFeedback = false;
  double? _pairedLastDestination, _pairedLastInset, _pairedLastTarget;
  final _passwordFitMotion = _InsetLayoutValue<CredentialHeadingFit>(
    _lerpFit,
    (a, b) =>
        (a.gaps - b.gaps).abs() < .001 &&
        (a.logo - b.logo).abs() < .001 &&
        (a.overlap - b.overlap).abs() < .001,
  );
  bool _methodFitSeeded = false;
  double _passwordGaps = 0, _passwordEndpointGaps = 0;
  double _passwordLogo = 0, _passwordEndpointLogo = 0;
  var _pinFit = _restingFit;
  double _passwordPublicHeadingHeight = 0;
  double _passwordPublicFieldHeight = 76;
  bool _passwordCanPinHeading = false;
  (Record, double)? _statusMeasurement;
  double _passwordOverlap = 0, _passwordEndpointOverlap = 0;
  final _pairedScrollMotion = _InsetLayoutValue<double>(
    (a, b, t) => a + (b - a) * t,
    (a, b) => (a - b).abs() < .01,
  );
  double _pairedViewportInset = 0;
  Size? _pairedViewportSize;
  bool _holdPairedViewport = false;
  double? _lastViewport;
  double? _lastViewportWidth;
  TextScaler? _lastTextScaler;
  final _passwordRules = GlobalKey();
  late final VoidCallback _unregister;
  bool _retired = false;
  bool _focused = false;
  bool _feedbackAnimated = false;
  bool _feedbackDismissed = false;
  final _shake = GlobalKey<ShakerState>();
  Timer? _clock;
  int _remainingMs = 0;

  CredentialFormState get frame => widget.frame;
  bool? _builtIn;
  late VaultKeyboardPresence _keyboard;
  bool _leavingVaultKeyboard = false;
  bool _reduced = false;
  bool _routeCurrent = true;
  bool get _hasPasswordFocus =>
      _primaryFocus.hasFocus || _confirmationFocus.hasFocus;
  bool get _wantsVaultKeyboard =>
      _builtIn == true &&
      !_leavingVaultKeyboard &&
      _routeCurrent &&
      _enabled &&
      _hasPasswordFocus;

  void _syncKeyboard() {
    if (!mounted) return;
    if (_wantsVaultKeyboard) {
      _keyboard.show(
        frame.identity,
        VaultKeyboardClient(
          signing: frame.signing != null,
          onPointerDown: _motion?.finish,
          onKey: _type,
          onDelete: () => _type(null),
          onSystemKeyboard: _useSystemKeyboard,
        ),
        move: !_reduced,
        route: ModalRoute.of(context),
      );
    } else {
      _keyboard.hide(frame.identity, move: !_reduced && _routeCurrent);
    }
  }

  bool get _awaitingPreference =>
      frame.method == CredentialMethod.password &&
      widget.controller.vaultKeyboard != null &&
      _builtIn == null;
  bool get _enabled =>
      !_retired && !_awaitingPreference && widget.controller.inputEnabled;

  void _type(int? code) {
    if (!mounted || !_wantsVaultKeyboard) return;
    final second =
        frame.combinedPassword &&
        (_confirmationFocus.hasFocus ||
            (!_primaryFocus.hasFocus &&
                _focusedPasswordField == _confirmationField));
    final field = second ? _confirmation : _password;
    if (!field.editPassword(code)) return;
    _passwordChanged();
    unawaited(HapticFeedback.selectionClick());
  }

  /// Leaves the Vault keyboard for this prompt only. Nothing typed on it may
  /// reach the system editor, and the saved preference stays as it is.
  void _useSystemKeyboard() {
    if (!mounted || !_wantsVaultKeyboard) return;
    _password.clear();
    _confirmation.clear();
    _primaryFocus.unfocus();
    _confirmationFocus.unfocus();
    // One keyboard leaves before the other arrives, so the form follows each.
    _keyboard.position.addListener(_vaultKeyboardMoved);
    setState(() => _leavingVaultKeyboard = true);
    _keyboard.hide(frame.identity, move: !_reduced);
    if (_leavingVaultKeyboard && _keyboard.position.value == 0) {
      _vaultKeyboardMoved();
    }
  }

  void _vaultKeyboardMoved() {
    if (_keyboard.position.value != 0) return;
    _keyboard.position.removeListener(_vaultKeyboardMoved);
    if (!mounted) return;
    // The built-in keyboard has its own viewport. Never reuse its scroll
    // position as the resting geometry for the system IME.
    _restOffset = _lastProgress = _anchorProgress = _anchorOffset = 0;
    _scrollDirection = 0;
    _pairedSeenKeyboard = false;
    _pairedLastDestination = null;
    _pairedScrollMotion.reset();
    _passwordFitMotion.reset();
    _passwordScroll.layoutOffset = null;
    if (_passwordScroll.hasClients) _passwordScroll.jumpTo(0);
    // Reuse the form's post-frame autofocus once the system field is mounted.
    setState(() {
      _leavingVaultKeyboard = false;
      _builtIn = false;
      _focusedPasswordField = null;
      _focused = false;
    });
  }

  bool get _checking =>
      widget.controller.phase == CredentialRoutePhase.checking;
  CredentialFeedback get _visibleFeedback =>
      _feedbackDismissed ||
          (frame.feedback == CredentialFeedback.delayed && _remainingMs == 0)
      ? CredentialFeedback.none
      : frame.feedback;

  @override
  void initState() {
    super.initState();
    if (widget.methodOrigin != null) {
      _motion = _MethodMotion(
        this,
        toPin: frame.method == CredentialMethod.pin,
      );
    }
    _concealmentGeneration = widget.controller.concealmentGeneration;
    _unregisterShape = widget.registerShape?.call(_publicMethodShape);
    _unregister = widget.controller.registerInputRetirement(
      frame.identity,
      _retire,
    );
    _primaryFocus.addListener(_passwordFocusChanged);
    _confirmationFocus.addListener(_passwordFocusChanged);
    _scheduleDelayTick();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _keyboard = VaultKeyboardScope.of(context);
    _reduced = VaultMotion.reduced(context);
    if (_reduced) _finishEntrance();
    final routeCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    if (routeCurrent != _routeCurrent) {
      _routeCurrent = routeCurrent;
      if (!_routeCurrent) {
        _finishEntrance();
        _keyboard.hide(frame.identity, move: false);
      }
    }
  }

  void _scheduleDelayTick() {
    _clock?.cancel();
    _clock = null;
    final remaining = widget.controller.remainingDelayMs;
    if (remaining <= 0) return;
    // Wake at the next displayed-second boundary, including the exact expiry.
    final remainder = remaining % 1000;
    _clock = Timer(
      Duration(milliseconds: remainder == 0 ? 1000 : remainder),
      () {
        if (!mounted) return;
        setState(() {});
        _scheduleDelayTick();
      },
    );
  }

  Rect? _bounds(GlobalKey key) {
    final box = key.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    final offset = box.localToGlobal(
      Offset.zero,
      ancestor: context.findRenderObject(),
    );
    return offset & box.size;
  }

  CredentialMethodShape _publicMethodShape() => CredentialMethodShape(
    frame.method == CredentialMethod.pin
        ? _pinFit
        : (logo: _passwordLogo, gaps: _passwordGaps, overlap: _passwordOverlap),
    MediaQuery.viewInsetsOf(context).bottom,
    _keyboard.position.value,
    // The logo fades over the first 16 points of scroll.
    _passwordScroll.hasClients
        ? _passwordScroll.position.pixels.clamp(0.0, 16.0)
        : 0,
    instruction: _bounds(_instruction),
    input: _bounds(
      frame.method == CredentialMethod.pin ? _dots : _primaryField,
    ),
    keypad: _bounds(_keypad),
    submit: _bounds(_submit),
    switcher: _bounds(_switcher),
  );

  void _passwordFocusChanged() {
    if (!mounted || !_enabled || frame.method != CredentialMethod.password) {
      return;
    }
    if (_primaryFocus.hasFocus || _confirmationFocus.hasFocus) {
      final next = _confirmationFocus.hasFocus
          ? _confirmationField
          : _primaryField;
      if (_focusedPasswordField != null &&
          _focusedPasswordField != next &&
          _pairedViewportInset > 0) {
        _holdPairedViewport = true;
      }
      _focusedPasswordField = next;
      setState(() => _revealRequested = true);
    } else if (_pairedViewportInset > 0) {
      setState(() {
        _pairedViewportInset = 0;
        _holdPairedViewport = false;
      });
    }
    _syncKeyboard();
    if (_reduced && mounted) setState(() {});
  }

  void _retire() {
    if (_retired) return;
    _retired = true;
    if (_checking) {
      _submittedPinCount = _count;
    } else {
      _clearSubmittedCounts();
    }
    _count = 0;
    final pin = _pin;
    _pin = null;
    var uncertain = false;
    for (final retire in <VoidCallback>[
      () => pin?.fillRange(0, pin.length, 0),
      _password.dispose,
      _confirmation.dispose,
      _primaryFocus.unfocus,
      _confirmationFocus.unfocus,
    ]) {
      try {
        retire();
      } catch (_) {
        uncertain = true;
      }
    }
    _finishEntrance();
    if (uncertain) {
      widget.controller.markInputCleanupUncertain();
      throw const CredentialFailure(CredentialFailureCode.cleanupUncertain);
    }
  }

  void _clearSubmittedCounts() {
    _submittedPinCount = 0;
    _submittedPasswordLength = 0;
    _submittedConfirmationLength = 0;
  }

  void _digit(int digit) {
    if (!_enabled || _count == 6 || digit < 0 || digit > 9) return;
    _feedbackDismissed = true;
    Haptics.select();
    _finishEntrance();
    _pin![_count++] = 0x30 + digit;
    if (_count == 6) {
      final owned = _pin!;
      _pin = null;
      unawaited(widget.controller.submit(SecretPayload.pin(owned)));
    }
    if (mounted) setState(() {});
  }

  void _delete() {
    if (!_enabled || _count == 0) return;
    setState(() {
      _feedbackDismissed = true;
      _pin![--_count] = 0;
    });
  }

  void _passwordChanged() {
    if (!_enabled) return;
    _finishEntrance();
    setState(() {
      _feedbackDismissed = true;
      _edited = true;
    });
  }

  bool _passwordReady(VaultPasswordController input) {
    final rules = input.rules;
    return rules.length && rules.letter && rules.digit && rules.symbol;
  }

  bool get _canSubmitPassword =>
      _enabled &&
      _passwordReady(_password) &&
      (!frame.combinedPassword ||
          (_passwordReady(_confirmation) && _password.matches(_confirmation)));

  void _submitPassword() {
    if (!_canSubmitPassword) return;
    // Presentation counts only. The actual values and editors still retire
    // synchronously under the existing input owner on submission.
    _submittedPasswordLength = _password.length;
    _submittedConfirmationLength = frame.combinedPassword
        ? _confirmation.length
        : 0;
    final primary = _password.takeBytes();
    Uint8List? confirmation;
    try {
      if (frame.combinedPassword) confirmation = _confirmation.takeBytes();
      final payload = SecretPayload.password(
        primary,
        confirmation: confirmation,
      );
      unawaited(widget.controller.submit(payload));
    } catch (_) {
      primary.fillRange(0, primary.length, 0);
      confirmation?.fillRange(0, confirmation.length, 0);
      _retire();
    }
    if (mounted) setState(() {});
  }

  double _pinSwitchHeight(BuildContext context, double width) {
    final style = context.type.caption.copyWith(
      fontSize: 14,
      height: 16 / 14,
      fontWeight: FontWeight.w500,
    );
    var height = 0.0;
    for (final action in frame.actions) {
      if (action != CredentialAction.switchToPassword &&
          action != CredentialAction.switchToPin) {
        continue;
      }
      final text = TextPainter(
        text: TextSpan(
          text: action == CredentialAction.switchToPassword
              ? 'Use a password'
              : 'Use a 6-digit PIN',
          style: style,
        ),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout(maxWidth: math.max(1, width - 24 - 16 - 4));
      height += math.max(44, text.height + 8);
      text.dispose();
    }
    return height;
  }

  double _pinStatusHeight(BuildContext context, double width) {
    final text = TextPainter(
      text: TextSpan(text: _statusText, style: context.type.footnote),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout(maxWidth: math.max(1, width));
    // Keep the ordinary spacing, but let wrapped feedback and the 14pt dots
    // determine the minimum at enlarged text before fitting the keypad.
    final height = math.max(96.0, 14 + 12 + text.height);
    text.dispose();
    return height;
  }

  @override
  Widget build(BuildContext context) {
    final form = _form();
    final motion = _motion;
    if (motion == null) return form;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => motion.finish(),
      child: Stack(
        fit: StackFit.expand,
        children: [
          form,
          if (widget.methodOrigin case final origin?) motion.ghost(origin),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _motion?.clock.dispose();
    _motion = null;
    _keyboard.position.removeListener(_vaultKeyboardMoved);
    _keyboard.hide(
      frame.identity,
      move: !_reduced && !widget.controller.showsCheckingCover,
    );
    _unregisterShape?.call();
    _primaryFocus.removeListener(_passwordFocusChanged);
    _confirmationFocus.removeListener(_passwordFocusChanged);
    _unregister();
    try {
      _retire();
    } catch (_) {
      widget.controller.markInputCleanupUncertain();
    }
    _clock?.cancel();
    _clearSubmittedCounts();
    _passwordScroll.dispose();
    _primaryFocus.dispose();
    _confirmationFocus.dispose();
    super.dispose();
  }
}
