part of 'credential_route_form.dart';

extension _PasswordGeometry on _CredentialRouteFormState {
  double _passwordStatusHeight(BuildContext context, double width) {
    final key = (
      width,
      frame.method,
      frame.feedback,
      _delayCopy,
      context.type.footnote,
      Directionality.of(context),
      MediaQuery.textScalerOf(context),
    );
    final cached = _statusMeasurement;
    if (cached != null && cached.$1 == key) return cached.$2;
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
    _statusMeasurement = (key, height);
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
  CredentialHeadingFit _passwordFit(
    BuildContext context, {
    double? openHeight,
  }) {
    final size = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    final width = math.min(520.0, size.width - padding.horizontal - 48);
    double text(String value, TextStyle style, [double? available]) =>
        _publicTextHeight(context, value, style, available ?? width);
    final apple = Theme.of(context).platform == TargetPlatform.iOS;
    final switchHeight = _pinSwitchHeight(context, width - (apple ? 128 : 0));
    final hasSwitch = switchHeight > 0;
    final button = math.max(
      54.0,
      text(
            frame.purpose == CredentialPurpose.unlock ? 'Unlock' : 'Continue',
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
        (openHeight ?? size.height) -
        padding.top -
        52 -
        KeyboardInsetScope.shownInsetOf(context) -
        dock;
    final label = math.max(
      text('Password', context.type.footnote, width - 72),
      frame.combinedPassword
          ? text('Enter it again', context.type.footnote, width - 72)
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
        CredentialSigningKind.amount => 'To sign ${signing.display}',
        CredentialSigningKind.vote => 'To sign the vote',
        CredentialSigningKind.request => 'To sign this request',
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
        MediaQuery.textScalerOf(context).scale(16) > 24;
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
