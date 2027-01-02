// Adapted from Nikita’s Vault UI: lib/features/signing/widgets/review_parts.dart.
// Source SHA-256: 194c72301a0397da30ce6099dd54143400c090fe1fb9491b69e9822023de4116.
import 'package:material_ui/material_ui.dart';

import '../../copy/screen_copy.dart';
import '../../qr/response_limits.dart';
import '../accessibility/vault_identified_semantics.dart';
import '../theme/design_tokens.dart';
import '../theme/theme.dart';
import '../theme/typography.dart' as typography;
import '../theme/vault_icons.dart';
import 'grouped.dart';
import 'balanced_text.dart';
import 'pool_badge.dart';
import 'pressable.dart';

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
    this.verticalPadding = 44,
  });

  /// As sent by Vizor, e.g. "1.25".
  final String amount;
  final String unit;
  final Widget? chip;
  final String? eyebrow;
  final String? caption;
  final double verticalPadding;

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
      padding: EdgeInsets.symmetric(vertical: verticalPadding),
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
    this.textStyle,
    this.below,
    this.verticalPadding,
    this.crossAxisAlignment = WrapCrossAlignment.end,
    this.mergeSemantics = true,
    this.spacing = 16,
  }) : assert(value == null || valueContent == null);

  final String label;
  final String? value;
  final Widget? valueContent;
  final Widget? valueLeading;

  /// The row that matters most (total leaving).
  final bool emphasis;
  final Color? valueColor;
  final TextStyle? textStyle;

  /// Shown under the line, full width (an address).
  final Widget? below;
  final double? verticalPadding;
  final WrapCrossAlignment crossAxisAlignment;
  final bool mergeSemantics;
  final double spacing;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final labelStyle = emphasis
        ? t.headline.copyWith(color: c.ink)
        : (textStyle ?? t.body).copyWith(color: c.inkSecondary);
    final valueStyle = emphasis
        ? t.headline.copyWith(
            color: valueColor ?? c.ink,
            fontWeight: FontWeight.w700,
          )
        : (textStyle ?? t.body).copyWith(
            color: valueColor ?? c.ink,
            fontWeight: FontWeight.w500,
          );
    final vertical = verticalPadding ?? (emphasis ? 15.0 : 13.0);
    final content = Padding(
      padding: EdgeInsets.symmetric(horizontal: 16, vertical: vertical),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: crossAxisAlignment,
            spacing: spacing,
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
    );
    return mergeSemantics ? MergeSemantics(child: content) : content;
  }
}

/// The verified recipient has its own card before message and fee facts.
class PayeeCard extends StatelessWidget {
  const PayeeCard({
    super.key,
    required this.kind,
    required this.address,
    required this.transparent,
    this.transparentAlias,
    this.addressIdentifier,
    this.addressKey,
    this.amount,
    this.message,
  });
  final String kind, address;
  final String? transparentAlias;

  /// Public on chain, whichever transparent kind [kind] names.
  final bool transparent;
  final String? addressIdentifier;
  final Key? addressKey;

  /// What this address receives, where a review lists several.
  final DetailRow? amount;

  /// The memo this address receives, where a review lists several.
  final Widget? message;

  @override
  Widget build(BuildContext context) => Section(
    children: [
      DetailRow(
        label: ScreenCopy.to,
        value: kind,
        valueLeading: PoolIcon(shielded: !transparent),
        valueColor: transparent ? context.colors.warnInk : null,
        // A folded address brings its own control, which stays a separate
        // button instead of turning the whole row into one.
        mergeSemantics: !FoldableAddress.folds(address),
        below: VaultIdentifiedSemantics(
          key: addressKey,
          identifier: addressIdentifier,
          child: ReviewAddress(
            address,
            transparentAlias: transparentAlias,
            foldLong: true,
          ),
        ),
      ),
      ?amount,
      ?message,
    ],
  );
}

/// The two spellings identify one recipient and share the same payment amount.
class ReviewAddress extends StatelessWidget {
  const ReviewAddress(
    this.address, {
    super.key,
    required this.transparentAlias,
    this.semanticsLabel,
    this.foldLong = false,
  });

  final String address;
  final String? transparentAlias, semanticsLabel;

  /// A recipient card folds a hybrid address. Details pages never fold.
  final bool foldLong;

  @override
  Widget build(BuildContext context) {
    final primary = foldLong
        ? FoldableAddress(address, semanticsLabel: semanticsLabel)
        : AddressBlock(address, semanticsLabel: semanticsLabel);
    final alias = transparentAlias;
    if (alias == null) return primary;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        primary,
        const SizedBox(height: VaultSpace.xs),
        Text(
          ScreenCopy.sameRecipient,
          style: context.type.callout.copyWith(
            color: context.colors.inkSecondary,
          ),
        ),
        const SizedBox(height: VaultSpace.xxs),
        AddressBlock(alias),
      ],
    );
  }
}

/// A whole address as one wrapping string in a fixed-width face. It is never
/// grouped, shaded or shortened. No selection or clipboard.
class AddressBlock extends StatelessWidget {
  const AddressBlock(this.address, {super.key, this.semanticsLabel});

  final String address;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.ltr,
    child: Text(
      address,
      textAlign: TextAlign.start,
      softWrap: true,
      overflow: TextOverflow.visible,
      semanticsLabel: semanticsLabel ?? ScreenCopy.fullAddress(address),
      style: VaultType.reviewCode.copyWith(color: context.colors.ink),
    ),
  );
}

/// An address that may be too long to compare at a glance. Only a hybrid
/// address is longer than [ResponseLimits.maximumReviewAddressBytes]
/// characters, and it opens as its two ends with a control that shows all of
/// it in place. Every other address is an [AddressBlock] and has no control.
class FoldableAddress extends StatefulWidget {
  const FoldableAddress(this.address, {super.key, this.semanticsLabel});

  /// How many characters a folded address keeps from each end.
  static const shownEachEnd = 24;

  static bool folds(String address) =>
      address.length > ResponseLimits.maximumReviewAddressBytes;

  /// The two ends of [address] around an ellipsis.
  static String summary(String address) =>
      '${address.substring(0, shownEachEnd)}…'
      '${address.substring(address.length - shownEachEnd)}';

  final String address;
  final String? semanticsLabel;

  @override
  State<FoldableAddress> createState() => _FoldableAddressState();
}

class _FoldableAddressState extends State<FoldableAddress> {
  bool _full = false;

  @override
  void didUpdateWidget(FoldableAddress oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Another address starts folded again.
    if (oldWidget.address != widget.address) _full = false;
  }

  @override
  Widget build(BuildContext context) {
    final address = widget.address;
    final whole = AddressBlock(address, semanticsLabel: widget.semanticsLabel);
    if (!FoldableAddress.folds(address)) return whole;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_full)
          whole
        else
          // Not an [AddressBlock]: the two ends are not the full address.
          Directionality(
            textDirection: TextDirection.ltr,
            child: Text(
              FoldableAddress.summary(address),
              textAlign: TextAlign.start,
              softWrap: true,
              overflow: TextOverflow.visible,
              semanticsLabel: ScreenCopy.shortenedAddress(
                widget.semanticsLabel ?? FoldableAddress.summary(address),
              ),
              style: VaultType.reviewCode.copyWith(color: context.colors.ink),
            ),
          ),
        Center(child: _control(context)),
      ],
    );
  }

  /// A [DetailsLink] in looks, with its one line centered in the tap target
  /// so it keeps clear of the address above it.
  Widget _control(BuildContext context) {
    final c = context.colors;
    final label = _full
        ? ScreenCopy.hideFullAddress
        : ScreenCopy.showFullAddress;
    return Pressable(
      semanticLabel: label,
      expanded: _full,
      onPressed: () => setState(() => _full = !_full),
      builder: (context, pressed) => ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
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
              RotatedBox(
                quarterTurns: _full ? 3 : 1,
                child: Icon(
                  VaultIcons.chevronRight,
                  size: 22,
                  color: pressed ? c.inkSecondary : c.inkTertiary,
                ),
              ),
            ],
          ),
        ),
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
    this.expanded,
  });

  final String label;
  final String? subtitle;
  final String? identifier;
  final bool? expanded;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Center(
      child: Pressable(
        identifier: identifier,
        semanticLabel: label,
        expanded: expanded,
        onPressed: onPressed,
        builder: (context, pressed) => ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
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
                    RotatedBox(
                      quarterTurns: expanded == null
                          ? 0
                          : expanded!
                          ? 3
                          : 1,
                      child: Icon(
                        VaultIcons.chevronRight,
                        size: 22,
                        color: pressed ? c.inkSecondary : c.inkTertiary,
                      ),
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
