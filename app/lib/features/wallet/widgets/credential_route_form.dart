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
import '../../../core/l10n/vault_l10n.dart';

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

class _CredentialRouteFormState extends State<CredentialRouteForm> {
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
  final _passwordMark = GlobalKey();
  final _passwordMessage = GlobalKey();
  final _passwordScroll = CredentialScrollController();
  final _passwordViewport = GlobalKey();
  final _pageShape = GlobalKey();
  final _keypadShape = GlobalKey();
  final _submitShape = GlobalKey();
  final _switchShape = GlobalKey();
  final _headingTitleShape = GlobalKey();
  final _detailShape = GlobalKey();
  final _navigationShape = GlobalKey();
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
  final _passwordFitMotion =
      _InsetLayoutValue<({double gaps, double overlap, double logo})>(
        (a, b, t) => (
          gaps: a.gaps + (b.gaps - a.gaps) * t,
          logo: a.logo + (b.logo - a.logo) * t,
          overlap: a.overlap + (b.overlap - a.overlap) * t,
        ),
        (a, b) =>
            (a.gaps - b.gaps).abs() < .001 &&
            (a.logo - b.logo).abs() < .001 &&
            (a.overlap - b.overlap).abs() < .001,
      );
  bool _methodFitSeeded = false;
  double _passwordGaps = 0, _passwordEndpointGaps = 0;
  double _passwordLogo = 0, _passwordEndpointLogo = 0;
  double _pinGaps = 0, _pinLogo = 0, _pinOverlap = 0;
  double _passwordPublicHeadingHeight = 0;
  double _passwordPublicFieldHeight = 76;
  bool _passwordCanPinHeading = false;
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
    final routeCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    if (routeCurrent != _routeCurrent) {
      _routeCurrent = routeCurrent;
      if (!_routeCurrent) {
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

  CredentialMethodShape _publicMethodShape() {
    final page = _pageShape.currentContext?.findRenderObject();
    final origin = page is RenderBox && page.attached
        ? page.localToGlobal(Offset.zero)
        : Offset.zero;
    Rect? bounds(GlobalKey key) {
      final box = key.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) return null;
      return (box.localToGlobal(Offset.zero) - origin) & box.size;
    }

    final current = <String, Rect>{
      for (final entry in <String, Rect?>{
        'dots': bounds(_shake),
        'keypad': bounds(_keypadShape),
        'password': bounds(_primaryField),
        'confirmation': bounds(_confirmationField),
        'submit': bounds(_submitShape),
        'switcher': bounds(_switchShape),
        'mark': bounds(_passwordMark),
        'title': bounds(_headingTitleShape),
        'detail': bounds(_detailShape),
        'navigation': bounds(_navigationShape),
        'bodyClip': bounds(_passwordViewport),
      }.entries)
        if (entry.value != null) entry.key: entry.value!,
    };
    // Construct the closed endpoint from measured public text/card sizes. These
    // bounded rectangles survive input retirement; no rendered frame is kept.
    final media = MediaQuery.of(context);
    final rest = Map<String, Rect>.from(current);
    var top = media.padding.top + 68 - _restOffset;
    if (current['mark'] case final mark?) {
      rest['mark'] = Rect.fromLTWH(mark.center.dx - 28, top, 56, 56);
      top += 84;
    }
    if (current['title'] case final title?) {
      rest['title'] = Rect.fromLTWH(title.left, top, title.width, title.height);
      top += title.height;
    }
    if (current['detail'] case final detail?) {
      top += 10;
      rest['detail'] = Rect.fromLTWH(
        detail.left,
        top,
        detail.width,
        detail.height,
      );
      top += detail.height;
    }
    top += 28;
    final restFieldTop = top;
    for (final id in ['password', 'confirmation']) {
      if (current[id] case final field?) {
        rest[id] = Rect.fromLTWH(field.left, top, field.width, field.height);
        top += field.height + 10;
      }
    }
    final width = math.min(
      520.0,
      media.size.width - media.padding.horizontal - 48,
    );
    final switchHeight = _pinSwitchHeight(context, width);
    final restBottom = media.size.height - Dock.restingBottomFor(context);
    if (current['switcher'] != null) {
      rest['switcher'] = Rect.fromLTWH(
        (media.size.width - width) / 2,
        restBottom - switchHeight,
        width,
        switchHeight,
      );
    }
    var dockHeight = 0.0;
    if (current['submit'] case final button?) {
      final buttonBottom =
          restBottom - (switchHeight > 0 ? switchHeight + Dock.gap : 0);
      rest['submit'] = Rect.fromLTWH(
        (media.size.width - width) / 2,
        buttonBottom - button.height,
        width,
        button.height,
      );
      dockHeight = media.size.height - buttonBottom + button.height + 4;
    }
    if (current['bodyClip'] case final clip?) {
      rest['bodyClip'] = Rect.fromLTRB(
        clip.left,
        frame.isSetup && _setupHeadingPinned
            ? restFieldTop + _restOffset
            : media.padding.top + 52,
        clip.right,
        media.size.height - dockHeight,
      );
    }
    // Copy geometry and static method copy only, never a widget, input owner,
    // controller, value, length, feedback or rendered pixels.
    return CredentialMethodShape(
      method: frame.method,
      dots: bounds(_shake),
      keypad: bounds(_keypadShape),
      password: bounds(_primaryField),
      submit: bounds(_submitShape),
      switcher: bounds(_switchShape),
      mark: bounds(_passwordMark),
      title: bounds(_headingTitleShape),
      detail: bounds(_detailShape),
      navigation: bounds(_navigationShape),
      confirmation: bounds(_confirmationField),
      prompt: _prompt,
      detailText: _detail,
      signing: frame.signing,
      submitLabel: frame.purpose == CredentialPurpose.unlock
          ? l10n.unlock
          : l10n.continueAction,
      close: frame.actions.contains(CredentialAction.cancel),
      capturedInset: media.viewInsets.bottom,
      restingBounds: Map.unmodifiable(rest),
      bodyClip: current['bodyClip'],
      capturedScroll: _passwordScroll.hasClients
          ? _passwordScroll.position.pixels
          : 0,
      restingScroll: _restOffset,
    );
  }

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

  String get _prompt {
    final password = frame.method == CredentialMethod.password;
    return switch (frame.purpose) {
      CredentialPurpose.unlock => 'Vizor Vault',
      CredentialPurpose.current =>
        password ? l10n.enterCurrentPassword : l10n.enterCurrentPin,
      CredentialPurpose.set => password ? l10n.setAPassword : l10n.setAPin,
      CredentialPurpose.confirm =>
        password ? l10n.confirmPassword : l10n.confirmPin,
      CredentialPurpose.delete =>
        password ? l10n.enterThisVaultsPassword : l10n.enterThisVaultsPin,
      CredentialPurpose.authorize =>
        password ? l10n.enterYourPassword : l10n.enterYourPin,
    };
  }

  String? get _vaultName {
    final vault = frame.vault;
    if (vault == null) return null;
    return vault.name.isEmpty ? null : vault.name;
  }

  String? get _detail => switch (frame.purpose) {
    CredentialPurpose.set =>
      frame.method == CredentialMethod.pin
          ? l10n.enter6DigitsForThisVault
          : null,
    CredentialPurpose.confirm =>
      frame.method == CredentialMethod.pin
          ? l10n.enterTheSame6DigitsAgain
          : l10n.enterTheSamePasswordAgain,
    CredentialPurpose.current =>
      Theme.of(context).platform == TargetPlatform.android
          ? l10n.toChangeThisVaultsUnlockMethod
          : l10n.toChangeHowThisVaultUnlocks,
    CredentialPurpose.unlock =>
      frame.method == CredentialMethod.password
          ? l10n.enterAVaultsPassword
          : l10n.enterAVaultsPin,
    CredentialPurpose.delete => switch (_vaultName) {
      null => l10n.removesThisVault,
      final name => l10n.removesVault(name),
    },
    CredentialPurpose.authorize => switch (frame.flow) {
      CredentialFlow.account => switch (_vaultName) {
        null => l10n.showAccountQrForThisVault,
        final name => l10n.showAccountQrFor(name),
      },
      CredentialFlow.networkSwitch => switch (_vaultName) {
        null => l10n.turnOnTestnetForThisVault,
        final name => l10n.turnOnTestnetFor(name),
      },
      _ => null,
    },
  };

  String? get _feedback => _feedbackFor(_visibleFeedback);

  String? _feedbackFor(CredentialFeedback feedback) {
    final password = frame.method == CredentialMethod.password;
    return switch (feedback) {
      CredentialFeedback.none => null,
      CredentialFeedback.biometricCancelled =>
        l10n.authenticationWasCancelledTryAgain,
      CredentialFeedback.faceIDUnavailable =>
        l10n.faceIdIsUnavailableCheckAccess,
      CredentialFeedback.touchIDUnavailable =>
        l10n.touchIdIsUnavailableCheckAccess,
      CredentialFeedback.biometricsUnavailable =>
        l10n.biometricsAreUnavailableCheckAccessFor,
      CredentialFeedback.biometricsLockedOut =>
        l10n.biometricsAreLockedForNowUnlock(l10nOs),
      CredentialFeedback.mismatch =>
        password
            ? l10n.thatPasswordDidntOpenAVault
            : l10n.thatPinDidntOpenAVault,
      CredentialFeedback.confirmationMismatch =>
        password
            ? l10n.passwordsDidntMatchTryAgain
            : l10n.pinsDidntMatchTryAgain,
      CredentialFeedback.duplicate =>
        password
            ? l10n.anotherVaultUsesThisPasswordChoose
            : l10n.anotherVaultUsesThisPinChoose,
      CredentialFeedback.delayed => _delayCopy,
    };
  }

  String? get _delayCopy {
    if (_remainingMs == 0) return null;
    final seconds = (_remainingMs / 1000).ceil();
    return l10n.tryAgainIn(
      '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}',
    );
  }

  Widget _heading(
    BuildContext context,
    double width, {
    double markOpacity = 1,
    double? gapProgress,
    double? logoProgress,
  }) {
    final progress =
        gapProgress ??
        (frame.method == CredentialMethod.pin ? _pinGaps : _passwordGaps);
    final markSize =
        VaultLogoMetal.promptSize -
        20 *
            (logoProgress ??
                (frame.method == CredentialMethod.pin
                    ? _pinLogo
                    : _passwordLogo));
    Widget mark() => SizedBox(
      key: _passwordMark,
      child: ExcludeSemantics(
        child: Opacity(
          opacity: markOpacity,
          child: VaultLogoMetal(key: widget.markKey, size: markSize),
        ),
      ),
    );
    final signing = frame.signing;
    if (signing != null) {
      final headline = switch (signing.kind) {
        CredentialSigningKind.amount => l10n.toSignAmount(signing.display!),
        CredentialSigningKind.vote => l10n.toSignTheVote,
        CredentialSigningKind.request => l10n.toSignThisRequest,
      };
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          mark(),
          SizedBox(height: 28 - 16 * progress),
          SizedBox(
            key: _headingTitleShape,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight:
                    frame.method == CredentialMethod.password &&
                        _builtIn != true
                    ? _passwordPublicHeadingHeight
                    : 0,
              ),
              child: CredentialSigningHeading(
                key: widget.titleKey,
                instruction: _feedback ?? _prompt,
                headline: headline,
                availableWidth: width,
                amountDisplay: signing.kind == CredentialSigningKind.amount
                    ? signing.display
                    : null,
                error: _feedback != null,
              ),
            ),
          ),
        ],
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!frame.isSetup || frame.method == CredentialMethod.pin) ...[
          mark(),
          SizedBox(height: 28 - 16 * progress),
        ],
        SizedBox(
          key: _headingTitleShape,
          child: SizedBox(
            key: _passwordTitle,
            child: CredentialTitle(
              _prompt,
              key: widget.titleKey,
              availableWidth: width,
            ),
          ),
        ),
        if (_detail case final detail?) ...[
          const SizedBox(height: 10),

          Text(
            key: _detailShape,
            detail,
            textAlign: TextAlign.center,
            style: context.type.body.copyWith(
              color: context.colors.inkSecondary,
            ),
          ),
        ],
      ],
    );
  }

  String get _statusText => frame.signing == null ? (_feedback ?? '') : '';

  Widget _status(BuildContext context) => Semantics(
    liveRegion: _feedback != null,
    child: Text(
      _statusText,
      textAlign: TextAlign.center,
      style: context.type.footnote.copyWith(color: context.colors.danger),
    ),
  );

  List<Widget> _switches(BuildContext context) => [
    for (final action in frame.actions)
      if (action == CredentialAction.switchToPassword ||
          action == CredentialAction.switchToPin)
        Pressable(
          key: _switchShape,
          semanticLabel: action == CredentialAction.switchToPassword
              ? l10n.useAPassword
              : l10n.useA6DigitPin,
          onPressed: _enabled
              ? () => unawaited(widget.controller.perform(action))
              : null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 96, minHeight: 44),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 4,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      action == CredentialAction.switchToPassword
                          ? VaultIcons.password
                          : VaultIcons.pin,
                      size: 16,
                      color: _enabled
                          ? context.colors.ink
                          : context.colors.inkTertiary,
                    ),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        action == CredentialAction.switchToPassword
                            ? l10n.useAPassword
                            : l10n.useA6DigitPin,
                        textAlign: TextAlign.center,
                        style: context.type.caption.copyWith(
                          fontSize: 14,
                          height: 16 / 14,
                          fontWeight: FontWeight.w500,
                          color: _enabled
                              ? context.colors.ink
                              : context.colors.inkTertiary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
  ];

  List<({String label, bool satisfied})> get _passwordChecks {
    // Submission requires every rule. Retain that constant public verdict
    // with the submitted mask, without reading the synchronously wiped input.
    final submitted = _checking && _submittedPasswordLength > 0;
    final rules = _password.rules;
    return [
      (label: l10n.passwordLengthRule, satisfied: submitted || rules.length),
      (
        label: l10n.englishLettersNumbersAndSymbols,
        satisfied: submitted || (rules.letter && rules.digit && rules.symbol),
      ),
      (
        label: l10n.bothEntriesMatch,
        satisfied: submitted || _password.matches(_confirmation),
      ),
    ];
  }

  Widget _rules(BuildContext context, {required double verticalPadding}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final rule in _passwordChecks)
            Padding(
              padding: EdgeInsets.symmetric(vertical: verticalPadding),
              child: Row(
                children: [
                  ExcludeSemantics(
                    child: StatusGlyph(
                      rule.satisfied ? CheckState.ok : CheckState.idle,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Semantics(
                      label: rule.satisfied
                          ? l10n.ruleMet(rule.label)
                          : l10n.ruleNotMet(rule.label),
                      excludeSemantics: true,
                      child: Text(
                        rule.label,
                        style: context.type.callout.copyWith(
                          color: rule.satisfied
                              ? context.colors.ink
                              : context.colors.inkSecondary,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _passwordRegion(Widget child, {bool dismissOutside = false}) =>
      TapRegion(
        groupId: VaultKeyboardPresence.tapGroup,
        onTapOutside: dismissOutside
            ? (event) {
                final fieldContext = _primaryField.currentContext;
                if (fieldContext == null) return;
                Actions.invoke(
                  fieldContext,
                  EditableTextTapOutsideIntent(
                    focusNode: _confirmationFocus.hasFocus
                        ? _confirmationFocus
                        : _primaryFocus,
                    pointerDownEvent: event,
                  ),
                );
              }
            : null,
        child: child,
      );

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
              ? l10n.useAPassword
              : l10n.useA6DigitPin,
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

  Widget _pinBody(BuildContext context, BoxConstraints bounds) =>
      CredentialPinLayout(
        heading: _heading,
        dots: Shaker(
          key: _shake,
          child: VaultPinDots(
            length: _checking ? _submittedPinCount : _count,
            error: _visibleFeedback != CredentialFeedback.none,
          ),
        ),
        status: _status(context),
        keypad: VaultPinKeypad(
          key: _keypadShape,
          onDigit: _digit,
          onDelete: _delete,
          enabled: _enabled,
          settle: widget.settlePinKeypad,
          canDelete: _enabled && _count > 0,
          focusNode: _primaryFocus,
        ),
        switches: _switches(context),
        switchExtent: _pinSwitchHeight,
        statusExtent: _pinStatusHeight,
        unlock: frame.purpose == CredentialPurpose.unlock,
        headingReserve: 20 * _pinLogo + 16 * _pinGaps + _pinOverlap,
      );

  double _passwordStatusHeight(BuildContext context, double width) {
    var height = 42.0;
    for (final feedback in CredentialFeedback.values) {
      if (const {
            CredentialFeedback.faceIDUnavailable,
            CredentialFeedback.touchIDUnavailable,
            CredentialFeedback.biometricsUnavailable,
            CredentialFeedback.biometricsLockedOut,
          }.contains(feedback) &&
          feedback != frame.feedback) {
        continue;
      }
      final text = _feedbackFor(feedback);
      if (text == null) continue;
      final painter = TextPainter(
        text: TextSpan(text: text, style: context.type.footnote),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout(maxWidth: math.max(1, width));
      height = math.max(height, painter.height);
      painter.dispose();
    }
    return height;
  }

  double _publicTextHeight(
    BuildContext context,
    String text,
    TextStyle style,
    double width,
  ) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout(maxWidth: math.max(1, width));
    final height = painter.height;
    painter.dispose();
    return height;
  }

  // Budget the complete resting group against the announced final IME, before
  // resizing the scaffold. Empty space above the dock is spent first. Only the
  // missing height consumes compression, reusable top-bar space, then scrolling.
  ({double gaps, double overlap, double logo}) _passwordFit(
    BuildContext context,
  ) {
    final media = MediaQuery.of(context);
    final width = math.min(
      520.0,
      media.size.width - media.padding.horizontal - 48,
    );
    double text(String value, TextStyle style, [double? available]) =>
        _publicTextHeight(context, value, style, available ?? width);
    final apple = Theme.of(context).platform == TargetPlatform.iOS;
    final switchHeight = _pinSwitchHeight(context, width - (apple ? 128 : 0));
    final hasSwitch = switchHeight > 0;
    final button = math.max(
      54.0,
      text(
            frame.purpose == CredentialPurpose.unlock
                ? l10n.unlock
                : l10n.continueAction,
            context.type.headline,
            width - 44 - (apple && !hasSwitch ? 64 : 0),
          ) +
          24,
    );
    final dock =
        4 +
        button +
        (hasSwitch ? Dock.gap + math.max(switchHeight, apple ? 52 : 44) : 0) +
        12;
    final endpoint =
        media.size.height -
        media.padding.top -
        52 -
        KeyboardInsetScope.shownInsetOf(context) -
        dock;
    final label = math.max(
      text(l10n.password, context.type.footnote, width - 72),
      frame.combinedPassword
          ? text(l10n.enterItAgain, context.type.footnote, width - 72)
          : 0.0,
    );
    final field = math.max(
      76.0,
      23 +
          math.max(
            48.0,
            label + 8 + text(' ', context.type.body, double.infinity),
          ),
    );
    _passwordPublicFieldHeight = field.toDouble();
    final signing = frame.signing;
    var heading = text(_prompt, context.type.title);
    if (signing != null) {
      final headline = switch (signing.kind) {
        CredentialSigningKind.amount => l10n.toSignAmount(signing.display!),
        CredentialSigningKind.vote => l10n.toSignTheVote,
        CredentialSigningKind.request => l10n.toSignThisRequest,
      };
      // Reserve instruction feedback as well as the ordinary public instruction.
      heading = CredentialFeedback.values.fold<double>(
        0,
        (height, feedback) => math.max(
          height,
          CredentialSigningHeading.heightFor(
            context,
            instruction: _feedbackFor(feedback) ?? _prompt,
            headline: headline,
            amountDisplay: signing.kind == CredentialSigningKind.amount
                ? signing.display
                : null,
            availableWidth: width,
          ),
        ),
      );
    } else if (_detail case final detail?) {
      heading += 10 + text(detail, context.type.body);
    }
    final rules = frame.combinedPassword
        ? _passwordChecks.fold<double>(
            0,
            (height, rule) =>
                height +
                math.max(
                  20.0,
                  text(rule.label, context.type.callout, width - 38),
                ) +
                10,
          )
        : 0.0;
    _passwordPublicHeadingHeight = heading;
    final required =
        16 +
        (frame.isSetup ? 0 : 56 + 28) +
        heading +
        28 +
        field * (frame.combinedPassword ? 2 : 1) +
        (frame.combinedPassword ? 10 + 8 + rules : 0) +
        (signing == null && !frame.combinedPassword
            ? (frame.isSetup ? 8 : 12) + _passwordStatusHeight(context, width)
            : 0);
    // Trailing blank padding goes first. Shrink gaps, reuse empty bar space,
    // then shrink the logo only if those cheaper spaces cannot supply enough.

    final capacity =
        (frame.isSetup ? 8 : 16) + 16 + (frame.combinedPassword ? 24 : 0);
    final missing = math.max(0.0, required - endpoint);
    final compression = (missing / capacity).clamp(0.0, 1.0);
    final clearOfNavigation =
        (width + 48 - VaultLogoMetal.promptSize) / 2 >= 68;
    // Keep the editing target below navigation when a large-text heading
    // still needs to scroll after all available compression.
    final needsBar =
        _builtIn == true &&
        missing > capacity + 52 + 20 &&
        media.textScaler.scale(16) > 24;
    final overlap = frame.isSetup || !clearOfNavigation || needsBar
        ? 0.0
        : (missing - capacity).clamp(0.0, 52.0);
    final logo = frame.isSetup
        ? 0.0
        : ((missing - capacity - overlap) / 20).clamp(0.0, 1.0);
    _passwordCanPinHeading =
        frame.isSetup &&
        endpoint - (16 - 8 * compression + heading + 28 - 16 * compression) >=
            field + 12;
    return (
      gaps: compression,
      // Setup progress occupies the central top bar; it is never covered.
      overlap: overlap,
      logo: logo,
    );
  }

  _PasswordSpacing _passwordSpacing(double compression) => (
    headingInset: frame.isSetup ? 16 - 8 * compression : 16,
    headingGap: 28 - 16 * compression,
    rulePadding: 5 - (frame.combinedPassword ? 4 * compression : 0),
  );

  Rect? _passwordContentRect(GlobalKey key) {
    final box = key.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached) return null;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return null;
    return Rect.fromLTWH(
      0,
      viewport.getOffsetToReveal(box, 0).offset,
      box.size.width,
      box.size.height,
    );
  }

  // Consume only actual edits. Reading guidance, moving the caret and
  // pressing Delete on an empty field must leave the scroll position alone.
  double? _editOffset(Rect field, double current, double viewport) {
    if (!_edited) return null;
    _edited = false;
    if (field.top >= current && field.bottom <= current + viewport) return null;
    final gap = (viewport - field.height - 12).clamp(0.0, 8.0);
    return math.max(0.0, field.top - gap);
  }

  Widget _passwordScrollTail(
    BuildContext context,
    SliverConstraints constraints,
    double progress,
  ) {
    if (frame.combinedPassword) {
      return _pairedPasswordScrollTail(context, constraints, progress);
    }
    final fieldKey = _focusedPasswordField ?? _primaryField;
    final field = _passwordContentRect(fieldKey);
    if (field == null) return const SliverToBoxAdapter();
    final current = _passwordScroll.position.pixels;
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    final shown = KeyboardInsetScope.shownInsetOf(context);
    final restBottom = Dock.restingBottomFor(context);
    // Predict the same viewport at the OS-announced docked endpoint. Body
    // overlap, header gap and dock footer also follow this single progress.
    final endpointViewport = progress == 0
        ? constraints.viewportMainAxisExtent
        : constraints.viewportMainAxisExtent -
              math.max(0, shown - inset) +
              (restBottom - 12) * (1 - progress) +
              (_passwordEndpointOverlap - _passwordOverlap);
    var end = field.bottom;
    var bottomClearance = 12.0;
    final message = frame.signing == null && _statusText.isNotEmpty
        ? _passwordContentRect(_passwordMessage)
        : null;
    if (message != null &&
        message.bottom - field.top <= endpointViewport - 12) {
      end = message.bottom;
    }
    // End geometry must include the header's remaining compacting travel,
    // otherwise its still-tall intermediate layout invents a scroll target.
    if (progress > 0) {
      end -=
          (frame.isSetup ? 24 : 32) * (_passwordEndpointGaps - _passwordGaps) +
          20 * (_passwordEndpointLogo - _passwordLogo);
    }
    if (message != null &&
        end >
            field.bottom -
                (frame.isSetup ? 24 : 32) *
                    (_passwordEndpointGaps - _passwordGaps) -
                20 * (_passwordEndpointLogo - _passwordLogo)) {
      bottomClearance = (endpointViewport - end).clamp(0.0, 12.0);
    }
    var target = math.max(0.0, end - endpointViewport + bottomClearance);
    if (progress == 0) {
      // Hardware and floating keyboards have no docked motion. Still reveal
      // the focused group after focus, window or text-scale changes.
      if (inset == 0 && target == 0) {
        _restOffset = 0;
      } else {
        target = current.clamp(target, math.max(target, field.top));
      }
    } else if (frame.isSetup && !_setupHeadingPinned) {
      final title = _passwordContentRect(_passwordTitle);
      if (title != null && target > title.top && target < title.bottom) {
        target = title.bottom;
      }
    }
    target = math.min(target, field.top);
    final changed = progress != _lastProgress;
    if (changed) {
      if (_lastProgress == 0 && progress > 0) _restOffset = current;
      final direction = progress > _lastProgress ? 1 : -1;
      if (direction != _scrollDirection) {
        _anchorProgress = _lastProgress;
        _anchorOffset = current;
        _scrollDirection = direction;
      }
    }
    final textScaler = MediaQuery.textScalerOf(context);
    final resized =
        _lastViewport != constraints.viewportMainAxisExtent ||
        _lastViewportWidth != constraints.crossAxisExtent ||
        _lastTextScaler != textScaler;
    if (_revealRequested && progress > 0 && progress < 1) {
      _anchorProgress = progress;
      _anchorOffset = current;
    }
    if (progress == 0 && !changed && (_revealRequested || resized)) {
      _passwordScroll.layoutOffset = target;
      _restOffset = target;
    } else if (changed || (progress > 0 && (_revealRequested || resized))) {
      final rising = _scrollDirection >= 0;
      final fraction = rising
          ? (progress - _anchorProgress) / (1 - _anchorProgress)
          : (_anchorProgress - progress) / _anchorProgress;
      _passwordScroll.layoutOffset = progress == 0
          ? _restOffset
          : progress == 1 && (_revealRequested || resized) && !changed
          ? target
          : _anchorOffset +
                ((rising ? target : _restOffset) - _anchorOffset) *
                    fraction.clamp(0.0, 1.0);
    } else {
      _passwordScroll.layoutOffset = null;
    }
    // With enlarged text, interpolating only the two endpoints can clip
    // the focused card while the header is still compressing.
    final offset = _passwordScroll.layoutOffset;
    if (offset != null && progress > 0 && progress < 1) {
      final minimum = field.bottom + 12 - constraints.viewportMainAxisExtent;
      _passwordScroll.layoutOffset = math.max(
        offset,
        math.min(field.top, minimum),
      );
    }
    final edit = _editOffset(
      field,
      current,
      constraints.viewportMainAxisExtent,
    );
    if (edit != null) {
      _passwordScroll.layoutOffset = edit;
      if (progress == 0) _restOffset = edit;
      target = edit;
    }
    _lastProgress = progress;
    _lastViewport = constraints.viewportMainAxisExtent;
    _lastViewportWidth = constraints.crossAxisExtent;
    _lastTextScaler = textScaler;
    _revealRequested = false;
    // Only the measured tail needed to reveal the focused group is scrollable.
    final tail = math.max(
      0.0,
      constraints.viewportMainAxisExtent +
          math.max(progress > 0 ? target : 0, _restOffset) -
          constraints.precedingScrollExtent,
    );
    return SliverToBoxAdapter(child: SizedBox(height: tail));
  }

  Widget _pairedPasswordScrollTail(
    BuildContext context,
    SliverConstraints constraints,
    double progress,
  ) {
    final field = _passwordContentRect(_focusedPasswordField ?? _primaryField);
    final primary = _passwordContentRect(_primaryField);
    final rules = _passwordContentRect(_passwordRules);
    if (field == null || primary == null || rules == null) {
      return const SliverToBoxAdapter();
    }
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    final targetInset = KeyboardInsetScope.targetInsetOf(context);
    final shown = KeyboardInsetScope.shownInsetOf(context);
    final current = _passwordScroll.position.pixels;
    if (!_pairedSeenKeyboard && targetInset > 0) {
      _restOffset = current;
      _pairedSeenKeyboard = true;
    }
    final returningToRest =
        _pairedSeenKeyboard && inset == 0 && targetInset == 0;
    if (inset == 0 && targetInset == 0) _pairedSeenKeyboard = false;
    final spacing = _pairedCurrentSpacing;
    final endpoint = _pairedEndpointSpacing;
    final footerTravel = Dock.restingBottomFor(context) - 12;
    final headingTravel = _setupHeadingPinned
        ? spacing.headingInset -
              endpoint.headingInset +
              spacing.headingGap -
              endpoint.headingGap
        : 0.0;
    final viewport =
        constraints.viewportMainAxisExtent -
        (shown - inset) +
        footerTravel * (1 - progress) +
        (_passwordEndpointOverlap - _passwordOverlap) +
        headingTravel;
    final markTravel = frame.isSetup
        ? 0.0
        : 16 * (_passwordEndpointGaps - _passwordGaps) +
              20 * (_passwordEndpointLogo - _passwordLogo);
    final gapTravel = _setupHeadingPinned
        ? 0.0
        : spacing.headingGap - endpoint.headingGap;
    final topTravel = frame.isSetup && !_setupHeadingPinned
        ? spacing.headingInset - endpoint.headingInset
        : 0.0;
    final ruleTravel = 6 * (spacing.rulePadding - endpoint.rulePadding);
    final openRulesBottom =
        rules.bottom - markTravel - gapTravel - topTravel - ruleTravel;
    final openPrimaryTop = primary.top - markTravel - gapTravel - topTravel;
    final openFieldTop = field.top - markTravel - gapTravel - topTravel;
    var clearance = 12.0;
    final confirmation = _passwordContentRect(_confirmationField);
    final contentTravel = markTravel + gapTravel + topTravel;
    final pairBottom = (confirmation?.bottom ?? field.bottom) - contentTravel;
    final message = _statusText.isNotEmpty
        ? _passwordContentRect(_passwordMessage)
        : null;
    final messageBottom = message == null
        ? pairBottom
        : message.bottom - contentTravel;
    // Prefer the same complete pair for either focus. Guidance that cannot fit
    // with both cards stays scrollable instead of pushing a visible card away.
    var end = field.bottom - contentTravel;
    if (pairBottom - openPrimaryTop <= viewport - clearance) end = pairBottom;
    if (messageBottom - openPrimaryTop <= viewport - clearance) {
      end = messageBottom;
    }
    if (openRulesBottom - openPrimaryTop <= viewport) {
      end = openRulesBottom;
      // The dock already supplies 4pt above its action. Consume blank trailing
      // space before moving a group whose visible rules still fit above it.
      clearance = (viewport - openRulesBottom).clamp(0.0, 12.0);
    }
    if (message != null && messageBottom - openFieldTop <= viewport - 12) {
      end = math.max(end, messageBottom);
      if (openRulesBottom - openFieldTop <= viewport - 12) {
        end = math.max(end, openRulesBottom);
      }
      clearance = 12;
    }
    var destination = math.max(0.0, end - viewport + clearance);
    destination = math.min(destination, math.max(0.0, openFieldTop));
    double clearPartialSetupTitle(double offset, double remainingTravel) {
      if (!frame.isSetup || _setupHeadingPinned) return offset;
      final title = _passwordContentRect(_passwordTitle);
      if (title == null) return offset;
      final top = title.top - remainingTravel;
      final bottom = title.bottom - remainingTravel;
      return offset > top && offset < bottom ? bottom : offset;
    }

    // When enlarged text cannot keep the title pinned, finish scrolling it
    // past the header instead of leaving a clipped last line above the card.
    destination = clearPartialSetupTitle(destination, topTravel);
    final resized =
        _lastViewport != constraints.viewportMainAxisExtent ||
        _lastViewportWidth != constraints.crossAxisExtent ||
        _lastTextScaler != MediaQuery.textScalerOf(context);
    if (inset == 0 &&
        targetInset == 0 &&
        !returningToRest &&
        (_revealRequested || resized)) {
      var restingEnd = field.bottom;
      if (rules.bottom - field.top <= constraints.viewportMainAxisExtent - 12) {
        restingEnd = rules.bottom;
      }
      if (message != null &&
          message.bottom - field.top <=
              constraints.viewportMainAxisExtent - 12) {
        restingEnd = math.max(restingEnd, message.bottom);
      }
      final minimum = math.max(
        0.0,
        restingEnd - constraints.viewportMainAxisExtent + 12,
      );
      _restOffset = clearPartialSetupTitle(
        minimum == 0 ? 0 : current.clamp(minimum, math.max(minimum, field.top)),
        0,
      );
    }
    final hasFeedback = _statusText.isNotEmpty;
    if (hasFeedback) {
      _pairedRetainingFeedback = false;
    } else if (_pairedHadFeedback) {
      _pairedRetainingFeedback = true;
    }
    if (_revealRequested ||
        resized ||
        inset != _pairedLastInset ||
        targetInset != _pairedLastTarget) {
      _pairedRetainingFeedback = false;
    }
    if (_pairedRetainingFeedback && targetInset > 0) {
      destination = math.max(destination, current);
    }
    final stable =
        !_revealRequested &&
        !resized &&
        inset == _pairedLastInset &&
        targetInset == _pairedLastTarget &&
        _pairedLastDestination != null &&
        (destination - _pairedLastDestination!).abs() < .01;
    final edit = _editOffset(
      field,
      current,
      constraints.viewportMainAxisExtent,
    );
    if (edit != null && targetInset == 0) _restOffset = edit;
    if (inset == 0 &&
        targetInset == 0 &&
        rules.bottom + 12 <= constraints.viewportMainAxisExtent &&
        (message == null ||
            message.bottom + 12 <= constraints.viewportMainAxisExtent)) {
      _restOffset = 0;
    }
    final offset =
        edit ??
        _pairedScrollMotion.resolve(
          inset: inset,
          targetInset: targetInset,
          initial: current,
          target: targetInset > 0 ? destination : _restOffset,
        );
    _passwordScroll.layoutOffset = edit ?? (stable ? null : offset);
    if (edit != null || stable) {
      _pairedScrollMotion.retain(edit ?? current, inset);
    }
    _pairedHadFeedback = hasFeedback;
    _pairedLastDestination = destination;
    _pairedLastInset = inset;
    _pairedLastTarget = targetInset;
    _lastProgress = progress;
    _lastViewport = constraints.viewportMainAxisExtent;
    _lastViewportWidth = constraints.crossAxisExtent;
    _lastTextScaler = MediaQuery.textScalerOf(context);
    _revealRequested = false;
    return SliverToBoxAdapter(
      child: SizedBox(
        height: math.max(
          0.0,
          constraints.viewportMainAxisExtent +
              math.max(current, offset) -
              constraints.precedingScrollExtent,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pref = widget.controller.vaultKeyboard;
    if (frame.method != CredentialMethod.password || pref == null) {
      return _systemForm(context);
    }
    final preference = pref();
    return ListenableBuilder(
      listenable: preference,
      builder: (context, _) {
        // A later preference change must not replace a live editor.
        if (!preference.busy) _builtIn ??= preference.useVaultKeyboard;
        if (_builtIn != true) return _systemForm(context);
        WidgetsBinding.instance.addPostFrameCallback((_) => _syncKeyboard());
        return VaultKeyboardLayout(
          signing: frame.signing != null,
          position: _reduced
              ? AlwaysStoppedAnimation(_wantsVaultKeyboard ? 1 : 0)
              : _keyboard.position,
          form: KeyboardInsetScope(
            progress: 0,
            shownInset: 0,
            targetInset: 0,
            child: Builder(builder: _buildPage),
          ),
        );
      },
    );
  }

  Widget _systemForm(BuildContext context) {
    final media = MediaQuery.of(context);
    final inset = media.viewInsets.bottom;
    final progress = KeyboardInsetScope.progressOf(context);
    final shown = KeyboardInsetScope.shownInsetOf(context);
    final target = KeyboardInsetScope.targetInsetOf(context);
    final paired =
        frame.combinedPassword &&
        Theme.of(context).platform == TargetPlatform.iOS;
    final focused = _primaryFocus.hasFocus || _confirmationFocus.hasFocus;
    if (!paired ||
        !_enabled ||
        !focused ||
        inset == 0 ||
        progress < .999 ||
        _pairedViewportSize != media.size) {
      _pairedViewportInset = 0;
      _holdPairedViewport = false;
    }
    _pairedViewportSize = media.size;
    if (!paired) return _buildForm(context);
    if (_enabled &&
        focused &&
        !_holdPairedViewport &&
        progress >= .999 &&
        (inset - shown).abs() < .5) {
      _pairedViewportInset = math.max(_pairedViewportInset, inset);
    }
    // The same password keyboard can briefly resize its accessory row on a
    // field transfer. Keep this form's settled geometry until closing starts.
    return MediaQuery(
      data: media.copyWith(
        viewInsets: media.viewInsets.copyWith(
          bottom: _holdPairedViewport ? _pairedViewportInset : inset,
        ),
      ),
      child: KeyboardInsetScope(
        progress: progress,
        shownInset: _holdPairedViewport ? _pairedViewportInset : shown,
        targetInset: _holdPairedViewport && target > 0
            ? _pairedViewportInset
            : target,
        child: Builder(builder: _buildForm),
      ),
    );
  }

  Widget _buildForm(BuildContext context) {
    if (frame.method == CredentialMethod.password &&
        MediaQuery.displayFeaturesOf(context).isNotEmpty) {
      return VaultTaskFrame(
        backgroundColor: context.colors.canvas,
        // Allow for the bar, action dock, method switch and one focused field.
        minimum: VaultTaskMinimum.withContent(
          context,
          76,
          fixedHeight: VaultTaskMinimum.barAndDock + 56,
        ),
        // Measure the keyboard fit against the pane before laying out the form.
        child: Builder(builder: _buildPage),
      );
    }
    return _buildPage(context);
  }

  Widget _buildPage(BuildContext context) {
    _remainingMs = widget.controller.remainingDelayMs;
    if (_concealmentGeneration != widget.controller.concealmentGeneration) {
      _concealmentGeneration = widget.controller.concealmentGeneration;
      _clearSubmittedCounts();
    }
    if (_enabled &&
        !_feedbackAnimated &&
        _visibleFeedback != CredentialFeedback.none &&
        _visibleFeedback != CredentialFeedback.delayed) {
      _feedbackAnimated = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            _enabled &&
            _visibleFeedback != CredentialFeedback.none) {
          Haptics.warning();
          _shake.currentState?.shake();
        }
      });
    }
    if (_enabled && !_focused) {
      _focused = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _enabled) _primaryFocus.requestFocus();
      });
    }
    final back = frame.actions.contains(CredentialAction.back)
        ? CredentialAction.back
        : frame.actions.contains(CredentialAction.cancel)
        ? CredentialAction.cancel
        : null;
    final canNavigate =
        back != null && !_retired && widget.controller.canPerform(back);
    final showNavigation =
        back != null && frame.purpose != CredentialPurpose.unlock;
    final changePinCancel =
        frame.flow == CredentialFlow.change &&
        frame.method == CredentialMethod.pin &&
        back == CredentialAction.cancel;
    final trailingClose =
        showNavigation &&
        !changePinCancel &&
        Theme.of(context).platform == TargetPlatform.android &&
        frame.flow == CredentialFlow.change &&
        frame.purpose == CredentialPurpose.current;
    final navigationIdentifier = back == CredentialAction.cancel
        ? VaultSemanticIds.actionCancel
        : VaultSemanticIds.actionBack;
    final navigationLabel = back == CredentialAction.cancel
        ? changePinCancel
              ? ScreenCopy.cancel
              : ScreenCopy.close
        : ScreenCopy.back;
    void navigate() => unawaited(widget.controller.perform(back!));
    final navigationControl = !showNavigation
        ? null
        : trailingClose || changePinCancel
        ? CloseButtonRound(
            identifier: navigationIdentifier,
            semanticLabel: navigationLabel,
            enabled: canNavigate,
            onPressed: navigate,
          )
        : BackChevron(
            identifier: navigationIdentifier,
            semanticLabel: navigationLabel,
            enabled: canNavigate,
            onPressed: navigate,
          );
    final pin = frame.method == CredentialMethod.pin;
    final confirmationError =
        frame.combinedPassword &&
        (_visibleFeedback == CredentialFeedback.confirmationMismatch ||
            (_confirmation.length > 0 &&
                _confirmation.length >= _password.length &&
                !_password.matches(_confirmation)));
    final passwordError =
        !confirmationError && _visibleFeedback != CredentialFeedback.none;
    final progress = pin ? 0.0 : KeyboardInsetScope.progressOf(context);
    if (pin) {
      final source = widget.methodOrigin;
      final mark = source?.mark;
      final title = source?.title;
      final ratio = source != null && source.capturedInset > 0
          ? (MediaQuery.viewInsetsOf(context).bottom / source.capturedInset)
                .clamp(0.0, 1.0)
          : 0.0;
      _pinLogo = mark == null
          ? 0
          : ((56 - mark.width) / 20).clamp(0.0, 1.0) * ratio;
      _pinGaps = mark == null || title == null
          ? 0
          : ((28 - (title.top - mark.bottom)) / 16).clamp(0.0, 1.0) * ratio;
      _pinOverlap = mark == null
          ? 0
          : (MediaQuery.paddingOf(context).top + 68 - mark.top).clamp(
                  0.0,
                  52.0,
                ) *
                ratio;
    }
    if (!pin) {
      final source = widget.methodOrigin;
      if (!_methodFitSeeded && source != null && source.capturedInset > 0) {
        _methodFitSeeded = true;
        final mark = source.mark;
        final title = source.title;
        _passwordFitMotion.retain((
          gaps: mark == null || title == null
              ? 0
              : ((28 - (title.top - mark.bottom)) / 16).clamp(0.0, 1.0),
          logo: mark == null ? 0 : ((56 - mark.width) / 20).clamp(0.0, 1.0),
          overlap: mark == null
              ? 0
              : (MediaQuery.paddingOf(context).top + 68 - mark.top).clamp(
                  0.0,
                  52.0,
                ),
        ), MediaQuery.viewInsetsOf(context).bottom);
      }
      final endpoint = _passwordFit(context);
      _passwordEndpointGaps = endpoint.gaps;
      _passwordEndpointLogo = endpoint.logo;
      _passwordEndpointOverlap = endpoint.overlap;
      // A local panel already occupies a measured part of this window.
      // Spend empty space and compress the header before scrolling the field.
      final fit = _builtIn == true
          ? endpoint
          : _passwordFitMotion.resolve(
              inset: MediaQuery.viewInsetsOf(context).bottom,
              targetInset: KeyboardInsetScope.targetInsetOf(context),
              initial: (gaps: 0, overlap: 0, logo: 0),
              target: KeyboardInsetScope.targetInsetOf(context) > 0
                  ? endpoint
                  : (gaps: 0, overlap: 0, logo: 0),
            );
      _passwordGaps = fit.gaps;
      _passwordLogo = fit.logo;
      // Never let a scrolled local heading intersect the navigation control.
      _passwordOverlap = fit.overlap;
    }
    final body = pin
        ? LayoutBuilder(builder: _pinBody)
        : LayoutBuilder(
            builder: (context, bounds) {
              final width = math.min(
                520.0,
                math.max(0.0, bounds.maxWidth - 48),
              );
              final compressionProgress = _passwordGaps;
              final spacing = _passwordSpacing(compressionProgress);
              _pairedCurrentSpacing = spacing;
              _pairedEndpointSpacing = _passwordSpacing(_passwordEndpointGaps);
              // Scroll the complete group only after its empty tail, spacing
              // and available top-bar space have been exhausted.
              _setupHeadingPinned = _passwordCanPinHeading;
              if (MediaQuery.viewInsetsOf(context).bottom == 0 &&
                  KeyboardInsetScope.targetInsetOf(context) == 0) {
                // Hardware/floating keyboards use the current resting dock and
                // uncompressed heading, rather than the docked-IME fit budget.
                _setupHeadingPinned =
                    frame.isSetup &&
                    bounds.maxHeight -
                            spacing.headingInset -
                            _passwordPublicHeadingHeight -
                            spacing.headingGap >=
                        _passwordPublicFieldHeight + 12;
              }
              final scroll = CustomScrollView(
                key: _passwordViewport,
                controller: _passwordScroll,
                slivers: [
                  SliverLayoutBuilder(
                    builder: (context, sliver) => SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          24,
                          _setupHeadingPinned ? 0 : spacing.headingInset,
                          24,
                          16,
                        ),
                        child: Align(
                          alignment: Alignment.topCenter,
                          child: SizedBox(
                            width: width,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (!_setupHeadingPinned) ...[
                                  _heading(
                                    context,
                                    width,
                                    gapProgress: compressionProgress,
                                    logoProgress: _passwordLogo,
                                    markOpacity: (1 - sliver.scrollOffset / 16)
                                        .clamp(0.0, 1.0),
                                  ),
                                  SizedBox(height: spacing.headingGap),
                                ],
                                if (_enabled) ...[
                                  _passwordRegion(
                                    Shaker(
                                      key: confirmationError ? null : _shake,
                                      child: VaultSecretTextField(
                                        key: _primaryField,
                                        label: l10n.password,
                                        controller: _password,
                                        useVaultKeyboard: _builtIn == true,
                                        showKeyboardDismissAction:
                                            _builtIn != true,
                                        identifier: VaultSemanticIds
                                            .credentialPasswordPrimary,
                                        enabled: _enabled,
                                        error: passwordError,
                                        focusNode: _primaryFocus,
                                        textInputAction: frame.combinedPassword
                                            ? TextInputAction.next
                                            : TextInputAction.done,
                                        onChanged: _passwordChanged,
                                        onSubmitted: frame.combinedPassword
                                            ? () {
                                                if (_enabled) {
                                                  _confirmationFocus
                                                      .requestFocus();
                                                }
                                              }
                                            : _submitPassword,
                                      ),
                                    ),
                                    dismissOutside: true,
                                  ),
                                  if (frame.combinedPassword) ...[
                                    const SizedBox(height: 10),
                                    _passwordRegion(
                                      Shaker(
                                        key: confirmationError ? _shake : null,
                                        child: VaultSecretTextField(
                                          key: _confirmationField,
                                          label: l10n.enterItAgain,
                                          semanticLabel: l10n.confirmPassword,
                                          controller: _confirmation,
                                          useVaultKeyboard: _builtIn == true,
                                          showKeyboardDismissAction:
                                              _builtIn != true,
                                          identifier: VaultSemanticIds
                                              .credentialPasswordConfirmation,
                                          enabled: _enabled,
                                          error: confirmationError,
                                          focusNode: _confirmationFocus,
                                          onChanged: _passwordChanged,
                                          onSubmitted: _submitPassword,
                                        ),
                                      ),
                                    ),
                                  ],
                                ] else ...[
                                  VaultRetiredSecretField(
                                    key: _primaryField,
                                    label: l10n.password,
                                    obscuredLength: _submittedPasswordLength,
                                    error: passwordError,
                                  ),
                                  if (frame.combinedPassword) ...[
                                    const SizedBox(height: 10),
                                    VaultRetiredSecretField(
                                      key: _confirmationField,
                                      label: l10n.enterItAgain,
                                      obscuredLength:
                                          _submittedConfirmationLength,
                                      semanticLabel: l10n.confirmPassword,
                                      error: confirmationError,
                                    ),
                                  ],
                                ],

                                if (frame.signing == null &&
                                    (!frame.combinedPassword ||
                                        _statusText.isNotEmpty)) ...[
                                  SizedBox(height: frame.isSetup ? 8 : 12),
                                  ConstrainedBox(
                                    key: _passwordMessage,
                                    constraints: BoxConstraints(
                                      minHeight: _passwordStatusHeight(
                                        context,
                                        width,
                                      ),
                                    ),
                                    child: _status(context),
                                  ),
                                ],
                                if (frame.combinedPassword) ...[
                                  const SizedBox(height: 8),
                                  SizedBox(
                                    key: _passwordRules,
                                    child: _rules(
                                      context,
                                      verticalPadding: spacing.rulePadding,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  SliverLayoutBuilder(
                    builder: (context, constraints) =>
                        _passwordScrollTail(context, constraints, progress),
                  ),
                ],
              );
              if (!_setupHeadingPinned) return scroll;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      24,
                      spacing.headingInset,
                      24,
                      0,
                    ),
                    child: _heading(context, width),
                  ),
                  SizedBox(height: spacing.headingGap),
                  Expanded(child: scroll),
                ],
              );
            },
          );
    final nextField =
        _builtIn == true &&
        _enabled &&
        frame.combinedPassword &&
        _focusedPasswordField != _confirmationField &&
        _confirmation.isEmpty;
    final page = Semantics(
      key: _pageShape,
      container: true,
      explicitChildNodes: true,
      identifier: VaultSemanticIds.screenCredential,
      child: PopScope<void>(
        canPop: false,
        child: StepScaffold(
          progress: frame.isSetup
              ? SetupStage.lock.at(
                  pin
                      ? frame.purpose == CredentialPurpose.confirm
                            ? SetupLockProgress.confirmPin
                            : SetupLockProgress.setPin
                      : SetupLockProgress.setPassword,
                )
              : null,
          showBack: showNavigation,
          onBack: back == null
              ? null
              : () => unawaited(widget.controller.perform(back)),
          close: showNavigation && back == CredentialAction.cancel,
          closeIdentifier: back == CredentialAction.cancel
              ? VaultSemanticIds.actionCancel
              : null,
          onClose: back == CredentialAction.cancel
              ? () => unawaited(widget.controller.perform(back!))
              : null,
          backFenced: !canNavigate,
          navigationControl: navigationControl == null
              ? null
              : SizedBox(key: _navigationShape, child: navigationControl),
          navigationAtEnd: trailingClose,
          body: _awaitingPreference ? const SizedBox.shrink() : body,
          bodyTopOverlap: pin ? _pinOverlap : _passwordOverlap,
          actions: pin || _awaitingPreference
              ? const []
              : [
                  VaultButton(
                    key: _submitShape,
                    identifier: VaultSemanticIds.credentialSubmit,
                    label: nextField
                        ? l10n.next
                        : _checking
                        ? frame.purpose == CredentialPurpose.unlock
                              ? l10n.unlocking
                              : l10n.homeCheckingConnection
                        : frame.purpose == CredentialPurpose.unlock
                        ? l10n.unlock
                        : l10n.continueAction,
                    onPressed: nextField && _passwordReady(_password)
                        ? () {
                            if (_enabled) _confirmationFocus.requestFocus();
                          }
                        : _canSubmitPassword
                        ? _submitPassword
                        : null,
                  ),
                  ..._switches(context),
                ],
        ),
      ),
    );
    if (!pin) return page;
    final media = MediaQuery.of(context);
    // The old password IME may still be closing. PIN uses its final viewport,
    // including the bottom safe area that the IME temporarily consumed.
    return MediaQuery(
      data: media.copyWith(
        viewInsets: media.viewInsets.copyWith(bottom: 0),
        padding: media.padding.copyWith(bottom: media.viewPadding.bottom),
      ),
      // Preserve edge-aligned navigation on uninterrupted wide windows.
      child: media.displayFeatures.isEmpty
          ? page
          : VaultTaskFrame(
              backgroundColor: context.colors.canvas,
              // Match the pending unlock pane with the password IME removed.
              minimum: Size(180, 574 + media.textScaler.scale(54)),
              child: page,
            ),
    );
  }

  @override
  void dispose() {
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

/// Corrects the viewport during layout so the first painted frame already
/// matches the current OS keyboard inset, without a post-frame scroll jump.
/// Interpolates the existing endpoint layouts from the inset already painted.
/// A changed OS target or reversal reanchors instead of changing that frame.
class _InsetLayoutValue<T> {
  _InsetLayoutValue(this.lerp, this.same);
  final T Function(T, T, double) lerp;
  final bool Function(T, T) same;
  T? _value, _from, _target;
  double _lastInset = 0, _anchorInset = 0, _targetInset = 0;

  T resolve({
    required double inset,
    required double targetInset,
    required T initial,
    required T target,
  }) {
    _value ??= initial;
    if (_target == null ||
        (_targetInset - targetInset).abs() > .001 ||
        !same(_target as T, target)) {
      _from = _value;
      _anchorInset = _lastInset;
      _target = target;
      _targetInset = targetInset;
    }
    final travel = _targetInset - _anchorInset;
    final t = travel.abs() < .001
        ? 1.0
        : ((inset - _anchorInset) / travel).clamp(0.0, 1.0);
    _lastInset = inset;
    return _value = lerp(_from as T, _target as T, t);
  }

  void reset() {
    _value = _from = _target = null;
    _lastInset = _anchorInset = _targetInset = 0;
  }

  void retain(T value, double inset) {
    _value = value;
    _lastInset = inset;
  }
}

/// Only public rectangles, a method enum and static copy. No input or count is
/// retained by the outgoing crossfade; every child below is constructed empty.
class CredentialMethodShape extends StatelessWidget {
  const CredentialMethodShape({
    super.key,
    required this.method,
    this.dots,
    this.keypad,
    this.password,
    this.submit,
    this.switcher,
    this.mark,
    this.title,
    this.detail,
    this.navigation,
    this.confirmation,
    this.prompt = '',
    this.detailText,
    this.signing,
    this._submitLabel,
    this.close = false,
    this.capturedInset = 0,
    this.restingBounds,
    this.bodyClip,
    this.capturedScroll = 0,
    this.restingScroll = 0,
    this.wholePage = false,
  });
  final double capturedInset, capturedScroll, restingScroll;
  final Map<String, Rect>? restingBounds;
  final Rect? bodyClip;
  final CredentialMethod method;
  final Rect? dots, keypad, password, submit, switcher;
  final Rect? mark, title, detail, navigation, confirmation;
  final String prompt;
  final String? _submitLabel;
  String get submitLabel => _submitLabel ?? l10n.unlock;
  final String? detailText;
  final CredentialSigningHeader? signing;
  final bool close, wholePage;
  bool get hasContent =>
      method == CredentialMethod.pin ? keypad != null : password != null;

  CredentialMethodShape _followingKeyboard(BuildContext context) {
    final rest = restingBounds;
    if (rest == null || capturedInset <= 0) return this;
    final fraction = (MediaQuery.viewInsetsOf(context).bottom / capturedInset)
        .clamp(0.0, 1.0);
    Rect? follow(String id, Rect? current) => current == null
        ? null
        : Rect.lerp(rest[id] ?? current, current, fraction);
    return CredentialMethodShape(
      method: method,
      dots: follow('dots', dots),
      keypad: follow('keypad', keypad),
      password: follow('password', password),
      confirmation: follow('confirmation', confirmation),
      submit: follow('submit', submit),
      switcher: follow('switcher', switcher),
      mark: follow('mark', mark),
      title: follow('title', title),
      detail: follow('detail', detail),
      navigation: navigation,
      bodyClip: follow('bodyClip', bodyClip),
      prompt: prompt,
      detailText: detailText,
      signing: signing,
      submitLabel: submitLabel,
      close: close,
      capturedScroll:
          restingScroll + (capturedScroll - restingScroll) * fraction,
    );
  }

  /// Reconstruct an empty opaque page from public geometry and static copy.
  /// No form, focus, editing state, count, feedback or callback is copied.
  Widget page(BuildContext context) => CredentialMethodShape(
    method: method,
    dots: dots,
    keypad: keypad,
    password: password,
    submit: submit,
    switcher: switcher,
    mark: mark,
    title: title,
    detail: detail,
    navigation: navigation,
    confirmation: confirmation,
    prompt: prompt,
    detailText: detailText,
    signing: signing,
    submitLabel: submitLabel,
    close: close,
    capturedInset: capturedInset,
    restingBounds: restingBounds,
    bodyClip: bodyClip,
    capturedScroll: capturedScroll,
    restingScroll: restingScroll,
    wholePage: true,
  );

  Widget _page(BuildContext context) => Material(
    color: Theme.of(context).scaffoldBackgroundColor,
    child: Stack(
      children: [
        ClipRect(
          clipper: bodyClip == null ? null : _CredentialShapeClip(bodyClip!),
          child: Stack(
            children: [
              _parts(context, includeDock: false),
              if (mark case final rect?)
                Positioned.fromRect(
                  rect: rect,
                  child: Opacity(
                    opacity: (1 - capturedScroll / 16).clamp(0.0, 1.0),
                    child: VaultLogoMetal(size: rect.width),
                  ),
                ),
              if (title case final rect?)
                Positioned.fromRect(
                  rect: rect,
                  child: signing == null
                      ? CredentialTitle(prompt, availableWidth: rect.width)
                      : CredentialSigningHeading(
                          instruction: prompt,
                          headline: switch (signing!.kind) {
                            CredentialSigningKind.amount => l10n.toSignAmount(
                              signing!.display!,
                            ),
                            CredentialSigningKind.vote => l10n.toSignTheVote,
                            CredentialSigningKind.request =>
                              l10n.toSignThisRequest,
                          },
                          amountDisplay: signing!.display,
                          availableWidth: rect.width,
                        ),
                ),
              if (detail case final rect? when detailText != null)
                Positioned.fromRect(
                  rect: rect,
                  child: Text(
                    detailText!,
                    textAlign: TextAlign.center,
                    style: context.type.body.copyWith(
                      color: context.colors.inkSecondary,
                    ),
                  ),
                ),
            ],
          ),
        ),
        _parts(context, includeBody: false),
        if (navigation case final rect?)
          Positioned.fromRect(
            rect: rect,
            child: close
                ? CloseButtonRound(onPressed: () {})
                : BackChevron(onPressed: () {}),
          ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final shape = _followingKeyboard(context);
    return wholePage ? shape._page(context) : shape._parts(context);
  }

  Widget _parts(
    BuildContext context, {
    bool includeBody = true,
    bool includeDock = true,
  }) => Stack(
    clipBehavior: Clip.none,
    children: [
      if (includeBody && method == CredentialMethod.pin) ...[
        if (dots case final rect?)
          Positioned.fromRect(rect: rect, child: const VaultPinDots(length: 0)),
        if (keypad case final rect?)
          Positioned.fromRect(
            rect: rect,
            child: VaultPinKeypad(
              enabled: false,
              onDigit: (_) {},
              onDelete: () {},
            ),
          ),
      ] else if (includeBody) ...[
        if (password case final rect?)
          Positioned.fromRect(
            rect: rect,
            child: VaultRetiredSecretField(label: l10n.password),
          ),
        if (confirmation case final rect?)
          Positioned.fromRect(
            rect: rect,
            child: VaultRetiredSecretField(label: l10n.enterItAgain),
          ),
      ],
      if (submit case final rect? when includeDock)
        Positioned.fromRect(
          rect: rect,
          child: VaultButton(label: submitLabel, onPressed: null),
        ),

      if (switcher case final rect? when includeDock)
        Positioned.fromRect(
          rect: rect,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    method == CredentialMethod.pin
                        ? VaultIcons.password
                        : VaultIcons.pin,
                    size: 16,
                    color: context.colors.ink,
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      method == CredentialMethod.pin
                          ? l10n.useAPassword
                          : l10n.useA6DigitPin,
                      textAlign: TextAlign.center,
                      style: context.type.caption.copyWith(
                        fontSize: 14,
                        height: 16 / 14,
                        fontWeight: FontWeight.w500,
                        color: context.colors.ink,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
    ],
  );
}

class _CredentialShapeClip extends CustomClipper<Rect> {
  const _CredentialShapeClip(this.rect);
  final Rect rect;
  @override
  Rect getClip(Size size) => rect;
  @override
  bool shouldReclip(_CredentialShapeClip oldClipper) => rect != oldClipper.rect;
}

/// Submitted values and editing widgets have already been removed.
