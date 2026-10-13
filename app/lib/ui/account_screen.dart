import 'package:flutter/material.dart';

import 'app_controller.dart';
import 'app_theme.dart';
import 'qr_frame_player.dart';

class AccountScreen extends StatelessWidget {
  const AccountScreen({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final display = controller.accountDisplay;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: 'Close account QR',
          onPressed: controller.closeAccountReveal,
          icon: const Icon(Icons.close),
        ),
        title: const Text('Account QR'),
      ),
      body: SafeArea(
        child: ListView(
          key: ValueKey(display != null),
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 32),
          children: [
            if (display == null) ...[
              const Icon(Icons.visibility_outlined, size: 42),
              const SizedBox(height: 24),
              Text(
                'Share viewing access',
                style: Theme.of(context).textTheme.headlineMedium,
              ),
              const SizedBox(height: 16),
              Text(
                'This QR lets Vizor see this account’s addresses and activity. It cannot spend funds. Anyone who copies the viewing key keeps that access; this app cannot revoke it.',
                style: Theme.of(context).textTheme.bodyLarge,
              ),
              const SizedBox(height: 16),
              Text(
                'Reveal it in a private space and scan it only with your intended companion. Use test accounts only.',
                style: Theme.of(context).textTheme.bodyLarge,
              ),
              const SizedBox(height: 24),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text('I understand this shares viewing access'),
                value: controller.accountAcknowledged,
                onChanged: controller.busy
                    ? null
                    : (value) => controller.acknowledgeAccount(value == true),
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: !controller.busy && controller.accountAcknowledged
                    ? controller.revealAccount
                    : null,
                child: controller.accountBusy
                    ? const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          SizedBox(width: 12),
                          Text('Authenticating'),
                        ],
                      )
                    : const Text('Reveal account QR'),
              ),
              if (controller.accountMessage case final message?) ...[
                const SizedBox(height: 16),
                Text(message),
              ],
            ] else ...[
              Text(
                'Scan with Vizor',
                style: Theme.of(context).textTheme.headlineMedium,
              ),
              const SizedBox(height: 8),
              Text(
                'Viewing access · Testnet · Account 0',
                style: Theme.of(context).textTheme.bodyMedium
                    ?.copyWith(color: context.secondaryText),
              ),
              const SizedBox(height: 24),
              QrFramePlayer(
                key: ObjectKey(display),
                frames: display.frames,
                isClosed: () => display.isClosed,
                label: 'Account QR',
              ),
              const SizedBox(height: 24),
              Text(
                'Pairing needs a compatible companion test build. Choose this account’s birthday in Vizor before scanning its history.',
                style: Theme.of(context).textTheme.bodyLarge,
              ),
              const SizedBox(height: 20),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text('Account details'),
                children: [
                  _Detail(
                    label: 'Account binding',
                    value: display.accountCommitment,
                  ),
                  const SizedBox(height: 16),
                  _Detail(
                    label: 'Seed fingerprint',
                    value: display.seedFingerprint,
                  ),
                  const SizedBox(height: 16),
                ],
              ),
              const SizedBox(height: 24),
              FilledButton(
                onPressed: controller.closeAccountReveal,
                child: const Text('Hide account QR'),
              ),
              const SizedBox(height: 12),
              Text(
                'Hiding the QR clears this view. It does not revoke a copied viewing key.',
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: context.secondaryText),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Detail extends StatelessWidget {
  const _Detail({required this.label, required this.value});
  final String label;
  final String value;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        label,
        style: Theme.of(context).textTheme.bodySmall
            ?.copyWith(color: context.secondaryText),
      ),
      const SizedBox(height: 6),
      Text(
        value,
        textDirection: TextDirection.ltr,
        style: Theme.of(context).textTheme.bodyMedium
            ?.copyWith(fontFamily: 'Geist Mono'),
      ),
    ],
  );
}
