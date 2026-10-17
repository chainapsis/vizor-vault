import 'package:flutter/material.dart';

import '../data/address_service.dart';
import '../data/signer_network.dart';
import 'address_controller.dart';
import 'action_dock.dart';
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
      final dockDecision = result != null;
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
              child: LayoutBuilder(
                builder: (context, bounds) => ScrollAffordance(
                  fadeEnabled:
                      handle == null && (result == null || dockDecision),
                  builder: (scroll) => ListView(
                    controller: scroll,
                    key: ValueKey('address-${controller.phase.name}'),
                    padding: EdgeInsets.fromLTRB(
                      HazeSpacing.pageInset(bounds.maxWidth),
                      12,
                      HazeSpacing.pageInset(bounds.maxWidth),
                      32,
                    ),
                    children: [
                      if (result != null) ...[
                        _AddressStatus(
                          ownership: result.ownership,
                          title: switch (result.ownership) {
                            AddressOwnership.external =>
                              'This address belongs to Account\u00A00',
                            AddressOwnership.internal =>
                              'This is a change address',
                            AddressOwnership.notOwned => 'Not from this wallet',
                          },
                          message: switch (result.ownership) {
                            AddressOwnership.external => 'The signer derived this external receiving address from the local vault.',
                            AddressOwnership.internal => 'This address belongs to the vault’s internal change scope. Use an external receiving address shown by your wallet app.',
                            AddressOwnership.notOwned => 'Do not receive to this address for this vault. Check the account selected in your wallet app.',
                          },
                        ),
                        const SizedBox(height: 28),
                        _AddressWell(address: result.address),
                        if (result.ownership == AddressOwnership.external) ...[
                          const SizedBox(height: 20),
                          const _AddressAside(
                            icon: Icons.compare_arrows_outlined,
                            text: 'Compare each group with the address in your wallet app before using it. This phone cannot see that app’s screen.',
                          ),
                        ],
                        const SizedBox(height: 24),
                        const _AddressFacts(
                          rows: [
                            ('Wallet account', 'Account\u00A00'),
                            ('Wallet network', kSignerNetworkLabel),
                            ('Shielded pool', 'Orchard'),
                          ],
                        ),
                        const SizedBox(height: 20),
                        const _AddressAside(
                          icon: Icons.info_outline,
                          text: 'This check confirms local ownership only. It does not verify your wallet app or check balances and confirmations.',
                        ),
                      ] else if (handle != null && id != null) ...[
                        Text(
                          'Scan the address shown in your wallet app',
                          style: Theme.of(context).textTheme.headlineSmall,
                        ),
                        const SizedBox(height: 12),
                        const Text(
                          'Use the plain address QR for this $kSignerNetwork account. The camera stops before native authentication checks ownership.',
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
                              : 'Scan a receiving address shown by your wallet app. This signer will use fresh device authentication to check it against the local vault.',
                        ),
                        const SizedBox(height: 28),
                        if (controller.busy)
                          const Center(child: CircularProgressIndicator()),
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
        ),
        bottomNavigationBar: dockDecision
            ? _AddressDecisionDock(onExit: onExit)
            : result == null && handle == null && !controller.busy
            ? HazeActionDock(
                key: const ValueKey('address-start-action-dock'),
                child: FilledButton(
                  onPressed: controller.canStart ? controller.start : null,
                  child: const Text('Scan address'),
                ),
              )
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
  Widget build(BuildContext context) => HazeActionDock(
    key: const ValueKey('address-result-decision-dock'),
    child: _AddressDecision(onExit: onExit),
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
  Widget build(BuildContext context) => HazeNotice(
    // Only external ownership earns the verified treatment.
    tone: switch (ownership) {
      AddressOwnership.external => HazeNoticeTone.verified,
      AddressOwnership.internal => HazeNoticeTone.info,
      AddressOwnership.notOwned => HazeNoticeTone.caution,
    },
    icon: switch (ownership) {
      AddressOwnership.external => Icons.verified_outlined,
      AddressOwnership.internal => Icons.info_outline,
      AddressOwnership.notOwned => Icons.error_outline,
    },
    title: title,
    titleStyle: Theme.of(context).textTheme.titleLarge,
    body: message,
  );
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
        HazeChunkedValue(address, style: HazeType.value),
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
          child: HazeFactRow(label: rows[index].$1, value: rows[index].$2),
        ),
        if (index != rows.length - 1) const Divider(height: 1),
      ],
    ],
  );
}
