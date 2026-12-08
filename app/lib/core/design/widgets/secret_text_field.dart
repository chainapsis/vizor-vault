import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import '../theme/tokens.dart';
import '../theme/vault_icons.dart';
import 'pressable.dart';
import 'secret_field_content.dart';

part 'standard_secret_text_field.dart';

bool _validExtraWord(String value) {
  if (value.length > 1024) return false;
  for (var i = 0; i < value.length; i++) {
    final unit = value.codeUnitAt(i);
    if (unit >= 0xd800 && unit <= 0xdbff) {
      if (++i == value.length) return false;
      final low = value.codeUnitAt(i);
      if (low < 0xdc00 || low > 0xdfff) return false;
    } else if (unit >= 0xdc00 && unit <= 0xdfff) {
      return false;
    }
  }
  return true;
}

/// Bounded live input; its route retires the controller with the native owner.
/// The route owns this controller and disposes it when its native owner retires.
class VaultPasswordController extends TextEditingController {
  VaultPasswordController()
    : _extraWord = false,
      _recoveryWord = false,
      super.fromValue(_empty);
  VaultPasswordController.extraWord()
    : _extraWord = true,
      _recoveryWord = false,
      super.fromValue(_empty);
  VaultPasswordController.recoveryWord()
    : _extraWord = false,
      _recoveryWord = true,
      super.fromValue(_empty);
  final bool _extraWord, _recoveryWord;
  // Android drops printable hardware keys when its editor has no selection.
  static const _empty = TextEditingValue(
    selection: TextSelection.collapsed(offset: 0),
  );
  bool _disposed = false;
  bool _sealed = false;

  int get length => value.text.length;
  bool get isEmpty => length == 0;
  bool get isComposing =>
      value.composing.isValid && !value.composing.isCollapsed;
  bool get extraWordWithinLimit =>
      value.text.runes.fold<int>(
        0,
        (count, rune) =>
            count +
            (rune <= 0x7f
                ? 1
                : rune <= 0x7ff
                ? 2
                : rune <= 0xffff
                ? 3
                : 4),
      ) <=
      256;
  bool get hasSpaceWarning {
    var first = true, previousSpace = false;
    for (final rune in value.text.runes) {
      final space =
          rune == 0x20 ||
          rune == 0xa0 ||
          rune == 0x1680 ||
          (rune >= 0x2000 && rune <= 0x200a) ||
          rune == 0x202f ||
          rune == 0x205f ||
          rune == 0x3000;
      if (space && (first || previousSpace)) return true;
      first = false;
      previousSpace = space;
    }
    return previousSpace;
  }

  /// Public dictionary lookup over only the current bounded recovery prefix.
  List<int> recoveryCandidates(List<String> dictionary) {
    if (!_recoveryWord || _disposed || _sealed || isEmpty || isComposing) {
      return [];
    }
    final result = <int>[];
    for (var i = 0; i < dictionary.length; i++) {
      if (dictionary[i].startsWith(value.text)) {
        result.add(i);
        if (result.length == 6) break;
      }
    }
    return result;
  }

  int? exactRecoveryWord(List<String> dictionary) {
    if (!_recoveryWord || _disposed || _sealed || isEmpty || isComposing) {
      return null;
    }
    final index = dictionary.indexOf(value.text);
    return index < 0 ? null : index;
  }

  void replaceRecoveryPrefix(String value) {
    if (!_recoveryWord ||
        value.length > 8 ||
        value.codeUnits.any((v) => v < 0x61 || v > 0x7a)) {
      throw ArgumentError('Invalid recovery prefix');
    }
    _replace(
      TextEditingValue(
        text: value,
        selection: TextSelection.collapsed(offset: value.length),
      ),
    );
  }

  /// Nonempty equality for live guidance, never native credential validation.
  bool matches(VaultPasswordController other) =>
      !_disposed &&
      !_sealed &&
      !other._disposed &&
      !other._sealed &&
      !isEmpty &&
      value.text == other.value.text;

  /// Live format guidance only; native code validates admitted credentials.
  ({bool length, bool letter, bool digit, bool symbol}) get rules {
    var letter = false;
    var digit = false;
    var symbol = false;
    for (var i = 0; i < length; i++) {
      final unit = value.text.codeUnitAt(i);
      final isLetter =
          (unit >= 0x41 && unit <= 0x5a) || (unit >= 0x61 && unit <= 0x7a);
      final isDigit = unit >= 0x30 && unit <= 0x39;
      letter |= isLetter;
      digit |= isDigit;
      symbol |= unit >= 0x21 && unit <= 0x7e && !isLetter && !isDigit;
    }
    return (
      length: length >= 8 && length <= 64,
      letter: letter,
      digit: digit,
      symbol: symbol,
    );
  }

  /// Transfers one bounded submission. The receiver must wipe the byte buffer.
  Uint8List takeBytes() {
    if ((_disposed || _sealed) && !_extraWord && !_recoveryWord) {
      return Uint8List(0);
    }
    if (_disposed ||
        _sealed ||
        isComposing ||
        (_extraWord && !extraWordWithinLimit)) {
      throw StateError('Secret input is not submittable');
    }
    if (_extraWord) {
      final bytes = utf8.encode(value.text);
      _sealed = true;
      clear();
      return bytes;
    }
    final bytes = Uint8List(length);
    for (var i = 0; i < bytes.length; i++) {
      bytes[i] = value.text.codeUnitAt(i);
    }
    _sealed = true;
    clear();
    return bytes;
  }

  @override
  void clear() {
    if (_disposed) return;
    final wasEmpty = value == _empty;
    super.value = _empty;
    if (wasEmpty && _sealed) notifyListeners();
  }

  /// Clear and seal before an owner exits; attached input clients close too.
  void retire() {
    if (_disposed || _sealed) return;
    _sealed = true;
    clear();
  }

  void _replace(TextEditingValue next) => value = next;

  @override
  set value(TextEditingValue next) {
    if (_disposed || _sealed) return;
    final text = next.text;
    final valid = _recoveryWord
        ? text.length <= 8 &&
              text.codeUnits.every((unit) => unit >= 0x61 && unit <= 0x7a)
        : _extraWord
        ? _validExtraWord(text)
        : text.length <= 64 &&
              text.codeUnits.every((unit) => unit >= 0x21 && unit <= 0x7e);
    if (valid) super.value = next;
  }

  @override
  void dispose() {
    _sealed = true;
    super.value = TextEditingValue.empty;
    _disposed = true;
    super.dispose();
  }
}

/// Bounded secret entry with a standard password editor and a recovery editor.
/// Mount and enable only after native safe-frame admission. The route removes
/// this widget on submit/revoke/exit; re-admission uses a fresh controller.
class VaultSecretTextField extends StatelessWidget {
  const VaultSecretTextField({
    super.key,
    required this.label,
    required this.controller,
    required this.enabled,
    this.error = false,
    this.identifier,
    this.semanticLabel,
    this.focusNode,
    this.onChanged,
    this.onSubmitted,
    this.onEmptyBackspace,
    this.recoveryPosition,
    this.showPasswordSuggestions = true,
    this.showKeyboardDismissAction = true,
    this.textInputAction = TextInputAction.done,
  });

  final String label;
  final VaultPasswordController controller;
  final bool enabled;
  final bool error;
  final int? recoveryPosition;

  /// iOS credential suggestions. Flutter autofill stays disabled in all cases.
  final bool showPasswordSuggestions;

  /// The floating keyboard-dismiss control, independent of suggestions.
  final bool showKeyboardDismissAction;

  /// A static public control role, never an input or operation identity.
  final String? identifier;

  /// Static public purpose when the visible label uses shorter interface copy.
  final String? semanticLabel;
  final FocusNode? focusNode;
  final VoidCallback? onChanged, onSubmitted, onEmptyBackspace;
  final TextInputAction textInputAction;

  @override
  Widget build(BuildContext context) => controller._recoveryWord
      ? _VaultRecoverySecretTextField(field: this)
      : _VaultStandardSecretTextField(field: this);
}

class _VaultRecoverySecretTextField extends StatefulWidget {
  const _VaultRecoverySecretTextField({required this.field});
  final VaultSecretTextField field;
  @override
  State<_VaultRecoverySecretTextField> createState() =>
      _VaultSecretTextFieldState();
}

class _VaultSecretTextFieldState extends State<_VaultRecoverySecretTextField>
    with WidgetsBindingObserver, TextInputClient {
  final _ownedFocusNode = FocusNode(debugLabel: 'VaultPassword');
  final _editorKey = GlobalKey();
  final _viewportKey = GlobalKey();
  final _caretKey = GlobalKey();
  final _scroll = ScrollController(keepScrollOffset: false);
  final _caretOpacity = ValueNotifier<double>(0);
  Timer? _caretTimer;
  bool _iosCaret = false;
  bool _tickersEnabled = true;
  int _caretFrame = 0;
  TextInputConnection? _connection;
  TextInputConnection? _preparingConnection, _preparedConnection;
  static const _keyboardChannel = MethodChannel(
    'com.keplr.vizor.vault/keyboard_toolbar',
  );
  bool _retired = false;
  bool _revealed = false;
  FocusNode get _focusNode => widget.field.focusNode ?? _ownedFocusNode;
  bool get _enabled =>
      widget.field.enabled &&
      !_retired &&
      !widget.field.controller._disposed &&
      !widget.field.controller._sealed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.field.controller.clear();
    widget.field.controller.addListener(_inputChanged);
    _focusNode.addListener(_focusChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _iosCaret = Theme.of(context).platform == TargetPlatform.iOS;
    _tickersEnabled = TickerMode.valuesOf(context).enabled;
    _restartCaretBlink();
  }

  // Flutter 3.50 EditableText's discrete iOS caret: hold for 500 ms,
  // fade out in four 37.5 ms steps, hold for 200 ms, then fade back in.
  // Android uses a 500 ms on/off interval. Like EditableText, reduced motion
  // does not suppress caret feedback. Only this value-free painter repaints.
  static const _iosCaretFrames = <(int, double)>[
    (537500, .75),
    (37500, .5),
    (37500, .25),
    (37500, 0),
    (237500, .25),
    (37500, .5),
    (37500, .75),
    (37500, 1),
  ];

  void _restartCaretBlink() {
    _stopCaretBlink();
    if (!_enabled ||
        !_focusNode.hasFocus ||
        !(_connection?.attached ?? false) ||
        !_tickersEnabled ||
        !widget.field.controller.value.selection.isCollapsed) {
      return;
    }
    _caretOpacity.value = 1;
    if (!EditableText.debugDeterministicCursor) _scheduleCaretTick();
  }

  void _scheduleCaretTick() {
    _caretTimer = Timer(
      _iosCaret
          ? Duration(microseconds: _iosCaretFrames[_caretFrame].$1)
          : const Duration(milliseconds: 500),
      () {
        if (_iosCaret) {
          _caretOpacity.value = _iosCaretFrames[_caretFrame].$2;
          _caretFrame = (_caretFrame + 1) % _iosCaretFrames.length;
        } else {
          _caretOpacity.value = 1 - _caretOpacity.value;
        }
        _scheduleCaretTick();
      },
    );
  }

  void _stopCaretBlink() {
    _caretTimer?.cancel();
    _caretTimer = null;
    _caretFrame = 0;
    _caretOpacity.value = 0;
  }

  @override
  void didUpdateWidget(_VaultRecoverySecretTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.field.controller != widget.field.controller) {
      _closeInput();
      oldWidget.field.controller.removeListener(_inputChanged);
      oldWidget.field.controller.clear();
      widget.field.controller.clear();
      widget.field.controller.addListener(_inputChanged);
      _retired = false;
      _revealed = false;
    }
    if (oldWidget.field.focusNode != widget.field.focusNode) {
      _closeInput();
      (oldWidget.field.focusNode ?? _ownedFocusNode).removeListener(
        _focusChanged,
      );
      _focusNode.addListener(_focusChanged);
    }
    if (!widget.field.enabled ||
        (oldWidget.field.label != widget.field.label &&
            !widget.field.controller._recoveryWord)) {
      _retire();
    }
    if ((oldWidget.field.textInputAction != widget.field.textInputAction ||
            oldWidget.field.showPasswordSuggestions !=
                widget.field.showPasswordSuggestions) &&
        _enabled &&
        _focusNode.hasFocus &&
        (_connection?.attached ?? false)) {
      if (_preparesKeyboard ||
          (defaultTargetPlatform == TargetPlatform.iOS &&
              !oldWidget.field.showPasswordSuggestions)) {
        // Reconfiguration resets UIKit traits. Replace the client while the
        // keyboard stays open, then prepare the new view before showing it.
        _closeInput();
        _openInput();
      } else {
        _connection!.updateConfig(_configuration);
      }
    }
  }

  void _inputChanged() {
    if (!mounted || widget.field.controller._disposed) return;
    if (widget.field.controller._sealed) {
      _retired = true;
      _revealed = false;
      _closeInput();
      _focusNode.unfocus();
    }
    if (_connection?.attached ?? false) {
      _connection!.setEditingState(widget.field.controller.value);
    }
    _restartCaretBlink();
    setState(() {});
  }

  void _focusChanged() {
    if (_focusNode.hasFocus && _enabled) {
      _openInput();
    } else {
      _closeInput();
    }
    if (mounted) setState(() {});
  }

  void _requestInput() {
    if (!_enabled) return;
    _focusNode.requestFocus();
    if (_focusNode.hasFocus) _openInput();
  }

  TextInputConfiguration get _configuration => TextInputConfiguration(
    viewId: View.of(context).viewId,
    // Android's engine ORs PASSWORD into this variation. Starting from
    // VISIBLE_PASSWORD would leave that visible variation set (0x90).
    inputType:
        defaultTargetPlatform == TargetPlatform.android &&
            !widget.field.controller._recoveryWord
        ? TextInputType.text
        : TextInputType.visiblePassword,
    obscureText:
        !widget.field.controller._recoveryWord ||
        defaultTargetPlatform != TargetPlatform.android,
    autocorrect: false,
    enableSuggestions: false,
    enableIMEPersonalizedLearning: false,
    enableInlinePrediction: false,
    enableInteractiveSelection: false,
    smartDashesType: SmartDashesType.disabled,
    smartQuotesType: SmartQuotesType.disabled,
    autofillConfiguration: AutofillConfiguration.disabled,
    inputAction: widget.field.textInputAction,
    keyboardAppearance: Theme.of(context).brightness,
  );

  void _openInput() {
    if (!_enabled) return;
    if (!(_connection?.attached ?? false)) {
      _connection = TextInput.attach(this, _configuration);
      _connection!.setEditingState(widget.field.controller.value);
    }
    final connection = _connection!;
    if (!_preparesKeyboard || identical(_preparedConnection, connection)) {
      connection.show();
      _restartCaretBlink();
    } else if (!identical(_preparingConnection, connection)) {
      _preparingConnection = connection;
      unawaited(_prepareKeyboardAndShow(connection));
    }
  }

  bool get _preparesKeyboard =>
      defaultTargetPlatform == TargetPlatform.iOS &&
      !widget.field.showPasswordSuggestions;

  Future<void> _prepareKeyboardAndShow(TextInputConnection connection) async {
    try {
      // attach() installs the secure UIKit input. Set its public content type
      // before show() lets UIKit choose credential AutoFill accessories.
      await _keyboardChannel.invokeMethod<void>('prepareSecretInput');
    } on PlatformException {
      if (identical(_connection, connection)) _closeInput();
      return;
    } on MissingPluginException {
      if (identical(_connection, connection)) _closeInput();
      return;
    } finally {
      if (identical(_preparingConnection, connection)) {
        _preparingConnection = null;
      }
    }
    if (!mounted ||
        !_enabled ||
        !_focusNode.hasFocus ||
        !_preparesKeyboard ||
        !identical(_connection, connection) ||
        !connection.attached) {
      return;
    }
    _preparedConnection = connection;
    connection.show();
    _restartCaretBlink();
  }

  void _closeInput() {
    _stopCaretBlink();
    final connection = _connection;
    _connection = null;
    _preparingConnection = null;
    _preparedConnection = null;
    if (connection?.attached ?? false) {
      connection!.setEditingState(TextEditingValue.empty);
      connection.close();
    }
  }

  void _retire() {
    if (_retired) return;
    _retired = true;
    _revealed = false;
    widget.field.controller._sealed = true;
    widget.field.controller.clear();
    _closeInput();
    _focusNode.unfocus();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _retire();
  }

  @override
  TextEditingValue? get currentTextEditingValue =>
      _enabled ? widget.field.controller.value : TextEditingValue.empty;

  @override
  AutofillScope? get currentAutofillScope => null;

  @override
  void updateEditingValue(TextEditingValue value) {
    if (!_enabled || !(_connection?.attached ?? false)) return;
    if (widget.field.controller._recoveryWord) {
      final trailingSpace = value.text.endsWith(' ');
      final text = trailingSpace
          ? value.text.substring(0, value.text.length - 1)
          : value.text;
      if (text.length > 8 ||
          text.codeUnits.any((v) => v < 0x61 || v > 0x7a) ||
          (trailingSpace && (text.isEmpty || !value.composing.isCollapsed))) {
        _connection?.setEditingState(widget.field.controller.value);
        return;
      }
      final previous = widget.field.controller.value;
      if (value == previous && value.text.isEmpty) {
        widget.field.onEmptyBackspace?.call();
        return;
      }
      widget.field.controller._replace(
        value.copyWith(
          text: text,
          selection: TextSelection.collapsed(
            offset: value.selection.extentOffset.clamp(0, text.length),
          ),
          composing: trailingSpace ? TextRange.empty : value.composing,
        ),
      );
      if (text != previous.text) widget.field.onChanged?.call();
      if (trailingSpace) widget.field.onSubmitted?.call();
      return;
    }
    // Bound entry before retaining it. Native validates the complete credential,
    // including minimum length and character classes, without normalization.
    if (widget.field.controller._extraWord
        ? !_validExtraWord(value.text)
        : value.text.length > 64 ||
              value.text.codeUnits.any((byte) => byte < 0x21 || byte > 0x7e)) {
      _connection?.setEditingState(widget.field.controller.value);
      return;
    }
    final changed = value.text != widget.field.controller.value.text;
    widget.field.controller._replace(
      value.copyWith(
        selection: TextSelection(
          baseOffset: value.selection.baseOffset.clamp(0, value.text.length),
          extentOffset: value.selection.extentOffset.clamp(
            0,
            value.text.length,
          ),
        ),
        composing: widget.field.controller._extraWord
            ? value.composing
            : TextRange.empty,
      ),
    );
    if (changed) widget.field.onChanged?.call();
  }

  void _deleteCharacter(DeleteCharacterIntent intent) {
    if (!_enabled ||
        !_focusNode.hasFocus ||
        !(_connection?.attached ?? false)) {
      return;
    }
    final value = widget.field.controller.value;
    final selection = value.selection;
    if (!selection.isValid) return;
    var start = selection.start;
    var end = selection.end;
    final boundary = CharacterBoundary(value.text);
    if (selection.isCollapsed) {
      if (intent.forward) {
        if (end == value.text.length) return;
        start = boundary.getLeadingTextBoundaryAt(start) ?? start;
        end = boundary.getTrailingTextBoundaryAt(end) ?? value.text.length;
      } else {
        if (start == 0) {
          if (widget.field.controller._recoveryWord) {
            widget.field.onEmptyBackspace?.call();
          }
          return;
        }
        end = boundary.getTrailingTextBoundaryAt(end - 1) ?? end;
        start = boundary.getLeadingTextBoundaryAt(start - 1) ?? 0;
      }
    } else {
      start = boundary.getLeadingTextBoundaryAt(start) ?? start;
      end = boundary.getTrailingTextBoundaryAt(end - 1) ?? end;
    }
    // Preserve whole Unicode characters, including surrogate pairs and clusters.
    updateEditingValue(
      TextEditingValue(
        text: value.text.replaceRange(start, end, ''),
        selection: TextSelection.collapsed(offset: start),
      ),
    );
  }

  @override
  void performAction(TextInputAction action) {
    if (!_enabled || !(_connection?.attached ?? false)) return;
    if (action == TextInputAction.done || action == TextInputAction.next) {
      if (widget.field.controller._recoveryWord &&
          widget.field.controller.isComposing) {
        return;
      }
      // Next may only move focus. An admitted submit calls takeBytes(), which
      // clears and seals synchronously before the route begins async work.
      widget.field.onSubmitted?.call();
    }
  }

  @override
  void connectionClosed() {
    if (_connection?.attached ?? false) {
      _connection!.connectionClosedReceived();
    }
    _connection = null;
    _retire();
  }

  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) {}

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {}

  @override
  void showAutocorrectionPromptRect(int start, int end) {}

  void _updateGeometry() {
    final editor = _editorKey.currentContext?.findRenderObject();
    final viewport = _viewportKey.currentContext?.findRenderObject();
    final caret = _caretKey.currentContext?.findRenderObject();
    if (!mounted ||
        !_enabled ||
        !(_connection?.attached ?? false) ||
        editor is! RenderBox ||
        viewport is! RenderBox ||
        caret is! RenderBox) {
      return;
    }
    if (_scroll.hasClients) {
      final x = caret.localToGlobal(Offset.zero, ancestor: viewport).dx;
      final delta = x < 0
          ? x
          : (x + caret.size.width - viewport.size.width).clamp(
              0.0,
              double.infinity,
            );
      final target = (_scroll.offset + delta).clamp(
        0.0,
        _scroll.position.maxScrollExtent,
      );
      if (target != _scroll.offset) {
        _scroll.jumpTo(target);
        WidgetsBinding.instance.addPostFrameCallback((_) => _updateGeometry());
        return;
      }
    }
    _connection!.setEditableSizeAndTransform(
      editor.size,
      editor.getTransformTo(null),
    );
    _connection!.setCaretRect(
      caret.localToGlobal(Offset.zero, ancestor: editor) & caret.size,
    );
    _connection!.setComposingRect(Rect.zero);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _closeInput();
    widget.field.controller.removeListener(_inputChanged);
    // A retired, already-empty controller has notified its owner before the
    // field leaves the tree. Do not notify that owner again during unmount.
    if (!widget.field.controller.isEmpty) widget.field.controller.clear();
    _focusNode.removeListener(_focusChanged);
    _ownedFocusNode.dispose();
    _scroll.dispose();
    _caretOpacity.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final length = widget.field.controller.length;
    final caret = widget.field.controller.value.selection.extentOffset.clamp(
      0,
      length,
    );
    final focused = _enabled && _focusNode.hasFocus;
    final visible = _revealed || widget.field.controller._recoveryWord;
    final recovery = widget.field.controller._recoveryWord;
    final placeholder = recovery && length == 0;
    final display = placeholder
        ? 'word ${widget.field.recoveryPosition ?? 1}'
        : visible
        ? widget.field.controller.value.text
        : '•' * length;
    final bodyStyle =
        (recovery
                ? context.type.word.copyWith(
                    fontSize: 22,
                    height: 28 / 22,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -.3,
                  )
                : context.type.body)
            .copyWith(color: placeholder ? c.inkTertiary : c.ink);
    // SF's body bullet is much smaller than UIKit's secure-entry dot. Match
    // its approximately 7pt circle / 10pt advance within the same 24pt line.
    // The same measured style drives painting, caret placement and scrolling.
    final style = !visible && Theme.of(context).platform == TargetPlatform.iOS
        ? bodyStyle.copyWith(fontSize: 34, height: 24 / 34, letterSpacing: -6)
        : bodyStyle;
    final painter = TextPainter(
      text: TextSpan(text: display, style: style),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final caretX = painter
        .getOffsetForCaret(TextPosition(offset: caret), Rect.zero)
        .dx;
    final textSize = painter.size;
    painter.dispose();
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateGeometry());
    final editor = ClipRect(
      key: _viewportKey,
      child: SelectionContainer.disabled(
        child: SingleChildScrollView(
          controller: _scroll,
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: textSize.width + 2,
            height: textSize.height,
            child: Stack(
              children: [
                Text(display, style: style, textDirection: TextDirection.ltr),
                Positioned(
                  left: caretX,
                  top: 0,
                  child: SizedBox(
                    key: _caretKey,
                    width: 2,
                    height: textSize.height,
                    child: RepaintBoundary(
                      child: CustomPaint(
                        painter: _SecretCaretPainter(_caretOpacity, c.ink),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final purpose = widget.field.semanticLabel ?? widget.field.label;
    return GestureDetector(
      onTap: _enabled ? _requestInput : null,
      excludeFromSemantics: true,
      behavior: HitTestBehavior.opaque,
      child: Container(
        key: _editorKey,
        constraints: BoxConstraints(minHeight: recovery ? 68 : 76),
        padding: recovery
            ? const EdgeInsets.fromLTRB(20, 8, 18, 8)
            : const EdgeInsets.fromLTRB(16, 10, 8, 7),
        decoration: ShapeDecoration(
          color: c.surface,
          shadows: recovery ? null : VaultShadows.raised(c),
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(
              recovery ? 20 : VaultRadius.row,
            ),
            side: BorderSide(
              color: recovery
                  ? Colors.transparent
                  : widget.field.error
                  ? c.danger
                  : focused
                  ? c.ink
                  : Colors.transparent,
              width: VaultStroke.outline,
            ),
          ),
        ),
        child: Row(
          children: [
            if (recovery) ...[
              ExcludeSemantics(
                child: SizedBox(
                  width: 30,
                  child: Text(
                    '${widget.field.recoveryPosition ?? 1}',
                    style: context.type.headline.copyWith(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      height: 22 / 18,
                      color: c.inkTertiary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: Semantics(
                identifier: widget.field.identifier,
                label: purpose,
                // A native text-field proxy can expose live input despite an
                // empty Dart value. The public purpose remains a button.
                button: true,
                enabled: _enabled,
                focusable: _enabled,
                focused: focused,
                onTap: _enabled ? _requestInput : null,
                excludeSemantics: true,
                child: Actions(
                  actions: <Type, Action<Intent>>{
                    DeleteCharacterIntent:
                        CallbackAction<DeleteCharacterIntent>(
                          onInvoke: (intent) {
                            _deleteCharacter(intent);
                            return null;
                          },
                        ),
                  },
                  child: Focus(
                    focusNode: _focusNode,
                    canRequestFocus: _enabled,
                    includeSemantics: false,
                    child: recovery
                        ? Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: editor,
                          )
                        : VaultSecretFieldContent(
                            label: widget.field.label,
                            valueStyle: style,
                            showPlaceholder: length == 0 && !_retired,
                            child: editor,
                          ),
                  ),
                ),
              ),
            ),
            if (!widget.field.controller._recoveryWord)
              Pressable(
                semanticLabel:
                    '${_revealed ? 'Hide' : 'Show'} ${purpose.toLowerCase()}',
                onPressed: _enabled
                    ? () {
                        setState(() => _revealed = !_revealed);
                        _requestInput();
                      }
                    : null,
                child: SizedBox.square(
                  dimension: 48,
                  child: Icon(
                    _revealed ? VaultIcons.eyeOff : VaultIcons.eye,
                    size: 22,
                    color: c.inkSecondary,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _SecretCaretPainter extends CustomPainter {
  _SecretCaretPainter(this.opacity, this.color) : super(repaint: opacity);

  final ValueListenable<double> opacity;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (opacity.value == 0) return;
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = color.withValues(alpha: color.a * opacity.value),
    );
  }

  @override
  bool shouldRepaint(_SecretCaretPainter oldDelegate) =>
      oldDelegate.opacity != opacity || oldDelegate.color != color;
}
