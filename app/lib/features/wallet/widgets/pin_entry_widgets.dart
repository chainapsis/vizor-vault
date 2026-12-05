import 'package:flutter/services.dart';
import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoButton;
import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/tokens.dart';

class VaultPinDots extends StatelessWidget {
  const VaultPinDots({super.key, required this.length, this.error = false})
    : assert(length >= 0 && length <= 6);
  final int length;
  final bool error;

  @override
  Widget build(BuildContext context) => Semantics(
    label: '$length of 6 digits entered',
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

/// Emits a digit index only; never assembles a credential or opens system input.
class VaultPinKeypad extends StatelessWidget {
  const VaultPinKeypad({
    super.key,
    required this.onDigit,
    required this.onDelete,
    required this.enabled,
    this.canDelete = false,
    this.focusNode,
    this.autofocus = false,
  });
  final ValueChanged<int> onDigit;
  final VoidCallback onDelete;
  final bool enabled, canDelete;
  final FocusNode? focusNode;
  final bool autofocus;

  static const _keys = [1, 2, 3, 4, 5, 6, 7, 8, 9, null, 0, -1];

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: focusNode,
    autofocus: autofocus && enabled,
    canRequestFocus: enabled,
    includeSemantics: false,
    onKeyEvent: (_, event) {
      if (!enabled || event is! KeyDownEvent) return KeyEventResult.ignored;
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
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var row = 0; row < 4; row++) ...[
              if (row > 0) const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var col = 0; col < 3; col++) ...[
                    if (col > 0) const SizedBox(width: 24),
                    _key(context, _keys[row * 3 + col], side),
                  ],
                ],
              ),
            ],
            const SizedBox(height: 32),
          ],
        );
      },
    ),
  );

  Widget _key(BuildContext context, int? value, double side) {
    if (value == null || (value == -1 && !canDelete)) {
      return SizedBox.square(dimension: side);
    }
    final label = value == -1 ? 'Delete' : '$value';
    final action = value == -1 ? onDelete : () => onDigit(value);
    final isDelete = value == -1;
    final iosDelete =
        isDelete && Theme.of(context).platform == TargetPlatform.iOS;
    final ink = enabled ? context.colors.ink : context.colors.inkTertiary;
    final key = Container(
      width: side,
      height: side,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: isDelete ? Colors.transparent : context.colors.surface,
        boxShadow: isDelete ? null : VaultShadows.raised(context.colors),
      ),
      child: isDelete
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
          : Text(label, style: context.type.keypad.copyWith(color: ink)),
    );
    return Semantics(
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
          : InkResponse(
              enableFeedback: false,
              canRequestFocus: false,
              excludeFromSemantics: true,
              splashFactory: NoSplash.splashFactory,
              highlightColor: Colors.transparent,
              hoverColor: Colors.transparent,
              focusColor: Colors.transparent,
              onTap: enabled ? action : null,
              child: key,
            ),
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
