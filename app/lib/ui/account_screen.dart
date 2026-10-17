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
    final compactConsent = display == null && usesCompactConsentLayout(context);
    return Scaffold(
      appBar: hazeAppBar(
        context,
        trailing: IconButton(
          tooltip: 'Close account QR',
          onPressed: controller.closeAccountReveal,
          icon: const Icon(Icons.close),
        ),
        title: const Text('Connect a wallet app'),
      ),
      body: SafeArea(
        child: HazePage(
          verticalInset: compactConsent ? 8 : 16,
          child: LayoutBuilder(
            builder: (context, bodyBounds) => ScrollAffordance(
              fadeEnabled: display == null,
              builder: (scroll) => ListView(
                controller: scroll,
                key: ValueKey(display != null),
                padding: const EdgeInsets.only(bottom: 16),
                children: [
                  if (display == null) ...[
                    if (!compactConsent) ...[
                      Text(
                        'Check what your wallet app can see',
                        style: Theme.of(context).textTheme.headlineMedium,
                      ),
                      const SizedBox(height: 20),
                    ],
                    HazeNotice(
                      tone: HazeNoticeTone.caution,
                      icon: Icons.visibility_outlined,
                      title: 'Your wallet app gets viewing access to this account’s activity, amounts and memos. Signing keys stay on this phone. Anyone who copies this viewing key keeps the same access.',
                      titleStyle: Theme.of(context).textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 12),
                    const _AccountAside(
                      icon: Icons.account_tree_outlined,
                      text: 'Public viewing information lets your wallet app create and track public receiving and refund addresses, follow their payments and refunds, and link them to this account.',
                    ),
                    SizedBox(height: compactConsent ? 16 : 28),
                    const _AccountFacts(
                      rows: [
                        ('Account', 'Account\u00A00'),
                        ('Network', kSignerNetworkLabel),
                      ],
                    ),
                    SizedBox(height: compactConsent ? 16 : 28),
                    const _AccountAside(
                      icon: Icons.info_outline,
                      text: 'In your wallet app, choose to connect Vizor Vault, then scan this code.',
                    ),
                    const SizedBox(height: 12),
                    const _AccountAside(
                      icon: Icons.visibility_outlined,
                      text: 'Show the code only to your wallet app, on a device where no one else can see or photograph it.',
                    ),
                    if (controller.accountMessage case final message?) ...[
                      const SizedBox(height: 16),
                      Semantics(
                        key: const ValueKey('account-reveal-status'),
                        container: true,
                        liveRegion: true,
                        child: Text(message),
                      ),
                    ],
                  ] else ...[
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
                                onUnavailable: () {
                                  if (controller.accountDisplayId ==
                                          displayId &&
                                      identical(
                                        controller.accountDisplay,
                                        display,
                                      )) {
                                    unawaited(controller.closeAccountReveal());
                                  }
                                },
                                child: QrFramePlayer(
                                  frames: display.frames,
                                  isClosed: () => display.isClosed,
                                  label: 'Account QR',
                                ),
                              ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    const HazeDirectionLabel(HazeDirection.toWalletApp),
                    const SizedBox(height: 8),
                    Text(
                      'Scan with your wallet app',
                      style: Theme.of(context).textTheme.headlineMedium,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Account\u00A00 · $kSignerNetworkLabel · Viewing access',
                      style: Theme.of(context).textTheme.bodyMedium
                          ?.copyWith(color: context.secondaryText),
                    ),
                    const SizedBox(height: 12),
                    _AccountAside(
                      icon: Icons.info_outline,
                      text: _birthdayGuidance(controller.setupMetadata),
                    ),
                    const SizedBox(height: 24),
                    Text(
                      'Your wallet app should show Account found · Account\u00A00 · $kSignerNetworkLabel. Hiding this QR clears this screen but cannot revoke a copied viewing key.',
                      style: Theme.of(context).textTheme.bodySmall
                          ?.copyWith(color: context.secondaryText),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
      bottomNavigationBar: HazeActionDock(
        key: const ValueKey('account-primary-action-dock'),
        child: display != null
            ? FilledButton(
                onPressed: controller.closeAccountReveal,
                child: const Text('Hide account QR'),
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(
                      compactConsent
                          ? 'Share viewing access'
                          : 'I understand this shares viewing access',
                    ),
                    value: controller.accountAcknowledged,
                    onChanged: controller.busy
                        ? null
                        : (value) =>
                              controller.acknowledgeAccount(value == true),
                  ),
                  const SizedBox(height: 8),
                  FilledButton(
                    onPressed:
                        !controller.busy && controller.accountAcknowledged
                        ? controller.revealAccount
                        : null,
                    child: controller.accountBusy
                        ? const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SizedBox.square(
                                dimension: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                              SizedBox(width: 12),
                              Flexible(child: Text('Authenticating')),
                            ],
                          )
                        : const Text('Show account QR'),
                  ),
                ],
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

class _AccountFacts extends StatelessWidget {
  const _AccountFacts({required this.rows});
  final List<(String, String)> rows;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      for (var index = 0; index < rows.length; index++) ...[
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: HazeFactRow(label: rows[index].$1, value: rows[index].$2),
        ),
        if (index != rows.length - 1) const Divider(height: 1),
      ],
    ],
  );
}
