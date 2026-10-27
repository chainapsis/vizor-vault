import 'copy/app_copy.dart';
import 'copy/screen_copy.dart';

import 'package:flutter/material.dart';

import '../data/app_appearance.dart';
import 'app_appearance_controller.dart';
import 'task_components.dart';

Future<void> showAppAppearanceSheet(
  BuildContext context,
  AppAppearanceController controller,
) => showHazeDetailsSheet<void>(
  context,
  title: ScreenCopy.theme,
  child: ListenableBuilder(
    listenable: controller,
    builder: (context, _) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final value in AppAppearance.values)
          Semantics(
            selected: controller.value == value,
            enabled: !controller.busy,
            child: ListTile(
              enabled: !controller.busy,
              contentPadding: EdgeInsets.zero,
              title: Text(AppAppearanceController.labelFor(value)),
              trailing: controller.value == value
                  ? const Icon(Icons.check)
                  : null,
              onTap: controller.busy
                  ? null
                  : () async {
                      final saved = await controller.select(value);
                      if (saved && context.mounted) Navigator.pop(context);
                    },
            ),
          ),
        if (controller.busy)
          const LinearProgressIndicator(semanticsLabel: ScreenCopy.savingTheme),
        if (controller.message case final message?)
          Semantics(liveRegion: true, child: Text(AppCopy.message(message))),
      ],
    ),
  ),
);
