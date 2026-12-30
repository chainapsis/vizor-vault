import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import '../theme/tokens.dart';
import '../theme/vault_icons.dart';
import 'pressable.dart';

bool _validPassphraseAccount(String value) {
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

/// Current password input only: no restoration or editing history.
/// The route owns this controller and disposes it when its native owner retires.
class VaultPasswordController extends ChangeNotifier {
  VaultPasswordController() : _passphraseAccount = false, _recoveryWord = false;
  VaultPasswordController.passphraseAccount()
    : _passphraseAccount = true,
      _recoveryWord = false;
  VaultPasswordController.recoveryWord()
    : _passphraseAccount = false,
      _recoveryWord = true;
  final bool _passphraseAccount, _recoveryWord;
  // Android drops printable hardware keys when its editor has no selection.
  static const _empty = TextEditingValue(
    selection: TextSelection.collapsed(offset: 0),
  );
  TextEditingValue _value = _empty;
  bool _disposed = false;
  bool _sealed = false;

  int get length => _value.text.length;
  bool get isEmpty => length == 0;
  bool get isComposing =>
      _value.composing.isValid && !_value.composing.isCollapsed;
  int get _utf8ByteLength => _value.text.runes.fold<int>(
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
  );
  bool get passphraseAccountWithinLimit => _utf8ByteLength <= 256;
  bool get hasSpaceWarning {
    var first = true, previousSpace = false;
    for (final rune in _value.text.runes) {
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
    // The BIP-39 dictionary is sorted. Matching entries form one range,
    // with an exact match first if present. Never keep a prefix cache.
    var low = 0;
    var high = dictionary.length;
    while (low < high) {
      final middle = (low + high) >> 1;
      if (dictionary[middle].compareTo(_value.text) < 0) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    final result = <int>[];
    for (var i = low; i < dictionary.length && result.length < 5; i++) {
      if (!dictionary[i].startsWith(_value.text)) break;
      result.add(i);
    }
    return result;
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

  /// Edits only the active secret field, at the existing caret, without an IME.
  /// Null means delete the preceding character.
  bool editPassword(int? code) {
    if (_disposed || _sealed || isComposing) {
      return false;
    }
    final selection = _value.selection;
    if (!selection.isValid || !selection.isCollapsed) return false;
    final end = selection.extentOffset;
    if (end > length) return false;
    if (code == null) {
      if (end == 0) return false;
    } else if (_recoveryWord) {
      if (code < 0x61 || code > 0x7a || length >= 8) return false;
    } else if (_passphraseAccount) {
      if (code < 0x20 || code > 0x7e || _utf8ByteLength >= 256) return false;
    } else {
      if (code < 0x21 || code > 0x7e || length >= 64) return false;
    }
    final start = code == null ? end - 1 : end;
    final insert = code == null ? '' : String.fromCharCode(code);
    _replace(
      TextEditingValue(
        text: _value.text.replaceRange(start, end, insert),
        selection: TextSelection.collapsed(offset: start + insert.length),
      ),
    );
    return true;
  }

  /// Nonempty equality for live guidance, never native credential validation.
  bool matches(VaultPasswordController other) =>
      !_disposed &&
      !_sealed &&
      !other._disposed &&
      !other._sealed &&
      !isEmpty &&
      _value.text == other._value.text;

  /// Live format guidance only; native code validates admitted credentials.
  ({bool length, bool letter, bool digit, bool symbol}) get rules {
    var letter = false;
    var digit = false;
    var symbol = false;
    for (var i = 0; i < length; i++) {
      final unit = _value.text.codeUnitAt(i);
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
    if ((_disposed || _sealed) && !_passphraseAccount && !_recoveryWord) {
      return Uint8List(0);
    }
    if (_disposed ||
        _sealed ||
        isComposing ||
        (_passphraseAccount && !passphraseAccountWithinLimit)) {
      throw StateError('Secret input is not submittable');
    }
    if (_passphraseAccount) {
      final bytes = utf8.encode(_value.text);
      _sealed = true;
      clear();
      return bytes;
    }
    final bytes = Uint8List(length);
    for (var i = 0; i < bytes.length; i++) {
      bytes[i] = _value.text.codeUnitAt(i);
    }
    _sealed = true;
    clear();
    return bytes;
  }

  void clear() {
    if (_disposed) return;
    final changed = _value != _empty;
    _value = _empty;
    if (changed || _sealed) notifyListeners();
  }

  /// Clear and seal before an owner exits; attached input clients close too.
  void retire() {
    if (_disposed || _sealed) return;
    _sealed = true;
    clear();
  }

  void _replace(TextEditingValue value) {
    if (_disposed || _sealed || value == _value) return;
    _value = value;
    notifyListeners();
  }

  @override
  void dispose() {
    _value = TextEditingValue.empty;
    _sealed = true;
    _disposed = true;
    super.dispose();
  }
}

/// Secret input without EditableText's retained UndoHistory.
/// Mount and enable only after native safe-frame admission. The route removes
/// this widget on submit/revoke/exit; re-admission uses a fresh controller.
class VaultSecretTextField extends StatefulWidget {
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
    this.useVaultKeyboard = false,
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
  final bool useVaultKeyboard;

  /// A static public control role, never an input or operation identity.
  final String? identifier;

  /// Static public purpose when the visible label uses shorter interface copy.
  final String? semanticLabel;
  final FocusNode? focusNode;
  final VoidCallback? onChanged, onSubmitted, onEmptyBackspace;
  final TextInputAction textInputAction;

  @override
  State<VaultSecretTextField> createState() => _VaultSecretTextFieldState();
}

class _VaultSecretTextFieldState extends State<VaultSecretTextField>
    with WidgetsBindingObserver, TextInputClient {
  final _ownedFocusNode = FocusNode(debugLabel: 'VaultPassword');
  final _editorKey = GlobalKey();
  final _viewportKey = GlobalKey();
  final _caretKey = GlobalKey();
  final _scroll = ScrollController(keepScrollOffset: false);
  final _caretOpacity = ValueNotifier<double>(0);
  // Only retain layout for mask glyphs, never revealed text or recovery words.
  TextPainter? _maskPainter;
  (int, int)? _paintedMask;
  Timer? _caretTimer;
  bool _iosCaret = false;
  bool _tickersEnabled = true;
  int _caretFrame = 0;
  TextInputConnection? _connection;
  TextEditingValue? _lastPlatformValue;
  double? _floatingStartX, _floatingOriginX;
  int? _floatingPreview;
  TextInputConnection? _preparingConnection, _preparedConnection;
  static const _keyboardChannel = MethodChannel(
    'com.keplr.vizor.vault/keyboard_toolbar',
  );
  bool _retired = false;
  bool _transientInactive = false;
  bool _revealed = false;
  FocusNode get _focusNode => widget.focusNode ?? _ownedFocusNode;
  bool get _enabled =>
      widget.enabled &&
      !_retired &&
      !_transientInactive &&
      !widget.controller._disposed &&
      !widget.controller._sealed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.controller.clear();
    widget.controller.addListener(_inputChanged);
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
        (!widget.useVaultKeyboard && !(_connection?.attached ?? false)) ||
        !_tickersEnabled ||
        !widget.controller._value.selection.isCollapsed) {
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
  void didUpdateWidget(VaultSecretTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _closeInput();
      oldWidget.controller.removeListener(_inputChanged);
      oldWidget.controller.clear();
      widget.controller.clear();
      widget.controller.addListener(_inputChanged);
      _retired = false;
      _revealed = false;
    }
    if (oldWidget.focusNode != widget.focusNode) {
      _closeInput();
      (oldWidget.focusNode ?? _ownedFocusNode).removeListener(_focusChanged);
      _focusNode.addListener(_focusChanged);
    }
    if (!widget.enabled &&
        (widget.controller._passphraseAccount ||
            widget.controller._recoveryWord)) {
      _concealDraft();
    } else if (!widget.enabled ||
        (oldWidget.label != widget.label && !widget.controller._recoveryWord)) {
      _retire();
    }
    if (oldWidget.useVaultKeyboard != widget.useVaultKeyboard) {
      if (widget.useVaultKeyboard) {
        _closeInput();
        if (_enabled && _focusNode.hasFocus) _restartCaretBlink();
      } else {
        if (!widget.controller.isEmpty) {
          widget.controller.clear();
        }
        if (_enabled && _focusNode.hasFocus) {
          _openInput();
        }
      }
    }
    if ((oldWidget.textInputAction != widget.textInputAction ||
            oldWidget.showPasswordSuggestions !=
                widget.showPasswordSuggestions) &&
        _enabled &&
        _focusNode.hasFocus &&
        (_connection?.attached ?? false)) {
      if (defaultTargetPlatform == TargetPlatform.iOS &&
          (!widget.showPasswordSuggestions ||
              !oldWidget.showPasswordSuggestions)) {
        // Replace the client to refresh UIKit traits, including the return key.
        // Only secure inputs need preparation before showing the new view.
        _closeInput();
        _openInput();
      } else {
        _connection!.updateConfig(_configuration);
      }
    }
  }

  void _inputChanged() {
    if (!mounted || widget.controller._disposed) return;
    if (widget.controller._sealed) {
      _retired = true;
      _revealed = false;
      _closeInput();
      _focusNode.unfocus();
    }
    _cancelFloatingCursor();
    final value = widget.controller._value;
    _sendEditingState(value);
    _restartCaretBlink();
    // Composition updates still notify the owner (e.g. submit eligibility).
    // The mask only depends on length and the caret's logical position.
    if (!_retired &&
        _paintedMask == (value.text.length, value.selection.extentOffset)) {
      return;
    }
    setState(() {});
  }

  void _sendEditingState(TextEditingValue value) {
    if ((_connection?.attached ?? false) && value != _lastPlatformValue) {
      _connection!.setEditingState(value);
      _lastPlatformValue = value;
    }
  }

  void _rejectEdit() {
    final previous = widget.controller._value;
    // The rejected platform edit may have ended composition. Do not restore a
    // stale composing range while rolling its text back to the bounded value.
    final rollback = previous.copyWith(composing: TextRange.empty);
    if (rollback != previous) widget.controller._replace(rollback);
    _sendEditingState(rollback);
  }

  ({String text, TextStyle style}) _paintedText() {
    final recovery = widget.controller._recoveryWord;
    final visible = _revealed || recovery;
    final placeholder = recovery && widget.controller.isEmpty;
    final text = _transientInactive
        ? ''
        : placeholder
        ? 'word ${widget.recoveryPosition ?? 1}'
        : visible
        ? widget.controller._value.text
        : '•' * widget.controller.length;
    final body =
        (recovery
                ? context.type.word.copyWith(
                    fontSize: 22,
                    height: 28 / 22,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -.3,
                  )
                : context.type.body)
            .copyWith(
              color: placeholder
                  ? context.colors.inkTertiary
                  : context.colors.ink,
            );
    return (
      text: text,
      style: !visible && Theme.of(context).platform == TargetPlatform.iOS
          ? body.copyWith(fontSize: 34, height: 24 / 34, letterSpacing: -6)
          : body,
    );
  }

  TextPainter _layoutText([({String text, TextStyle style})? display]) {
    final painted = display ?? _paintedText();
    final masked = !_revealed && !widget.controller._recoveryWord;
    final painter =
        (masked ? _maskPainter : null) ??
        TextPainter(textDirection: TextDirection.ltr);
    if (masked) _maskPainter = painter;
    return painter
      ..text = TextSpan(text: painted.text, style: painted.style)
      ..textScaler = MediaQuery.textScalerOf(context)
      ..layout();
  }

  void _releaseLayout(TextPainter painter) {
    if (!identical(painter, _maskPainter)) painter.dispose();
  }

  int _snapCaret(int offset) {
    final text = widget.controller._value.text;
    offset = offset.clamp(0, text.length);
    if (offset == 0 || offset == text.length) return offset;
    final boundary = CharacterBoundary(text);
    final leading = boundary.getLeadingTextBoundaryAt(offset) ?? 0;
    if (leading == offset) return offset;
    final trailing = boundary.getTrailingTextBoundaryAt(offset) ?? text.length;
    return offset - leading <= trailing - offset ? leading : trailing;
  }

  int _caretAtX(TextPainter painter, double x) => _snapCaret(
    painter.getPositionForOffset(Offset(x, painter.height / 2)).offset,
  );

  void _clearPersistentRange(Duration _) {
    if (!mounted ||
        !_enabled ||
        !_allowImeRange ||
        !(_connection?.attached ?? false)) {
      return;
    }
    final value = widget.controller._value;
    if (!value.selection.isCollapsed && value.composing.isCollapsed) {
      _moveCaret(value.selection.extentOffset);
    }
  }

  void _moveCaret(int offset) {
    final value = widget.controller._value;
    final moved = value.copyWith(
      selection: TextSelection.collapsed(offset: _snapCaret(offset)),
      composing: TextRange.empty,
    );
    if (moved == value) {
      _restartCaretBlink();
      return;
    }
    widget.controller._replace(moved);
  }

  void _placeCaret(Offset globalPosition) {
    if (!_enabled) return;
    _requestInput();
    final viewport = _viewportKey.currentContext?.findRenderObject();
    if (viewport is! RenderBox) return;
    final painter = _layoutText();
    final int offset;
    try {
      final x =
          viewport.globalToLocal(globalPosition).dx +
          (_scroll.hasClients ? _scroll.offset : 0);
      offset = _caretAtX(painter, x);
    } finally {
      _releaseLayout(painter);
    }
    _moveCaret(offset);
  }

  void _cancelFloatingCursor() {
    _floatingStartX = _floatingOriginX = null;
    _floatingPreview = null;
  }

  void _focusChanged() {
    if (_focusNode.hasFocus && _enabled) {
      _openInput();
    } else {
      if (widget.useVaultKeyboard) _revealed = false;
      _closeInput();
    }
    if (mounted) setState(() {});
  }

  void _requestInput() {
    if (!_enabled) return;
    _focusNode.requestFocus();
    if (_focusNode.hasFocus) _openInput();
  }

  // UIKit secure entry restricts keyboard languages. Keep passphrases
  // masked in _paintedText while allowing the system IME to compose Unicode.
  bool get _obscureText => switch (defaultTargetPlatform) {
    TargetPlatform.iOS => !widget.controller._passphraseAccount,
    TargetPlatform.android => !widget.controller._recoveryWord,
    _ => true,
  };

  // Flutter iOS gates UITextInput.selectedTextRange on this flag. A Korean
  // keyboard replaces multiple characters with select/delete/insert. This
  // editor still has only a caret, with no selection UI or clipboard actions.
  bool get _allowImeRange =>
      defaultTargetPlatform == TargetPlatform.iOS &&
      widget.controller._passphraseAccount;

  TextInputConfiguration get _configuration => TextInputConfiguration(
    viewId: View.of(context).viewId,
    // UIKit maps visiblePassword to an ASCII keyboard. Android adds
    // PASSWORD to obscured text, so start from the plain variation.
    inputType:
        widget.controller._passphraseAccount ||
            (defaultTargetPlatform == TargetPlatform.android &&
                !widget.controller._recoveryWord)
        ? TextInputType.text
        : TextInputType.visiblePassword,
    obscureText: _obscureText,
    autocorrect: false,
    enableSuggestions: false,
    enableIMEPersonalizedLearning: false,
    enableInlinePrediction: false,
    enableInteractiveSelection: _allowImeRange,
    smartDashesType: SmartDashesType.disabled,
    smartQuotesType: SmartQuotesType.disabled,
    autofillConfiguration: AutofillConfiguration.disabled,
    inputAction: widget.textInputAction,
    keyboardAppearance: Theme.of(context).brightness,
  );

  KeyEventResult _vaultKey(FocusNode node, KeyEvent event) {
    final keyboard = HardwareKeyboard.instance;
    if (!_enabled ||
        !node.hasPrimaryFocus ||
        event is! KeyDownEvent ||
        event.synthesized ||
        keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      widget.onSubmitted?.call();
      return KeyEventResult.handled;
    }
    int? code;
    if (key != LogicalKeyboardKey.backspace) {
      final character = event.character;
      if (character == null || character.length != 1) {
        return KeyEventResult.ignored;
      }
      code = character.codeUnitAt(0);
    }
    if (code == null &&
        widget.controller._recoveryWord &&
        widget.controller.isEmpty) {
      widget.onEmptyBackspace?.call();
      return KeyEventResult.handled;
    }
    if (widget.controller.editPassword(code)) widget.onChanged?.call();
    return KeyEventResult.handled;
  }

  void _openInput() {
    if (!_enabled) return;
    if (widget.useVaultKeyboard) {
      _restartCaretBlink();
      return;
    }
    if (!(_connection?.attached ?? false)) {
      _connection = TextInput.attach(this, _configuration);
      _lastPlatformValue = null;
      _sendEditingState(widget.controller._value);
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
      _obscureText &&
      !widget.showPasswordSuggestions;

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
    _maskPainter?.dispose();
    _maskPainter = null;
    _paintedMask = null;
    final connection = _connection;
    final lastValue = _lastPlatformValue;
    _connection = null;
    _lastPlatformValue = null;
    _cancelFloatingCursor();
    _preparingConnection = null;
    _preparedConnection = null;
    if (connection?.attached ?? false) {
      if (lastValue != TextEditingValue.empty) {
        connection!.setEditingState(TextEditingValue.empty);
      }
      connection!.close();
    }
  }

  void _retire() {
    if (_retired) return;
    _retired = true;
    _revealed = false;
    widget.controller._sealed = true;
    widget.controller.clear();
    _closeInput();
    _focusNode.unfocus();
  }

  void _concealDraft() {
    _revealed = false;
    _closeInput();
    _focusNode.unfocus();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive &&
        (widget.controller._recoveryWord ||
            widget.controller._passphraseAccount)) {
      // The draft survives a transient overlay; its reveal and IME do not.
      _transientInactive = true;
      _concealDraft();
      if (mounted) setState(() {});
    } else if (state == AppLifecycleState.resumed && _transientInactive) {
      setState(() => _transientInactive = false);
    } else if (state != AppLifecycleState.resumed) {
      _retire();
    }
  }

  @override
  TextEditingValue? get currentTextEditingValue =>
      _enabled ? widget.controller._value : TextEditingValue.empty;

  @override
  AutofillScope? get currentAutofillScope => null;

  @override
  void updateEditingValue(TextEditingValue value) =>
      _applyEditingValue(value, fromPlatform: true);

  void _applyEditingValue(TextEditingValue value, {bool fromPlatform = false}) {
    if (!_enabled || !(_connection?.attached ?? false)) return;
    if (fromPlatform) _lastPlatformValue = value;
    final controller = widget.controller;
    final previous = controller._value;
    final recovery = controller._recoveryWord;
    final trailingSpace = recovery && value.text.endsWith(' ');
    final text = trailingSpace
        ? value.text.substring(0, value.text.length - 1)
        : value.text;
    if (recovery) {
      if (text.length > 8 ||
          text.codeUnits.any((v) => v < 0x61 || v > 0x7a) ||
          (trailingSpace && (text.isEmpty || !value.composing.isCollapsed))) {
        _rejectEdit();
        return;
      }
      if (value == previous && text.isEmpty) {
        widget.onEmptyBackspace?.call();
        return;
      }
    } else if (controller._passphraseAccount
        ? !_validPassphraseAccount(text)
        : text.length > 64 ||
              text.codeUnits.any((byte) => byte < 0x21 || byte > 0x7e)) {
      _rejectEdit();
      return;
    }

    // The IME owns valid edits. Reconstructing the selection drops affinity
    // and directionality and can interrupt an in-progress Hangul syllable.
    final selection = value.selection;
    final extent = selection.extentOffset.clamp(0, text.length);
    final base = recovery ? extent : selection.baseOffset.clamp(0, text.length);
    final composing =
        (controller._passphraseAccount || recovery) &&
            !trailingSpace &&
            value.isComposingRangeValid
        ? value.composing
        : TextRange.empty;
    final corrected =
        trailingSpace ||
        base != selection.baseOffset ||
        extent != selection.extentOffset ||
        composing != value.composing;
    final accepted = corrected
        ? value.copyWith(
            text: text,
            selection: selection.copyWith(
              baseOffset: base,
              extentOffset: extent,
            ),
            composing: composing,
          )
        : value;
    controller._replace(accepted);
    if (_allowImeRange && !accepted.selection.isCollapsed) {
      // Do not echo a selection correction between UIKit's select and delete.
      // Never retain the editing value in a pending frame callback.
      WidgetsBinding.instance.scheduleFrameCallback(_clearPersistentRange);
    }
    // A correction back to the existing value emits no controller notification.
    if (corrected && accepted == previous) _sendEditingState(accepted);
    if (text != previous.text) widget.onChanged?.call();
    if (trailingSpace) widget.onSubmitted?.call();
  }

  void _deleteCharacter(DeleteCharacterIntent intent) {
    if (!_enabled ||
        !_focusNode.hasFocus ||
        !(_connection?.attached ?? false)) {
      return;
    }
    final value = widget.controller._value;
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
          if (widget.controller._recoveryWord) widget.onEmptyBackspace?.call();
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
    _applyEditingValue(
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
      if (widget.controller._recoveryWord && widget.controller.isComposing) {
        return;
      }
      // Next may only move focus. An admitted submit calls takeBytes(), which
      // clears and seals synchronously before the route begins async work.
      widget.onSubmitted?.call();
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
  void updateFloatingCursor(RawFloatingCursorPoint point) {
    if (!_enabled ||
        !_focusNode.hasFocus ||
        !(_connection?.attached ?? false)) {
      return;
    }
    if (point.state == FloatingCursorDragState.End) {
      final preview = _floatingPreview;
      _cancelFloatingCursor();
      if (preview != null) _moveCaret(preview);
      return;
    }
    final painter = _layoutText();
    final previous = _floatingPreview;
    try {
      if (point.state == FloatingCursorDragState.Start) {
        final offset = _snapCaret(
          widget.controller._value.selection.extentOffset,
        );
        _floatingStartX = painter
            .getOffsetForCaret(TextPosition(offset: offset), Rect.zero)
            .dx;
        _floatingOriginX = point.offset?.dx ?? 0;
        _floatingPreview = offset;
        _stopCaretBlink();
        _caretOpacity.value = 1;
      } else if (_floatingStartX != null &&
          _floatingOriginX != null &&
          point.offset != null) {
        // The rightmost painted caret can precede the measured width (mask
        // letter spacing), and need not be the last logical offset (RTL text).
        final maximum = widget.controller.isEmpty
            ? 0.0
            : painter
                  .getOffsetForCaret(
                    TextPosition(offset: _caretAtX(painter, painter.width)),
                    Rect.zero,
                  )
                  .dx;
        final raw = _floatingStartX! + point.offset!.dx - _floatingOriginX!;
        final bounded = raw.clamp(0.0, maximum);
        if (raw != bounded) {
          // Discard overshoot so reversing at either end responds immediately.
          _floatingStartX = bounded;
          _floatingOriginX = point.offset!.dx;
        }
        _floatingPreview = _caretAtX(painter, bounded);
      }
      if (_floatingPreview != previous) setState(() {});
    } finally {
      _releaseLayout(painter);
    }
  }

  @override
  void showAutocorrectionPromptRect(int start, int end) {}

  void _updateGeometry() {
    final viewport = _viewportKey.currentContext?.findRenderObject();
    final caret = _caretKey.currentContext?.findRenderObject();
    if (!mounted ||
        !_enabled ||
        !_focusNode.hasFocus ||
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
    final connection = _connection;
    if (connection == null || !connection.attached) return;
    final editor = _editorKey.currentContext?.findRenderObject();
    if (editor is! RenderBox) return;
    connection.setEditableSizeAndTransform(
      editor.size,
      editor.getTransformTo(null),
    );
    connection.setCaretRect(
      caret.localToGlobal(Offset.zero, ancestor: editor) & caret.size,
    );
    connection.setComposingRect(Rect.zero);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _closeInput();
    widget.controller.removeListener(_inputChanged);
    // A retired, already-empty controller has notified its owner before the
    // field leaves the tree. Do not notify that owner again during unmount.
    if (!widget.controller.isEmpty) widget.controller.clear();
    _focusNode.removeListener(_focusChanged);
    _ownedFocusNode.dispose();
    _scroll.dispose();
    _caretOpacity.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final length = widget.controller.length;
    final caret =
        (_floatingPreview ?? widget.controller._value.selection.extentOffset)
            .clamp(0, length);
    final focused = _enabled && _focusNode.hasFocus;
    final recovery = widget.controller._recoveryWord;
    final painted = _paintedText();
    final display = painted.text, style = painted.style;
    _paintedMask = !_revealed && !recovery ? (length, caret) : null;
    final painter = _layoutText(painted);
    final caretX = painter
        .getOffsetForCaret(TextPosition(offset: caret), Rect.zero)
        .dx;
    final textSize = painter.size;
    _releaseLayout(painter);
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateGeometry());
    final purpose = widget.semanticLabel ?? widget.label;
    return GestureDetector(
      onTapUp: _enabled
          ? (details) => _placeCaret(details.globalPosition)
          : null,
      onLongPressStart: _enabled
          ? (details) => _placeCaret(details.globalPosition)
          : null,
      onLongPressMoveUpdate: _enabled
          ? (details) => _placeCaret(details.globalPosition)
          : null,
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
                  : widget.error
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
                    '${widget.recoveryPosition ?? 1}',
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
                identifier: widget.identifier,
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
                    onKeyEvent: widget.useVaultKeyboard ? _vaultKey : null,
                    canRequestFocus: _enabled,
                    includeSemantics: false,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!recovery)
                          Text(
                            widget.label,
                            style: context.type.footnote.copyWith(
                              color: c.inkSecondary,
                            ),
                          ),
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: ClipRect(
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
                                      Text(
                                        display,
                                        style: style,
                                        textDirection: TextDirection.ltr,
                                      ),
                                      Positioned(
                                        left: caretX,
                                        top: 0,
                                        child: SizedBox(
                                          key: _caretKey,
                                          width: 2,
                                          height: textSize.height,
                                          child: RepaintBoundary(
                                            child: CustomPaint(
                                              painter: _SecretCaretPainter(
                                                _caretOpacity,
                                                c.ink,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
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
              ),
            ),
            if (!widget.controller._recoveryWord)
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
