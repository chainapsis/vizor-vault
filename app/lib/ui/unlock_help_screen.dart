import 'package:flutter/material.dart';

import 'action_dock.dart';
import 'app_controller.dart';
import 'copy/app_copy.dart';
import 'copy/screen_copy.dart';
import 'haze_components.dart';
import 'task_components.dart';
import 'vault_identified_semantics.dart';
import 'vault_semantic_ids.dart';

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
            icon: const Icon(Icons.arrow_back),
          ),
        ),
        title: const Text(ScreenCopy.troubleUnlocking),
      ),
      body: SafeArea(
        child: HazePage(
          child: HazeStatusPanel(
            centerContent: true,
            icon: Icons.lock_outline,
            title: ScreenCopy.retryScreenLock,
            primary: const SizedBox.shrink(),
            secondary: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (controller.unlockHelpMessage case final message?)
                  Semantics(
                    liveRegion: true,
                    child: Text(AppCopy.message(message)),
                  ),
                for (final (title, detail) in causes)
                  HazeDetailsRow(label: title, child: Text(detail)),
                const HazeDetailsRow(
                  label: ScreenCopy.recoveryOptions,
                  semanticsIdentifier: VaultSemanticIds.recoveryExposure,
                  child: Text(ScreenCopy.recoveryOptionsDetail),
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
