// Adapted from Nikita’s Vault UI: lib/features/signing/widgets/review_parts.dart.
// Source SHA-256: aa5d4d6fdff3205441a019b79573a182570e3fd85dabb3286bafc4649187f0dd.
import 'package:material_ui/material_ui.dart';

import '../../copy/screen_copy.dart';
import '../theme/design_tokens.dart';
import 'vault_components.dart' show VaultChunkedValue;
import '../theme/theme.dart';
import '../theme/typography.dart' as typography;
import '../theme/tokens.dart';
import '../theme/vault_icons.dart';
import 'grouped.dart';
import 'pressable.dart';
import 'slide_to_confirm.dart';
import 'step_scaffold.dart';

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
    content: [hero, const SizedBox(height: 28), ...content],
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
      fontWeight: FontWeight.w600,
      color: c.inkSecondary,
    );

    // Full width, so the heading is centred on the page whatever its parts.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        const SizedBox(width: double.infinity),
        if (chip != null) ...[chip!, const SizedBox(height: 18)],
        if (eyebrow != null)
          Text(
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
          // One line always: a long amount shrinks rather than breaks.
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(text: amount, style: figure),
                  TextSpan(text: ' $unit', style: unitStyle),
                ],
              ),
              maxLines: 1,
            ),
          ),
        ),
        if (caption != null)
          Text(
            caption!,
            textAlign: TextAlign.center,
            style: t.body.copyWith(color: c.inkSecondary),
          ),
      ],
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
    this.emphasis = false,
    this.valueColor,
    this.below,
    this.verticalPadding,
  }) : assert(value == null || valueContent == null);

  final String label;
  final String? value;
  final Widget? valueContent;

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
                if (value != null) Text(value!, style: valueStyle),
                if (valueContent != null)
                  DefaultTextStyle(style: valueStyle, child: valueContent!),
              ],
            ),
            if (below != null) ...[const SizedBox(height: 10), below!],
          ],
        ),
      ),
    );
  }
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
      semanticsLabel: semanticsLabel ?? ScreenCopy.fullAddress(address),
      color: c.ink,
      alternateColor: c.inkSecondary,
      alignedColumns: true,
      style: const TextStyle(
        fontFamily: VaultType.valueFamily,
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
    this.trailing,
    this.identifier,
  });

  final String title;
  final VoidCallback onTap;
  final String? subtitle;

  /// Said after the subtitle, e.g. the address kind.
  final String? tag;
  final bool tagWarn;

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
                    if (subtitle != null || tag != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text.rich(
                          TextSpan(
                            children: [
                              if (subtitle != null) TextSpan(text: subtitle),
                              if (subtitle != null && tag != null)
                                const TextSpan(text: ' · '),
                              if (tag != null)
                                TextSpan(
                                  text: tag,
                                  style: tagWarn
                                      ? TextStyle(
                                          color: c.warnInk,
                                          fontWeight: FontWeight.w600,
                                        )
                                      : null,
                                ),
                            ],
                          ),
                          style: sub,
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
    return GroupCard(
      dividerIndent: 16,
      children: [
        NavRow(
          title: label,
          subtitle: subtitle,
          identifier: identifier,
          onTap: onPressed,
        ),
      ],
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
