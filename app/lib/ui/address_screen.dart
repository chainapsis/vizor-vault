import 'package:flutter/material.dart';

import '../data/address_service.dart';
import 'address_controller.dart';
import 'app_theme.dart';
import 'design_tokens.dart';
import 'qr_camera.dart';
import 'scroll_affordance.dart';
import 'haze_components.dart';

class AddressScreen extends StatelessWidget {
  const AddressScreen({
    super.key,
    required this.controller,
    required this.onExit,
    this.cameraBuilder,
  });
  final AddressController controller;
  final Future<void> Function() onExit;
  final CameraBuilder? cameraBuilder;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      if (controller.covered) {
        return const Scaffold(body: Center(child: Text('Address hidden')));
      }
      final result = controller.verification,
          handle = controller.scanHandle,
          id = controller.operationId;
      final largeText = MediaQuery.textScalerOf(context).scale(14) >= 21;
      final dockDecision = result != null && !largeText;
      return Scaffold(
        appBar: hazeAppBar(
          context,
          trailing: IconButton(
            tooltip: 'Close address check',
            onPressed: onExit,
            icon: const Icon(Icons.close),
          ),
          title: const Text('Check receive address'),
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: HazeSizing.contentWidth,
              ),
              child: ScrollAffordance(
                fadeEnabled: handle == null && (result == null || dockDecision),
                builder: (scroll) => ListView(
                  controller: scroll,
                  key: ValueKey('address-${controller.phase.name}'),
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
                  children: [
                    if (result != null) ...[
                      _AddressStatus(
                        ownership: result.ownership,
                        title: switch (result.ownership) {
                          AddressOwnership.external =>
                            'This address belongs to Account 0',
                          AddressOwnership.internal =>
                            'This is a change address',
                          AddressOwnership.notOwned => 'Not from this wallet',
                        },
                        message: switch (result.ownership) {
                          AddressOwnership.external => 'The signer derived this external receiving address from the local vault.',
                          AddressOwnership.internal => 'This address belongs to the vault’s internal change scope. Use an external receiving address shown by Vizor.',
                          AddressOwnership.notOwned => 'Do not receive to this address for this vault. Check the account selected in Vizor.',
                        },
                      ),
                      const SizedBox(height: 28),
                      _AddressWell(address: result.address),
                      if (result.ownership == AddressOwnership.external) ...[
                        const SizedBox(height: 20),
                        const _AddressAside(
                          icon: Icons.compare_arrows_outlined,
                          text: 'Compare every character with the address shown in Vizor before using it. This phone cannot inspect Vizor’s screen.',
                        ),
                      ],
                      const SizedBox(height: 24),
                      const _AddressFacts(
                        rows: [
                          ('Wallet account', 'Account 0'),
                          ('Wallet network', 'Zcash testnet'),
                          ('Shielded pool', 'Orchard'),
                        ],
                      ),
                      const SizedBox(height: 20),
                      const _AddressAside(
                        icon: Icons.info_outline,
                        text: 'This check confirms local ownership only. It does not authenticate Vizor or check balances and confirmations.',
                      ),
                      if (!dockDecision) ...[
                        const SizedBox(height: 28),
                        _AddressDecision(onExit: onExit),
                      ],
                    ] else if (handle != null && id != null) ...[
                      Text(
                        'Scan the address in Vizor',
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'Use the plain address QR for this testnet account. The camera stops before native authentication checks ownership.',
                      ),
                      const SizedBox(height: 24),
                      SizedBox(
                        height: 300,
                        child:
                            cameraBuilder?.call(
                              handle,
                              (result) => controller.acceptCameraResult(
                                id,
                                handle,
                                result,
                              ),
                            ) ??
                            QrCamera(
                              key: ValueKey('address-camera-$handle'),
                              handle: handle,
                              onResult: (result) => controller
                                  .acceptCameraResult(id, handle, result),
                            ),
                      ),
                    ] else ...[
                      const Icon(Icons.shield_outlined, size: 48),
                      const SizedBox(height: 28),
                      Text(
                        controller.phase == AddressPhase.authenticating
                            ? 'Checking address ownership'
                            : 'Check a receiving address',
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        controller.phase == AddressPhase.authenticating
                            ? 'The camera has stopped and the scanned address is fixed for this check. Confirm fresh device authentication to continue.'
                            : 'Scan a receiving address shown by Vizor. This signer will use fresh device authentication to check it against the local vault.',
                      ),
                      const SizedBox(height: 28),
                      if (controller.busy)
                        const Center(child: CircularProgressIndicator())
                      else
                        FilledButton(
                          onPressed: controller.canStart
                              ? controller.start
                              : null,
                          child: const Text('Scan address'),
                        ),
                    ],
                    if (controller.message case final message?) ...[
                      const SizedBox(height: 24),
                      Semantics(liveRegion: true, child: Text(message)),
                    ],
                    if (result == null && handle != null) ...[
                      const SizedBox(height: 24),
                      OutlinedButton(
                        onPressed: controller.close,
                        child: const Text('Cancel check'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
        bottomNavigationBar: dockDecision
            ? _AddressDecisionDock(onExit: onExit)
            : null,
      );
    },
  );
}

class _AddressDecision extends StatelessWidget {
  const _AddressDecision({required this.onExit});
  final Future<void> Function() onExit;

  @override
  Widget build(BuildContext context) => FilledButton(
    onPressed: onExit,
    child: const Text('Hide and return home'),
  );
}

class _AddressDecisionDock extends StatelessWidget {
  const _AddressDecisionDock({required this.onExit});
  final Future<void> Function() onExit;

  @override
  Widget build(BuildContext context) => Material(
    key: const ValueKey('address-result-decision-dock'),
    color: Theme.of(context).scaffoldBackgroundColor,
    child: SafeArea(
      top: false,
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: HazeSizing.contentWidth),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
            child: SizedBox(
              width: double.infinity,
              child: _AddressDecision(onExit: onExit),
            ),
          ),
        ),
      ),
    ),
  );
}

class _AddressStatus extends StatelessWidget {
  const _AddressStatus({
    required this.ownership,
    required this.title,
    required this.message,
  });

  final AddressOwnership ownership;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    final color = switch (ownership) {
      AddressOwnership.external => context.positiveMark,
      AddressOwnership.internal => context.warningMark,
      AddressOwnership.notOwned => Theme.of(context).colorScheme.error,
    };
    final icon = switch (ownership) {
      AddressOwnership.external => Icons.verified_outlined,
      AddressOwnership.internal => Icons.info_outline,
      AddressOwnership.notOwned => Icons.error_outline,
    };
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(left: BorderSide(color: color, width: 2)),
      ),
      child: Padding(
        padding: const EdgeInsets.only(left: 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: color, size: 22),
            const SizedBox(height: 14),
            Text(title, style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 8),
            Text(message),
          ],
        ),
      ),
    );
  }
}

class _AddressWell extends StatelessWidget {
  const _AddressWell({required this.address});
  final String address;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(HazeRadii.surface),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Checked address', style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: 4),
        Text(
          'Shielded · Orchard',
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: context.secondaryText),
        ),
        const SizedBox(height: 14),
        Text(
          address,
          textDirection: TextDirection.ltr,
          style: Theme.of(context).textTheme.bodyMedium
              ?.copyWith(fontFamily: 'Geist Mono', height: 1.6),
        ),
      ],
    ),
  );
}

class _AddressAside extends StatelessWidget {
  const _AddressAside({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Icon(icon, size: 17, color: context.secondaryText),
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

class _AddressFacts extends StatelessWidget {
  const _AddressFacts({required this.rows});
  final List<(String, String)> rows;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      for (var index = 0; index < rows.length; index++) ...[
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: Text(rows[index].$1)),
              const SizedBox(width: 16),
              Flexible(
                child: Text(
                  rows[index].$2,
                  textAlign: TextAlign.end,
                  style: Theme.of(context).textTheme.labelLarge,
                ),
              ),
            ],
          ),
        ),
        if (index != rows.length - 1) const Divider(height: 1),
      ],
    ],
  );
}
