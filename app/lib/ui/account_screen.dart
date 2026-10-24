import 'dart:async';

import 'package:flutter/material.dart';

import '../data/presentation_preferences_service.dart';
import '../data/signer_network.dart';
import '../data/setup_metadata_service.dart';

import 'app_controller.dart';
import 'action_dock.dart';
import 'app_theme.dart';
import 'haze_components.dart';
import 'qr_frame_player.dart';
import 'qr_presentation_surface.dart';
import 'scroll_affordance.dart';
import 'reveal_consent.dart';
import 'task_components.dart';

class AccountScreen extends StatelessWidget {
  const AccountScreen({
    super.key,
    required this.controller,
    this.presentationService,
  });

  static final _platformPresentation = PlatformQrPresentationService();
  final AppController controller;
  final QrPresentationService? presentationService;

  @override
  Widget build(BuildContext context) {
    final display = controller.accountDisplay;
    final displayId = controller.accountDisplayId;
    if (display == null) {
      return RevealConsent(
        title: 'Connect a wallet app',
        heading: 'Share viewing access',
        description: 'Your wallet app can see payments, amounts and messages, and create and track public receiving addresses and refunds for this account. Signing keys stay on this phone.',
        warning: 'Anyone who copies this QR keeps the same viewing access.',
        scopeLabels: [
          controller.accountDisplayName.signingLabel,
          kSignerNetworkLabel,
          'Viewing access',
        ],
        cautionLabels: {if (kSignerNetwork == 'testnet') kSignerNetworkLabel},
        binding: 'account-reveal',
        label: 'Slide to show QR',
        compactLabel: 'Show QR',
        cancelLabel: 'Close account QR',
        enabled:
            !controller.busy &&
            controller.hasLockedVault &&
            controller.hasViewingContext,
        onApproved: () async {
          controller.acknowledgeAccount(true);
          await controller.revealAccount();
        },
        onCancel: controller.closeAccountReveal,
        details: const Text(
          'Viewing access reveals this account’s activity, amounts and memos. Public viewing information lets your wallet app create and track public receiving and refund addresses, follow their payments and refunds, and link them to this account. Show this QR only to your wallet app; hiding it cannot revoke a copied viewing key.',
        ),
        status: controller.accountMessage == null
            ? null
            : Semantics(
                key: const ValueKey('account-reveal-status'),
                container: true,
                liveRegion: true,
                child: Text(controller.accountMessage!),
              ),
      );
    }
    final qrFirst =
        MediaQuery.textScalerOf(context).scale(14) >= 14 * 1.3 ||
        MediaQuery.sizeOf(context).height < 640;
    final scope = HazeScopeLine(
      labels: [
        controller.accountDisplayName.signingLabel,
        kSignerNetworkLabel,
        'Viewing access',
      ],
      cautionLabels: {if (kSignerNetwork == 'testnet') kSignerNetworkLabel},
    );
    return Scaffold(
      appBar: hazeAppBar(context, title: const Text('Connect a wallet app')),
      body: SafeArea(
        child: HazePage(
          child: LayoutBuilder(
            builder: (context, bodyBounds) => ScrollAffordance(
              fadeEnabled: false,
              builder: (scroll) => SingleChildScrollView(
                controller: scroll,
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: bodyBounds.maxHeight),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (!qrFirst) ...[scope, const SizedBox(height: 12)],
                      Center(
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: bodyBounds.maxHeight
                                .clamp(0.0, 360.0)
                                .toDouble(),
                          ),
                          child: displayId == null
                              ? const SizedBox.shrink()
                              : QrPresentationSurface(
                                  key: ObjectKey(display),
                                  service:
                                      presentationService ??
                                      _platformPresentation,
                                  id: displayId,
                                  preparing: QrFramePlayer(
                                    key: const ValueKey('account-qr-preparing'),
                                    frames: display.frames,
                                    isClosed: () => display.isClosed,
                                    label: 'Account QR',
                                    preparing: true,
                                    maxSide: 280,
                                    showControls: display.frameCount > 1,
                                  ),
                                  onUnavailable: (_) {
                                    if (controller.accountDisplayId ==
                                            displayId &&
                                        identical(
                                          controller.accountDisplay,
                                          display,
                                        )) {
                                      unawaited(
                                        controller.closeAccountReveal(),
                                      );
                                    }
                                  },
                                  child: QrFramePlayer(
                                    frames: display.frames,
                                    isClosed: () => display.isClosed,
                                    label: 'Account QR',
                                    maxSide: 280,
                                    showControls: display.frameCount > 1,
                                  ),
                                ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'Use your wallet app to scan this QR and connect your account.',
                      ),
                      const SizedBox(height: 12),
                      if (qrFirst) ...[scope, const SizedBox(height: 12)],
                      _AccountAside(
                        icon: Icons.info_outline,
                        text: _birthdayGuidance(controller.setupMetadata),
                      ),
                      const SizedBox(height: 12),
                      const HazeDetailsRow(
                        label: 'Details',
                        child: Text(
                          'Hiding this QR clears this screen but cannot revoke a copied viewing key. Your wallet app should show Account found with the same account and network.',
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      bottomNavigationBar: HazeActionDock(
        key: const ValueKey('account-primary-action-dock'),
        child: HazeButton(
          onPressed: controller.closeAccountReveal,
          label: 'Hide account QR',
        ),
      ),
    );
  }
}

String _birthdayGuidance(
  VaultSetupMetadata? metadata,
) => switch (metadata?.origin) {
  VaultSetupOrigin.created =>
    'This wallet was created on this phone in ${metadata!.month}. In your wallet app, choose that month or an earlier one.',
  VaultSetupOrigin.restored =>
    'These recovery words were restored on this phone in ${metadata!.month}. In your wallet app, use the wallet’s original date if you know it; otherwise choose an earlier date, not the restore month.',
  null => 'This phone does not know when this wallet was first created. In your wallet app, choose an earlier date rather than a later one so history is not missed.',
};

class _AccountAside extends StatelessWidget {
  const _AccountAside({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Icon(icon, size: 16, color: context.secondaryText),
      const SizedBox(width: 8),
      Expanded(
        child: Text(
          text,
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: context.secondaryText),
        ),
      ),
    ],
  );
}
