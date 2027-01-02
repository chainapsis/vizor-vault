part of 'credential_route_form.dart';

extension _FormContent on _CredentialRouteFormState {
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
    return vault.name.isEmpty ? 'this vault' : vault.name;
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
    CredentialPurpose.unlock => _UnlockInstruction.text(
      frame.method == CredentialMethod.password,
    ),
    CredentialPurpose.delete => 'This removes $_vaultName from this phone.',
    CredentialPurpose.authorize => switch (frame.flow) {
      CredentialFlow.account => 'To show the account QR for $_vaultName.',
      CredentialFlow.networkSwitch => 'To turn on Testnet for $_vaultName.',
      _ => null,
    },
  };

  String? get _feedback => _feedbackFor(_visibleFeedback);

  String? _feedbackFor(CredentialFeedback feedback) {
    final password = frame.method == CredentialMethod.password;
    return switch (feedback) {
      CredentialFeedback.none => null,
      CredentialFeedback.biometricCancelled ||
      CredentialFeedback.faceIDUnavailable ||
      CredentialFeedback.touchIDUnavailable ||
      CredentialFeedback.biometricsUnavailable ||
      CredentialFeedback.biometricsLockedOut => null,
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

  Widget _heading(
    BuildContext context,
    double width, {
    double markOpacity = 1,
    double? gapProgress,
    double? logoProgress,
  }) {
    final progress =
        gapProgress ??
        (frame.method == CredentialMethod.pin ? _pinFit.gaps : _passwordGaps);
    final markSize =
        VaultLogoMetal.promptSize -
        20 *
            (logoProgress ??
                (frame.method == CredentialMethod.pin
                    ? _pinFit.logo
                    : _passwordLogo));
    Widget mark() => ExcludeSemantics(
      child: Opacity(
        opacity: markOpacity,
        child: VaultLogoMetal(key: widget.markKey, size: markSize),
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
          ConstrainedBox(
            constraints: BoxConstraints(
              minHeight:
                  frame.method == CredentialMethod.password && _builtIn != true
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
          key: _passwordTitle,
          child: CredentialTitle(
            _prompt,
            key: widget.titleKey,
            availableWidth: width,
          ),
        ),
        if (_detail case final detail?) ...[
          const SizedBox(height: 10),

          if (frame.purpose == CredentialPurpose.unlock)
            _unlockInstruction
          else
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

  List<Widget> _switches() => [
    for (final action in frame.actions)
      if (action == CredentialAction.switchToPassword ||
          action == CredentialAction.switchToPin)
        _methodSwitch(action),
  ];

  Widget _methodSwitch(CredentialAction action) {
    final label = _MethodSwitchLabel(
      toPin: action == CredentialAction.switchToPin,
      enabled: _enabled,
    );
    return _incoming(
      Pressable(
        key: _switcher,
        semanticLabel: label.label,
        onPressed: _enabled
            ? () => unawaited(widget.controller.perform(action))
            : null,
        child: label,
      ),
    );
  }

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

  Widget _pinHeading(BuildContext context, double width, double insetRatio) {
    final origin = widget.methodOrigin;
    if (origin == null) return _heading(context, width);

    // Reserve the complete overlap in the viewport. Only the heading changes
    // inside that space, leaving the keypad and switch at their resting rects.
    Widget heading(double ratio) {
      _pinFit = _lerpFit(_restingFit, origin.fit, ratio);
      final scroll = origin.scroll * ratio;
      return Padding(
        padding: EdgeInsets.only(
          top: origin.fit.overlap - _pinFit.overlap,
          bottom: 20 * _pinFit.logo + 16 * _pinFit.gaps + _pinFit.overlap,
        ),
        child: Transform.translate(
          offset: Offset(0, -scroll),
          child: _heading(context, width, markOpacity: 1 - scroll / 16),
        ),
      );
    }

    if (origin.position == 0) return heading(insetRatio);
    return AnimatedBuilder(
      animation: _keyboard.position,
      builder: (_, _) =>
          heading((_keyboard.position.value / origin.position).clamp(0.0, 1.0)),
    );
  }
}
