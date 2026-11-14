import 'copy/app_copy.dart';
import 'copy/screen_copy.dart';

import 'package:material_ui/material_ui.dart';

import '../data/app_appearance.dart';
import 'app_appearance_controller.dart';
import 'app_theme.dart';
import 'vault_sheet.dart' show VaultRowPress;
import 'task_components.dart';
import 'vault_semantic_ids.dart';
import 'vault_icon.dart';

String _themeIdentifier(AppAppearance appearance) => switch (appearance) {
  AppAppearance.system => VaultSemanticIds.settingsThemeSystem,
  AppAppearance.light => VaultSemanticIds.settingsThemeLight,
  AppAppearance.dark => VaultSemanticIds.settingsThemeDark,
};

Future<void> showAppAppearanceSheet(
  BuildContext context,
  AppAppearanceController controller,
) => showVaultDetailsSheet<void>(
  context,
  title: ScreenCopy.theme,
  child: ListenableBuilder(
    listenable: controller,
    builder: (context, _) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final value in AppAppearance.values) ...[
          Semantics(
            identifier: _themeIdentifier(value),
            selected: controller.value == value,
            enabled: !controller.busy,
            child: VaultRowPress(
              onTap: controller.busy
                  ? null
                  : () async {
                      final route = ModalRoute.of(context);
                      final navigator = Navigator.of(context);
                      final saved = await controller.select(value);
                      // A closed sheet stays mounted through its exit transition.
                      // Its late save ACK must not pop the page underneath it.
                      if (saved &&
                          context.mounted &&
                          route?.isCurrent == true) {
                        navigator.pop();
                      }
                    },
              child: ListTile(
                enabled: !controller.busy,
                contentPadding: EdgeInsets.zero,
                minTileHeight: 52,
                title: Text(AppAppearanceController.labelFor(value)),
                trailing: controller.value == value
                    ? const VaultIcon(VaultGlyph.check)
                    : null,
                onTap: null,
              ),
            ),
          ),
          if (value != AppAppearance.values.last) const Divider(height: 1),
        ],
        if (controller.busy)
          LinearProgressIndicator(
            color: context.plumForeground,
            semanticsLabel: ScreenCopy.savingTheme,
          ),
        if (controller.message case final message?)
          Semantics(liveRegion: true, child: Text(AppCopy.message(message))),
      ],
    ),
  ),
);
