part of 'settings_screen.dart';

String _autoLockLabel(AutoLockDelay delay) => switch (delay) {
  AutoLockDelay.immediately => l10n.immediately,
  AutoLockDelay.thirtySeconds => l10n.after30Seconds,
  AutoLockDelay.oneMinute => l10n.after1Minute,
};

class _AutoLockSettings extends StatefulWidget {
  const _AutoLockSettings({required this.controller});
  final AppController controller;

  @override
  State<_AutoLockSettings> createState() => _AutoLockSettingsState();
}

class _AutoLockSettingsState extends State<_AutoLockSettings> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(widget.controller.autoLock.load());
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final preference = widget.controller.autoLock;
      final enabled =
          widget.controller.isActive &&
          !widget.controller.busy &&
          !preference.busy;
      final page = StepScaffold(
        title: l10n.autoLock,
        backFenced: preference.changing,
        onBack: () {
          if (!preference.changing) Navigator.of(context).pop();
        },
        content: [
          Text(l10n.chooseWhenThisVaultLocksAfter, style: context.type.body),
          const SizedBox(height: 20),
          _Section(
            children: [
              for (final delay in AutoLockDelay.values)
                MergeSemantics(
                  child: Semantics(
                    checked: preference.delay == delay,
                    inMutuallyExclusiveGroup: true,
                    child: _Row(
                      title: _autoLockLabel(delay),
                      identifier: 'vault.settings.auto_lock.${delay.name}',
                      value: preference.delay == delay ? l10n.selected : null,
                      chevron: false,
                      onPressed: enabled
                          ? () =>
                                unawaited(widget.controller.setAutoLock(delay))
                          : null,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 20),
          Text(
            l10n.lockingThisPhoneAlwaysLocksVizor,
            style: context.type.callout.copyWith(
              color: context.colors.inkSecondary,
            ),
          ),
          if (preference.failure case final failure?) ...[
            const SizedBox(height: 20),
            _PreferenceNotice(
              text: failure == AutoLockSettingFailure.read
                  ? l10n.couldntReadAutoLockCheckThe
                  : l10n.couldntConfirmTheChangeCheckThe,
            ),
            VaultButton(
              label: ShellCopy.checkSettingAgain,
              onPressed: enabled ? () => unawaited(preference.load()) : null,
            ),
          ],
        ],
      );
      return VaultTaskFrame(
        backgroundColor: context.colors.canvas,
        // Keep the title bar and a scrollable delay option in a clear pane.
        minimum: VaultTaskMinimum.withoutDock(context, 60),
        child: page,
      );
    },
  );
}
