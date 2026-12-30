import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/copy/shell_copy.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/theme/design_tokens.dart' show VaultSheetTokens;
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/pressable.dart';
import '../../../core/design/widgets/task_components.dart' show showVaultSheet;
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/vault_sheet.dart';
import '../../../core/l10n/vault_l10n.dart';
import '../state/app_language_controller.dart';

/// The name a choice goes by. A language always keeps its own name, so someone
/// who cannot read the current one still finds theirs.
String languageChoiceLabel(AppLanguageChoice choice) =>
    choice.language?.nativeName ?? l10n.languageSystem;

/// Welcome and Settings open this one picker.
Future<void> showLanguagePicker(
  BuildContext context,
  AppLanguageController controller,
) => showVaultSheet<void>(
  context,
  builder: (sheetContext, close) => VaultSheetContents(
    title: l10n.language,
    onClose: close,
    child: _LanguageChoices(
      controller: controller,
      onSelected: () {
        if (sheetContext.mounted) close?.call();
      },
    ),
  ),
);

class _LanguageChoices extends StatefulWidget {
  const _LanguageChoices({required this.controller, required this.onSelected});
  final AppLanguageController controller;
  final VoidCallback onSelected;

  @override
  State<_LanguageChoices> createState() => _LanguageChoicesState();
}

class _LanguageChoicesState extends State<_LanguageChoices> {
  Future<void> _select(AppLanguageChoice choice) async {
    final confirmed = await widget.controller.set(choice);
    if (mounted && confirmed) widget.onSelected();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final controller = widget.controller;
      final enabled = !controller.busy && controller.ready;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.languageScope,
            style: context.type.callout.copyWith(
              color: context.colors.inkSecondary,
            ),
          ),
          const SizedBox(height: VaultSheetTokens.titleGap),
          GroupCard(
            dividerIndent: 18,
            children: [
              for (final choice in AppLanguageChoice.values)
                _LanguageRow(
                  choice: choice,
                  selected: controller.selection == choice,
                  onPressed: enabled ? () => unawaited(_select(choice)) : null,
                ),
            ],
          ),
          if (controller.failure case final failure?) ...[
            const SizedBox(height: VaultSheetTokens.titleGap),
            Semantics(
              liveRegion: true,
              child: Text(
                failure == AppLanguageFailure.read
                    ? l10n.thisSettingCouldNotBeChecked
                    : l10n.couldntConfirmTheChangeCheckThe,
                style: context.type.callout.copyWith(
                  color: context.colors.inkSecondary,
                ),
              ),
            ),
            const SizedBox(height: VaultSheetTokens.titleGap),
            VaultButton(
              label: ShellCopy.checkSettingAgain,
              onPressed: controller.busy
                  ? null
                  : () => unawaited(controller.load()),
            ),
          ],
        ],
      );
    },
  );
}

class _LanguageRow extends StatelessWidget {
  const _LanguageRow({
    required this.choice,
    required this.selected,
    required this.onPressed,
  });
  final AppLanguageChoice choice;
  final bool selected;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final label = languageChoiceLabel(choice);
    return MergeSemantics(
      child: Semantics(
        inMutuallyExclusiveGroup: true,
        child: Pressable(
          identifier: '${VaultSemanticIds.settingsLanguage}.${choice.wire}',
          semanticLabel: label,
          checked: selected,
          keepFocusWhenDisabled: true,
          scale: 1,
          onPressed: onPressed,
          builder: (context, pressed) => ColoredBox(
            color: pressed ? c.surfaceSunken : c.surface,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 60),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 12,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        label,
                        locale: choice.language?.locale,
                        style: context.type.callout.copyWith(
                          color: c.ink,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    // Held while empty, so the rows keep one text width.
                    SizedBox.square(
                      dimension: 24,
                      child: selected
                          ? Icon(VaultIcons.check, size: 24, color: c.ink)
                          : null,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
