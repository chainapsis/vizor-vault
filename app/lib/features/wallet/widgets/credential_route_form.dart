import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/tokens.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/motion/shaker.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/keyboard_inset_motion.dart';
import '../../../core/design/widgets/pressable.dart';
import '../../../core/design/widgets/secret_text_field.dart';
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

/// The one mounted form owns current input; route state owns no credential.
class CredentialRouteForm extends StatefulWidget {
  const CredentialRouteForm({
    super.key,
    required this.controller,
    required this.frame,
  });

  final CredentialRouteController controller;
  final CredentialFormState frame;

  @override
  State<CredentialRouteForm> createState() => _CredentialRouteFormState();
}

class _CredentialRouteFormState extends State<CredentialRouteForm>
    with WidgetsBindingObserver {
  Uint8List? _pin = Uint8List(6);
  int _count = 0;
  final _password = VaultPasswordController();
  final _confirmation = VaultPasswordController();
  final _primaryFocus = FocusNode(debugLabel: 'CredentialPrimary');
  final _confirmationFocus = FocusNode(debugLabel: 'CredentialConfirmation');
  final _primaryField = GlobalKey();
  final _confirmationField = GlobalKey();
  final _passwordHeading = GlobalKey();
  final _passwordRules = GlobalKey();
  final _passwordInputGroup = Object();
  late final VoidCallback _unregister;
  bool _retired = false;
  bool _focused = false;
  bool _feedbackAnimated = false;
  bool _feedbackDismissed = false;
  bool _revealScheduled = false;
  double _passwordRevealTail = 0;
  final _shake = GlobalKey<ShakerState>();
  Timer? _clock;
  final _elapsed = Stopwatch();

  CredentialFormState get frame => widget.frame;
  bool get _enabled => !_retired && widget.controller.inputEnabled;
  bool get _checking =>
      widget.controller.phase == CredentialRoutePhase.checking;
  CredentialFeedback get _visibleFeedback =>
      _feedbackDismissed ? CredentialFeedback.none : frame.feedback;

  @override
  void initState() {
    super.initState();
    _unregister = widget.controller.registerInputRetirement(
      frame.identity,
      _retire,
    );
    WidgetsBinding.instance.addObserver(this);
    _primaryFocus.addListener(_schedulePasswordReveal);
    _confirmationFocus.addListener(_schedulePasswordReveal);
    if (frame.remainingMs > 0) {
      _elapsed.start();
      _clock = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _schedulePasswordReveal();
  }

  @override
  void didChangeMetrics() => _schedulePasswordReveal();

  @override
  void didChangeTextScaleFactor() => _schedulePasswordReveal();

  void _schedulePasswordReveal() {
    if (_revealScheduled ||
        !_enabled ||
        frame.method != CredentialMethod.password ||
        (!_primaryFocus.hasFocus && !_confirmationFocus.hasFocus)) {
      return;
    }
    _revealScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealScheduled = false;
      if (!mounted ||
          !_enabled ||
          (!_primaryFocus.hasFocus && !_confirmationFocus.hasFocus)) {
        return;
      }
      final fieldContext =
          (_confirmationFocus.hasFocus ? _confirmationField : _primaryField)
              .currentContext;
      if (fieldContext == null) return;
      final field = fieldContext.findRenderObject();
      final scrollable = Scrollable.maybeOf(fieldContext, axis: Axis.vertical);
      final viewport = RenderAbstractViewport.maybeOf(field);
      if (field is! RenderBox ||
          !field.attached ||
          scrollable == null ||
          viewport == null ||
          !scrollable.position.hasContentDimensions) {
        return;
      }
      // The custom input client has no EditableText reveal behavior. Keep the
      // label, entire input and reveal control clear of the visible body edge.
      var rect = field.paintBounds.inflate(12);
      final rules = _passwordRules.currentContext?.findRenderObject();
      if (rules is RenderBox && rules.attached) {
        final guidance = rect.expandToInclude(
          MatrixUtils.transformRect(
            rules.getTransformTo(field),
            rules.paintBounds,
          ).inflate(12),
        );
        // Keep guidance beside the focused input when both fit. At enlarged
        // text sizes the whole form remains scrollable without hiding input.
        if (guidance.height <= scrollable.position.viewportDimension) {
          rect = guidance;
        }
      }
      final heading = frame.isSetup
          ? _passwordHeading.currentContext?.findRenderObject()
          : null;
      if (heading is RenderBox && heading.attached) {
        final withHeading = rect.expandToInclude(
          MatrixUtils.transformRect(
            heading.getTransformTo(field),
            heading.paintBounds,
          ),
        );
        if (withHeading.height <= scrollable.position.viewportDimension) {
          rect = withHeading;
        }
      }
      final end = viewport
          .getOffsetToReveal(field, 1, rect: rect, axis: Axis.vertical)
          .offset;
      final start = viewport
          .getOffsetToReveal(field, 0, rect: rect, axis: Axis.vertical)
          .offset;
      final position = scrollable.position;
      var target = position.pixels;
      if (target < end) target = end;
      if (target > start) target = start;
      if (heading is RenderBox && heading.attached) {
        final headingTop = viewport.getOffsetToReveal(heading, 0).offset;
        final headingBottom = viewport
            .getOffsetToReveal(
              heading,
              0,
              rect: Rect.fromLTWH(
                0,
                heading.size.height,
                heading.size.width,
                0,
              ),
            )
            .offset;
        // If the title and required guidance cannot fit together, move the
        // complete title past the pinned header instead of clipping a line.
        if (headingTop < target && target < headingBottom) {
          target = math.min(start, headingBottom);
        }
        final missingTail = target - position.maxScrollExtent;
        if (missingTail > .01 &&
            MediaQuery.viewInsetsOf(fieldContext).bottom > 0) {
          // A short form needs only the measured tail that lets its complete
          // title pass the header while keeping input and rules clear.
          setState(() => _passwordRevealTail += missingTail);
          _schedulePasswordReveal();
          return;
        }
      }
      target = target.clamp(position.minScrollExtent, position.maxScrollExtent);
      if (target != position.pixels) position.jumpTo(target);
    });
  }

  void _retire() {
    if (_retired) return;
    _retired = true;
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
      CredentialFlow.account => 'To show the account QR for $_vaultName.',
      _ => null,
    },
  };

  String? get _feedback {
    final password = frame.method == CredentialMethod.password;
    return switch (_visibleFeedback) {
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

  String get _delayCopy {
    final ms = (frame.remainingMs - _elapsed.elapsedMilliseconds).clamp(
      0,
      frame.remainingMs,
    );
    final seconds = (ms / 1000).ceil();
    return 'Try again in ${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
  }

  Widget _heading(BuildContext context, double width, {bool compact = false}) {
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
          const ExcludeSemantics(
            child: VaultLogoMetal(size: VaultLogoMetal.promptSize),
          ),
          SizedBox(height: compact ? VaultSpace.xs : 28),
          CredentialSigningHeading(
            instruction: _feedback ?? _prompt,
            headline: headline,
            availableWidth: width,
            amountDisplay: signing.kind == CredentialSigningKind.amount
                ? signing.display
                : null,
            error: _feedback != null,
          ),
        ],
      );
    }
    final progress = frame.method == CredentialMethod.password
        ? KeyboardInsetScope.progressOf(context)
        : 0.0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!frame.isSetup || frame.method == CredentialMethod.pin) ...[
          ExcludeSemantics(
            child: VaultLogoMetal(
              size: VaultLogoMetal.promptSize - 20 * progress,
            ),
          ),
          SizedBox(height: compact ? VaultSpace.xs : 28 - 16 * progress),
        ],
        CredentialTitle(_prompt, availableWidth: width),
        if (_detail case final detail?) ...[
          SizedBox(height: compact ? VaultSpace.xs : 10),
          Text(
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
  ];

  Widget _rules(BuildContext context) {
    final rules = _password.rules;
    final progress = KeyboardInsetScope.progressOf(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final rule in [
            (label: '8–64 characters', satisfied: rules.length),
            (
              label: 'English letters, numbers and symbols',
              satisfied: rules.letter && rules.digit && rules.symbol,
            ),
            (
              label: 'Both entries match',
              satisfied: _password.matches(_confirmation),
            ),
          ])
            Padding(
              padding: EdgeInsets.symmetric(vertical: 5 * (1 - progress)),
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

  Widget _passwordRegion(Widget child, {bool dismissOutside = false}) =>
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

  Widget _pinBody(BuildContext context, BoxConstraints bounds) {
    final width = math.min(520.0, math.max(0.0, bounds.maxWidth - 48));
    final widthSide = ((width - 48) / 3).clamp(44.0, 76.0);
    final bottom = math.max(MediaQuery.paddingOf(context).bottom, 16.0);
    final switchHeight = _pinSwitchHeight(context, width);
    final statusHeight = _pinStatusHeight(context, width);
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
            child: Center(
              child: SizedBox(width: width, child: _heading(context, width)),
            ),
          ),
        ),
        SliverLayoutBuilder(
          builder: (context, constraints) {
            // Like the native keypad, fit keys into the actual space left
            // after the rendered heading. Keep scrolling when even 44pt keys
            // and full-size guidance cannot fit at enlarged text or short height.
            final remaining = math.max(
              0.0,
              constraints.viewportMainAxisExtent -
                  constraints.precedingScrollExtent,
            );
            final heightSide =
                (remaining - bottom - switchHeight - statusHeight - 48 - 32) /
                4;
            final side = math.min(widthSide, math.max(44.0, heightSide));
            final keypadHeight = side * 4 + 48 + 32;
            final height = math.max(
              remaining,
              statusHeight + keypadHeight + switchHeight + bottom,
            );
            return SliverToBoxAdapter(
              child: SizedBox(
                height: height,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(24, 0, 24, bottom),
                  child: Center(
                    child: SizedBox(
                      width: width,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Shaker(
                                    key: _shake,
                                    child: VaultPinDots(
                                      length: _count,
                                      error:
                                          _visibleFeedback !=
                                          CredentialFeedback.none,
                                    ),
                                  ),
                                  const SizedBox(height: 12),
                                  _status(context),
                                ],
                              ),
                            ),
                          ),
                          Center(
                            child: SizedBox(
                              width: side * 3 + 48,
                              height: keypadHeight,
                              child: VaultPinKeypad(
                                onDigit: _digit,
                                onDelete: _delete,
                                enabled: _enabled,
                                canDelete: _enabled && _count > 0,
                                focusNode: _primaryFocus,
                              ),
                            ),
                          ),
                          ..._switches(context),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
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
        _visibleFeedback == CredentialFeedback.confirmationMismatch;
    final passwordError =
        !confirmationError && _visibleFeedback != CredentialFeedback.none;
    final progress = pin ? 0.0 : KeyboardInsetScope.progressOf(context);
    final body = pin
        ? LayoutBuilder(builder: _pinBody)
        : LayoutBuilder(
            builder: (context, bounds) => SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: bounds.maxHeight),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    24,
                    16,
                    24,
                    16 +
                        (frame.isSetup &&
                                MediaQuery.viewInsetsOf(context).bottom > 0
                            ? _passwordRevealTail
                            : 0),
                  ),
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 520),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(
                            key: _passwordHeading,
                            child: _heading(
                              context,
                              math.min(
                                520.0,
                                math.max(0.0, bounds.maxWidth - 48),
                              ),
                              compact: false,
                            ),
                          ),
                          SizedBox(
                            height: 28 - (frame.isSetup ? 20 : 4) * progress,
                          ),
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
                                            _confirmationFocus.requestFocus();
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
                            _RetiredPasswordField(
                              label: 'Password',
                              error: passwordError,
                            ),
                            if (frame.combinedPassword) ...[
                              const SizedBox(height: 10),
                              _RetiredPasswordField(
                                label: 'Enter it again',
                                semanticLabel: 'Confirm password',
                                error: confirmationError,
                              ),
                            ],
                          ],
                          if (confirmationError) ...[
                            const SizedBox(height: 8),
                            Semantics(
                              liveRegion: true,
                              child: Text(
                                _feedback!,
                                style: context.type.footnote.copyWith(
                                  color: context.colors.danger,
                                ),
                              ),
                            ),
                          ],
                          if (frame.combinedPassword) ...[
                            const SizedBox(height: 16),
                            SizedBox(
                              key: _passwordRules,
                              child: _rules(context),
                            ),
                          ],
                          if (!confirmationError && _feedback != null) ...[
                            const SizedBox(height: 16),
                            _status(context),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
    return Semantics(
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
          navigationControl: navigationControl,
          navigationAtEnd: trailingClose,
          body: body,
          bodyTopOverlap: !pin && frame.purpose == CredentialPurpose.unlock
              ? 43 * progress
              : 0,
          actions: pin
              ? const []
              : [
                  VaultButton(
                    identifier: VaultSemanticIds.credentialSubmit,
                    label: frame.purpose == CredentialPurpose.unlock
                        ? 'Unlock'
                        : 'Continue',
                    icon: _checking
                        ? TickerMode(
                            enabled: !MediaQuery.disableAnimationsOf(context),
                            child: const SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                        : null,
                    onPressed: _canSubmitPassword ? _submitPassword : null,
                  ),
                  ..._switches(context),
                ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _primaryFocus.removeListener(_schedulePasswordReveal);
    _confirmationFocus.removeListener(_schedulePasswordReveal);
    _unregister();
    try {
      _retire();
    } catch (_) {
      widget.controller.markInputCleanupUncertain();
    }
    _clock?.cancel();
    _elapsed.stop();
    _primaryFocus.dispose();
    _confirmationFocus.dispose();
    super.dispose();
  }
}

/// Submitted values and editing widgets have already been removed.
class _RetiredPasswordField extends StatelessWidget {
  const _RetiredPasswordField({
    required this.label,
    this.semanticLabel,
    this.error = false,
  });
  final String label;
  final String? semanticLabel;
  final bool error;

  @override
  Widget build(BuildContext context) {
    final progress = KeyboardInsetScope.progressOf(context);
    return Container(
      constraints: BoxConstraints(minHeight: 76 - 12 * progress),
      padding: EdgeInsets.fromLTRB(16, 10 - 2 * progress, 8, 7 - 5 * progress),
      decoration: ShapeDecoration(
        color: context.colors.surface,
        shadows: VaultShadows.raised(context.colors),
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(VaultRadius.row),
          side: BorderSide(
            color: error ? context.colors.danger : Colors.transparent,
            width: VaultStroke.outline,
          ),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              label: semanticLabel ?? label,
              enabled: false,
              excludeSemantics: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    style: context.type.footnote.copyWith(
                      color: context.colors.inkSecondary,
                    ),
                  ),
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: 4 - 3 * progress),
                    child: Text('\u200b', style: context.type.body),
                  ),
                ],
              ),
            ),
          ),
          Semantics(
            button: true,
            enabled: false,
            label: 'Show ${(semanticLabel ?? label).toLowerCase()}',
            excludeSemantics: true,
            child: SizedBox.square(
              dimension: 48,
              child: Icon(
                VaultIcons.eye,
                size: 22,
                color: context.colors.inkSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
