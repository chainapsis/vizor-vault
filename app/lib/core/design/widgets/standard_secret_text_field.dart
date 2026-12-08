part of 'secret_text_field.dart';

/// The framework owns editing, cursor gestures and the active editing history.
/// The surrounding field retains its public geometry and value-free purpose.
class _VaultStandardSecretTextField extends StatefulWidget {
  const _VaultStandardSecretTextField({required this.field});
  final VaultSecretTextField field;
  @override
  State<_VaultStandardSecretTextField> createState() =>
      _VaultStandardSecretTextFieldState();
}

class _VaultStandardSecretTextFieldState
    extends State<_VaultStandardSecretTextField>
    with WidgetsBindingObserver {
  final _ownedFocusNode = FocusNode(debugLabel: 'VaultPassword');
  final _scrollController = ScrollController(keepScrollOffset: false);
  bool _retired = false, _revealed = false;
  bool _oneTimeCode = false, _autofillDiscarded = false;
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

  void _inputChanged() {
    if (!mounted || widget.field.controller._disposed) return;
    if (widget.field.controller._sealed) {
      _retired = true;
      _revealed = false;
      _focusNode.unfocus();
      _discardAutofill();
    }
    setState(() {});
  }

  void _focusChanged() {
    if (mounted) setState(() {});
  }

  void _deleteCharacter(DeleteCharacterIntent intent) {
    if (!_enabled || !_focusNode.hasFocus) return;
    final value = widget.field.controller.value;
    final selection = value.selection;
    if (!selection.isValid) return;
    var start = selection.start, end = selection.end;
    final boundary = CharacterBoundary(value.text);
    if (selection.isCollapsed) {
      if (intent.forward) {
        if (end == value.text.length) return;
        start = boundary.getLeadingTextBoundaryAt(start) ?? start;
        end = boundary.getTrailingTextBoundaryAt(end) ?? value.text.length;
      } else {
        if (start == 0) return;
        end = boundary.getTrailingTextBoundaryAt(end - 1) ?? end;
        start = boundary.getLeadingTextBoundaryAt(start - 1) ?? 0;
      }
    } else {
      start = boundary.getLeadingTextBoundaryAt(start) ?? start;
      end = boundary.getTrailingTextBoundaryAt(end - 1) ?? end;
    }
    // Keep the existing extra-word Unicode deletion boundary. The standard
    // obscured editor otherwise deletes one code point of a grapheme cluster.
    widget.field.controller.value = TextEditingValue(
      text: value.text.replaceRange(start, end, ''),
      selection: TextSelection.collapsed(offset: start),
    );
    widget.field.onChanged?.call();
  }

  void _retire() {
    if (_retired) return;
    _retired = true;
    _revealed = false;
    widget.field.controller.retire();
    _focusNode.unfocus();
    _discardAutofill();
  }

  void _discardAutofill() {
    if (!_oneTimeCode || _autofillDiscarded) return;
    _autofillDiscarded = true;
    TextInput.finishAutofillContext(shouldSave: false);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _retire();
      if (mounted) setState(() {});
    }
  }

  @override
  void didUpdateWidget(_VaultStandardSecretTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.field.controller != widget.field.controller) {
      _focusNode.unfocus();
      oldWidget.field.controller.removeListener(_inputChanged);
      oldWidget.field.controller.clear();
      widget.field.controller.clear();
      widget.field.controller.addListener(_inputChanged);
      _retired = false;
      _revealed = false;
      _autofillDiscarded = false;
    }
    if (oldWidget.field.focusNode != widget.field.focusNode) {
      (oldWidget.field.focusNode ?? _ownedFocusNode).removeListener(
        _focusChanged,
      );
      _focusNode.addListener(_focusChanged);
    }
    if (!widget.field.enabled || oldWidget.field.label != widget.field.label) {
      _retire();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.field.controller.removeListener(_inputChanged);
    _focusNode.removeListener(_focusChanged);
    _retire();
    _ownedFocusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final ios = Theme.of(context).platform == TargetPlatform.iOS;
    _oneTimeCode = ios && !widget.field.showPasswordSuggestions;
    final purpose = widget.field.semanticLabel ?? widget.field.label;
    final style = !_revealed && ios
        ? context.type.body.copyWith(
            fontSize: 34,
            height: 24 / 34,
            letterSpacing: -6,
          )
        : context.type.body;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTap: _enabled ? _focusNode.requestFocus : null,
      child: Container(
        constraints: const BoxConstraints(minHeight: 76),
        padding: const EdgeInsets.fromLTRB(16, 10, 8, 7),
        decoration: ShapeDecoration(
          color: colors.surface,
          shadows: VaultShadows.raised(colors),
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(VaultRadius.row),
            side: BorderSide(
              color: widget.field.error
                  ? colors.danger
                  : _enabled && _focusNode.hasFocus
                  ? colors.ink
                  : Colors.transparent,
              width: VaultStroke.outline,
            ),
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                identifier: widget.field.identifier,
                label: purpose,
                button: true,
                enabled: _enabled,
                focusable: _enabled,
                focused: _enabled && _focusNode.hasFocus,
                onTap: _enabled ? _focusNode.requestFocus : null,
                excludeSemantics: true,
                child: VaultSecretFieldContent(
                  label: widget.field.label,
                  valueStyle: style,
                  showPlaceholder: widget.field.controller.isEmpty && !_retired,
                  child: _retired
                      ? SizedBox(
                          height: MediaQuery.textScalerOf(context).scale(24),
                        )
                      : Actions(
                          actions: <Type, Action<Intent>>{
                            DeleteCharacterIntent:
                                CallbackAction<DeleteCharacterIntent>(
                                  onInvoke: (intent) {
                                    _deleteCharacter(intent);
                                    return null;
                                  },
                                ),
                            CopySelectionTextIntent:
                                CallbackAction<CopySelectionTextIntent>(
                                  onInvoke: (_) => null,
                                ),
                            PasteTextIntent: CallbackAction<PasteTextIntent>(
                              onInvoke: (_) => null,
                            ),
                            UndoTextIntent: CallbackAction<UndoTextIntent>(
                              onInvoke: (_) => null,
                            ),
                            RedoTextIntent: CallbackAction<RedoTextIntent>(
                              onInvoke: (_) => null,
                            ),
                          },
                          child: SelectionContainer.disabled(
                            child: TextField(
                              controller: widget.field.controller,
                              scrollController: _scrollController,
                              focusNode: _focusNode,
                              enabled: _enabled,
                              style: style.copyWith(color: colors.ink),
                              decoration: null,
                              textInputAction: widget.field.textInputAction,
                              keyboardType: ios
                                  ? TextInputType.visiblePassword
                                  : TextInputType.text,
                              obscureText: !_revealed,
                              autocorrect: false,
                              enableSuggestions: false,
                              enableIMEPersonalizedLearning: false,
                              enableInlinePrediction: false,
                              smartDashesType: SmartDashesType.disabled,
                              smartQuotesType: SmartQuotesType.disabled,
                              spellCheckConfiguration:
                                  const SpellCheckConfiguration.disabled(),
                              stylusHandwritingEnabled: false,
                              autofillHints: _oneTimeCode
                                  ? const [AutofillHints.oneTimeCode]
                                  : null,
                              restorationId: null,
                              contextMenuBuilder: null,
                              cursorColor: colors.ink,
                              cursorWidth: 2,
                              cursorRadius: Radius.zero,
                              selectAllOnFocus: false,
                              onChanged: (_) => widget.field.onChanged?.call(),
                              onEditingComplete: () {},
                              onSubmitted: (_) =>
                                  widget.field.onSubmitted?.call(),
                            ),
                          ),
                        ),
                ),
              ),
            ),
            Pressable(
              semanticLabel:
                  '${_revealed ? 'Hide' : 'Show'} ${purpose.toLowerCase()}',
              onPressed: _enabled
                  ? () {
                      setState(() => _revealed = !_revealed);
                      _focusNode.requestFocus();
                    }
                  : null,
              child: SizedBox.square(
                dimension: 48,
                child: Icon(
                  _revealed ? VaultIcons.eyeOff : VaultIcons.eye,
                  size: 22,
                  color: colors.inkSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
