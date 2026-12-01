// Adapted from Nikita's Vault UI: lib/core/widgets/vault_text_field.dart.
// Source SHA-256: 32cfd86a8741eaf7343e21b5c80f0be2fc57617451d148920cf8f789129ceac9.
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import '../theme/tokens.dart';

/// A text field for public labels and other non-secret input.
class VaultTextField extends StatelessWidget {
  const VaultTextField({
    super.key,
    required this.controller,
    required this.label,
    this.hint,
    this.focusNode,
    this.enabled = true,
    this.error = false,
    this.onChanged,
    this.onSubmitted,
    this.inputFormatters,
    this.textInputAction,
    this.keyboardType,
  });

  final TextEditingController controller;
  final String label;
  final String? hint;
  final FocusNode? focusNode;
  final bool enabled;
  final bool error;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final List<TextInputFormatter>? inputFormatters;
  final TextInputAction? textInputAction;
  final TextInputType? keyboardType;

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    focusNode: focusNode,
    enabled: enabled,
    onChanged: onChanged,
    onSubmitted: onSubmitted,
    inputFormatters: inputFormatters,
    textInputAction: textInputAction,
    keyboardType: keyboardType,
    autocorrect: false,
    enableSuggestions: false,
    enableIMEPersonalizedLearning: false,
    smartDashesType: SmartDashesType.disabled,
    smartQuotesType: SmartQuotesType.disabled,
    style: context.type.body.copyWith(color: context.colors.ink),
    cursorColor: context.colors.ink,
    decoration: InputDecoration(
      labelText: label,
      hintText: hint,
      labelStyle: context.type.footnote.copyWith(
        color: context.colors.inkSecondary,
      ),
      hintStyle: context.type.body.copyWith(color: context.colors.inkSecondary),
      filled: true,
      fillColor: context.colors.surface,
      contentPadding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
      enabledBorder: _border(
        error ? context.colors.danger : context.colors.hairline,
      ),
      disabledBorder: _border(context.colors.hairline),
      focusedBorder: _border(
        error ? context.colors.danger : context.colors.ink,
      ),
    ),
  );

  OutlineInputBorder _border(Color color) => OutlineInputBorder(
    borderRadius: BorderRadius.circular(VaultRadius.row),
    borderSide: BorderSide(width: VaultStroke.outline, color: color),
  );
}
