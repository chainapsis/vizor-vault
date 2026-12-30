import '../../settings/state/pin_shuffle_controller.dart';
import '../../../core/design/theme/design_tokens.dart' show VaultMotion;

import 'package:flutter/services.dart';
import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoButton;
import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/tokens.dart';
import '../../../core/l10n/vault_l10n.dart';

class VaultPinDots extends StatelessWidget {
  const VaultPinDots({super.key, required this.length, this.error = false})
    : assert(length >= 0 && length <= 6);
  final int length;
  final bool error;

  @override
  Widget build(BuildContext context) => Semantics(
    label: l10n.digitsEntered(length),
    excludeSemantics: true,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < 6; i++) ...[
          if (i > 0) const SizedBox(width: 18),
          Container(
            width: 14,
            height: 14,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: i < length
                  ? error
                        ? context.colors.danger
                        : context.colors.ink
                  : context.colors.surfacePressed,
            ),
          ),
        ],
      ],
    ),
  );
}

/// Emits a digit value only; never assembles a credential or opens system input.
class VaultPinKeypad extends StatefulWidget {
  const VaultPinKeypad({
    super.key,
    required this.onDigit,
    required this.onDelete,
    required this.enabled,
    this.canDelete = false,
    this.settle = false,
    this.focusNode,
    this.autofocus = false,
  });
  final ValueChanged<int> onDigit;
  final VoidCallback onDelete;
  final bool enabled, canDelete;

  /// Plays the shuffle motion. A first appearance shows its order at once.
  final bool settle;
  final FocusNode? focusNode;
  final bool autofocus;

  @override
  State<VaultPinKeypad> createState() => _VaultPinKeypadState();
}

// CredentialRoutePresenter keys the form by its fresh prompt identity.
// Never derive the layout from dot count, focus or a settings rebuild.
class _VaultPinKeypadState extends State<VaultPinKeypad>
    with SingleTickerProviderStateMixin {
  static const _standard = [1, 2, 3, 4, 5, 6, 7, 8, 9, 0];
  late final _settle = AnimationController(
    vsync: this,
    duration: VaultMotion.pinShuffle,
    value: 1,
  );
  List<int>? _digits;
  bool _reduced = false;
  bool _unavailable = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = VaultMotion.reduced(context);
    if (_reduced) _finish();
    _admit();
  }

  @override
  void didUpdateWidget(VaultPinKeypad oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) _finish();
    if (widget.enabled && !oldWidget.enabled) _admit();
  }

  void _admit() {
    if (!widget.enabled || _digits != null) return;
    final preference = PinShuffleScope.of(context);
    final shuffle = preference?.takePromptChoice();
    if (preference == null || shuffle == false) {
      _digits = _standard;
      return;
    }
    if (shuffle == null) {
      if (!preference.busy) {
        // Loading notifies the app, so start it outside the build.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && widget.enabled && _digits == null) preference.load();
        });
      }
      return;
    }
    try {
      _digits = preference.nextDigits();
    } on UnsupportedError {
      _digits = _standard;
      _unavailable = true;
      return;
    }
    if (widget.settle && !_reduced) _settle.forward(from: 0);
  }

  void _finish() {
    if (_settle.isAnimating) _settle.value = 1;
  }

  @override
  void dispose() {
    _settle.dispose();
    super.dispose();
  }

  bool get enabled => widget.enabled;
  bool get canDelete => widget.canDelete;
  void onDigit(int value) {
    _finish();
    widget.onDigit(value);
  }

  void onDelete() {
    _finish();
    widget.onDelete();
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: widget.focusNode,
    autofocus: widget.autofocus && enabled,
    canRequestFocus: enabled,
    includeSemantics: false,
    onKeyEvent: (_, event) {
      if (!enabled || _digits == null || event is! KeyDownEvent) {
        return KeyEventResult.ignored;
      }
      if (HardwareKeyboard.instance.isControlPressed ||
          HardwareKeyboard.instance.isMetaPressed ||
          HardwareKeyboard.instance.isAltPressed) {
        return KeyEventResult.ignored;
      }
      if (event.logicalKey == LogicalKeyboardKey.backspace && canDelete) {
        onDelete();
        return KeyEventResult.handled;
      }
      const digits = [
        LogicalKeyboardKey.digit0,
        LogicalKeyboardKey.digit1,
        LogicalKeyboardKey.digit2,
        LogicalKeyboardKey.digit3,
        LogicalKeyboardKey.digit4,
        LogicalKeyboardKey.digit5,
        LogicalKeyboardKey.digit6,
        LogicalKeyboardKey.digit7,
        LogicalKeyboardKey.digit8,
        LogicalKeyboardKey.digit9,
      ];
      final digit = digits.indexOf(event.logicalKey);
      const numpad = [
        LogicalKeyboardKey.numpad0,
        LogicalKeyboardKey.numpad1,
        LogicalKeyboardKey.numpad2,
        LogicalKeyboardKey.numpad3,
        LogicalKeyboardKey.numpad4,
        LogicalKeyboardKey.numpad5,
        LogicalKeyboardKey.numpad6,
        LogicalKeyboardKey.numpad7,
        LogicalKeyboardKey.numpad8,
        LogicalKeyboardKey.numpad9,
      ];
      final index = digit >= 0 ? digit : numpad.indexOf(event.logicalKey);
      if (index < 0) return KeyEventResult.ignored;
      onDigit(index);
      return KeyEventResult.handled;
    },
    child: LayoutBuilder(
      builder: (context, box) {
        final side = ((box.maxWidth - 48) / 3).clamp(44.0, 76.0);
        final shuffled = _digits != null && !identical(_digits, _standard);
        final preference = PinShuffleScope.of(context);
        final blank =
            _digits == null &&
            (enabled || (preference != null && preference.confirmed != false));
        return Listener(
          onPointerDown: (_) => _finish(),
          child: Semantics(
            container: shuffled,
            explicitChildNodes: shuffled,
            label: shuffled ? l10n.pinKeypadDigitsShuffled : null,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ..._keyRows((slot) => _slot(context, slot, side, blank)),
                if (_unavailable)
                  Text(
                    l10n.keypadShuffleIsUnavailableUsingThe,
                    style: context.type.footnote,
                  ),
                const SizedBox(height: 32),
              ],
            ),
          ),
        );
      },
    ),
  );

  Widget _slot(BuildContext context, int slot, double side, bool blank) {
    if (blank && slot != 9 && slot != 11) {
      return _keyFace(context, side);
    }
    final value = switch (slot) {
      9 => null,
      11 => -1,
      10 => (_digits ?? _standard)[9],
      _ => (_digits ?? _standard)[slot],
    };

    if (value == null || (value == -1 && !canDelete)) {
      return SizedBox.square(dimension: side);
    }
    final label = value == -1 ? l10n.delete : '$value';
    final action = value == -1 ? onDelete : () => onDigit(value);
    final isDelete = value == -1;
    final iosDelete =
        isDelete && Theme.of(context).platform == TargetPlatform.iOS;
    final ink = enabled ? context.colors.ink : context.colors.inkTertiary;
    final face = isDelete
        ? iosDelete
              // The native 28pt SF Symbol has a 107x88px natural 3x extent.
              ? Image.asset(
                  'assets/icons/pin-delete-ios-${Theme.of(context).brightness.name}.png',
                  width: 107 / 3,
                  height: 88 / 3,
                  color: enabled ? null : ink,
                )
              : CustomPaint(
                  size: const Size.square(28),
                  painter: _AndroidPinDeletePainter(ink),
                )
        : _digitLabel(
            Text(label, style: context.type.keypad.copyWith(color: ink)),
            slot,
          );
    final key = SizedBox.square(
      dimension: side,
      child: Center(child: face),
    );
    return Semantics(
      key: ValueKey(value),
      identifier: value == -1
          ? 'vault.credential.pin.delete'
          : 'vault.credential.pin.key.$value',
      label: label,
      button: true,
      enabled: enabled,
      onTap: enabled ? action : null,
      excludeSemantics: true,
      child: iosDelete
          ? CupertinoButton(
              padding: EdgeInsets.zero,
              minimumSize: Size.square(side),
              onPressed: enabled ? action : null,
              child: key,
            )
          : DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: isDelete ? Colors.transparent : context.colors.surface,
                boxShadow: isDelete
                    ? null
                    : VaultShadows.raised(context.colors),
              ),
              child: Material(
                type: MaterialType.transparency,
                child: InkResponse(
                  containedInkWell: true,
                  customBorder: const CircleBorder(),
                  enableFeedback: false,
                  canRequestFocus: false,
                  excludeFromSemantics: true,
                  splashFactory: NoSplash.splashFactory,
                  highlightColor: context.colors.ink.withValues(alpha: .10),
                  hoverColor: Colors.transparent,
                  focusColor: Colors.transparent,
                  onTap: enabled ? action : null,
                  child: key,
                ),
              ),
            ),
    );
  }

  Widget _digitLabel(Widget label, int slot) {
    if (_digits == null || identical(_digits, _standard)) return label;
    return AnimatedBuilder(
      animation: _settle,
      child: label,
      builder: (context, child) {
        final remaining = 1 - VaultMotion.easeOut.transform(_settle.value);
        return Transform.translate(
          offset: Offset((slot.isEven ? -4 : 4) * remaining, 0),
          child: Opacity(opacity: 1 - .32 * remaining, child: child),
        );
      },
    );
  }
}

List<Widget> _keyRows(Widget Function(int) slot) => [
  for (var row = 0; row < 4; row++) ...[
    if (row > 0) const SizedBox(height: 16),
    Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (var col = 0; col < 3; col++) ...[
          if (col > 0) const SizedBox(width: 24),
          slot(row * 3 + col),
        ],
      ],
    ),
  ],
];

Widget _keyFace(BuildContext context, double side, {int? digit}) => Container(
  width: side,
  height: side,
  alignment: Alignment.center,
  decoration: BoxDecoration(
    shape: BoxShape.circle,
    color: context.colors.surface,
    boxShadow: VaultShadows.raised(context.colors),
  ),
  child: digit == null
      ? null
      : Text(
          '$digit',
          style: context.type.keypad.copyWith(color: context.colors.ink),
        ),
);

/// Static public keys only. As on the pending screen, never reveal a new
/// order or carry the old permutation over when shuffling is enabled.
class VaultPinKeypadGhost extends StatelessWidget {
  const VaultPinKeypadGhost({super.key});

  @override
  Widget build(BuildContext context) {
    final preference = PinShuffleScope.of(context);
    final blank = preference != null && preference.confirmed != false;
    return LayoutBuilder(
      builder: (context, box) {
        final side = ((box.maxWidth - 48) / 3).clamp(44.0, 76.0);
        return Column(
          children: [
            ..._keyRows(
              (slot) => slot == 9 || slot == 11
                  ? SizedBox.square(dimension: side)
                  : _keyFace(
                      context,
                      side,
                      digit: blank
                          ? null
                          : slot == 10
                          ? 0
                          : slot + 1,
                    ),
            ),
            const SizedBox(height: 32),
          ],
        );
      },
    );
  }
}

/// The existing Android native_pin_erase.xml path, without a new icon font.
class _AndroidPinDeletePainter extends CustomPainter {
  const _AndroidPinDeletePainter(this.ink);
  final Color ink;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..fillType = PathFillType.evenOdd
      ..moveTo(8, 4)
      ..lineTo(21, 4)
      ..arcToPoint(const Offset(23, 6), radius: const Radius.circular(2))
      ..lineTo(23, 18)
      ..arcToPoint(const Offset(21, 20), radius: const Radius.circular(2))
      ..lineTo(8, 20)
      ..arcToPoint(const Offset(6.4, 19.2), radius: const Radius.circular(2))
      ..lineTo(1, 12)
      ..lineTo(6.4, 4.8)
      ..arcToPoint(const Offset(8, 4), radius: const Radius.circular(2))
      ..close()
      ..moveTo(10, 8.4)
      ..lineTo(11.4, 7)
      ..lineTo(15, 10.6)
      ..lineTo(18.6, 7)
      ..lineTo(20, 8.4)
      ..lineTo(16.4, 12)
      ..lineTo(20, 15.6)
      ..lineTo(18.6, 17)
      ..lineTo(15, 13.4)
      ..lineTo(11.4, 17)
      ..lineTo(10, 15.6)
      ..lineTo(13.6, 12)
      ..close();
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);
    canvas.drawPath(path, Paint()..color = ink);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_AndroidPinDeletePainter oldDelegate) =>
      oldDelegate.ink != ink;
}
