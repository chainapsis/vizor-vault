// Adapted from Nikita’s Vault UI: lib/features/signing/widgets/review_parts.dart.
// Source SHA-256: 194c72301a0397da30ce6099dd54143400c090fe1fb9491b69e9822023de4116.
import 'package:material_ui/material_ui.dart';

import '../../copy/screen_copy.dart';
import '../accessibility/vault_identified_semantics.dart';
import '../theme/design_tokens.dart';
import 'vault_components.dart' show VaultChunkedValue;
import '../theme/theme.dart';
import '../theme/typography.dart' as typography;
import '../theme/tokens.dart';
import '../theme/vault_icons.dart';
import 'grouped.dart';
import 'balanced_text.dart';
import 'pool_badge.dart';
import 'pressable.dart';
import 'slide_to_confirm.dart';
import 'step_scaffold.dart';
import '../../../features/signing/review/review_presentation.dart'
    show reviewAddressGroups;

/// Renders admitted review facts and routes actions back to the current owner.
class ReviewScaffold extends StatelessWidget {
  const ReviewScaffold({
    super.key,
    required this.title,
    required this.hero,
    required this.content,
    required this.onClose,
    required this.approvalBinding,
    required this.approvalLabel,
    this.onApproved,
  });

  final String title;
  final Widget hero;
  final List<Widget> content;
  final VoidCallback onClose;
  final String approvalBinding;
  final String approvalLabel;
  final VoidCallback? onApproved;

  @override
  Widget build(BuildContext context) => StepScaffold(
    title: title,
    close: true,
    onClose: onClose,
    headingGap: 8,
    content: [hero, const SizedBox(height: 24), ...content],
    actions: [
      SlideToConfirm(
        label: approvalLabel,
        binding: approvalBinding,
        onConfirmed: onApproved,
      ),
    ],
  );
}

enum ChipTone { neutral, warn }

/// What kind of request this is, in a capsule above the amount.
class KindChip extends StatelessWidget {
  const KindChip({
    super.key,
    required this.label,
    required this.icon,
    this.tone = ChipTone.neutral,
    this.labelContent,
  });

  final String label;
  final IconData icon;
  final ChipTone tone;
  final Widget? labelContent;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final warn = tone == ChipTone.warn;
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: warn ? c.warnSoft : c.surfaceSunken,
        shape: const StadiumBorder(),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(11, 6, 14, 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 18, color: warn ? c.warnInk : c.inkSecondary),
            const SizedBox(width: 6),
            Flexible(
              child: labelContent == null
                  ? Text(
                      label,
                      textAlign: TextAlign.center,
                      style: context.type.callout.copyWith(
                        color: c.ink,
                        fontWeight: FontWeight.w600,
                      ),
                    )
                  : Semantics(
                      label: label,
                      excludeSemantics: true,
                      child: DefaultTextStyle(
                        style: context.type.callout.copyWith(
                          color: c.ink,
                          fontWeight: FontWeight.w600,
                        ),
                        child: labelContent!,
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The amount, large, with what it is above it and who it's for below.
class AmountHero extends StatelessWidget {
  const AmountHero({
    super.key,
    required this.amount,
    this.unit = 'ZEC',
    this.chip,
    this.eyebrow,
    this.caption,
  });

  /// As sent by Vizor, e.g. "1.25".
  final String amount;
  final String unit;
  final Widget? chip;
  final String? eyebrow;
  final String? caption;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final figure = t.display.copyWith(
      fontSize: 64,
      height: 66 / 64,
      fontWeight: FontWeight.w500,
      letterSpacing: -.6,
      color: c.ink,
      fontFeatures: typography.VaultType.serifFigures,
    );
    final unitStyle = t.title2.copyWith(
      fontSize: 26,
      fontWeight: FontWeight.w500,
      color: c.inkSecondary,
    );

    // Full width, so the heading is centred on the page whatever its parts.
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 44),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          const SizedBox(width: double.infinity),
          if (chip != null) ...[chip!, const SizedBox(height: 18)],
          if (eyebrow != null)
            BalancedText(
              eyebrow!,
              textAlign: TextAlign.center,
              style: t.footnote.copyWith(
                color: c.inkSecondary,
                fontWeight: FontWeight.w600,
              ),
            ),
          Semantics(
            label: '$amount $unit',
            excludeSemantics: true,
            child: Column(
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(amount, maxLines: 1, style: figure),
                ),
                Text(unit, style: unitStyle),
              ],
            ),
          ),
          if (caption != null) ...[
            const SizedBox(height: 6),
            BalancedText(
              caption!,
              textAlign: TextAlign.center,
              style: t.body.copyWith(color: c.inkSecondary),
            ),
          ],
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- rows

/// A label and its value. They share a line when both fit; with large text
/// the value moves under the label instead of squeezing.
class DetailRow extends StatelessWidget {
  const DetailRow({
    super.key,
    required this.label,
    this.value,
    this.valueContent,
    this.valueLeading,
    this.emphasis = false,
    this.valueColor,
    this.below,
    this.verticalPadding,
  }) : assert(value == null || valueContent == null);

  final String label;
  final String? value;
  final Widget? valueContent;
  final Widget? valueLeading;

  /// The row that matters most (total leaving).
  final bool emphasis;
  final Color? valueColor;

  /// Shown under the line, full width (an address).
  final Widget? below;
  final double? verticalPadding;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final labelStyle = emphasis
        ? t.headline.copyWith(color: c.ink)
        : t.body.copyWith(color: c.inkSecondary);
    final valueStyle = emphasis
        ? t.headline.copyWith(
            color: valueColor ?? c.ink,
            fontWeight: FontWeight.w700,
          )
        : t.body.copyWith(
            color: valueColor ?? c.ink,
            fontWeight: FontWeight.w500,
          );
    final vertical = verticalPadding ?? (emphasis ? 15.0 : 13.0);
    return MergeSemantics(
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: 16, vertical: vertical),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.end,
              spacing: 16,
              runSpacing: 2,
              children: [
                Text(label, style: labelStyle),
                if (value != null && valueLeading == null)
                  Text(value!, style: valueStyle),
                if (value != null && valueLeading != null)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      valueLeading!,
                      const SizedBox(width: 6),
                      Flexible(child: Text(value!, style: valueStyle)),
                    ],
                  ),
                if (valueContent != null)
                  DefaultTextStyle(style: valueStyle, child: valueContent!),
              ],
            ),
            if (below != null) ...[const SizedBox(height: 8), below!],
          ],
        ),
      ),
    );
  }
}

/// A caveated request type among the verified facts, below the payee.
class KindRow extends StatelessWidget {
  const KindRow(this.kind, {super.key, this.caveat});
  final String kind;
  final String? caveat;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final value = context.type.body.copyWith(
      color: c.ink,
      fontWeight: FontWeight.w500,
    );
    final labelStyle = context.type.body.copyWith(color: c.inkSecondary);
    final caveatStyle = value.copyWith(
      color: c.warnInk,
      fontWeight: FontWeight.w600,
    );
    double widthOf(String text, TextStyle style) {
      final painter = TextPainter(
        text: TextSpan(
          text: text,
          style: MediaQuery.boldTextOf(context)
              ? style.copyWith(fontWeight: FontWeight.bold)
              : style,
        ),
        textScaler: MediaQuery.textScalerOf(context),
        textDirection: Directionality.of(context),
        maxLines: 1,
      )..layout();
      final width = painter.width;
      painter.dispose();
      return width;
    }

    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
        child: LayoutBuilder(
          builder: (context, box) {
            final available = box.maxWidth - widthOf('Type', labelStyle) - 16;
            final words = [
              for (final word in kind.split(RegExp(r'\s+'))) (word, value),
              if (caveat != null)
                for (final word in caveat!.split(RegExp(r'\s+')))
                  (word, caveatStyle),
            ];
            final stacked = words.any(
              (word) => widthOf(word.$1, word.$2) > available,
            );
            Widget values() => Column(
              crossAxisAlignment: stacked
                  ? CrossAxisAlignment.start
                  : CrossAxisAlignment.end,
              children: [
                Text(
                  kind,
                  textAlign: stacked ? TextAlign.start : TextAlign.end,
                  style: value,
                ),
                if (caveat != null)
                  Text(
                    caveat!,
                    textAlign: stacked ? TextAlign.start : TextAlign.end,
                    style: caveatStyle,
                  ),
              ],
            );
            if (stacked) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('Type', style: labelStyle),
                  const SizedBox(height: 2),
                  values(),
                ],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Type', style: labelStyle),
                const SizedBox(width: 16),
                Expanded(child: values()),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// The verified recipient has its own card before message and fee facts.
class PayeeCard extends StatelessWidget {
  const PayeeCard({
    super.key,
    required this.kind,
    required this.address,
    required this.transparent,
    this.addressIdentifier,
    this.addressKey,
  });
  final String kind, address;
  final bool transparent;
  final String? addressIdentifier;
  final Key? addressKey;

  @override
  Widget build(BuildContext context) => Section(
    children: [
      DetailRow(
        label: ScreenCopy.to,
        value: kind,
        valueLeading: PoolIcon(shielded: !transparent),
        valueColor: transparent ? context.colors.warnInk : null,
        below: VaultIdentifiedSemantics(
          key: addressKey,
          identifier: addressIdentifier,
          child: AddressBlock(address),
        ),
      ),
    ],
  );
}

/// A whole address, in groups of four in a fixed-width face, alternating
/// shade, so it can be checked group by group against Vizor's screen.
class AddressBlock extends StatelessWidget {
  const AddressBlock(this.address, {super.key, this.semanticsLabel});

  final String address;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return VaultChunkedValue(
      address,
      groupBuilder: reviewAddressGroups,
      semanticsLabel: semanticsLabel ?? ScreenCopy.fullAddress(address),
      color: c.ink,
      alternateColor: c.inkSecondary,
      alignedColumns: true,
      style: const TextStyle(
        fontFamily: 'Menlo',
        fontFamilyFallback: ['Courier', 'monospace'],
        fontSize: 17,
        height: 24 / 17,
        fontWeight: FontWeight.w700,
        letterSpacing: .2,
      ),
    );
  }
}

/// A row that opens a detail screen.
class NavRow extends StatelessWidget {
  const NavRow({
    super.key,
    required this.title,
    required this.onTap,
    this.subtitle,
    this.tag,
    this.tagWarn = false,
    this.trailingBelow,
    this.trailing,
    this.identifier,
  });

  final String title;
  final VoidCallback onTap;
  final String? subtitle;

  /// Said after the subtitle, e.g. the address kind.
  final String? tag;
  final bool tagWarn;
  final Widget? trailingBelow;

  /// An amount on the right.
  final String? trailing;
  final String? identifier;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final sub = t.callout.copyWith(color: c.inkSecondary);
    return MergeSemantics(
      child: Pressable(
        identifier: identifier,
        scale: 1,
        onPressed: onTap,
        builder: (context, pressed) => AnimatedContainer(
          duration: VaultMotion.press,
          curve: VaultMotion.easeOut,
          color: pressed ? c.surfacePressed : c.surface,
          padding: const EdgeInsets.fromLTRB(16, 13, 10, 13),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Title and amount share the line when they fit.
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.end,
                      spacing: 12,
                      runSpacing: 2,
                      children: [
                        Text(title, style: t.headline.copyWith(color: c.ink)),
                        if (trailing != null)
                          Text(
                            trailing!,
                            style: t.body.copyWith(
                              color: c.ink,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                      ],
                    ),
                    if (subtitle != null ||
                        tag != null ||
                        trailingBelow != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Wrap(
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 12,
                          runSpacing: 2,
                          children: [
                            Text(subtitle ?? '', style: sub),
                            if (trailingBelow != null)
                              trailingBelow!
                            else if (tag != null)
                              Text(
                                tag!,
                                style: sub.copyWith(
                                  color: tagWarn ? c.warnInk : c.inkSecondary,
                                  fontWeight: tagWarn ? FontWeight.w600 : null,
                                ),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Icon(VaultIcons.chevronRight, size: 22, color: c.inkTertiary),
            ],
          ),
        ),
      ),
    );
  }
}

/// "Transaction details", under a review's figures.
class DetailsLink extends StatelessWidget {
  const DetailsLink({
    super.key,
    required this.label,
    required this.onPressed,
    this.subtitle,
    this.identifier,
  });

  final String label;
  final String? subtitle;
  final String? identifier;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Center(
      child: Pressable(
        identifier: identifier,
        semanticLabel: label,
        onPressed: onPressed,
        builder: (context, pressed) => ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        label,
                        style: context.type.body.copyWith(
                          color: pressed ? c.ink : c.inkSecondary,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    const SizedBox(width: 2),
                    Icon(
                      VaultIcons.chevronRight,
                      size: 22,
                      color: pressed ? c.inkSecondary : c.inkTertiary,
                    ),
                  ],
                ),
                if (subtitle != null)
                  Text(
                    subtitle!,
                    textAlign: TextAlign.center,
                    style: context.type.callout.copyWith(color: c.inkSecondary),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A label over a card, kept together as one block.
class Section extends StatelessWidget {
  const Section({super.key, this.label, required this.children, this.footer});

  final String? label;
  final List<Widget> children;

  /// A line under the card.
  final String? footer;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (label != null) SectionLabel(label!),
        GroupCard(dividerIndent: 16, children: children),
        if (footer != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
            child: Text(
              footer!,
              style: context.type.callout.copyWith(
                color: context.colors.inkSecondary,
              ),
            ),
          ),
      ],
    );
  }
}

/// Space between the blocks of a review.
const sectionGap = SizedBox(height: VaultSpace.md + 4);
