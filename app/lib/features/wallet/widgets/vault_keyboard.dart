import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/tokens.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/pressable.dart';
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/design/widgets/vault_window_layout.dart';
import '../../setup/model/recovery_dictionary.dart';
import 'vault_keyboard_presence.dart';
import '../../../core/l10n/vault_l10n.dart';

/// Owns only UI presentation state (page, one-shot Shift). Stores zero typed
/// characters; forwards every key, delete, or submit directly to the active
/// secret buffer.
class VaultKeyboard extends StatefulWidget {
  const VaultKeyboard({
    super.key,
    this.mode = VaultKeyboardMode.full,
    this.allowSpace = false,
    required this.onKey,
    required this.onDelete,
    required this.onSystemKeyboard,
    this.onDismiss,
    this.onSubmit,
    this.submitLabel,
    this.submitHighlighted = false,
    this.suggestions = const [],
    this.onSuggestion,
  });

  final VaultKeyboardMode mode;
  final bool allowSpace;
  final ValueChanged<int> onKey;
  final VoidCallback onDelete;
  final VoidCallback onSystemKeyboard;
  final VoidCallback? onDismiss;
  final VoidCallback? onSubmit;
  final String? submitLabel;
  final bool submitHighlighted;
  final List<int> suggestions;
  final void Function(int slot, int index)? onSuggestion;

  static const _letters = 'qwertyuiopasdfghjklzxcvbnm';
  static const _numbers = r'1234567890!@#$%^&*()-_+=.?';
  static const _symbols = r'''"',/:;<>[\]`{|}~''';
  static const _bip39Rows = ['qwertyuiop', 'asdfghjkl', 'zxcvbnm'];

  static int columns(double width, double scale) => width >= 370 && scale <= 1.4
      ? 7
      : width >= 280
      ? 5
      : 4;
  static double keyHeight(double scale) => math.max(48, 32 * scale);

  static double _toolbarHeight(double scale) => math.max(44, 16 * scale + 12);

  static double _chipHeight(double scale) =>
      math.max(36, math.min(_toolbarHeight(scale) - 4, 20 * scale + 8));

  static double height(
    double width,
    double scale, {
    VaultKeyboardMode mode = VaultKeyboardMode.full,
  }) => switch (mode) {
    VaultKeyboardMode.full =>
      _toolbarHeight(scale) +
          12 +
          (28 / columns(width, scale)).ceil() * (keyHeight(scale) + 4) +
          keyHeight(scale) +
          8,
    VaultKeyboardMode.bip39Word =>
      _toolbarHeight(scale) + 12 + 4 * (keyHeight(scale) + 4) + 8,
  };

  @override
  State<VaultKeyboard> createState() => _VaultKeyboardState();
}

class _VaultKeyboardState extends State<VaultKeyboard> {
  int page = 0;
  bool shift = false;
  final _scroll = ScrollController(keepScrollOffset: false);

  @override
  void didUpdateWidget(VaultKeyboard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mode != widget.mode) {
      page = 0;
      shift = false;
    }
  }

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
    int flex = 1,
    double? fontSize,
    Color? fillColor,
    Color? foregroundColor,
  }) {
    final c = context.colors;
    final active = selected == true;
    final color = foregroundColor ?? (active ? c.onPrimary : c.ink);
    final background =
        fillColor ??
        (active
            ? c.primary
            : icon != null || selected != null
            ? c.hairline
            : c.surface);
    final button = Pressable(
      key: ValueKey(id),
      identifier: '${VaultSemanticIds.vaultKeyboard}.$id',
      semanticLabel: label,
      selected: selected,
      onPressed: tap,
      scale: 1,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 1, vertical: 2),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(11),
          ),
          child: Center(
            child: icon != null
                ? Icon(icon, color: color, size: 24)
                : FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        text!,
                        style: context.type.body.copyWith(
                          color: color,
                          fontSize: fontSize ?? (selected == null ? 20 : 15),
                          fontWeight: FontWeight.w600,
                        ),
                        maxLines: 1,
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
    return fixed
        ? SizedBox(width: 48, child: button)
        : Expanded(flex: flex, child: button);
  }

  Widget _systemSwitcher({required bool compact, required double scale}) {
    final c = context.colors;
    final style = context.type.caption.copyWith(
      fontSize: 14,
      height: 16 / 14,
      fontWeight: FontWeight.w500,
    );
    final label = widget.mode == VaultKeyboardMode.bip39Word
        ? l10n.useSystemKeyboardForThisEntry
        : l10n.useSystemKeyboardForThisEntryClearsWhatYou;
    return Pressable(
      identifier: '${VaultSemanticIds.vaultKeyboard}.system',
      semanticLabel: label,
      onPressed: widget.onSystemKeyboard,
      scale: 1,
      child: compact
          ? Container(
              height: VaultKeyboard._chipHeight(scale),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: ShapeDecoration(
                color: c.hairline,
                shape: const StadiumBorder(),
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(VaultIcons.keyboard, size: 16, color: c.ink),
                    const SizedBox(width: 4),
                    Text(
                      l10n.systemKeyboardShort,
                      maxLines: 1,
                      style: style.copyWith(color: c.ink),
                    ),
                  ],
                ),
              ),
            )
          : FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(VaultIcons.keyboard, size: 16, color: c.ink),
                  const SizedBox(width: 4),
                  Text(
                    l10n.systemKeyboard,
                    maxLines: 1,
                    style: style.copyWith(color: c.ink),
                  ),
                ],
              ),
            ),
    );
  }

  Widget _dismissButton(double scale, {bool compact = false}) {
    final c = context.colors;
    return Pressable(
      identifier: '${VaultSemanticIds.vaultKeyboard}.dismiss',
      semanticLabel: l10n.hideKeyboard,
      onPressed: widget.onDismiss,
      scale: 1,
      child: SizedBox(
        width: compact ? 36 : 40,
        height: VaultKeyboard._toolbarHeight(scale),
        child: Center(
          child: VaultIcon(
            VaultGlyph.chevronDown,
            size: 20,
            color: c.inkSecondary,
          ),
        ),
      ),
    );
  }

  Widget _toolbar(int columns, double scale) {
    final c = context.colors;
    final style = context.type.caption.copyWith(
      fontSize: 14,
      height: 16 / 14,
      fontWeight: FontWeight.w500,
    );
    final switcher = _systemSwitcher(compact: false, scale: scale);
    final dismiss = widget.onDismiss != null ? _dismissButton(scale) : null;
    return SizedBox(
      height: VaultKeyboard._toolbarHeight(scale),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (scale <= 1.4 && columns != 4) ...[
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  // The panel already announces its name.
                  child: ExcludeSemantics(
                    child: Text(
                      l10n.vaultKeyboard,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: style.copyWith(color: c.inkSecondary),
                    ),
                  ),
                ),
              ),
              switcher,
            ] else
              Flexible(child: switcher),
            if (dismiss != null) ...[const SizedBox(width: 8), dismiss],
          ],
        ),
      ),
    );
  }

  Widget _bip39Toolbar(double width, double scale) {
    final suggestions = widget.suggestions;
    if (suggestions.isEmpty) {
      return _toolbar(VaultKeyboard.columns(width, scale), scale);
    }
    final c = context.colors;
    return SizedBox(
      height: VaultKeyboard._toolbarHeight(scale),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Row(
          children: [
            Expanded(
              child: SingleChildScrollView(
                key: const ValueKey('vault.recovery.input.suggestionViewport'),
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final (slot, index) in suggestions.indexed) ...[
                      if (slot > 0) const SizedBox(width: 8),
                      Semantics(
                        identifier: 'vault.recovery.input.suggestion.$slot',
                        label: l10n.wordSuggestion(slot + 1),
                        button: true,
                        enabled: true,
                        onTap: () => widget.onSuggestion?.call(slot, index),
                        excludeSemantics: true,
                        child: Pressable(
                          onPressed: () =>
                              widget.onSuggestion?.call(slot, index),
                          builder: (context, pressed) => Container(
                            height: VaultKeyboard._chipHeight(scale),
                            alignment: Alignment.center,
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            decoration: ShapeDecoration(
                              color: suggestions.length == 1
                                  ? pressed
                                        ? c.primaryPressed
                                        : c.primary
                                  : pressed
                                  ? c.surfacePressed
                                  : c.surface,
                              shape: const StadiumBorder(),
                              shadows: VaultShadows.raised(c),
                            ),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                recoveryDictionary[index],
                                maxLines: 1,
                                style: context.type.word.copyWith(
                                  fontSize: 16,
                                  height: 20 / 16,
                                  color: suggestions.length == 1
                                      ? pressed
                                            ? c.onPrimaryPressed
                                            : c.onPrimary
                                      : c.ink,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),
            _systemSwitcher(compact: true, scale: scale),
            if (widget.onDismiss != null) ...[
              const SizedBox(width: 6),
              _dismissButton(scale, compact: true),
            ],
          ],
        ),
      ),
    );
  }

  /// Read on every build, so a language change reaches the spoken names.
  static String? _symbolName(int code) => switch (code) {
    32 => l10n.space,
    33 => l10n.exclamationMark,
    34 => l10n.doubleQuote,
    35 => l10n.numberSign,
    36 => l10n.dollarSign,
    37 => l10n.percent,
    38 => l10n.ampersand,
    39 => l10n.apostrophe,
    40 => l10n.leftParenthesis,
    41 => l10n.rightParenthesis,
    42 => l10n.asterisk,
    43 => l10n.plus,
    44 => l10n.comma,
    45 => l10n.hyphen,
    46 => l10n.period,
    47 => l10n.slash,
    58 => l10n.colon,
    59 => l10n.semicolon,
    60 => l10n.lessThan,
    61 => l10n.equals,
    62 => l10n.greaterThan,
    63 => l10n.questionMark,
    64 => l10n.atSign,
    91 => l10n.leftBracket,
    92 => l10n.backslash,
    93 => l10n.rightBracket,
    94 => l10n.caret,
    95 => l10n.underscore,
    96 => l10n.backtick,
    123 => l10n.leftBrace,
    124 => l10n.verticalBar,
    125 => l10n.rightBrace,
    126 => l10n.tilde,
    _ => null,
  };

  Widget character(int code, {int flex = 1}) {
    final text = String.fromCharCode(code);
    final upper = code >= 65 && code <= 90;
    final lower = code >= 97 && code <= 122;
    final label = upper
        ? l10n.capitalLetter(text)
        : lower
        ? l10n.lowercaseLetter(text)
        : _symbolName(code) ?? text;
    return key(
      'key.$code',
      label,
      () {
        if (shift) setState(() => shift = false);
        widget.onKey(code);
      },
      text: text,
      flex: flex,
    );
  }

  Widget _buildBip39(BuildContext context, BoxConstraints box, double scale) {
    final c = context.colors;
    final h = VaultKeyboard.keyHeight(scale);
    final availableWidth = math.max(0.0, box.maxWidth - 20);
    final halfKeyInset = availableWidth / 20;
    final submitText = widget.submitLabel ?? l10n.next;
    final submitActive = widget.submitHighlighted;

    Widget letterRow(int rowIndex) {
      final letters = VaultKeyboard._bip39Rows[rowIndex];
      final inset = rowIndex == 1 ? halfKeyInset : 0.0;
      return SizedBox(
        height: h + 4,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: inset),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < letters.length; i++)
                character(letters.codeUnitAt(i), flex: rowIndex == 2 ? 10 : 1),
              if (rowIndex == 2)
                key(
                  'delete',
                  l10n.delete,
                  widget.onDelete,
                  icon: VaultIcons.keyboardDelete,
                  flex: 18,
                ),
            ],
          ),
        ),
      );
    }

    final actionRow = SizedBox(
      height: h + 4,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 1, vertical: 2),
              child: ExcludeSemantics(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: c.hairline,
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: Center(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Text(
                          l10n.aZOnlyBip39,
                          maxLines: 1,
                          style: context.type.caption.copyWith(
                            color: c.inkSecondary,
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          key(
            'submit',
            submitText,
            widget.onSubmit ?? () {},
            text: submitText,
            fontSize: 16,
            fillColor: submitActive ? c.primary : c.surface,
            foregroundColor: submitActive ? c.onPrimary : c.ink,
          ),
        ],
      ),
    );

    Widget inset(Widget child) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: child,
    );

    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 10),
      child: Column(
        children: [
          _bip39Toolbar(box.maxWidth, scale),
          Expanded(
            child: SingleChildScrollView(
              controller: _scroll,
              child: inset(
                Column(
                  children: [
                    letterRow(0),
                    letterRow(1),
                    letterRow(2),
                    actionRow,
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFull(BuildContext context, BoxConstraints box, double scale) {
    final h = VaultKeyboard.keyHeight(scale);
    final chars = switch (page) {
      0 =>
        shift ? VaultKeyboard._letters.toUpperCase() : VaultKeyboard._letters,
      1 => VaultKeyboard._numbers,
      _ => VaultKeyboard._symbols,
    };
    final cols = VaultKeyboard.columns(box.maxWidth, scale);
    final enlarged = cols == 5 && scale > 1.4;
    final rows = enlarged ? (chars.length / cols).ceil() : (28 / cols).ceil();
    final leading = page == 0
        ? key(
            'shift',
            l10n.shift,
            () => setState(() => shift = !shift),
            icon: VaultIcons.keyboardShift,
            selected: shift,
            fixed: enlarged,
          )
        : key(
            'return',
            l10n.returnToLetters,
            () => select(0),
            icon: VaultIcons.keyboard,
            fixed: enlarged,
          );
    final delete = key(
      'delete',
      l10n.delete,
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
              for (var i = start; i < start + count - (controls ? 2 : 0); i++)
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
          for (final (i, label, title) in [
            (0, l10n.letters, 'ABC'),
            (1, l10n.numbersAndSymbols, '123'),
            (2, l10n.moreSymbols, '#+='),
          ])
            key(
              'page.$i',
              label,
              () => select(i),
              text: title,
              selected: page == i,
            ),
          if (widget.allowSpace)
            key(
              'key.32',
              l10n.space,
              () {
                if (shift) setState(() => shift = false);
                widget.onKey(0x20);
              },
              text: 'space',
              fontSize: 15,
              flex: enlarged ? 1 : 2,
            ),
          if (enlarged) delete,
        ],
      ),
    );
    final gridHeight = box.maxHeight - VaultKeyboard._toolbarHeight(scale) - 16;
    // In short panes, keep at least a tappable strip of keys above pinned tabs.
    final keepTabs =
        gridHeight >= 2 * (h + 4) || (enlarged && gridHeight >= h + 4 + 44);
    final keepLast = !enlarged && gridHeight >= 3 * (h + 4);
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
          _toolbar(cols, scale),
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
  }

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(20) / 20;
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: l10n.vaultKeyboard,
      child: Material(
        color: context.colors.surfaceSunken,
        child: LayoutBuilder(
          builder: (context, box) => widget.mode == VaultKeyboardMode.bip39Word
              ? _buildBip39(context, box, scale)
              : _buildFull(context, box, scale),
        ),
      ),
    );
  }
}

/// Window regions for the form and the panel, shared so both move together.
class _KeyboardRegions {
  const _KeyboardRegions._({
    required this.area,
    required this.companion,
    required this.height,
    required this.travel,
    required this.hidden,
    required this.scale,
  });
  final Rect area;
  final Rect? companion;
  final double height, travel, scale;
  final bool hidden;

  static _KeyboardRegions of(
    BuildContext context, {
    required bool signing,
    VaultKeyboardMode mode = VaultKeyboardMode.full,
    bool useCompanion = true,
  }) {
    final scale = MediaQuery.textScalerOf(context).scale(20) / 20;
    final regions = VaultWindowLayout.of(
      context,
      primaryMinimum: Size(180, 280 + scale * 80),
      companionMinimum: useCompanion
          ? Size(360, VaultKeyboard.height(384, scale, mode: mode))
          : null,
    );
    final hidden = regions.primary.isEmpty;
    final area = hidden ? const Rect.fromLTWH(0, 0, 320, 568) : regions.primary;
    // Keep room for the signing instruction and amount above the field.
    final minimumFormHeight = signing ? 280 + 76 * scale : 230 + 64 * scale;
    final height = math.min(
      VaultKeyboard.height(area.width, scale, mode: mode),
      math.min(
        area.height * .5,
        math.max(144.0, area.height - minimumFormHeight),
      ),
    );
    return _KeyboardRegions._(
      area: area,
      companion: regions.companion,
      height: height,
      // Like the system keyboard, leave through the bottom edge of the window.
      travel:
          regions.companion?.height ??
          height + math.max(0, MediaQuery.sizeOf(context).height - area.bottom),
      hidden: hidden,
      scale: scale,
    );
  }

  double _top(double position) =>
      area.bottom - height + travel * (1 - position);

  Rect editor(double position) => companion != null
      ? area
      : Rect.fromLTRB(
          area.left,
          area.top,
          area.right,
          math.min(area.bottom, _top(position)),
        );

  Rect panel(double position) =>
      companion?.translate(0, travel * (1 - position)) ??
      Rect.fromLTWH(area.left, _top(position), area.width, height);
}

MediaQueryData _paneMedia(MediaQueryData media, Size size) => media.copyWith(
  size: size,
  padding: EdgeInsets.zero,
  viewInsets: EdgeInsets.zero,
  viewPadding: EdgeInsets.zero,
  displayFeatures: const [],
);

/// The editor is already resized by the panel. Expose its destination so
/// a heading can interpolate to the final fit on the same clock.
class _KeyboardFit extends InheritedWidget {
  const _KeyboardFit({
    required this.height,
    required this.position,
    required super.child,
  });
  final double height, position;

  @override
  bool updateShouldNotify(_KeyboardFit oldWidget) =>
      height != oldWidget.height || position != oldWidget.position;
}

/// Use the actual window regions once, keeping the editor subtree mounted
/// across compact, folded and two-pane layouts. Never synthesize IME insets.
/// The form ends where the panel begins on every frame of its travel.
class VaultKeyboardLayout extends StatelessWidget {
  const VaultKeyboardLayout({
    super.key,
    required this.signing,
    required this.position,
    required this.form,
    this.mode = VaultKeyboardMode.full,
    this.useCompanion = true,
  });
  final bool signing;
  final Animation<double> position;
  final Widget form;

  static ({double height, double position}) fitOf(BuildContext context) {
    final fit = context.dependOnInheritedWidgetOfExactType<_KeyboardFit>()!;
    return (height: fit.height, position: fit.position);
  }

  final VaultKeyboardMode mode;
  final bool useCompanion;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final regions = _KeyboardRegions.of(
      context,
      signing: signing,
      mode: mode,
      useCompanion: useCompanion,
    );
    final minimumHeight = 208.0 + 54 * regions.scale;
    final openHeight = math.max(regions.editor(1).height, minimumHeight);
    return ExcludeFocus(
      excluding: regions.hidden,
      child: Offstage(
        offstage: regions.hidden,
        child: ColoredBox(
          color: context.colors.canvas,
          child: AnimatedBuilder(
            animation: position,
            child: form,
            builder: (context, form) {
              final editor = regions.editor(position.value);
              // Short landscape windows must still lay out the entire action
              // dock and at least one editable field. Scroll the pane without
              // replacing it.
              final formHeight = math.max(editor.height, minimumHeight);
              return Stack(
                fit: StackFit.expand,
                children: [
                  Positioned.fromRect(
                    rect: editor,
                    child: ClipRect(
                      child: MediaQuery(
                        data: _paneMedia(media, Size(editor.width, formHeight)),
                        child: SingleChildScrollView(
                          primary: false,
                          child: SizedBox(
                            height: formHeight,
                            child: _KeyboardFit(
                              height: openHeight,
                              position: position.value,
                              child: form!,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// The one Vault keyboard panel, above every form that borrows it.
/// A closing panel is paint only and takes no input.
class VaultKeyboardPanel extends StatelessWidget {
  const VaultKeyboardPanel({super.key, required this.presence});
  final VaultKeyboardPresence presence;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: presence,
    builder: (context, _) => AnimatedBuilder(
      animation: presence.position,
      child: presence.open || presence.closing
          ? TapRegion(
              groupId: VaultKeyboardPresence.tapGroup,
              child: Listener(
                onPointerDown: (_) => presence.pointerDown(),
                child: VaultKeyboard(
                  key: ValueKey(presence.owner),
                  mode: presence.mode,
                  allowSpace: presence.allowSpace,
                  onKey: presence.key,
                  onDelete: presence.delete,
                  onSystemKeyboard: presence.useSystemKeyboard,
                  onDismiss: presence.canDismiss ? presence.dismiss : null,
                  onSubmit: presence.submit,
                  submitLabel: presence.submitLabel,
                  submitHighlighted: presence.submitHighlighted,
                  suggestions: presence.suggestions,
                  onSuggestion: presence.chooseSuggestion,
                ),
              ),
            )
          : null,
      builder: (context, keyboard) {
        if (!presence.routeCurrent ||
            keyboard == null ||
            (!presence.open &&
                (!presence.closing || presence.position.value == 0))) {
          return const SizedBox.shrink();
        }
        final windowHeight = MediaQuery.sizeOf(context).height;
        final regions = _KeyboardRegions.of(
          context,
          signing: presence.signing,
          mode: presence.mode,
        );
        if (regions.hidden) return const SizedBox.shrink();
        final panel = regions.panel(presence.position.value);
        final companion = regions.companion;
        final clip =
            companion ??
            Rect.fromLTRB(
              regions.area.left,
              regions.area.top,
              regions.area.right,
              windowHeight,
            );
        return Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fromRect(
              rect: clip,
              child: ClipRect(
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned(
                      left: 0,
                      right: 0,
                      top: panel.top - clip.top,
                      // Cover the safe area below the keys as well.
                      height: companion != null
                          ? panel.height
                          : panel.height + windowHeight,
                      child: IgnorePointer(
                        ignoring: !presence.open,
                        child: ExcludeSemantics(
                          excluding: !presence.open,
                          child: ExcludeFocus(
                            excluding: !presence.open,
                            child: ColoredBox(
                              color: context.colors.canvas,
                              child: Align(
                                alignment: companion != null
                                    ? Alignment.center
                                    : Alignment.topCenter,
                                child: SizedBox(
                                  width: panel.width,
                                  height: math.min(
                                    panel.height,
                                    VaultKeyboard.height(
                                      panel.width,
                                      regions.scale,
                                      mode: presence.mode,
                                    ),
                                  ),
                                  child: Builder(
                                    builder: (context) => MediaQuery(
                                      data: _paneMedia(
                                        MediaQuery.of(context),
                                        panel.size,
                                      ),
                                      child: keyboard,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    ),
  );
}
