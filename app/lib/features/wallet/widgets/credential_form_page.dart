part of 'credential_route_form.dart';

extension _FormPage on _CredentialRouteFormState {
  Widget _form() {
    final pref = widget.controller.vaultKeyboard;
    if (frame.method != CredentialMethod.password || pref == null) {
      return _layout();
    }
    final preference = pref();
    return ListenableBuilder(
      listenable: preference,
      builder: (context, _) {
        // A later preference change must not replace a live editor.
        if (!preference.busy) _builtIn ??= preference.useVaultKeyboard;
        return _layout();
      },
    );
  }

  // Only a change to the live form (input, focus, preference, or challenge)
  // rebuilds the controls. Inset and panel frames reuse those same children.
  Widget _layout() {
    _remainingMs = widget.controller.remainingDelayMs;
    if (_concealmentGeneration != widget.controller.concealmentGeneration) {
      _concealmentGeneration = widget.controller.concealmentGeneration;
      _clearSubmittedCounts();
    }

    final pin = frame.method == CredentialMethod.pin;
    final dots = pin
        ? _incoming(
            Shaker(
              key: _shake,
              child: VaultPinDots(
                key: _dots,
                length: _checking ? _submittedPinCount : _count,
                error: _visibleFeedback != CredentialFeedback.none,
              ),
            ),
          )
        : null;
    final keypad = pin
        ? _incoming(
            VaultPinKeypad(
              key: _keypad,
              onDigit: _digit,
              onDelete: _delete,
              enabled: _enabled,
              settle: widget.settlePinKeypad,
              canDelete: _enabled && _count > 0,
              focusNode: _primaryFocus,
            ),
            keypad: true,
          )
        : null;
    final confirmationError =
        frame.combinedPassword &&
        (_visibleFeedback == CredentialFeedback.confirmationMismatch ||
            (_confirmation.length > 0 &&
                _confirmation.length >= _password.length &&
                !_password.matches(_confirmation)));
    final passwordError =
        !confirmationError && _visibleFeedback != CredentialFeedback.none;
    final fields = <Widget>[
      if (!pin) ...[
        if (_enabled) ...[
          _incoming(
            _passwordRegion(
              Shaker(
                key: confirmationError ? null : _shake,
                child: VaultSecretTextField(
                  key: _primaryField,
                  label: 'Password',
                  controller: _password,
                  useVaultKeyboard: _builtIn == true,
                  showKeyboardDismissAction: _builtIn != true,
                  identifier: VaultSemanticIds.credentialPasswordPrimary,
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
          ),
          if (frame.combinedPassword) ...[
            const SizedBox(height: 10),
            _incoming(
              _passwordRegion(
                Shaker(
                  key: confirmationError ? _shake : null,
                  child: VaultSecretTextField(
                    key: _confirmationField,
                    label: 'Enter it again',
                    semanticLabel: 'Confirm password',
                    controller: _confirmation,
                    useVaultKeyboard: _builtIn == true,
                    showKeyboardDismissAction: _builtIn != true,
                    identifier: VaultSemanticIds.credentialPasswordConfirmation,
                    enabled: _enabled,
                    error: confirmationError,
                    focusNode: _confirmationFocus,
                    onChanged: _passwordChanged,
                    onSubmitted: _submitPassword,
                  ),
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
              obscuredLength: _submittedConfirmationLength,
              semanticLabel: 'Confirm password',
              error: confirmationError,
            ),
          ],
        ],
      ],
    ];
    final nextField =
        _builtIn == true &&
        _enabled &&
        frame.combinedPassword &&
        _focusedPasswordField != _confirmationField &&
        _confirmation.isEmpty;
    final submit = pin
        ? null
        : _incoming(
            VaultButton(
              key: _submit,
              identifier: VaultSemanticIds.credentialSubmit,
              label: nextField
                  ? 'Next'
                  : _checking
                  ? frame.purpose == CredentialPurpose.unlock
                        ? 'Unlocking…'
                        : 'Checking…'
                  : frame.purpose == CredentialPurpose.unlock
                  ? 'Unlock'
                  : 'Continue',
              onPressed: nextField && _passwordReady(_password)
                  ? () {
                      if (_enabled) _confirmationFocus.requestFocus();
                    }
                  : _canSubmitPassword
                  ? _submitPassword
                  : null,
            ),
          );
    final switches = _switches();
    Widget page(BuildContext context) =>
        _buildPage(context, dots, keypad, fields, submit, switches);
    if (_builtIn != true) {
      return Builder(builder: (context) => _systemForm(context, page));
    }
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
        child: Builder(builder: page),
      ),
    );
  }

  Widget _systemForm(BuildContext context, WidgetBuilder page) {
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    final size = MediaQuery.sizeOf(context);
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
        _pairedViewportSize != size) {
      _pairedViewportInset = 0;
      _holdPairedViewport = false;
    }
    _pairedViewportSize = size;
    if (!paired) return _buildForm(context, page);
    if (_enabled &&
        focused &&
        !_holdPairedViewport &&
        progress >= .999 &&
        (inset - shown).abs() < .5) {
      _pairedViewportInset = math.max(_pairedViewportInset, inset);
    }
    final media = MediaQuery.of(context);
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
        child: Builder(builder: (context) => _buildForm(context, page)),
      ),
    );
  }

  Widget _buildForm(BuildContext context, WidgetBuilder page) {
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
        child: Builder(builder: page),
      );
    }
    return page(context);
  }

  Widget _buildPage(
    BuildContext context,
    Widget? dots,
    Widget? keypad,
    List<Widget> fields,
    Widget? submit,
    List<Widget> switches,
  ) {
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
    final back = frame.backAction;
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
    final progress = pin ? 0.0 : KeyboardInsetScope.progressOf(context);
    final source = widget.methodOrigin;
    final insetRatio = pin && source != null && source.inset > 0
        ? (MediaQuery.viewInsetsOf(context).bottom / source.inset).clamp(
            0.0,
            1.0,
          )
        : 0.0;
    double? dockRestingBottom;
    if (!pin) {
      final local = _builtIn == true && source != null && !_reduced
          ? VaultKeyboardLayout.fitOf(context)
          : null;
      if (local != null) {
        // The pane already ends above the system safe area. Match the PIN
        // switch at rest, then open the usual gap above the moving panel.
        final closed =
            Dock.restingBottomFor(this.context) -
            MediaQuery.viewPaddingOf(this.context).bottom;
        final open = Dock.restingBottomFor(context);
        dockRestingBottom = closed + (open - closed) * local.position;
      }
      if (!_methodFitSeeded && source != null && !_awaitingPreference) {
        _passwordFitMotion.reset();
        _methodFitSeeded = true;
        _passwordFitMotion.retain(
          source.fit,
          local == null ? source.inset : source.position,
        );
      }
      final endpoint = _passwordFit(context, openHeight: local?.height);
      _passwordEndpointGaps = endpoint.gaps;
      _passwordEndpointLogo = endpoint.logo;
      _passwordEndpointOverlap = endpoint.overlap;
      // Use the open editor height once. Interpolating a fit calculated from
      // the already shrinking editor would apply the keyboard travel twice.
      final target = local == null
          ? KeyboardInsetScope.targetInsetOf(context)
          : _wantsVaultKeyboard
          ? 1.0
          : 0.0;
      final fit = _builtIn == true && local == null
          ? endpoint
          : _passwordFitMotion.resolve(
              inset: local?.position ?? MediaQuery.viewInsetsOf(context).bottom,
              targetInset: target,
              initial: _restingFit,
              target: target > 0 ? endpoint : _restingFit,
            );
      _passwordGaps = fit.gaps;
      _passwordLogo = fit.logo;
      // Never let a scrolled local heading intersect the navigation control.
      _passwordOverlap = fit.overlap;
    }
    final body = pin
        ? LayoutBuilder(
            builder: (context, _) => CredentialPinLayout(
              heading: (context, width) =>
                  _pinHeading(context, width, insetRatio),
              dots: dots!,
              status: _status(context),
              keypad: keypad!,
              switches: switches,
              switchExtent: _pinSwitchHeight,
              statusExtent: _pinStatusHeight,
              unlock: frame.purpose == CredentialPurpose.unlock,
            ),
          )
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
                                ...fields,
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
      key: _pageKey,
      container: true,
      explicitChildNodes: true,
      identifier: VaultSemanticIds.screenCredential,
      child: PopScope<void>(
        canPop: false,
        child: StepScaffold(
          // The presenter moves the entire overlay, including its ground.
          allowEdgeBack: false,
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
          body: _awaitingPreference ? const SizedBox.shrink() : body,
          dockRestingBottom: dockRestingBottom,
          bodyTopOverlap: pin ? source?.fit.overlap ?? 0 : _passwordOverlap,
          actions: pin || _awaitingPreference
              ? const []
              : [submit!, ...switches],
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
}
