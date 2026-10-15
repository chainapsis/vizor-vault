import 'package:flutter/material.dart';

import '../data/account_display_name.dart';
import 'app_theme.dart';
import 'design_tokens.dart';

Future<bool?> showAccountNameEditor(
  BuildContext context, {
  required AccountDisplayNameController controller,
}) => showModalBottomSheet<bool>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  isDismissible: false,
  enableDrag: false,
  showDragHandle: true,
  builder: (_) => AccountNameEditor(controller: controller),
);

/// Edits the display-only alias for the current local vault.
///
/// This surface has no persistence adapter or production route of its own.
final class AccountNameEditor extends StatefulWidget {
  const AccountNameEditor({super.key, required this.controller});

  final AccountDisplayNameController controller;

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
      if (mounted) Navigator.of(context).pop(true);
    } on FormatException catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error =
            error.message == AccountDisplayName.tooLongFormatError
                ? 'This name is too long. Try a shorter name.'
                : 'Use a single line without control characters.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'Account name could not be saved. Try again.';
      });
    }
  }

  void _close() {
    if (!_busy) Navigator.of(context).pop(false);
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final current = widget.controller.homeLabel;
    final count = _text.text.runes.length;
    return PopScope(
      canPop: !_busy,
      child: AnimatedPadding(
        key: const ValueKey('account-name-keyboard-inset'),
        duration: HazeMotion.feedback,
        curve: HazeMotion.enter,
        padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
        child: SafeArea(
          top: false,
          child: Material(
            color: Theme.of(context).colorScheme.surface,
            child: SingleChildScrollView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: HazeSizing.contentWidth,
                  ),
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      HazeSpacing.pageInset(media.size.width),
                      4,
                      HazeSpacing.pageInset(media.size.width),
                      24,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Account name',
                                    style:
                                        Theme.of(
                                          context,
                                        ).textTheme.headlineMedium,
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    'Current: $current',
                                    style: Theme.of(
                                      context,
                                    ).textTheme.bodyMedium?.copyWith(
                                      color: context.secondaryText,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              key: const ValueKey('account-name-close'),
                              tooltip: 'Close account name editor',
                              onPressed: _busy ? null : _close,
                              icon: const Icon(Icons.close),
                            ),
                          ],
                        ),
                        const SizedBox(height: 24),
                        Semantics(
                          liveRegion: _error != null,
                          child: TextField(
                            key: const ValueKey('account-name-input'),
                            controller: _text,
                            autofocus: true,
                            enabled: !_busy,
                            maxLines: 1,
                            textInputAction: TextInputAction.done,
                            onSubmitted: (_) => _save(),
                            decoration: InputDecoration(
                              labelText: 'Name',
                              helperText: 'Leave blank to use Account 0.',
                              errorText: _error,
                              counterText:
                                  '$count/${AccountDisplayName.maximumCodePoints}',
                            ),
                          ),
                        ),
                        const SizedBox(height: 20),
                        if (!widget.controller.value.isDefault) ...[
                          OutlinedButton(
                            key: const ValueKey('account-name-reset'),
                            onPressed: _busy ? null : () => _save(value: ''),
                            child: const Text('Use Account 0'),
                          ),
                          const SizedBox(height: 12),
                        ],
                        FilledButton(
                          key: const ValueKey('account-name-save'),
                          onPressed: _busy ? null : _save,
                          child:
                              _saving
                                  ? const Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      SizedBox.square(
                                        dimension: 18,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      ),
                                      SizedBox(width: 12),
                                      Flexible(child: Text('Saving')),
                                    ],
                                  )
                                  : const Text('Save'),
                        ),
                        const SizedBox(height: 8),
                        TextButton(
                          key: const ValueKey('account-name-cancel'),
                          onPressed: _busy ? null : _close,
                          child: const Text('Cancel'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
