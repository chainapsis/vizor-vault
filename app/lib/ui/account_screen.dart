import 'package:flutter/material.dart';

import '../data/account_service.dart';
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
    final tex =
        controller.accountRevealProfile == AccountRevealProfile.linkedTex;
    final compactConsent = display == null && usesCompactConsentLayout(context);
    return Scaffold(
      appBar: hazeAppBar(
        context,
        trailing: IconButton(
          tooltip: 'Close account QR',
          onPressed: controller.closeAccountReveal,
          icon: const Icon(Icons.close),
        ),
        title: Text(
          tex
              ? 'TEX connection QR'
              : compactConsent
              ? 'Share viewing access'
              : 'Account QR',
        ),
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
                        tex
                            ? 'Connect linked TEX payments'
                            : 'Share account viewing access',
                        style: Theme.of(context).textTheme.headlineMedium,
                      ),
                      const SizedBox(height: 20),
                    ],
                    HazeNotice(
                      tone: HazeNoticeTone.caution,
                      icon: Icons.visibility_outlined,
                      title: tex
                          ? 'This code shares an account public key for linked TEX payments. Anyone who copies it can derive related transparent addresses and link their activity. It cannot spend funds.'
                          : 'Vizor can see this account’s activity, amounts and memos. It cannot spend funds. Anyone who copies this viewing key keeps the same access.',
                      titleStyle: Theme.of(context).textTheme.bodyMedium,
                    ),
                    SizedBox(height: compactConsent ? 16 : 28),
                    if (tex) ...[
                      const _AccountAside(
                        icon: Icons.link,
                        text: 'Import Account\u00A00 with its viewing-access QR first. Then scan this separate code into that same account in Vizor.',
                      ),
                      const SizedBox(height: 16),
                    ],
                    const _AccountFacts(
                      rows: [
                        ('Account', 'Account\u00A00'),
                        ('Network', 'Zcash testnet'),
                      ],
                    ),
                    SizedBox(height: compactConsent ? 16 : 28),
                    const _AccountAside(
                      icon: Icons.visibility_outlined,
                      text: 'Show the code only to Vizor on your own device, where no one else can see or photograph it.',
                    ),
                    const SizedBox(height: 8),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton(
                        onPressed: controller.busy
                            ? null
                            : () => controller.selectAccountRevealProfile(
                                tex
                                    ? AccountRevealProfile.viewing
                                    : AccountRevealProfile.linkedTex,
                              ),
                        child: Text(
                          tex
                              ? 'Use viewing-access QR'
                              : 'Connect linked TEX payments',
                        ),
                      ),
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
                          label: tex ? 'TEX connection QR' : 'Account QR',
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
                      tex
                          ? 'Account\u00A00 · Zcash testnet · Linked TEX extension'
                          : 'Account\u00A00 · Zcash testnet · Viewing access',
                      style: Theme.of(context).textTheme.bodyMedium
                          ?.copyWith(color: context.secondaryText),
                    ),
                    const SizedBox(height: 12),
                    _AccountAside(
                      icon: Icons.info_outline,
                      text: tex
                          ? 'Scan into the matching imported account. This extension does not replace the viewing-access QR.'
                          : 'This signer cannot determine the wallet birthday. Choose it in Vizor before scanning history.',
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
                        if (display.seedFingerprint case final fingerprint?)
                          _Detail(
                            label: 'Seed fingerprint',
                            value: fingerprint,
                          ),
                        if (display.texContextCommitment case final commitment?)
                          _Detail(
                            label: 'TEX context binding',
                            value: commitment,
                          ),
                        const SizedBox(height: 16),
                      ],
                    ),
                    const SizedBox(height: 24),
                    Text(
                      tex
                          ? 'Verify the account and TEX context in Vizor before hiding this QR. Hiding it cannot revoke a copied public key.'
                          : 'Verify Account\u00A00 in Vizor before hiding this QR. Hiding it clears this screen but cannot revoke a copied viewing key.',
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
                child: Text(tex ? 'Hide TEX connection QR' : 'Hide account QR'),
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(
                      tex
                          ? 'I understand this shares a correlatable public key'
                          : compactConsent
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
                        : Text(
                            tex
                                ? 'Reveal TEX connection QR'
                                : 'Reveal account QR',
                          ),
                  ),
                ],
              ),
      ),
    );
  }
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
          child: HazeFactRow(label: rows[index].$1, value: rows[index].$2),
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
