import 'package:flutter/material.dart';

import 'action_dock.dart';
import 'app_controller.dart';
import 'copy/app_copy.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'disclosure_row.dart';
import 'haze_components.dart';
import 'scroll_affordance.dart';
import 'task_components.dart';
import 'vault_identified_semantics.dart';
import 'vault_semantic_ids.dart';
import 'vault_icon.dart';

/// Authentication help is separate from device-fault recovery and removal.
class UnlockHelpScreen extends StatelessWidget {
  const UnlockHelpScreen({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final android = Theme.of(context).platform == TargetPlatform.android;
    final causes = [
      (
        ScreenCopy.unlockingDidNotFinish,
        android
            ? ScreenCopy.unlockAndroidInstruction
            : ScreenCopy.unlockIosInstruction,
      ),
      (
        android
            ? ScreenCopy.androidScreenLockTemporarilyLocked
            : ScreenCopy.iosPasscodeTemporarilyLocked,
        android
            ? ScreenCopy.androidUnlockPhoneInstruction
            : ScreenCopy.iosUnlockPhoneInstruction,
      ),
      (
        android ? ScreenCopy.androidScreenLockOff : ScreenCopy.iosPasscodeOff,
        ScreenCopy.screenLockRecoveryWarning,
      ),
      (
        android
            ? ScreenCopy.forgotAndroidScreenLock
            : ScreenCopy.forgotIosPasscode,
        android
            ? ScreenCopy.androidCannotResetScreenLock
            : ScreenCopy.iosCannotResetPasscode,
      ),
    ];
    return Scaffold(
      appBar: hazeAppBar(
        context,
        leading: VaultIdentifiedSemantics(
          identifier: VaultSemanticIds.actionBack,
          child: IconButton(
            tooltip: ScreenCopy.back,
            onPressed: controller.closeRecoveryGuide,
            icon: const VaultIcon(VaultGlyph.back),
          ),
        ),
        title: const Text(ScreenCopy.troubleUnlocking),
      ),
      body: SafeArea(
        child: HazePage(
          verticalInset: 0,
          child: ScrollAffordance(
            builder: (scroll) => ListView(
              controller: scroll,
              padding: const EdgeInsets.only(top: 20, bottom: HazeSpacing.lg),
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Semantics(
                    container: true,
                    liveRegion: true,
                    child: Column(
                      children: [
                        Container(
                          width: 64,
                          height: 64,
                          decoration: BoxDecoration(
                            color: Theme.of(context).colorScheme.surface,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: Theme.of(context).dividerColor,
                            ),
                          ),
                          child: VaultIcon(
                            VaultGlyph.lock,
                            size: 28,
                            color: Theme.of(context).colorScheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: HazeSpacing.md),
                        Text(
                          ScreenCopy.retryScreenLock,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.headlineMedium
                              ?.copyWith(fontSize: 26, height: 30 / 26),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                if (controller.unlockHelpMessage case final message?)
                  Padding(
                    padding: const EdgeInsets.only(bottom: HazeSpacing.md),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(AppCopy.message(message)),
                    ),
                  ),
                HazeSurface(
                  padding: const EdgeInsets.symmetric(
                    horizontal: HazeSpacing.md,
                  ),
                  child: Column(
                    children: [
                      for (final (index, (title, detail))
                          in causes.indexed) ...[
                        if (index > 0) const Divider(height: 1),
                        HazeDisclosureRow(
                          label: title,
                          expandedCrossAxisAlignment:
                              CrossAxisAlignment.stretch,
                          children: [Text(detail)],
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                const HazeSurface(
                  padding: EdgeInsets.symmetric(horizontal: HazeSpacing.md),
                  child: HazeDetailsRow(
                    label: ScreenCopy.recoveryOptions,
                    semanticsIdentifier: VaultSemanticIds.recoveryExposure,
                    child: Text(ScreenCopy.recoveryOptionsDetail),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: HazeActionDock(
        child: HazeButton(
          label: ScreenCopy.unlockWallet,
          semanticsIdentifier: VaultSemanticIds.settingsRecheck,
          onPressed: controller.canOpenRecoveryGuide
              ? controller.unlockFromHelp
              : null,
        ),
      ),
    );
  }
}
