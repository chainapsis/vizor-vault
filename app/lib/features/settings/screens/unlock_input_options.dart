part of 'settings_screen.dart';

/// The selection belongs to this page only. It never chooses a credential for
/// the change flow, which always uses the vault's enrolled method.
class _UnlockInputOptions extends StatefulWidget {
  const _UnlockInputOptions({
    required this.controller,
    required this.initialPassword,
    required this.active,
  });

  final AppController controller;
  final bool initialPassword;
  final bool active;

  @override
  State<_UnlockInputOptions> createState() => _UnlockInputOptionsState();
}

class _UnlockInputOptionsState extends State<_UnlockInputOptions> {
  late bool _password = widget.initialPassword;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      // Fit the longer label plus padding, radio and gap in either half.
      final label = TextPainter(
        text: TextSpan(
          text: 'Password',
          style: context.type.body.copyWith(fontWeight: FontWeight.w500),
        ),
        textScaler: MediaQuery.textScalerOf(context),
        textDirection: Directionality.of(context),
      )..layout();
      final vertical = label.width + 32 + 22 + 10 > constraints.maxWidth / 2;
      label.dispose();
      return _Section(
        label: 'On this device',
        children: [
          Flex(
            direction: vertical ? Axis.vertical : Axis.horizontal,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final password in [false, true])
                if (vertical)
                  _choice(context, password)
                else
                  Expanded(child: _choice(context, password)),
            ],
          ),
          ListenableBuilder(
            listenable: _password
                ? widget.controller.passwordKeyboard
                : widget.controller.pinShuffle,
            builder: (context, _) =>
                _option(context, constraints.maxWidth, showIcon: !vertical),
          ),
        ],
      );
    },
  );

  Widget _choice(BuildContext context, bool password) {
    final selected = _password == password;
    final label = password ? 'Password' : 'PIN';
    final colors = context.colors;
    return MergeSemantics(
      child: Semantics(
        inMutuallyExclusiveGroup: true,
        child: Pressable(
          identifier: password
              ? VaultSemanticIds.settingsInputPassword
              : VaultSemanticIds.settingsInputPin,
          semanticLabel: '$label input options',
          checked: selected,
          onPressed: widget.active
              ? () {
                  if (selected) return;
                  Haptics.pick();
                  setState(() => _password = password);
                }
              : null,
          scale: 1,
          builder: (context, pressed) => Container(
            color: pressed ? colors.surfaceSunken : colors.surface,
            constraints: const BoxConstraints(minHeight: 60),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(
              children: [
                Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: selected ? colors.ink : colors.inkTertiary,
                      width: selected ? 7 : 1.5,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    label,
                    style: context.type.body.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _option(BuildContext context, double width, {required bool showIcon}) {
    final pin = widget.controller.pinShuffle;
    final keyboard = widget.controller.passwordKeyboard;
    final title = _password
        ? PasswordKeyboardPreference.title
        : PinShuffleCopy.title;
    final id = _password
        ? VaultSemanticIds.settingsPasswordKeyboard
        : VaultSemanticIds.settingsPinShuffle;
    final confirmed = _password ? keyboard.enabled : pin.confirmed;
    final value = confirmed ?? true;
    final busy = _password ? keyboard.busy : pin.busy;
    final reading = _password ? keyboard.reading : pin.reading;
    final failed =
        confirmed != null &&
        !reading &&
        (_password
            ? keyboard.saveFailed
            : pin.error == PinShuffleCopy.saveError);
    final unknown = confirmed == null && !reading;
    final String detail;
    if (reading) {
      detail = 'Checking setting…';
    } else if (unknown) {
      detail = _password
          ? 'Couldn’t confirm. Using Vault for now.'
          : 'Couldn’t confirm. Shuffling for now.';
    } else if (failed) {
      final option = _password ? 'the Vault keyboard' : 'PIN shuffle';
      detail = value
          ? 'Couldn’t turn off $option.'
          : 'Couldn’t turn on $option.';
    } else {
      detail = _password
          ? PasswordKeyboardPreference.detail
          : 'Shuffle digits for each PIN entry in all vaults.';
    }
    final colors = context.colors;
    final style = context.type.callout;
    final titleStyle = style.copyWith(fontWeight: FontWeight.w500);
    final label = ExcludeSemantics(child: Text(title, style: titleStyle));
    final control = Semantics(
      identifier: id,
      label: title,
      child: VaultSettingsToggle(
        value: value,
        available: true,
        changing: busy,
        onChanged: !widget.active || busy
            ? null
            : (next) {
                Haptics.toggle();
                if (_password) {
                  unawaited(keyboard.set(next));
                } else {
                  unawaited(pin.set(next));
                }
              },
      ),
    );
    // Keep the title to two lines beside the switch, or give it the full width.
    final indent = showIcon ? 40.0 : 0.0;
    final text = TextPainter(
      text: TextSpan(text: title, style: titleStyle),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 2,
    )..layout(maxWidth: (width - 34 - indent - 68).clamp(0.0, double.infinity));
    final stack = text.didExceedMaxLines;
    text.dispose();
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(18, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (showIcon) ...[
                SizedBox(
                  width: 26,
                  child: Icon(
                    _password ? VaultIcons.keyboard : VaultIcons.shuffle,
                    size: 24,
                    color: colors.ink,
                  ),
                ),
                const SizedBox(width: 14),
              ],
              Expanded(child: label),
              if (!stack) ...[const SizedBox(width: 8), control],
            ],
          ),
          if (stack)
            Align(alignment: AlignmentDirectional.centerEnd, child: control),
          const SizedBox(height: 4),
          Padding(
            padding: EdgeInsetsDirectional.only(start: indent),
            child: Semantics(
              container: true,
              liveRegion: reading || unknown || failed,
              child: Text(
                detail,
                style: style.copyWith(
                  color: failed ? colors.dangerGlint : colors.inkSecondary,
                ),
              ),
            ),
          ),
          if (unknown)
            Padding(
              padding: EdgeInsetsDirectional.only(start: indent),
              child: Pressable(
                scale: 1,
                semanticLabel: 'Check again',
                onPressed: !widget.active || busy
                    ? null
                    : () {
                        if (_password) {
                          unawaited(keyboard.load());
                        } else {
                          unawaited(pin.checkAgain());
                        }
                      },
                builder: (context, pressed) => Container(
                  constraints: const BoxConstraints(minHeight: 48),
                  padding: const EdgeInsets.only(top: 10, bottom: 6),
                  child: Center(
                    widthFactor: 1,
                    heightFactor: 1,
                    child: Text(
                      'Check again',
                      style: style.copyWith(
                        color: pressed ? colors.inkSecondary : colors.ink,
                        fontWeight: FontWeight.w600,
                        decoration: TextDecoration.underline,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
