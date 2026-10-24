import 'package:flutter/material.dart';

import 'action_dock.dart';
import 'app_controller.dart';
import 'haze_components.dart';
import 'task_components.dart';

/// Authentication help is separate from device-fault recovery and removal.
class UnlockHelpScreen extends StatelessWidget {
  const UnlockHelpScreen({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final android = Theme.of(context).platform == TargetPlatform.android;
    final causes = [
      (
        'Unlocking didn’t finish',
        android
            ? 'Tap Unlock wallet and enter your phone’s PIN, pattern or password.'
            : 'Tap Unlock wallet and enter your phone’s passcode.',
      ),
      (
        android
            ? 'Screen lock is temporarily locked'
            : 'The phone’s passcode is temporarily locked',
        android
            ? 'Unlock this phone with your PIN, pattern or password, then come back and tap Unlock wallet.'
            : 'Unlock this phone from its Lock Screen with your passcode, then come back and tap Unlock wallet.',
      ),
      (
        android
            ? 'Screen lock was turned off'
            : 'The phone’s passcode was turned off',
        'Keep your recovery backup. Turning screen lock back on may not restore access to this wallet.',
      ),
      (
        android
            ? 'I forgot this phone’s screen lock'
            : 'I forgot this phone’s passcode',
        android
            ? 'Vizor Vault can’t reset your PIN, pattern or password. Keep your recovery backup and review Recovery options.'
            : 'Vizor Vault can’t reset your phone’s passcode. Keep your recovery backup and review Recovery options.',
      ),
    ];
    return Scaffold(
      appBar: hazeAppBar(
        context,
        leading: IconButton(
          tooltip: 'Back',
          onPressed: controller.closeRecoveryGuide,
          icon: const Icon(Icons.arrow_back),
        ),
        title: const Text('Trouble unlocking'),
      ),
      body: SafeArea(
        child: HazePage(
          child: HazeStatusPanel(
            centerContent: true,
            icon: Icons.lock_outline,
            title: 'Try your screen lock again',
            message: android
                ? 'Enter your phone’s PIN, pattern or password to try again.'
                : 'Enter your phone’s passcode to try again.',
            primary: const SizedBox.shrink(),
            secondary: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (controller.unlockHelpMessage case final message?)
                  Semantics(liveRegion: true, child: Text(message)),
                for (final (title, detail) in causes)
                  HazeDetailsRow(label: title, child: Text(detail)),
                const HazeDetailsRow(
                  label: 'Recovery options',
                  child: Text(
                    'You can restore this wallet with your recovery words on another prepared offline phone. Keep this phone and your backup until you’ve checked that the restored account matches. Do not reinstall the app as a repair. Enter recovery words only in the offline signer’s recovery screen, never in your wallet app or a QR.',
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: HazeActionDock(
        child: HazeButton(
          label: 'Unlock wallet',
          onPressed: controller.canOpenRecoveryGuide
              ? controller.unlockFromHelp
              : null,
        ),
      ),
    );
  }
}
