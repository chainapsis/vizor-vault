// Adapted from Nikita’s Vault UI: lib/core/widgets/grouped.dart.
// Source SHA-256: 0f60e00ba365c0307b97ad116bcf5cdad23950db6c048ef6050b2b6eb53055e9.
import 'package:material_ui/material_ui.dart';

import '../haptics.dart';
import '../theme/design_tokens.dart';
import '../theme/theme.dart';
import '../theme/tokens.dart';
import 'pressable.dart';
import 'dashed_outline.dart';
import 'warn_mark.dart';
import 'balanced_text.dart';
import '../motion/swap.dart';
import '../theme/vault_icons.dart';

/// Small label above a grouped card.
class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Text(
        text,
        style: context.type.footnote.copyWith(
          color: context.colors.inkSecondary,
        ),
      ),
    );
  }
}

/// A rounded card holding rows separated by inset hairlines.
class GroupCard extends StatelessWidget {
  const GroupCard({
    super.key,
    required this.children,
    this.dividerIndent = 56,
    this.elevated = true,
  });

  final List<Widget> children;
  final double dividerIndent;
  final bool elevated;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) {
        rows.add(
          Padding(
            padding: EdgeInsets.only(left: dividerIndent),
            child: Container(height: 0.5, color: c.hairline),
          ),
        );
      }
      rows.add(children[i]);
    }
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: c.surface,
        shadows: elevated ? VaultShadows.raised(c) : null,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(VaultRadius.card),
        ),
      ),
      child: ClipRSuperellipse(
        borderRadius: BorderRadius.circular(VaultRadius.card),
        child: Column(mainAxisSize: MainAxisSize.min, children: rows),
      ),
    );
  }
}

/// [manual] marks a setting this phone cannot read: the person checks it
/// themselves, so it is never drawn as ok or warn.
enum CheckState { ok, warn, pending, idle, manual }

/// Round status glyph: a check, an alert, or a spinner while checking.
class StatusGlyph extends StatelessWidget {
  const StatusGlyph(
    this.state, {
    super.key,
    this.size = 26,
    this.currentUi = false,
  });

  final CheckState state;
  final double size;
  final bool currentUi;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final Widget glyph = switch (state) {
      CheckState.ok => _mark(
        key: const ValueKey('ok'),
        icon: VaultIcons.okFill,
        color: c.ok,
      ),
      CheckState.warn =>
        currentUi
            ? _mark(
                key: const ValueKey('warn'),
                icon: VaultIcons.warnFill,
                color: c.warn,
              )
            : WarnMark(key: const ValueKey('warn'), size: size),
      CheckState.pending => SizedBox(
        key: const ValueKey('pending'),
        width: size,
        height: size,
        child: Padding(
          padding: EdgeInsets.all(size * 0.18),
          child: CircularProgressIndicator(
            value: VaultMotion.reduced(context) ? 0.25 : null,
            strokeWidth: 2,
            color: c.inkTertiary,
          ),
        ),
      ),
      CheckState.manual => CustomPaint(
        key: const ValueKey('manual'),
        painter: DashedOutlinePainter(
          color: c.inkTertiary,
          radius: size / 2,
          dash: 3,
          gap: 2.5,
          strokeWidth: 1.5,
        ),
        child: SizedBox.square(
          dimension: size,
          child: Center(
            child: Text(
              '?',
              textScaler: TextScaler.noScaling,
              style: TextStyle(
                fontSize: size * 0.58,
                height: 1,
                fontWeight: FontWeight.w700,
                color: c.inkSecondary,
              ),
            ),
          ),
        ),
      ),
      CheckState.idle => Container(
        key: const ValueKey('idle'),
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: c.inkTertiary, width: 1.5),
        ),
      ),
    };
    return SizedBox.square(
      dimension: size,
      child: Swap(scale: 0.8, child: glyph),
    );
  }

  // Remix filled circles sit inside a 24-unit box with a ~20-unit circle, so
  // draw them a little larger than the slot to keep the circle at [size].
  Widget _mark({
    required Key key,
    required IconData icon,
    required Color color,
  }) {
    return OverflowBox(
      key: key,
      maxWidth: size * 1.2,
      maxHeight: size * 1.2,
      child: Icon(icon, size: size * 1.2, color: color),
    );
  }
}

/// A row reporting something Vault checked on its own.
class StatusRow extends StatelessWidget {
  const StatusRow({
    super.key,
    required this.label,
    required this.state,
    this.value,
    this.currentUi = false,
  });

  final String label;
  final CheckState state;
  final String? value;
  final bool currentUi;

  @override
  Widget build(BuildContext context) {
    if (currentUi) return _currentBuild(context);
    final c = context.colors;
    final t = context.type;
    final valueColor = switch (state) {
      CheckState.ok => c.ok,
      CheckState.warn => c.warnInk,
      _ => c.inkTertiary,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final labelStyle = t.body.copyWith(color: c.ink);
          final valueStyle = t.callout.copyWith(
            color: valueColor,
            fontWeight: FontWeight.w600,
          );
          double textWidth(String text, TextStyle style) {
            final defaults = DefaultTextStyle.of(context).style;
            var effective = defaults.merge(style);
            if (MediaQuery.boldTextOf(context)) {
              effective = effective.copyWith(fontWeight: FontWeight.bold);
            }
            final painter = TextPainter(
              text: TextSpan(text: text, style: effective),
              textDirection: Directionality.of(context),
              textScaler: MediaQuery.textScalerOf(context),
            )..layout();
            final width = painter.width;
            painter.dispose();
            return width;
          }

          double widestWord(String text, TextStyle style) {
            var widest = 0.0;
            for (final word in text.split(RegExp(r'\s+'))) {
              final width = textWidth(word, style);
              if (width > widest) widest = width;
            }
            return widest;
          }

          final valueWidth = value == null
              ? 0.0
              : textWidth(
                  value!,
                  valueStyle,
                ).clamp(0.0, constraints.maxWidth * .46);
          final stacked =
              value != null &&
              (widestWord(value!, valueStyle) > valueWidth ||
                  widestWord(label, labelStyle) >
                      constraints.maxWidth - 26 - 14 - 12 - valueWidth);
          final labelText = BalancedText(label, style: labelStyle);
          final valueText = value == null
              ? null
              : Swap(
                  alignment: Alignment.centerRight,
                  child: Text(
                    value!,
                    key: ValueKey(value),
                    textAlign: TextAlign.end,
                    style: valueStyle,
                  ),
                );
          if (stacked) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    StatusGlyph(state),
                    const SizedBox(width: 14),
                    Expanded(child: labelText),
                  ],
                ),
                const SizedBox(height: 8),
                valueText!,
              ],
            );
          }
          return Row(
            children: [
              StatusGlyph(state),
              const SizedBox(width: 14),
              Expanded(child: labelText),
              if (value != null) ...[
                const SizedBox(width: 12),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: constraints.maxWidth * .46,
                  ),
                  child: valueText,
                ),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _currentBuild(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final valueColor = switch (state) {
      CheckState.ok => c.ok,
      CheckState.warn => c.warnInk,
      _ => c.inkTertiary,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          children: [
            StatusGlyph(state, currentUi: true),
            const SizedBox(width: 14),
            Expanded(
              child: Text(label, style: t.body.copyWith(color: c.ink)),
            ),
            if (value != null) ...[
              const SizedBox(width: 12),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: constraints.maxWidth * .46,
                ),
                child: Swap(
                  alignment: Alignment.centerRight,
                  child: Text(
                    value!,
                    key: ValueKey(value),
                    textAlign: TextAlign.end,
                    style: t.callout.copyWith(
                      color: valueColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// A row the person confirms themselves by ticking it.
class ConfirmRow extends StatelessWidget {
  const ConfirmRow({
    super.key,
    required this.label,
    required this.checked,
    this.onChanged,
  });

  final String label;
  final bool checked;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Pressable(
      scale: 0.985,
      checked: checked,
      semanticLabel: label,
      onPressed: onChanged == null
          ? null
          : () {
              Haptics.toggle(!checked);
              onChanged!(!checked);
            },
      builder: (context, pressed) => AnimatedContainer(
        duration: VaultMotion.press,
        color: pressed ? c.surfaceSunken : c.surface,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            VaultCheckbox(checked: checked),
            const SizedBox(width: 14),
            Expanded(
              child: BalancedText(label, style: t.body.copyWith(color: c.ink)),
            ),
          ],
        ),
      ),
    );
  }
}

/// Rounded-square checkbox whose tick draws itself in.
class VaultCheckbox extends StatelessWidget {
  const VaultCheckbox({super.key, required this.checked, this.size = 26});

  final bool checked;
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return AnimatedContainer(
      duration: VaultMotion.quick,
      curve: VaultMotion.easeOut,
      width: size,
      height: size,
      decoration: ShapeDecoration(
        color: checked ? c.ink : c.surface,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: checked ? c.ink : c.inkTertiary, width: 1.5),
        ),
      ),
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: checked ? 1 : 0),
        duration: VaultMotion.base,
        curve: VaultMotion.easeOut,
        builder: (context, progress, _) => CustomPaint(
          painter: _TickPainter(progress: progress, color: c.canvas),
        ),
      ),
    );
  }
}

class _TickPainter extends CustomPainter {
  _TickPainter({required this.progress, required this.color});

  final double progress;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0) return;
    final path = Path()
      ..moveTo(size.width * 0.27, size.height * 0.52)
      ..lineTo(size.width * 0.44, size.height * 0.68)
      ..lineTo(size.width * 0.74, size.height * 0.35);
    final metric = path.computeMetrics().first;
    final partial = metric.extractPath(0, metric.length * progress);
    canvas.drawPath(
      partial,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_TickPainter old) =>
      old.progress != progress || old.color != color;
}
