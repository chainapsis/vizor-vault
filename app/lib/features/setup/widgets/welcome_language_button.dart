import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/theme/design_tokens.dart' show VaultSizing;
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/pressable.dart';
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/l10n/vault_l10n.dart';
import '../../settings/screens/language_picker.dart';
import '../../settings/state/app_language_controller.dart';

/// The language on screen, by its own name, before any vault exists.
///
/// Vizor Wallet's Welcome control: its language icon, the name and a small
/// chevron. The icon carries the meaning for someone who cannot read the name.
class WelcomeLanguageButton extends StatelessWidget {
  const WelcomeLanguageButton({super.key, required this.controller});
  final AppLanguageController controller;

  @override
  Widget build(BuildContext context) => Material(
    // It floats above the page's own Scaffold, so it brings a text style.
    type: MaterialType.transparency,
    child: ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final c = context.colors;
        final language = controller.language;
        return Pressable(
          identifier: VaultSemanticIds.setupLanguage,
          semanticLabel: l10n.labelValue(l10n.language, language.nativeName),
          onPressed: () => unawaited(showLanguagePicker(context, controller)),
          builder: (context, pressed) => ConstrainedBox(
            constraints: const BoxConstraints(
              minWidth: VaultSizing.iconTarget,
              minHeight: VaultSizing.iconTarget,
            ),
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  color: pressed ? c.surfaceSunken : c.surface,
                  shape: const StadiumBorder(),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      VaultIcon(VaultGlyph.language, size: 16, color: c.ink),
                      const SizedBox(width: 6),
                      Text(
                        language.nativeName,
                        locale: language.locale,
                        style: context.type.callout.copyWith(
                          color: c.ink,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(width: 4),
                      VaultIcon(VaultGlyph.chevronDown, size: 12, color: c.ink),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
}
