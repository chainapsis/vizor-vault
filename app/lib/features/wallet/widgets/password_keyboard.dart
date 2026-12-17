import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/pressable.dart';
import '../../../core/design/widgets/vault_window_layout.dart';

/// Owns only the visible page and one-shot Shift. The form owns both editors.
class VaultPasswordKeyboard extends StatefulWidget {
  const VaultPasswordKeyboard({
    super.key,
    required this.onKey,
    required this.onDelete,
  });
  final ValueChanged<int> onKey;
  final VoidCallback onDelete;

  static const _letters = 'qwertyuiopasdfghjklzxcvbnm';
  static const _numbers = r'1234567890!@#$%^&*()-_+=.?';
  static const _symbols = r'''"',/:;<>[\]`{|}~''';
  static int columns(double width, double scale) => width >= 370 && scale <= 1.4
      ? 7
      : width >= 280
      ? 5
      : 4;
  static double keyHeight(double scale) => math.max(48, 32 * scale);
  static double height(double width, double scale) =>
      12 +
      (28 / columns(width, scale)).ceil() * (keyHeight(scale) + 4) +
      keyHeight(scale) +
      8;

  @override
  State<VaultPasswordKeyboard> createState() => _VaultPasswordKeyboardState();
}

class _VaultPasswordKeyboardState extends State<VaultPasswordKeyboard> {
  int page = 0;
  bool shift = false;
  final _scroll = ScrollController(keepScrollOffset: false);

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void select(int index) {
    if (index != page && _scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      page = index;
      shift = false;
    });
  }

  Widget key(
    String id,
    String label,
    VoidCallback tap, {
    String? text,
    IconData? icon,
    bool? selected,
    bool fixed = false,
  }) {
    final c = context.colors;
    final active = selected == true;
    final color = active ? c.onPrimary : c.ink;
    final button = Pressable(
      key: ValueKey(id),
      identifier: '${VaultSemanticIds.passwordKeyboard}.$id',
      semanticLabel: label,
      selected: selected,
      onPressed: tap,
      scale: 1,
      builder: (context, pressed) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 1, vertical: 2),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: pressed
                ? (active ? c.primaryPressed : c.surfacePressed)
                : active
                ? c.primary
                : icon != null || selected != null
                ? c.hairline
                : c.surface,
            borderRadius: BorderRadius.circular(11),
          ),
          child: Center(
            child: icon != null
                ? Icon(icon, color: color, size: 24)
                : FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      text!,
                      style: context.type.body.copyWith(
                        color: color,
                        fontSize: selected == null ? 20 : 15,
                        fontWeight: FontWeight.w600,
                      ),
                      maxLines: 1,
                    ),
                  ),
          ),
        ),
      ),
    );
    return fixed ? SizedBox(width: 48, child: button) : Expanded(child: button);
  }

  static const _names = <int, String>{
    33: 'Exclamation mark',
    34: 'Double quote',
    35: 'Number sign',
    36: 'Dollar sign',
    37: 'Percent',
    38: 'Ampersand',
    39: 'Apostrophe',
    40: 'Left parenthesis',
    41: 'Right parenthesis',
    42: 'Asterisk',
    43: 'Plus',
    44: 'Comma',
    45: 'Hyphen',
    46: 'Period',
    47: 'Slash',
    58: 'Colon',
    59: 'Semicolon',
    60: 'Less than',
    61: 'Equals',
    62: 'Greater than',
    63: 'Question mark',
    64: 'At sign',
    91: 'Left bracket',
    92: 'Backslash',
    93: 'Right bracket',
    94: 'Caret',
    95: 'Underscore',
    96: 'Backtick',
    123: 'Left brace',
    124: 'Vertical bar',
    125: 'Right brace',
    126: 'Tilde',
  };

  Widget character(int code) {
    final text = String.fromCharCode(code);
    final upper = code >= 65 && code <= 90;
    final lower = code >= 97 && code <= 122;
    final label = upper
        ? 'Capital $text'
        : lower
        ? 'Lowercase $text'
        : _names[code] ?? text;
    return key('key.$code', label, () {
      if (shift) setState(() => shift = false);
      widget.onKey(code);
    }, text: text);
  }

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(20) / 20;
    final h = VaultPasswordKeyboard.keyHeight(scale);
    final chars = switch (page) {
      0 =>
        shift
            ? VaultPasswordKeyboard._letters.toUpperCase()
            : VaultPasswordKeyboard._letters,
      1 => VaultPasswordKeyboard._numbers,
      _ => VaultPasswordKeyboard._symbols,
    };
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: 'Vault keyboard',
      child: Material(
        color: context.colors.surfaceSunken,
        child: LayoutBuilder(
          builder: (context, box) {
            final cols = VaultPasswordKeyboard.columns(box.maxWidth, scale);
            final enlarged = cols == 5 && scale > 1.4;
            final rows = enlarged
                ? (chars.length / cols).ceil()
                : (28 / cols).ceil();
            final leading = page == 0
                ? key(
                    'shift',
                    'Shift',
                    () => setState(() => shift = !shift),
                    icon: VaultIcons.keyboardShift,
                    selected: shift,
                    fixed: enlarged,
                  )
                : key(
                    'return',
                    'Return to letters',
                    () => select(0),
                    icon: VaultIcons.keyboard,
                    fixed: enlarged,
                  );
            final delete = key(
              'delete',
              'Delete',
              widget.onDelete,
              icon: VaultIcons.keyboardDelete,
              fixed: enlarged,
            );

            Widget row(int r) {
              final last = r == rows - 1;
              final controls = !enlarged && last;
              // Each five-column page ends in six characters. Center 4 + 2
              // at the normal key width instead of leaving a lone final key.
              final count = enlarged && r >= rows - 2 ? (last ? 2 : 4) : cols;
              final start = r * cols - (enlarged && last ? 1 : 0);
              final inset = (box.maxWidth - 20) * (cols - count) / (2 * cols);
              return SizedBox(
                height: h + 4,
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: inset),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (controls) leading,
                      for (
                        var i = start;
                        i < start + count - (controls ? 2 : 0);
                        i++
                      )
                        if (i < chars.length)
                          character(chars.codeUnitAt(i))
                        else
                          const Spacer(),
                      if (controls) delete,
                    ],
                  ),
                ),
              );
            }

            final tabs = SizedBox(
              height: h + 4,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (enlarged) leading,
                  for (final (i, label, title) in const [
                    (0, 'Letters', 'ABC'),
                    (1, 'Numbers and symbols', '123'),
                    (2, 'More symbols', '#+='),
                  ])
                    key(
                      'page.$i',
                      label,
                      () => select(i),
                      text: title,
                      selected: page == i,
                    ),
                  if (enlarged) delete,
                ],
              ),
            );
            final keepTabs = enlarged || box.maxHeight >= 2 * (h + 4) + 16;
            final keepLast = !enlarged && box.maxHeight >= 3 * (h + 4) + 16;
            Widget inset(Widget child) => Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: child,
            );
            final list = SingleChildScrollView(
              controller: _scroll,
              child: inset(
                Column(
                  children: [
                    for (var r = 0; r < rows - (keepLast ? 1 : 0); r++) row(r),
                    if (!keepTabs) tabs,
                  ],
                ),
              ),
            );
            return Padding(
              padding: const EdgeInsets.only(top: 6, bottom: 10),
              child: Column(
                children: [
                  Expanded(
                    child: enlarged
                        ? RawScrollbar(
                            controller: _scroll,
                            thumbVisibility: true,
                            thumbColor: context.colors.inkSecondary,
                            thickness: 4,
                            radius: const Radius.circular(2),
                            crossAxisMargin: 3,
                            mainAxisMargin: 2,
                            child: list,
                          )
                        : list,
                  ),
                  if (keepLast) inset(row(rows - 1)),
                  if (keepTabs) inset(tabs),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Use the actual window regions once, keeping the editor subtree mounted
/// across compact, folded and two-pane layouts. Never synthesize IME insets.
class PasswordKeyboardLayout extends StatelessWidget {
  const PasswordKeyboardLayout({
    super.key,
    required this.signing,
    required this.form,
    required this.keyboard,
  });
  final bool signing;
  final Widget form;
  final Widget keyboard;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final scale = media.textScaler.scale(20) / 20;
    final regions = VaultWindowLayout.of(
      context,
      primaryMinimum: Size(180, 280 + scale * 80),
      companionMinimum: Size(360, VaultPasswordKeyboard.height(384, scale)),
    );
    final hidden = regions.primary.isEmpty;
    final area = hidden ? const Rect.fromLTWH(0, 0, 320, 568) : regions.primary;
    final companion = regions.companion;
    // Keep room for the signing instruction and amount above the field.
    final minimumFormHeight = signing ? 280 + 76 * scale : 230 + 64 * scale;
    final height = math.min(
      VaultPasswordKeyboard.height(area.width, scale),
      math.min(
        area.height * .5,
        math.max(144.0, area.height - minimumFormHeight),
      ),
    );
    final editor = companion != null
        ? area
        : Rect.fromLTRB(area.left, area.top, area.right, area.bottom - height);
    final panel =
        companion ??
        Rect.fromLTRB(area.left, editor.bottom, area.right, area.bottom);
    Widget pane(Rect rect, Widget child, {double? height}) =>
        Positioned.fromRect(
          rect: rect,
          child: ClipRect(
            child: MediaQuery(
              data: media.copyWith(
                size: Size(rect.width, height ?? rect.height),
                padding: EdgeInsets.zero,
                viewInsets: EdgeInsets.zero,
                viewPadding: EdgeInsets.zero,
                displayFeatures: const [],
              ),
              child: child,
            ),
          ),
        );
    // Short landscape windows must still lay out the entire action dock
    // and at least one editable field. Scroll the pane without replacing it.
    final formHeight = math.max(editor.height, 208.0 + 54 * scale);
    return ExcludeFocus(
      excluding: hidden,
      child: Offstage(
        offstage: hidden,
        child: ColoredBox(
          color: context.colors.canvas,
          child: Stack(
            fit: StackFit.expand,
            children: [
              pane(
                editor,
                SingleChildScrollView(
                  primary: false,
                  child: SizedBox(height: formHeight, child: form),
                ),
                height: formHeight,
              ),
              pane(
                panel,
                Center(
                  child: SizedBox(
                    width: panel.width,
                    height: math.min(
                      panel.height,
                      VaultPasswordKeyboard.height(panel.width, scale),
                    ),
                    child: keyboard,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
