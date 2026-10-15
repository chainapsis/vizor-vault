import 'package:flutter/material.dart';

import 'app_controller.dart';
import 'action_dock.dart';
import 'app_theme.dart';
import 'haze_components.dart';
import 'qr_frame_player.dart';
import 'scroll_affordance.dart';

class AccountScreen extends StatelessWidget {
  const AccountScreen({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final display = controller.accountDisplay;
    final compactConsent = display == null && usesCompactConsentLayout(context);
    return Scaffold(
      appBar: hazeAppBar(
        context,
        trailing: IconButton(
          tooltip: 'Close account QR',
          onPressed: controller.closeAccountReveal,
          icon: const Icon(Icons.close),
        ),
        title: Text(compactConsent ? 'Share viewing access' : 'Account QR'),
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
                        'Share account viewing access',
                        style: Theme.of(context).textTheme.headlineMedium,
                      ),
                      const SizedBox(height: 20),
                    ],
                    const _AccountNotice(
                      icon: Icons.visibility_outlined,
                      text: 'Vizor can see this account’s activity, amounts and memos. It cannot spend funds. Anyone who copies this viewing key keeps the same access.',
                    ),
                    SizedBox(height: compactConsent ? 16 : 28),
                    const _AccountFacts(
                      rows: [
                        ('Account', 'Account 0'),
                        ('Network', 'Zcash testnet'),
                      ],
                    ),
                    SizedBox(height: compactConsent ? 16 : 28),
                    const _AccountAside(
                      icon: Icons.visibility_outlined,
                      text: 'Show the code only to Vizor on your own device, where no one else can see or photograph it.',
                    ),
                    if (controller.accountMessage case final message?) ...[
                      const SizedBox(height: 16),
                      Text(message),
                    ],
                  ] else ...[
                    Center(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: bodyBounds.maxHeight
                              .clamp(0.0, 360.0)
                              .toDouble(),
                        ),
                        child: QrFramePlayer(
                          key: ObjectKey(display),
                          frames: display.frames,
                          isClosed: () => display.isClosed,
                          label: 'Account QR',
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    Text(
                      'Scan with Vizor',
                      style: Theme.of(context).textTheme.headlineMedium,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Account 0 · Zcash testnet · Viewing access',
                      style: Theme.of(context).textTheme.bodyMedium
                          ?.copyWith(color: context.secondaryText),
                    ),
                    const SizedBox(height: 12),
                    const _AccountAside(
                      icon: Icons.info_outline,
                      text: 'This signer cannot determine the wallet birthday. Choose it in Vizor before scanning history.',
                    ),
                    const SizedBox(height: 12),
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
                    Text(
                      'Verify Account 0 in Vizor before hiding this QR. Hiding it clears this screen but cannot revoke a copied viewing key.',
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
                        : const Text('Reveal account QR'),
                  ),
                ],
              ),
      ),
    );
  }
}

class _AccountNotice extends StatelessWidget {
  const _AccountNotice({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      border: Border(left: BorderSide(color: context.warningMark, width: 2)),
    ),
    child: Padding(
      padding: const EdgeInsets.only(left: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18),
          const SizedBox(width: 10),
          Expanded(child: Text(text)),
        ],
      ),
    ),
  );
}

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
          child: LayoutBuilder(
            builder: (context, constraints) {
              final stacked =
                  MediaQuery.textScalerOf(context).scale(14) >= 21 ||
                  constraints.maxWidth < 280;
              final value = Text(
                rows[index].$2,
                textAlign: stacked ? TextAlign.start : TextAlign.end,
                style: Theme.of(context).textTheme.labelLarge,
              );
              return stacked
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(rows[index].$1),
                        const SizedBox(height: 6),
                        value,
                      ],
                    )
                  : Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: Text(rows[index].$1)),
                        const SizedBox(width: 16),
                        Flexible(child: value),
                      ],
                    );
            },
          ),
        ),
        if (index != rows.length - 1) const Divider(height: 1),
      ],
    ],
  );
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
