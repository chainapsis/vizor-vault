part of 'settings_screen.dart';

class _ThemeChoices extends StatefulWidget {
  const _ThemeChoices({required this.preference, required this.onSelected});
  final AppAppearanceController preference;
  final VoidCallback onSelected;

  @override
  State<_ThemeChoices> createState() => _ThemeChoicesState();
}

class _ThemeChoicesState extends State<_ThemeChoices> {
  final _focus = {for (final mode in AppAppearance.values) mode: FocusNode()};

  @override
  void initState() {
    super.initState();
    if (!widget.preference.ready && !widget.preference.busy) {
      unawaited(widget.preference.load());
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _focus[widget.preference.selection ?? AppAppearance.system]!
            .requestFocus();
      }
    });
  }

  @override
  void dispose() {
    for (final node in _focus.values) {
      node.dispose();
    }
    super.dispose();
  }

  KeyEventResult _key(AppAppearance mode, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final step = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowDown || LogicalKeyboardKey.arrowRight => 1,
      LogicalKeyboardKey.arrowUp || LogicalKeyboardKey.arrowLeft => -1,
      _ => 0,
    };
    if (step == 0) return KeyEventResult.ignored;
    if (!widget.preference.busy && widget.preference.ready) {
      final next = AppAppearance
          .values[(mode.index + step) % AppAppearance.values.length];
      _focus[next]!.requestFocus();
      unawaited(widget.preference.set(next));
    }
    return KeyEventResult.handled;
  }

  Future<void> _select(AppAppearance mode) async {
    final confirmed = await widget.preference.set(mode);
    if (mounted && confirmed) widget.onSelected();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.preference,
    builder: (context, _) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Applies to this app on this device.',
          style: context.type.callout.copyWith(
            color: context.colors.inkSecondary,
          ),
        ),
        const SizedBox(height: VaultSheetTokens.titleGap),
        _Section(
          children: [
            for (final mode in AppAppearance.values)
              MergeSemantics(
                child: Semantics(
                  checked: widget.preference.selection == mode,
                  inMutuallyExclusiveGroup: true,
                  child: Focus(
                    canRequestFocus: false,
                    onKeyEvent: (_, event) => _key(mode, event),
                    child: _Row(
                      focusNode: _focus[mode],
                      keepFocusWhenDisabled: true,
                      title: mode.label,
                      value: widget.preference.selection == mode
                          ? 'Selected'
                          : null,
                      identifier: 'vault.settings.theme.${mode.name}',
                      chevron: false,
                      onPressed:
                          widget.preference.busy || !widget.preference.ready
                          ? null
                          : () => unawaited(_select(mode)),
                    ),
                  ),
                ),
              ),
          ],
        ),
        if (widget.preference.failure != null) ...[
          const SizedBox(height: VaultSheetTokens.titleGap),
          _PreferenceNotice(
            text: widget.preference.failure == AppAppearanceFailure.read
                ? 'This setting could not be checked. Try again.'
                : 'Couldn’t confirm the change. Check the setting again.',
          ),
          VaultButton(
            label: ShellCopy.checkSettingAgain,
            onPressed: widget.preference.busy
                ? null
                : () => unawaited(widget.preference.load()),
          ),
        ],
      ],
    ),
  );
}
