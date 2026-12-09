import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/motion/shaker.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/keyboard_inset_motion.dart';
import '../../../core/design/widgets/pressable.dart';
import '../../../core/design/widgets/secret_text_field.dart';
import '../../../core/design/widgets/retired_secret_field.dart';
import '../../../core/design/widgets/step_progress.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/vault_logo.dart';
import '../../../core/native/secret_payload.dart';
import '../../../core/native/credential_operation_contract.dart';
import '../state/credential_route_controller.dart';
import '../state/credential_form_state.dart';
import 'credential_heading_layout.dart';
import 'pin_entry_widgets.dart';
import 'credential_pin_layout.dart';

typedef _PasswordSpacing = ({
  double headingInset,
  double headingGap,
  double rulePadding,
  bool pinHeading,
});

/// The one mounted form owns current input; route state owns no credential.
class CredentialRouteForm extends StatefulWidget {
  const CredentialRouteForm({
    super.key,
    required this.controller,
    required this.frame,
    this.markKey,
    this.titleKey,
    this.entryOpacity,
    this.registerShape,
  });

  final CredentialRouteController controller;
  final CredentialFormState frame;
  final GlobalKey? markKey, titleKey;
  final Animation<double>? entryOpacity;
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
  final _passwordScroll = _CredentialScrollController();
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
  bool _setupHeadingPinned = true;
  late _PasswordSpacing _pairedCurrentSpacing, _pairedEndpointSpacing;
  bool _pairedSeenKeyboard = false;
  bool _pairedHadFeedback = false, _pairedRetainingFeedback = false;
  double? _pairedLastDestination, _pairedLastInset, _pairedLastTarget;
  final _pairedSpacingMotion = _InsetLayoutValue<_PasswordSpacing>(
    (a, b, t) => (
      headingInset: a.headingInset + (b.headingInset - a.headingInset) * t,
      headingGap: a.headingGap + (b.headingGap - a.headingGap) * t,
      rulePadding: a.rulePadding + (b.rulePadding - a.rulePadding) * t,
      pinHeading: b.pinHeading,
    ),
    (a, b) =>
        (a.headingInset - b.headingInset).abs() < .01 &&
        (a.headingGap - b.headingGap).abs() < .01 &&
        (a.rulePadding - b.rulePadding).abs() < .01 &&
        a.pinHeading == b.pinHeading,
  );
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
  final _passwordInputGroup = Object();
  late final VoidCallback _unregister;
  bool _retired = false;
  bool _focused = false;
  bool _feedbackAnimated = false;
  bool _feedbackDismissed = false;
  final _shake = GlobalKey<ShakerState>();
  Timer? _clock;
  int _remainingMs = 0;

  CredentialFormState get frame => widget.frame;
  bool get _enabled => !_retired && widget.controller.inputEnabled;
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
          ? 'Unlock'
          : 'Continue',
      close: frame.actions.contains(CredentialAction.cancel),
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
    if (_enabled) setState(() => _feedbackDismissed = true);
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
        'Enter your current ${password ? 'password' : 'PIN'}',
      CredentialPurpose.set => password ? 'Set a password' : 'Set a PIN',
      CredentialPurpose.confirm =>
        password ? 'Confirm password' : 'Confirm PIN',
      CredentialPurpose.delete =>
        'Enter this vault’s ${password ? 'password' : 'PIN'}',
      CredentialPurpose.authorize =>
        'Enter your ${password ? 'password' : 'PIN'}',
    };
  }

  String get _vaultName {
    if (frame.context.hiddenVault) return 'the hidden vault';
    final vault = frame.vault;
    if (vault == null) return 'this vault';
    return vault.name.isEmpty ? 'Vault ${vault.number}' : vault.name;
  }

  String? get _detail => switch (frame.purpose) {
    CredentialPurpose.set =>
      frame.method == CredentialMethod.pin
          ? 'Enter 6 digits for this vault.'
          : null,
    CredentialPurpose.confirm =>
      frame.method == CredentialMethod.pin
          ? 'Enter the same 6 digits again.'
          : 'Enter the same password again.',
    CredentialPurpose.current =>
      Theme.of(context).platform == TargetPlatform.android
          ? "To change this vault's unlock method."
          : 'To change how this vault unlocks.',
    CredentialPurpose.unlock =>
      frame.method == CredentialMethod.password
          ? "Enter a vault's password"
          : "Enter a vault's PIN",
    CredentialPurpose.delete => 'This removes $_vaultName from this phone.',
    CredentialPurpose.authorize => switch (frame.flow) {
      CredentialFlow.phrase => 'To show the secret passphrase for $_vaultName.',
      CredentialFlow.account =>
        frame.context.hiddenVault
            ? "To show the hidden vault's account QR."
            : 'To show the account QR for $_vaultName.',
      _ => null,
    },
  };

  String? get _feedback => _feedbackFor(_visibleFeedback);

  String? _feedbackFor(CredentialFeedback feedback) {
    final password = frame.method == CredentialMethod.password;
    return switch (feedback) {
      CredentialFeedback.none => null,
      CredentialFeedback.biometricCancelled =>
        'Authentication was cancelled. Try again.',
      CredentialFeedback.mismatch =>
        password
            ? 'That password didn’t open a vault.'
            : 'That PIN didn’t open a vault.',
      CredentialFeedback.confirmationMismatch =>
        password
            ? 'Passwords didn’t match. Try again.'
            : 'PINs didn’t match. Try again.',
      CredentialFeedback.duplicate =>
        password
            ? 'Another vault uses this password. Choose a different password.'
            : 'Another vault uses this PIN. Choose a different PIN.',
      CredentialFeedback.delayed => _delayCopy,
    };
  }

  String? get _delayCopy {
    if (_remainingMs == 0) return null;
    final seconds = (_remainingMs / 1000).ceil();
    return 'Try again in ${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
  }

  Widget _entry(Widget child) {
    final opacity = widget.entryOpacity;
    if (opacity == null || MediaQuery.disableAnimationsOf(context)) {
      return child;
    }
    return FadeTransition(opacity: opacity, child: child);
  }

  Widget _heading(
    BuildContext context,
    double width, {
    double markOpacity = 1,
    double? compressionProgress,
  }) {
    final progress =
        compressionProgress ?? KeyboardInsetScope.progressOf(context);
    final markSize = VaultLogoMetal.promptSize - 20 * progress;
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
        CredentialSigningKind.amount => 'To sign ${signing.display}',
        CredentialSigningKind.vote => 'To sign the vote',
        CredentialSigningKind.request => 'To sign this request',
      };
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          mark(),
          SizedBox(height: 28 - 16 * progress),
          SizedBox(
            key: _headingTitleShape,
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
          _entry(
            Text(
              key: _detailShape,
              detail,
              textAlign: TextAlign.center,
              style: context.type.body.copyWith(
                color: context.colors.inkSecondary,
              ),
            ),
          ),
        ],
      ],
    );
  }

  String get _statusText => frame.signing == null ? (_feedback ?? '') : '';

  Widget _status(BuildContext context) => _entry(
    Semantics(
      liveRegion: _feedback != null,
      child: Text(
        _statusText,
        textAlign: TextAlign.center,
        style: context.type.footnote.copyWith(color: context.colors.danger),
      ),
    ),
  );

  List<Widget> _switches(BuildContext context) => [
    for (final action in frame.actions)
      if (action == CredentialAction.switchToPassword ||
          action == CredentialAction.switchToPin)
        _entry(
          Pressable(
            key: _switchShape,
            semanticLabel: action == CredentialAction.switchToPassword
                ? 'Use a password'
                : 'Use a 6-digit PIN',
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
                              ? 'Use a password'
                              : 'Use a 6-digit PIN',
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
        ),
  ];

  List<({String label, bool satisfied})> get _passwordChecks {
    // Submission requires every rule. Retain that constant public verdict
    // with the submitted mask, without reading the synchronously wiped input.
    final submitted = _checking && _submittedPasswordLength > 0;
    final rules = _password.rules;
    return [
      (label: '8–64 characters', satisfied: submitted || rules.length),
      (
        label: 'English letters, numbers and symbols',
        satisfied: submitted || (rules.letter && rules.digit && rules.symbol),
      ),
      (
        label: 'Both entries match',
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
                      label:
                          '${rule.label}, ${rule.satisfied ? 'met' : 'not met'}',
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

  Widget _passwordRegion(Widget child, {bool dismissOutside = false}) => _entry(
    TapRegion(
      groupId: _passwordInputGroup,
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
    ),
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

  Widget _pinBody(BuildContext context, BoxConstraints bounds) =>
      CredentialPinLayout(
        heading: _heading,
        dots: _entry(
          Shaker(
            key: _shake,
            child: VaultPinDots(
              length: _checking ? _submittedPinCount : _count,
              error: _visibleFeedback != CredentialFeedback.none,
            ),
          ),
        ),
        status: _status(context),
        keypad: _entry(
          VaultPinKeypad(
            key: _keypadShape,
            onDigit: _digit,
            onDelete: _delete,
            enabled: _enabled,
            canDelete: _enabled && _count > 0,
            focusNode: _primaryFocus,
          ),
        ),
        switches: _switches(context),
        switchExtent: _pinSwitchHeight,
        statusExtent: _pinStatusHeight,
        unlock: frame.purpose == CredentialPurpose.unlock,
      );

  double _passwordStatusHeight(BuildContext context, double width) {
    var height = 42.0;
    for (final feedback in CredentialFeedback.values) {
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

  double _unlockPasswordCompression(
    BuildContext context,
    double width,
    double height,
    double progress,
  ) {
    if (frame.purpose != CredentialPurpose.unlock) return progress;
    double textHeight(String text, TextStyle style, double maxWidth) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout(maxWidth: math.max(1, maxWidth));
      final result = painter.height;
      painter.dispose();
      return result;
    }

    final inset = MediaQuery.viewInsetsOf(context).bottom;
    final endpoint = KeyboardInsetScope.shownInsetOf(context);
    final footerTravel = Dock.restingBottomFor(context) - 12;
    // The scaffold has already removed the dock and current IME. Predict its
    // final body, including the existing 52pt unlock top-bar overlap, before
    // deciding how much of the old 52pt mark/gap compression is necessary.
    final endpointHeight =
        height + inset - endpoint + (footerTravel + 52) * (1 - progress);
    final fieldHeight = math.max(
      76.0,
      23 +
          math.max(
            48.0,
            textHeight('Password', context.type.footnote, width - 72) +
                8 +
                textHeight(' ', context.type.body, double.infinity),
          ),
    );
    final detail = _detail;
    final required =
        16 +
        VaultLogoMetal.promptSize +
        28 +
        textHeight(_prompt, context.type.title, width) +
        (detail == null
            ? 0
            : 10 + textHeight(detail, context.type.body, width)) +
        28 +
        fieldHeight +
        12 +
        _passwordStatusHeight(context, width) +
        16;
    final compression = ((required - endpointHeight) / 52).clamp(0.0, 1.0);
    return progress * compression;
  }

  ({
    double headingInset,
    double headingGap,
    double rulePadding,
    bool pinHeading,
  })
  _passwordSpacingAt(
    BuildContext context,
    double width,
    double height,
    double progress,
  ) {
    final headingInset = 16 - 8 * progress;
    if (!frame.combinedPassword) {
      return (
        headingInset: headingInset,
        headingGap: 28 - 16 * progress,
        rulePadding: 5,
        pinHeading: frame.isSetup,
      );
    }
    double textHeight(String text, TextStyle style, double maxWidth) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout(maxWidth: math.max(1, maxWidth));
      final result = painter.height;
      painter.dispose();
      return result;
    }

    final labelHeight = math.max(
      textHeight('Password', context.type.footnote, width - 72),
      textHeight('Enter it again', context.type.footnote, width - 72),
    );
    // Same fixed card minimum, padding, outline and growing text roles as the
    // secret field. Feedback never enters this budget: showing a failure must
    // not change the card spacing chosen for the current viewport.
    final fieldHeight = math.max(
      76.0,
      23 +
          math.max(
            48,
            labelHeight +
                8 +
                textHeight(' ', context.type.body, double.infinity),
          ),
    );
    final rulesHeight = _passwordChecks.fold<double>(
      0,
      (total, rule) =>
          total +
          math.max(
            20,
            textHeight(rule.label, context.type.callout, width - 38),
          ),
    );
    final titleHeight = textHeight(_prompt, context.type.title, width);
    final detail = _detail;
    final headingHeight =
        titleHeight +
        (detail == null
            ? 0
            : 10 + textHeight(detail, context.type.body, width));
    final available = height - headingHeight;
    final required = 2 * fieldHeight + 10 + 8 + rulesHeight + 12;
    // Preserve at least 12pt under the title and 4pt between 20pt rule rings.
    // Spend remaining room on rule spacing before restoring the 28pt title gap.
    final top = frame.isSetup
        ? math.min(headingInset, math.max(0.0, available - required - 18))
        : 0.0;
    final spare = available - top - required;
    final rulePadding = ((spare - 12) / 6).clamp(1.0, 5.0);
    final gap = (spare - 6 * rulePadding).clamp(12.0, 28.0);
    return (
      headingInset: top,
      headingGap: gap,
      rulePadding: rulePadding,
      pinHeading: available - top - gap >= fieldHeight + 12,
    );
  }

  _PasswordSpacing _pairedPasswordSpacing(
    BuildContext context,
    double width,
    double height,
    double progress,
  ) {
    if (!frame.combinedPassword) {
      return _passwordSpacingAt(context, width, height, progress);
    }
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    final target = KeyboardInsetScope.targetInsetOf(context);
    final shown = KeyboardInsetScope.shownInsetOf(context);
    final footerTravel = Dock.restingBottomFor(context) - 12;
    final restingHeight = height + inset - footerTravel * progress;
    final closed = _passwordSpacingAt(context, width, restingHeight, 0);
    final open = _passwordSpacingAt(
      context,
      width,
      restingHeight - shown + footerTravel,
      1,
    );
    _pairedEndpointSpacing = open;
    _pairedCurrentSpacing = _pairedSpacingMotion.resolve(
      inset: inset,
      targetInset: target,
      initial: closed,
      target: target > 0 ? open : closed,
    );
    return (
      headingInset: _pairedCurrentSpacing.headingInset,
      headingGap: _pairedCurrentSpacing.headingGap,
      rulePadding: _pairedCurrentSpacing.rulePadding,
      pinHeading: closed.pinHeading && open.pinHeading,
    );
  }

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
              (restBottom -
                      12 +
                      (frame.purpose == CredentialPurpose.unlock ? 52 : 0) +
                      (frame.isSetup ? 8 : 0)) *
                  (1 - progress);
    var end = field.bottom;
    var bottomClearance = 12.0;
    // The keyed message may still be inactive for this layout pass after its
    // blank paired-form feedback is removed. Only measure a mounted message.
    final message =
        frame.signing == null &&
            (!frame.combinedPassword || _statusText.isNotEmpty)
        ? _passwordContentRect(_passwordMessage)
        : null;
    if (message != null &&
        message.bottom - field.top <= endpointViewport - 12) {
      end = message.bottom;
    }
    final rules = _passwordContentRect(_passwordRules);
    if (rules != null) {
      final primary = frame.combinedPassword
          ? _passwordContentRect(_primaryField)
          : null;
      if (primary != null) {
        final spare = endpointViewport - (rules.bottom - primary.top);
        if (spare >= 4) {
          // Spend empty space above Continue before scrolling either card.
          // The focused input still has the entire rules block below it.
          bottomClearance = spare.clamp(4.0, 12.0);
        }
      }
      final dockedRulesBottom = rules.bottom;
      if (dockedRulesBottom - field.top <= endpointViewport - bottomClearance) {
        end = dockedRulesBottom;
      }
    }
    // End geometry must include the header's remaining compacting travel,
    // otherwise its still-tall intermediate layout invents a scroll target.
    if (!frame.isSetup) end -= 52 * (1 - progress);
    var target = math.max(0.0, end - endpointViewport + bottomClearance);
    if (progress == 0) {
      // Hardware and floating keyboards have no docked motion. Still reveal
      // the focused group after focus, window or text-scale changes.
      target = current.clamp(target, math.max(target, field.top));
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
    _lastProgress = progress;
    _lastViewport = constraints.viewportMainAxisExtent;
    _lastViewportWidth = constraints.crossAxisExtent;
    _lastTextScaler = textScaler;
    // Collapsing paired-form feedback must not clamp the scroll extent and
    // move the focused card on its first edit.
    final retainedOffset =
        frame.combinedPassword && !changed && !resized && !_revealRequested
        ? current
        : 0.0;
    _revealRequested = false;
    // Only the measured tail needed to reveal the focused group is scrollable.
    final tail = math.max(
      0.0,
      constraints.viewportMainAxisExtent +
          math.max(
            math.max(progress > 0 ? target : 0, _restOffset),
            retainedOffset,
          ) -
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
        headingTravel;
    final markTravel = frame.isSetup ? 0.0 : 36 * (1 - progress);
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
    final title = _passwordContentRect(_passwordTitle);
    final titleOffset = frame.isSetup
        ? 0.0
        : math.max(0.0, (title?.top ?? 0) - markTravel);
    final spare = viewport - (openRulesBottom - openPrimaryTop);
    final clearance = spare >= 4 ? spare.clamp(4.0, 12.0) : 12.0;
    var end = openRulesBottom;
    if (_setupHeadingPinned &&
        openRulesBottom - openPrimaryTop > viewport - 4) {
      // Do not switch reveal groups while the keyboard travels. If the whole
      // pair cannot fit at the endpoint, reveal the focused card instead.
      end = field.bottom;
    }
    final message = _statusText.isNotEmpty
        ? _passwordContentRect(_passwordMessage)
        : null;
    if (message != null && message.bottom - field.top <= viewport - 12) {
      end = math.max(end, message.bottom);
      if (openRulesBottom - openFieldTop <= viewport - 12) {
        end = math.max(end, openRulesBottom);
      }
    }
    var destination = math.max(
      titleOffset,
      math.max(0.0, end - viewport + clearance),
    );
    destination = math.min(destination, math.max(0.0, openFieldTop));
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
      _restOffset = current.clamp(minimum, math.max(minimum, field.top));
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
    final offset = _pairedScrollMotion.resolve(
      inset: inset,
      targetInset: targetInset,
      initial: current,
      target: targetInset > 0 ? destination : _restOffset,
    );
    _passwordScroll.layoutOffset = stable ? null : offset;
    if (stable) _pairedScrollMotion.retain(current, inset);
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
            _visibleFeedback != CredentialFeedback.none &&
            !MediaQuery.disableAnimationsOf(context)) {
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
    final body = pin
        ? LayoutBuilder(builder: _pinBody)
        : LayoutBuilder(
            builder: (context, bounds) {
              final width = math.min(
                520.0,
                math.max(0.0, bounds.maxWidth - 48),
              );
              final compressionProgress = _unlockPasswordCompression(
                context,
                width,
                bounds.maxHeight,
                progress,
              );
              final spacing = _pairedPasswordSpacing(
                context,
                width,
                bounds.maxHeight,
                frame.combinedPassword ? progress : compressionProgress,
              );
              // A pinned title must leave room for one complete growing card
              // plus its bottom clearance. Otherwise scroll the whole heading.
              _setupHeadingPinned = frame.isSetup && spacing.pinHeading;
              final scroll = CustomScrollView(
                key: _passwordViewport,
                controller: _passwordScroll,
                slivers: [
                  SliverLayoutBuilder(
                    builder: (context, sliver) => SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          24,
                          frame.isSetup
                              ? (_setupHeadingPinned ? 0 : spacing.headingInset)
                              : 16,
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
                                    compressionProgress: compressionProgress,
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
                                        label: 'Password',
                                        controller: _password,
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
                                          label: 'Enter it again',
                                          semanticLabel: 'Confirm password',
                                          controller: _confirmation,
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
                                    label: 'Password',
                                    obscuredLength: _submittedPasswordLength,
                                    error: passwordError,
                                  ),
                                  if (frame.combinedPassword) ...[
                                    const SizedBox(height: 10),
                                    VaultRetiredSecretField(
                                      key: _confirmationField,
                                      label: 'Enter it again',
                                      obscuredLength:
                                          _submittedConfirmationLength,
                                      semanticLabel: 'Confirm password',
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
          body: body,
          bodyTopOverlap: frame.purpose == CredentialPurpose.unlock
              ? 52 * KeyboardInsetScope.progressOf(context)
              : 0,
          actions: pin
              ? const []
              : [
                  _entry(
                    VaultButton(
                      key: _submitShape,
                      identifier: VaultSemanticIds.credentialSubmit,
                      label: _checking
                          ? frame.purpose == CredentialPurpose.unlock
                                ? 'Unlocking…'
                                : 'Checking…'
                          : frame.purpose == CredentialPurpose.unlock
                          ? 'Unlock'
                          : 'Continue',
                      onPressed: _canSubmitPassword ? _submitPassword : null,
                    ),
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
      child: page,
    );
  }

  @override
  void dispose() {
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

  void retain(T value, double inset) {
    _value = value;
    _lastInset = inset;
  }
}

class _CredentialScrollController extends ScrollController {
  double? layoutOffset;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _CredentialScrollPosition(this, physics, context, oldPosition);
}

class _CredentialScrollPosition extends ScrollPositionWithSingleContext {
  _CredentialScrollPosition(
    this.owner,
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) : super(physics: physics, context: context, oldPosition: oldPosition);

  final _CredentialScrollController owner;

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    final target = owner.layoutOffset?.clamp(minScrollExtent, maxScrollExtent);
    owner.layoutOffset = null;
    if (target != null && (target - pixels).abs() > .01) {
      correctPixels(target);
      return false;
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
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
    this.submitLabel = 'Unlock',
    this.close = false,
  });
  final CredentialMethod method;
  final Rect? dots, keypad, password, submit, switcher;
  final Rect? mark, title, detail, navigation, confirmation;
  final String prompt, submitLabel;
  final String? detailText;
  final CredentialSigningHeader? signing;
  final bool close;
  bool get hasContent =>
      method == CredentialMethod.pin ? keypad != null : password != null;

  /// Reconstruct an empty opaque page from public geometry and static copy.
  /// No form, focus, editing state, count, feedback or callback is copied.
  Widget page(BuildContext context) => Material(
    color: Theme.of(context).scaffoldBackgroundColor,
    child: Stack(
      children: [
        this,
        if (mark case final rect?)
          Positioned.fromRect(
            rect: rect,
            child: VaultLogoMetal(size: rect.width),
          ),
        if (title case final rect?)
          Positioned.fromRect(
            rect: rect,
            child: signing == null
                ? CredentialTitle(prompt, availableWidth: rect.width)
                : CredentialSigningHeading(
                    instruction: prompt,
                    headline: switch (signing!.kind) {
                      CredentialSigningKind.amount =>
                        'To sign ${signing!.display}',
                      CredentialSigningKind.vote => 'To sign the vote',
                      CredentialSigningKind.request => 'To sign this request',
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
  Widget build(BuildContext context) => Stack(
    clipBehavior: Clip.none,
    children: [
      if (method == CredentialMethod.pin) ...[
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
      ] else ...[
        if (password case final rect?)
          Positioned.fromRect(
            rect: rect,
            child: const VaultRetiredSecretField(label: 'Password'),
          ),
        if (confirmation case final rect?)
          Positioned.fromRect(
            rect: rect,
            child: const VaultRetiredSecretField(label: 'Enter it again'),
          ),
        if (submit case final rect?)
          Positioned.fromRect(
            rect: rect,
            child: VaultButton(label: submitLabel, onPressed: null),
          ),
      ],
      if (switcher case final rect?)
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
                          ? 'Use a password'
                          : 'Use a 6-digit PIN',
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

/// Submitted values and editing widgets have already been removed.
