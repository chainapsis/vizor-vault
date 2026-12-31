part of 'settings_screen.dart';

String _autoLockLabel(AutoLockDelay delay) => switch (delay) {
  AutoLockDelay.immediately => 'Immediately',
  AutoLockDelay.thirtySeconds => 'After 30 seconds',
  AutoLockDelay.oneMinute => 'After 1 minute',
};

class _AutoLockSettingsSheet extends StatelessWidget {
  const _AutoLockSettingsSheet({
    required this.controller,
    required this.onSelected,
  });
  final AppController controller;
  final VoidCallback onSelected;

  Future<void> _select(AutoLockDelay delay) async {
    await controller.setAutoLock(delay);
    final preference = controller.autoLock;
    if (!preference.busy &&
        preference.failure == null &&
        preference.delay == delay) {
      onSelected();
    }
  }

  @override
  Widget build(BuildContext context) {
    final preference = controller.autoLock;
    final enabled = controller.isActive && !controller.busy && !preference.busy;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Choose when this vault locks after you leave the app.',
          style: context.type.callout.copyWith(
            color: context.colors.inkSecondary,
          ),
        ),
        const SizedBox(height: VaultSheetTokens.titleGap),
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
                    onPressed: enabled ? () => unawaited(_select(delay)) : null,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: VaultSheetTokens.titleGap),
        Text(
          'Locking this phone always locks Vizor Vault immediately. Secret input clears as soon as you leave the app.',
          style: context.type.callout.copyWith(
            color: context.colors.inkSecondary,
          ),
        ),
        if (preference.failure case final failure?) ...[
          const SizedBox(height: VaultSheetTokens.titleGap),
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
  }
}
