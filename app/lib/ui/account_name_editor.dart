import 'package:flutter/material.dart';

import '../data/account_display_name.dart';
import 'copy/screen_copy.dart';
import 'task_components.dart';
import 'vault_semantic_ids.dart';

Future<bool?> showAccountNameEditorSheet(
  BuildContext context, {
  required AccountDisplayNameController controller,
}) async {
  final saving = ValueNotifier(false);
  try {
    return await showHazeDetailsSheet<bool>(
      context,
      title: ScreenCopy.accountNameTitle,
      dismissalListenable: Listenable.merge([controller, saving]),
      canDismiss: () => !controller.busy && !saving.value,
      child: Builder(
        builder: (context) => AccountNameEditor(
          controller: controller,
          onSavingChanged: (value) => saving.value = value,
          onFinished: (saved) => Navigator.of(context).pop(saved),
        ),
      ),
    );
  } finally {
    saving.dispose();
  }
}

final class AccountNameEditor extends StatefulWidget {
  const AccountNameEditor({
    super.key,
    required this.controller,
    required this.onFinished,
    this.onSavingChanged,
  });

  final AccountDisplayNameController controller;
  final ValueChanged<bool> onFinished;
  final ValueChanged<bool>? onSavingChanged;

  @override
  State<AccountNameEditor> createState() => _AccountNameEditorState();
}

class _AccountNameEditorState extends State<AccountNameEditor> {
  late final TextEditingController _text;
  bool _saving = false;
  String? _error;

  bool get _busy => _saving || widget.controller.busy;
  String get _counter => ScreenCopy.accountNameCounter(
    _text.text.runes.length,
    AccountDisplayName.maximumCodePoints,
  );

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

  Future<void> _save() async {
    if (_busy) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    widget.onSavingChanged?.call(true);
    try {
      await widget.controller.saveLocalInput(_text.text);
      if (!mounted) return;
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) widget.onFinished(true);
    } on FormatException catch (error) {
      if (!mounted) return;
      widget.onSavingChanged?.call(false);
      setState(() {
        _saving = false;
        _error = error.message == AccountDisplayName.tooLongFormatError
            ? ScreenCopy.accountNameTooLong
            : ScreenCopy.accountNameInvalid;
      });
    } catch (_) {
      if (!mounted) return;
      widget.onSavingChanged?.call(false);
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
      Semantics(
        identifier: VaultSemanticIds.settingsNameInput,
        child: TextField(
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
            counterText: MediaQuery.textScalerOf(context).scale(14) > 18
                ? ''
                : _counter,
          ),
        ),
      ),
      if (MediaQuery.textScalerOf(context).scale(14) > 18)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Align(
            alignment: AlignmentDirectional.centerEnd,
            child: Text(
              _counter,
              key: const ValueKey('account-name-counter'),
              style: Theme.of(context).textTheme.bodySmall,
              semanticsLabel: ScreenCopy.accountNameCounterSemantics(
                _text.text.runes.length,
                AccountDisplayName.maximumCodePoints,
              ),
            ),
          ),
        ),
      const SizedBox(height: 8),
      if (!widget.controller.value.isDefault)
        HazeButton(
          key: const ValueKey('account-name-reset'),
          label: ScreenCopy.useDefaultAccountName,
          semanticsIdentifier: VaultSemanticIds.settingsNameReset,
          kind: HazeButtonKind.secondary,
          onPressed: _busy ? null : _text.clear,
        ),
      HazeButton(
        key: const ValueKey('account-name-save'),
        label: _saving ? ScreenCopy.saving : ScreenCopy.save,
        semanticsIdentifier: VaultSemanticIds.settingsNameSave,
        onPressed: _busy ? null : _save,
      ),
      HazeButton(
        key: const ValueKey('account-name-cancel'),
        label: ScreenCopy.cancel,
        semanticsIdentifier: VaultSemanticIds.settingsNameCancel,
        kind: HazeButtonKind.secondary,
        onPressed: _busy ? null : _close,
      ),
    ],
  );
}
