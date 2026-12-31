// Adapted from Nikita’s Vault UI: lib/core/widgets/grouped.dart.
// Source SHA-256: 0f60e00ba365c0307b97ad116bcf5cdad23950db6c048ef6050b2b6eb53055e9.
import 'package:material_ui/material_ui.dart';

import '../haptics.dart';
import '../theme/design_tokens.dart';
import '../theme/theme.dart';
import '../theme/tokens.dart';
import 'pressable.dart';
import 'vault_icon.dart';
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

enum CheckState { ok, warn, pending, idle }

/// Round status glyph: a check, an alert, or a still clock while checking.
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
        child: Icon(VaultIcons.timer, size: size, color: c.inkTertiary),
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
    this.compactIcon = false,
    this.currentUi = false,
    this.reservePendingValue = false,
  });

  final String label;
  final CheckState state;
  final String? value;
  final bool compactIcon;
  final bool currentUi;
  final bool reservePendingValue;

  String? get _value => state == CheckState.pending ? 'Checking…' : value;

  static const compactIconSize = 18.0;
  static const compactIconGap = 12.0;

  double get _iconSize => compactIcon ? compactIconSize : 26;
  double get _iconGap => compactIcon ? compactIconGap : 14;

  Widget _glyph(BuildContext context) {
    if (!compactIcon) return StatusGlyph(state, currentUi: currentUi);
    final ok = state == CheckState.ok;
    return SizedBox(
      width: _iconSize,
      height: 26,
      child: Center(
        child: ok || state == CheckState.warn
            ? Swap(
                scale: .8,
                child: VaultIcon(
                  ok ? VaultGlyph.check : VaultGlyph.warning,
                  key: ValueKey(state),
                  size: _iconSize,
                  color: ok ? context.colors.ok : context.colors.warnInk,
                ),
              )
            : StatusGlyph(state, size: _iconSize, currentUi: currentUi),
      ),
    );
  }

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

          final pendingWidth = reservePendingValue
              ? textWidth(
                  'Checking…',
                  valueStyle,
                ).clamp(0.0, constraints.maxWidth * .46)
              : 0.0;
          final actualWidth = _value == null
              ? 0.0
              : textWidth(
                  _value!,
                  valueStyle,
                ).clamp(0.0, constraints.maxWidth * .46);
          final valueWidth = actualWidth < pendingWidth
              ? pendingWidth
              : actualWidth;
          final labelWidth =
              constraints.maxWidth - _iconSize - _iconGap - 12 - valueWidth;
          final stacked =
              _value != null &&
              (widestWord(_value!, valueStyle) > valueWidth ||
                  widestWord(label, labelStyle) > labelWidth);
          final labelText = BalancedText(label, style: labelStyle);
          final valueText = _value == null
              ? null
              : Swap(
                  alignment: Alignment.centerRight,
                  child: Text(
                    _value!,
                    key: ValueKey(_value),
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
                    _glyph(context),
                    SizedBox(width: _iconGap),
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
              _glyph(context),
              SizedBox(width: _iconGap),
              Expanded(child: labelText),
              if (_value != null) ...[
                const SizedBox(width: 12),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    minWidth: pendingWidth,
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
            _glyph(context),
            SizedBox(width: _iconGap),
            Expanded(
              child: Text(label, style: t.body.copyWith(color: c.ink)),
            ),
            if (_value != null) ...[
              const SizedBox(width: 12),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: constraints.maxWidth * .46,
                ),
                child: Swap(
                  alignment: Alignment.centerRight,
                  child: Text(
                    _value!,
                    key: ValueKey(_value),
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
    this.identifier,
  });

  final String label;
  final bool checked;
  final ValueChanged<bool>? onChanged;
  final String? identifier;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Pressable(
      identifier: identifier,
      scale: 0.985,
      checked: checked,
      semanticLabel: label,
      onPressed: onChanged == null
          ? null
          : () {
              Haptics.toggle();
              onChanged!(!checked);
            },
      builder: (context, pressed) => AnimatedContainer(
        duration: VaultMotion.press,
        color: pressed ? c.surfaceSunken : c.surface,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            AnimatedContainer(
              key: const ValueKey('confirm-checkbox'),
              duration: VaultMotion.quick,
              curve: VaultMotion.easeOut,
              width: 26,
              height: 26,
              decoration: ShapeDecoration(
                color: checked ? c.ink : c.surface,
                shape: RoundedSuperellipseBorder(
                  borderRadius: BorderRadius.circular(8),
                  side: BorderSide(
                    color: checked ? c.ink : c.inkTertiary,
                    width: 1.5,
                  ),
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
            ),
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
