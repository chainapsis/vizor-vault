import 'package:flutter/material.dart';

import '../data/signer_network.dart';
import 'action_dock.dart';
import 'app_controller.dart';
import 'app_theme.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'scroll_affordance.dart';

/// Authentication help is separate from device-fault recovery and removal.
class UnlockHelpScreen extends StatelessWidget {
  const UnlockHelpScreen({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final android = Theme.of(context).platform == TargetPlatform.android;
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
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: HazeSizing.contentWidth,
            ),
            child: LayoutBuilder(
              builder: (context, bounds) => ScrollAffordance(
                builder: (scroll) => ListView(
                  controller: scroll,
                  padding: EdgeInsets.fromLTRB(
                    HazeSpacing.pageInset(bounds.maxWidth),
                    16,
                    HazeSpacing.pageInset(bounds.maxWidth),
                    28,
                  ),
                  children: [
                    Text(
                      kSignerNetworkLabel,
                      style: Theme.of(context).textTheme.labelLarge
                          ?.copyWith(color: context.secondaryText),
                    ),
                    const SizedBox(height: 8),
                    if (controller.unlockHelpMessage case final message?) ...[
                      Semantics(liveRegion: true, child: Text(message)),
                      const SizedBox(height: 16),
                    ],
                    _Cause(
                      title: android
                          ? 'Fingerprint or face unlock didn’t work'
                          : 'Face ID or Touch ID didn’t work',
                      detail: android
                          ? 'Tap Unlock vault to try again. You can use your PIN, '
                                'pattern or password when the phone offers that option.'
                          : 'Tap Unlock vault to try again. You can use your device '
                                'passcode when the phone offers that option.',
                    ),
                    const Divider(height: 1),
                    _Cause(
                      title: android
                          ? 'Fingerprint or face unlock is locked'
                          : 'Face ID or passcode is locked',
                      detail: android
                          ? 'Unlock this phone with your PIN, pattern or password, '
                                'then come back and tap Unlock vault.'
                          : 'Unlock this phone from its Lock Screen with your '
                                'passcode, then come back and tap Unlock vault.',
                    ),
                    const Divider(height: 1),
                    _Cause(
                      title: android
                          ? 'Screen lock was turned off'
                          : 'The phone’s passcode was turned off',
                      detail: android
                          ? 'Keep your recovery backup. Turning screen lock back '
                                'on may not restore access to this wallet.'
                          : 'Keep your recovery backup. Turning the passcode back '
                                'on may not restore access to this wallet.',
                    ),
                    const Divider(height: 1),
                    _Cause(
                      title: android
                          ? 'I forgot this phone’s screen lock'
                          : 'I forgot this phone’s passcode',
                      detail: android
                          ? 'Vizor Vault can’t reset your PIN, pattern or password. '
                                'Keep your recovery backup and review Recovery options below.'
                          : 'Vizor Vault can’t reset your phone’s passcode. Keep '
                                'your recovery backup and review Recovery options below.',
                    ),
                    const Divider(height: 1),
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      childrenPadding: const EdgeInsets.only(bottom: 16),
                      title: const Text('Recovery options'),
                      subtitle: const Text(
                        'If this phone can’t be used any more.',
                      ),
                      children: const [
                        Text(
                          'You can restore this wallet with your recovery words '
                          'on another prepared offline phone. Keep this phone and '
                          'your backup until you’ve checked that the restored '
                          'account matches. Do not reinstall the app as a repair.',
                        ),
                        SizedBox(height: 12),
                        Text(
                          'Enter recovery words only in the offline signer’s '
                          'recovery screen. Never send them through QR or enter '
                          'them in your wallet app.',
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
      bottomNavigationBar: HazeActionDock(
        child: FilledButton(
          onPressed: controller.canOpenRecoveryGuide
              ? controller.unlockFromHelp
              : null,
          child: const Text('Unlock vault'),
        ),
      ),
    );
  }
}

class _Cause extends StatelessWidget {
  const _Cause({required this.title, required this.detail});

  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 20),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(title, style: Theme.of(context).textTheme.titleMedium),
        ),
        const SizedBox(height: 4),
        Text(detail, style: Theme.of(context).textTheme.bodyLarge),
      ],
    ),
  );
}
