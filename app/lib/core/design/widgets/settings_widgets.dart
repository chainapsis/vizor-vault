// Adapted from Nikita’s Vault UI: lib/features/settings/settings_widgets.dart.
// Source SHA-256: f44472126e65866bfe55f55e20ef1152b63c7aa4104c1106590569a8d1ecfc99.
import 'package:material_ui/material_ui.dart';

import '../haptics.dart';
import '../theme/design_tokens.dart';
import '../theme/theme.dart';
import '../theme/tokens.dart';
import '../theme/vault_icons.dart';
import 'pressable.dart';
import '../motion/swap.dart';

/// What a row's symbol and title say about it: nothing special, needs care
/// (experimental), or can't be undone.
enum RowTone { normal, warn, danger }

/// Space between a card's edge and its rows' content. Hairlines between rows
/// are inset by the same amount on both sides.
const double _inset = 18;
const double _rowHeight = 60;

/// A raised white card of rows on the grouped page, with an optional label
/// above and a line of explanation below.
class SettingsSection extends StatelessWidget {
  const SettingsSection({
    super.key,
    this.label,
    required this.children,
    this.footer,
  });

  final String? label;
  final List<Widget> children;
  final String? footer;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final shape = RoundedSuperellipseBorder(
      borderRadius: BorderRadius.circular(VaultRadius.card),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (label != null)
          Padding(
            padding: const EdgeInsets.only(left: 6, bottom: 10),
            child: Text(
              label!,
              style: t.callout.copyWith(color: c.inkSecondary),
            ),
          ),
        DecoratedBox(
          decoration: ShapeDecoration(
            color: c.surface,
            shape: shape,
            shadows: VaultShadows.raised(c),
          ),
          child: ClipRSuperellipse(
            borderRadius: BorderRadius.circular(VaultRadius.card),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (i, child) in children.indexed) ...[
                  if (i > 0)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: _inset),
                      child: Container(height: 0.5, color: c.hairline),
                    ),
                  child,
                ],
              ],
            ),
          ),
        ),
        if (footer != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 10, 6, 0),
            child: Text(
              footer!,
              style: t.callout.copyWith(color: c.inkSecondary),
            ),
          ),
      ],
    );
  }
}

/// A row's symbol: plain, in ink, no tile behind it.
class _RowIcon extends StatelessWidget {
  const _RowIcon(this.icon, {this.tone = RowTone.normal});

  final IconData icon;
  final RowTone tone;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final color = switch (tone) {
      RowTone.normal => c.ink,
      RowTone.warn => c.warnInk,
      RowTone.danger => c.danger,
    };
    return SizedBox(width: 26, child: Icon(icon, size: 24, color: color));
  }
}

/// The title and the grey line under it. A changing line swaps in place.
class _RowText extends StatelessWidget {
  const _RowText({
    required this.title,
    this.titleStyle,
    this.titleColor,
    this.detail,
    this.detailColor,
  });

  final String title;
  final TextStyle? titleStyle;
  final Color? titleColor;
  final String? detail;
  final Color? detailColor;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          style: (titleStyle ?? t.body.copyWith(fontWeight: FontWeight.w500))
              .copyWith(color: titleColor ?? c.ink),
        ),
        if (detail != null) ...[
          const SizedBox(height: 1),
          Swap(
            alignment: AlignmentDirectional.centerStart,
            child: Text(
              detail!,
              key: ValueKey('$detail$detailColor'),
              style: t.callout.copyWith(color: detailColor ?? c.inkSecondary),
            ),
          ),
        ],
      ],
    );
  }
}

/// One row of a settings card: a symbol, a title, the current value on the
/// right, and a chevron when it opens another screen. Pressing tints the
/// whole row; the row never shrinks inside its card.
///
/// With no [onTap] the row is static (a log entry). With [enabled] false it
/// is dimmed and ignores taps.
class SettingsRow extends StatelessWidget {
  const SettingsRow({
    super.key,
    required this.title,
    this.icon,
    this.leading,
    this.titleStyle,
    this.detail,
    this.detailColor,
    this.value,
    this.valueColor,
    this.onTap,
    this.chevron = true,
    this.enabled = true,
    this.tone = RowTone.normal,
  });

  final String title;
  final IconData? icon;

  /// Replaces the symbol (the vault's picture).
  final Widget? leading;
  final TextStyle? titleStyle;

  /// A grey line under the title (a log entry's time, the profile's hint).
  final String? detail;
  final Color? detailColor;

  /// The setting's current value, shown before the chevron. Kept to a word
  /// or two; it swaps in place when it changes.
  final String? value;
  final Color? valueColor;
  final VoidCallback? onTap;
  final bool chevron;
  final bool enabled;
  final RowTone tone;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final lead = leading ?? (icon == null ? null : _RowIcon(icon!, tone: tone));
    final interactive = onTap != null && enabled;

    Widget body(bool pressed) => AnimatedContainer(
      duration: VaultMotion.press,
      curve: VaultMotion.easeOut,
      color: pressed ? c.surfaceSunken : c.surface,
      constraints: const BoxConstraints(minHeight: _rowHeight),
      padding: const EdgeInsets.symmetric(horizontal: _inset, vertical: 12),
      child: AnimatedOpacity(
        opacity: enabled ? 1 : 0.4,
        duration: VaultMotion.quick,
        curve: VaultMotion.easeOut,
        child: Row(
          children: [
            if (lead != null) ...[lead, const SizedBox(width: 14)],
            // The title takes the room it needs; the value keeps to the
            // right edge and shortens before the title does.
            Expanded(
              child: _RowText(
                title: title,
                titleStyle: titleStyle,
                titleColor: tone == RowTone.danger ? c.danger : null,
                detail: detail,
                detailColor: detailColor,
              ),
            ),
            if (value != null) ...[
              const SizedBox(width: 12),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 132),
                child: Swap(
                  alignment: AlignmentDirectional.centerEnd,
                  child: Text(
                    value!,
                    key: ValueKey('$value$valueColor'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.body.copyWith(color: valueColor ?? c.inkSecondary),
                  ),
                ),
              ),
            ],
            if (chevron && onTap != null) ...[
              const SizedBox(width: 6),
              Icon(VaultIcons.chevronRight, size: 24, color: c.inkSecondary),
            ],
          ],
        ),
      ),
    );

    if (onTap == null) return body(false);
    return Pressable(
      scale: 1,
      onPressed: interactive ? onTap : null,
      builder: (context, pressed) => body(pressed),
    );
  }
}

/// A row with a switch. Tapping anywhere on the row flips it; screen readers
/// hear one toggle with the row's title.
class SettingsSwitchRow extends StatelessWidget {
  const SettingsSwitchRow({
    super.key,
    required this.icon,
    required this.title,
    required this.value,
    required this.onChanged,
    this.detail,
    this.tone = RowTone.normal,
  });

  final IconData icon;
  final String title;
  final String? detail;
  final bool value;
  final ValueChanged<bool> onChanged;
  final RowTone tone;

  void _flip(bool next) {
    Haptics.select();
    onChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return MergeSemantics(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: () => _flip(!value),
        child: ColoredBox(
          color: c.surface,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: _rowHeight),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(_inset, 12, 14, 12),
              child: Row(
                children: [
                  _RowIcon(icon, tone: tone),
                  const SizedBox(width: 14),
                  Expanded(
                    child: _RowText(title: title, detail: detail),
                  ),
                  const SizedBox(width: 10),
                  Switch.adaptive(
                    value: value,
                    activeTrackColor: c.ok,
                    onChanged: _flip,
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

/// One option of a single choice made in place (the network): a title and
/// a check mark on the chosen one.
class SettingsCheckRow extends StatelessWidget {
  const SettingsCheckRow({
    super.key,
    required this.title,
    required this.selected,
    required this.onTap,
  });

  final String title;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Pressable(
      scale: 1,
      selected: selected,
      onPressed: () {
        if (selected) return;
        Haptics.select();
        onTap();
      },
      builder: (context, pressed) => AnimatedContainer(
        duration: VaultMotion.press,
        curve: VaultMotion.easeOut,
        color: pressed && !selected ? c.surfaceSunken : c.surface,
        constraints: const BoxConstraints(minHeight: _rowHeight),
        padding: const EdgeInsets.symmetric(horizontal: _inset, vertical: 12),
        child: Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: t.body.copyWith(
                  color: c.ink,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            const SizedBox(width: 12),
            // The mark lands on the new choice as it leaves the old one; the
            // two are in different rows, so they never cover each other.
            AnimatedScale(
              scale: selected ? 1 : 0.6,
              duration: VaultMotion.quick,
              curve: VaultMotion.easeOut,
              child: AnimatedOpacity(
                opacity: selected ? 1 : 0,
                duration: VaultMotion.quick,
                curve: VaultMotion.easeOut,
                child: Icon(VaultIcons.check, size: 24, color: c.ink),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// "Wi-Fi", "Wi-Fi and Bluetooth", "Wi-Fi, Location and Bluetooth".
String joinAnd(List<String> items) {
  if (items.length <= 1) return items.join();
  return '${items.sublist(0, items.length - 1).join(', ')} and ${items.last}';
}
