import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/pressable.dart';
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/copy/shell_copy.dart';
import '../native/connection_state_client.dart';
import '../../../core/l10n/vault_l10n.dart';
import '../../../core/l10n/layout_words.dart';

class AndroidConnectionFacts extends StatelessWidget {
  const AndroidConnectionFacts({
    super.key,
    required this.observation,
    required this.onOpenSettings,
    required this.checking,
  });
  final ConnectionObservation observation;
  final ValueChanged<ConnectionSettingsTarget> onOpenSettings;
  final bool checking;

  @override
  Widget build(BuildContext context) {
    final facts = [
      (
        ScreenCopy.homeTurnOnAirplaneMode,
        observation.airplaneMode,
        true,
        ConnectionSettingsTarget.airplane,
      ),
      (
        ScreenCopy.turnOffWifi,
        observation.wifi,
        false,
        ConnectionSettingsTarget.wifi,
      ),
      (
        ScreenCopy.turnOffBluetooth,
        observation.bluetooth,
        false,
        ConnectionSettingsTarget.bluetooth,
      ),
      (
        ScreenCopy.homeTurnOffLocationServices,
        observation.locationServices,
        false,
        ConnectionSettingsTarget.location,
      ),
    ];
    String value(ConnectionSetting state) => switch (state) {
      ConnectionSetting.on => ShellCopy.on,
      ConnectionSetting.off => ShellCopy.off,
      ConnectionSetting.unknown => ShellCopy.checkManually,
    };
    final style = context.type.callout;
    final valueStyle = style.copyWith(fontWeight: FontWeight.w500);
    Size textSize(
      String text,
      TextStyle style, [
      double width = double.infinity,
    ]) {
      final painter = TextPainter(
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        text: TextSpan(text: text, style: style),
      )..layout(maxWidth: math.max(1, width));
      final size = painter.size;
      painter.dispose();
      return size;
    }

    return LayoutBuilder(
      builder: (context, bounds) {
        // Reserve the chevron column for every row, including observed-safe facts.
        final available = math.max(1.0, bounds.maxWidth - 24 - 26 - 8 - 20);
        var naturalValue = 0.0, longestValue = 0.0, longestLabel = 0.0;
        for (final fact in facts) {
          naturalValue = math.max(
            naturalValue,
            textSize(value(fact.$2), valueStyle).width,
          );
          for (final word in layoutWords(value(fact.$2))) {
            longestValue = math.max(
              longestValue,
              textSize(word, valueStyle).width,
            );
          }
          for (final word in layoutWords(fact.$1)) {
            longestLabel = math.max(longestLabel, textSize(word, style).width);
          }
        }
        final stacked = longestLabel + longestValue + 8 > available;
        final valueWidth = math.min(
          140.0,
          math.max(longestValue, math.min(naturalValue, available * .4)),
        );
        final labelWidth = stacked
            ? available
            : math.max(1.0, available - valueWidth);
        var labelHeight = 0.0, valueHeight = 0.0;
        for (final fact in facts) {
          labelHeight = math.max(
            labelHeight,
            textSize(fact.$1, style, labelWidth).height,
          );
          valueHeight = math.max(
            valueHeight,
            textSize(
              value(fact.$2),
              valueStyle,
              stacked ? available : valueWidth,
            ).height,
          );
        }
        final height = math.max(
          44.0,
          16.0 +
              (stacked
                  ? labelHeight + 6 + valueHeight
                  : math.max(labelHeight, valueHeight)),
        );
        return GroupCard(
          dividerIndent: 16,
          children: [
            for (final fact in facts)
              Builder(
                builder: (context) {
                  final unknown = fact.$2 == ConnectionSetting.unknown;
                  final ok =
                      fact.$2 ==
                      (fact.$3 ? ConnectionSetting.on : ConnectionSetting.off);
                  final actionable = !ok;
                  final ink = unknown
                      ? context.colors.inkSecondary
                      : ok
                      ? context.colors.ok
                      : context.colors.warnInk;
                  final id = 'vault.connection.setting.${fact.$4.name}';
                  Widget content() => SizedBox(
                    height: height,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      child: Row(
                        children: [
                          SizedBox.square(
                            dimension: 18,
                            child: unknown
                                ? Center(
                                    child: Text(
                                      '—',
                                      style: style.copyWith(color: ink),
                                    ),
                                  )
                                : VaultIcon(
                                    ok ? VaultGlyph.check : VaultGlyph.warning,
                                    size: 18,
                                    color: ink,
                                  ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: stacked
                                ? Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Text(
                                        fact.$1,
                                        style: style.copyWith(
                                          color: context.colors.ink,
                                        ),
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        value(fact.$2),
                                        textAlign: TextAlign.end,
                                        style: valueStyle.copyWith(color: ink),
                                      ),
                                    ],
                                  )
                                : Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          fact.$1,
                                          style: style.copyWith(
                                            color: context.colors.ink,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      SizedBox(
                                        width: valueWidth,
                                        child: Text(
                                          value(fact.$2),
                                          textAlign: TextAlign.end,
                                          style: valueStyle.copyWith(
                                            color: ink,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                          ),
                          const SizedBox(width: 4),
                          SizedBox(
                            width: 16,
                            child: actionable
                                ? Icon(
                                    VaultIcons.chevronRight,
                                    size: 16,
                                    color: ink,
                                  )
                                : null,
                          ),
                        ],
                      ),
                    ),
                  );
                  if (!actionable) {
                    return Semantics(
                      key: ValueKey(id),
                      identifier: id,
                      label: l10n.labelValue(fact.$1, value(fact.$2)),
                      excludeSemantics: true,
                      child: content(),
                    );
                  }
                  return Pressable(
                    identifier: id,
                    semanticLabel: l10n.opensSettings(fact.$1, value(fact.$2)),
                    scale: 1,
                    onPressed: checking ? null : () => onOpenSettings(fact.$4),
                    builder: (context, pressed) => ColoredBox(
                      color: pressed
                          ? context.colors.surfaceSunken
                          : Colors.transparent,
                      child: content(),
                    ),
                  );
                },
              ),
          ],
        );
      },
    );
  }
}
