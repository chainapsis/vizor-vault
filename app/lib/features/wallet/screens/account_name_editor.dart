import 'package:material_ui/material_ui.dart';

import '../state/account_display_name_controller.dart';
import '../../../core/copy/model_copy.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/widgets/task_components.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/widgets/vault_icon.dart';

Future<bool?> showAccountNameEditorSheet(
  BuildContext context, {
  required AccountDisplayNameController controller,
}) async {
  if (!controller.canBeginEdit) return false;
  final saving = ValueNotifier(false);
  try {
    return await showVaultDetailsSheet<bool>(
      context,
      title: ScreenCopy.accountNameTitle,
      closeLabel: ScreenCopy.cancel,
      closeIdentifier: VaultSemanticIds.settingsNameCancel,
      closeKey: const ValueKey('account-name-cancel'),
      closeResult: false,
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
  late final AccountNameEdit _editSession;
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
    _editSession = widget.controller.beginEdit();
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
    if (!mounted || _busy) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    widget.onSavingChanged?.call(true);
    try {
      await widget.controller.saveLocalInput(_text.text, edit: _editSession);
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

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      ExcludeSemantics(
        child: Text(
          ScreenCopy.accountNameField,
          style: Theme.of(context).textTheme.bodyLarge,
        ),
      ),
      const SizedBox(height: 6),
      Semantics(
        identifier: VaultSemanticIds.settingsNameInput,
        label: ScreenCopy.accountNameField,
        child: TextField(
          key: const ValueKey('account-name-input'),
          controller: _text,
          autofocus: true,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          smartQuotesType: SmartQuotesType.disabled,
          smartDashesType: SmartDashesType.disabled,
          spellCheckConfiguration: const SpellCheckConfiguration.disabled(),
          autofillHints: null,
          enableInteractiveSelection: false,
          contextMenuBuilder: null,
          enabled: !_busy,
          maxLines: 1,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _save(),
          decoration: InputDecoration(
            hintText: ModelCopy.account0,
            filled: true,
            fillColor: Theme.of(context).colorScheme.surfaceContainerHighest,
            constraints: const BoxConstraints(
              minHeight: VaultSheetTokens.inputHeight,
            ),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 14,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(VaultSheetTokens.inputRadius),
              borderSide: BorderSide.none,
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(VaultSheetTokens.inputRadius),
              borderSide: BorderSide.none,
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(VaultSheetTokens.inputRadius),
              borderSide: BorderSide(
                color: Theme.of(context).colorScheme.onSurface,
                width: 1.5,
              ),
            ),
            errorBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(VaultSheetTokens.inputRadius),
              borderSide: BorderSide(
                color: Theme.of(context).colorScheme.error,
                width: 1.5,
              ),
            ),
            focusedErrorBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(VaultSheetTokens.inputRadius),
              borderSide: BorderSide(
                color: Theme.of(context).colorScheme.error,
                width: 1.5,
              ),
            ),
            helperText: ScreenCopy.accountNameHelper,
            helperMaxLines: 4,
            errorText: _error,
            errorMaxLines: 6,
            counterText: '',
            suffixIcon: _text.text.isEmpty
                ? null
                : Semantics(
                    identifier: VaultSemanticIds.settingsNameClear,
                    child: IconButton(
                      key: const ValueKey('account-name-clear'),
                      tooltip: ScreenCopy.clearAccountName,
                      onPressed: _busy ? null : _text.clear,
                      icon: const VaultIcon(VaultGlyph.close),
                    ),
                  ),
            suffixText: MediaQuery.textScalerOf(context).scale(14) > 18
                ? null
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
              style: Theme.of(context).textTheme.bodyLarge,
              semanticsLabel: ScreenCopy.accountNameCounterSemantics(
                _text.text.runes.length,
                AccountDisplayName.maximumCodePoints,
              ),
            ),
          ),
        ),
      const SizedBox(height: 24),
      VaultButton(
        key: const ValueKey('account-name-save'),
        label: _saving ? ScreenCopy.saving : ScreenCopy.save,
        semanticsIdentifier: VaultSemanticIds.settingsNameSave,
        onPressed: _busy ? null : _save,
      ),
    ],
  );
}
