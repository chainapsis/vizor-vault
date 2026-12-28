part of 'settings_screen.dart';

/// Device-wide PIN keypad options shown inside Unlock method.
class _UnlockInputOptions extends StatelessWidget {
  const _UnlockInputOptions({required this.controller, required this.active});

  final AppController controller;
  final bool active;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => _Section(
      label: 'On this device',
      children: [
        ListenableBuilder(
          listenable: controller.pinShuffle,
          builder: (context, _) => _option(context, constraints.maxWidth),
        ),
      ],
    ),
  );

  Widget _option(BuildContext context, double width) {
    final pin = controller.pinShuffle;
    final confirmed = pin.confirmed;
    final value = confirmed ?? true;
    final busy = pin.busy;
    final reading = pin.reading;
    final failed =
        confirmed != null && !reading && pin.error == PinShuffleCopy.saveError;
    final unknown = confirmed == null && !reading;
    final String detail;
    if (reading) {
      detail = 'Checking setting…';
    } else if (unknown) {
      detail = 'Couldn’t confirm. Shuffling for now.';
    } else if (failed) {
      detail = value
          ? 'Couldn’t turn off PIN shuffle.'
          : 'Couldn’t turn on PIN shuffle.';
    } else {
      detail = 'Shuffle digits for each PIN entry in all vaults.';
    }
    final colors = context.colors;
    final style = context.type.callout;
    final titleStyle = style.copyWith(fontWeight: FontWeight.w500);
    final label = ExcludeSemantics(
      child: Text(PinShuffleCopy.title, style: titleStyle),
    );
    final control = Semantics(
      identifier: VaultSemanticIds.settingsPinShuffle,
      label: PinShuffleCopy.title,
      child: VaultSettingsToggle(
        value: value,
        available: true,
        changing: busy,
        onChanged: !active || busy
            ? null
            : (next) {
                Haptics.toggle();
                unawaited(pin.set(next));
              },
      ),
    );
    const indent = 40.0;
    final text = TextPainter(
      text: TextSpan(text: PinShuffleCopy.title, style: titleStyle),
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
              SizedBox(
                width: 26,
                child: Icon(VaultIcons.shuffle, size: 24, color: colors.ink),
              ),
              const SizedBox(width: 14),
              Expanded(child: label),
              if (!stack) ...[const SizedBox(width: 8), control],
            ],
          ),
          if (stack)
            Align(alignment: AlignmentDirectional.centerEnd, child: control),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsetsDirectional.only(start: indent),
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
              padding: const EdgeInsetsDirectional.only(start: indent),
              child: Pressable(
                scale: 1,
                semanticLabel: 'Check again',
                onPressed: !active || busy
                    ? null
                    : () => unawaited(pin.checkAgain()),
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
