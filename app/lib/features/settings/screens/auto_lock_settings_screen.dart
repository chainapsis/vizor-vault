part of 'settings_screen.dart';

String _autoLockLabel(AutoLockDelay delay) => switch (delay) {
  AutoLockDelay.immediately => 'Immediately',
  AutoLockDelay.thirtySeconds => 'After 30 seconds',
  AutoLockDelay.oneMinute => 'After 1 minute',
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
        title: 'Auto-lock',
        backFenced: preference.changing,
        onBack: () {
          if (!preference.changing) Navigator.of(context).pop();
        },
        content: [
          Text(
            'Choose when this vault locks after you leave the app.',
            style: context.type.body,
          ),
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
                      value: preference.delay == delay ? 'Selected' : null,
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
            'Locking this phone always locks Vizor Vault immediately. Secret input clears as soon as you leave the app.',
            style: context.type.callout.copyWith(
              color: context.colors.inkSecondary,
            ),
          ),
          if (preference.failure case final failure?) ...[
            const SizedBox(height: 20),
            _PreferenceNotice(
              text: failure == AutoLockSettingFailure.read
                  ? 'Couldn’t read Auto-lock. Check the setting again.'
                  : 'Couldn’t confirm the change. Check the setting again.',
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
