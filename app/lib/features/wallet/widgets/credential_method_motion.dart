part of 'credential_route_form.dart';

/// Only public geometry crosses the input retirement boundary. Never keep an
/// old form, painted layer, controller, validation result or obscured length.
final class CredentialMethodShape {
  const CredentialMethodShape(
    this.fit,
    this.inset,
    this.position,
    this.scroll, {
    required this.instruction,
    required this.input,
    required this.keypad,
    required this.submit,
    required this.switcher,
  });

  final CredentialHeadingFit fit;
  final double inset, position, scroll;
  final Rect? instruction, input, keypad, submit, switcher;
}

class _MethodMotion {
  _MethodMotion(TickerProvider vsync, {required this.toPin})
    : clock = AnimationController(
        vsync: vsync,
        duration: const Duration(milliseconds: 272),
      )..forward();

  final AnimationController clock;
  final bool toPin;
  late final _enter = clock.drive(
    CurveTween(curve: const Interval(.12, 1, curve: Curves.easeOutCubic)),
  );
  late final _rise = clock.drive(CurveTween(curve: Curves.easeOutCubic));
  late final _exit = ReverseAnimation(
    clock.drive(
      CurveTween(curve: const Interval(0, .45, curve: Curves.easeIn)),
    ),
  );
  late final _drop = ReverseAnimation(
    clock.drive(
      CurveTween(curve: const Interval(0, .55, curve: Curves.easeIn)),
    ),
  );

  void finish() {
    if (clock.isAnimating) clock.value = 1;
  }

  Widget move(Widget child, {bool keypad = false, bool outgoing = false}) {
    final opacity = outgoing
        ? (keypad ? _drop : _exit)
        : (keypad ? _rise : _enter);
    final direction = toPin ? -1.0 : 1.0;
    final travel = keypad
        ? const Offset(0, 32)
        : Offset(direction * (outgoing ? -36 : 36), 0);
    return FadeTransition(
      opacity: opacity,
      alwaysIncludeSemantics: !outgoing,
      child: AnimatedBuilder(
        animation: opacity,
        child: child,
        builder: (_, child) => Transform.translate(
          offset: travel * (1 - opacity.value),
          child: child,
        ),
      ),
    );
  }

  Widget ghost(CredentialMethodShape origin) {
    Widget place(Rect rect, Widget child, {bool keypad = false}) =>
        Positioned.fromRect(
          rect: rect,
          child: move(child, outgoing: true, keypad: keypad),
        );

    final visibility = toPin ? _exit : _drop;
    return AnimatedBuilder(
      animation: visibility,
      builder: (_, child) =>
          visibility.value == 0 ? const SizedBox.shrink() : child!,
      child: IgnorePointer(
        key: const ValueKey('credential-method-ghost'),
        child: ExcludeSemantics(
          child: ExcludeFocus(
            child: Material(
              type: MaterialType.transparency,
              child: Stack(
                children: [
                  if (origin.instruction case final rect?)
                    place(rect, _UnlockInstruction(password: toPin)),
                  if (origin.input case final rect?)
                    place(
                      rect,
                      toPin
                          ? const VaultRetiredSecretField(label: 'Password')
                          : const VaultPinDots(length: 0),
                    ),
                  if (origin.keypad case final rect?)
                    place(rect, const VaultPinKeypadGhost(), keypad: true),
                  if (origin.submit case final rect?)
                    place(
                      rect,
                      const VaultButton(label: 'Unlock', onPressed: null),
                    ),
                  if (origin.switcher case final rect?)
                    place(
                      rect,
                      _MethodSwitchLabel(toPin: toPin, enabled: true),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _UnlockInstruction extends StatelessWidget {
  const _UnlockInstruction({super.key, required this.password});
  final bool password;

  static String text(bool password) =>
      password ? "Enter a vault's password" : "Enter a vault's PIN";

  @override
  Widget build(BuildContext context) => Text(
    text(password),
    textAlign: TextAlign.center,
    style: context.type.body.copyWith(color: context.colors.inkSecondary),
  );
}

class _MethodSwitchLabel extends StatelessWidget {
  const _MethodSwitchLabel({required this.toPin, required this.enabled});
  final bool toPin, enabled;
  String get label => toPin ? 'Use a 6-digit PIN' : 'Use a password';

  @override
  Widget build(BuildContext context) {
    final color = enabled ? context.colors.ink : context.colors.inkTertiary;
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 96, minHeight: 44),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                toPin ? VaultIcons.pin : VaultIcons.password,
                size: 16,
                color: color,
              ),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  style: context.type.caption.copyWith(
                    fontSize: 14,
                    height: 16 / 14,
                    fontWeight: FontWeight.w500,
                    color: color,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
