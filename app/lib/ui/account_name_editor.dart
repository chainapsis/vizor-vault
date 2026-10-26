import 'package:flutter/material.dart';

import '../data/account_display_name.dart';
import 'copy/screen_copy.dart';
import 'task_components.dart';

final class AccountNameEditor extends StatefulWidget {
  const AccountNameEditor({
    super.key,
    required this.controller,
    required this.onFinished,
  });

  final AccountDisplayNameController controller;
  final ValueChanged<bool> onFinished;

  @override
  State<AccountNameEditor> createState() => _AccountNameEditorState();
}

class _AccountNameEditorState extends State<AccountNameEditor> {
  late final TextEditingController _text;
  bool _saving = false;
  String? _error;

  bool get _busy => _saving || widget.controller.busy;

  @override
  void initState() {
    super.initState();
    _text = TextEditingController(
      text: widget.controller.value.customLabel ?? '',
    )..addListener(_inputChanged);
    widget.controller.addListener(_controllerChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_controllerChanged);
    _text
      ..removeListener(_inputChanged)
      ..dispose();
    super.dispose();
  }

  void _controllerChanged() {
    if (mounted) setState(() {});
  }

  void _inputChanged() {
    if (!mounted) return;
    setState(() => _error = null);
  }

  Future<void> _save({String? value}) async {
    if (_busy) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.controller.saveLocalInput(value ?? _text.text);
      if (!mounted) return;
      setState(() => _saving = false);
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) widget.onFinished(true);
    } on FormatException catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = error.message == AccountDisplayName.tooLongFormatError
            ? ScreenCopy.accountNameTooLong
            : ScreenCopy.accountNameInvalid;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = ScreenCopy.accountNameSaveFailed;
      });
    }
  }

  void _close() {
    if (!_busy) widget.onFinished(false);
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      TextField(
        key: const ValueKey('account-name-input'),
        controller: _text,
        autofocus: true,
        enabled: !_busy,
        maxLines: 1,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _save(),
        decoration: InputDecoration(
          labelText: ScreenCopy.accountNameField,
          helperText: ScreenCopy.accountNameHelper,
          helperMaxLines: 4,
          errorText: _error,
          errorMaxLines: 6,
          counterText: ScreenCopy.accountNameCounter(
            _text.text.runes.length,
            AccountDisplayName.maximumCodePoints,
          ),
        ),
      ),
      const SizedBox(height: 8),
      if (!widget.controller.value.isDefault)
        HazeButton(
          key: const ValueKey('account-name-reset'),
          label: ScreenCopy.useDefaultAccountName,
          kind: HazeButtonKind.secondary,
          onPressed: _busy ? null : () => _save(value: ''),
        ),
      HazeButton(
        key: const ValueKey('account-name-save'),
        label: _saving ? ScreenCopy.saving : ScreenCopy.save,
        onPressed: _busy ? null : _save,
      ),
      HazeButton(
        key: const ValueKey('account-name-cancel'),
        label: ScreenCopy.cancel,
        kind: HazeButtonKind.secondary,
        onPressed: _busy ? null : _close,
      ),
    ],
  );
}
