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
            builder: (context, _) => _option(stackControl: vertical),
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
            constraints: const BoxConstraints(minHeight: 56),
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

  Widget _option({required bool stackControl}) {
    final pin = widget.controller.pinShuffle;
    final keyboard = widget.controller.passwordKeyboard;
    final title = _password
        ? PasswordKeyboardPreference.title
        : PinShuffleCopy.title;
    final icon = _password ? VaultIcons.keyboard : VaultIcons.shuffle;
    final id = _password
        ? VaultSemanticIds.settingsPasswordKeyboard
        : VaultSemanticIds.settingsPinShuffle;
    final busy = _password ? keyboard.busy : pin.busy;
    final enabled = widget.active && !busy;
    final value = _password
        ? keyboard.enabled
        : !pin.ready || pin.error == PinShuffleCopy.readError
        ? null
        : pin.confirmed;
    if (value == null) {
      final last = _password ? null : pin.confirmed;
      return _Row(
        title: title,
        icon: icon,
        identifier: id,
        value: busy
            ? ShellCopy.loading
            : last == null
            ? ShellCopy.couldnTLoadTapToRetry
            : "Last confirmed: ${last ? 'On' : 'Off'}. Tap to retry.",
        onPressed: enabled ? (_password ? keyboard.load : pin.load) : null,
      );
    }
    return _BoolRow(
      stackControl: stackControl,
      icon: icon,
      title: title,
      identifier: id,
      detail: _password
          ? keyboard.saveFailed
                ? 'Couldn’t save the setting. Try again.'
                : PasswordKeyboardPreference.detail
          : pin.error ?? PinShuffleCopy.detail,
      value: value,
      available: true,
      changing: busy,
      onChanged: enabled ? (_password ? keyboard.set : pin.set) : null,
    );
  }
}
