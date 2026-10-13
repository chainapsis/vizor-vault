import 'package:flutter/material.dart';

import '../data/address_service.dart';
import 'address_controller.dart';
import 'qr_camera.dart';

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
      return Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: 'Close address check',
            onPressed: onExit,
            icon: const Icon(Icons.close),
          ),
          title: const Text('Check receive address'),
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: ListView(
                key: ValueKey('address-${controller.phase.name}'),
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
                children: [
                  if (result != null) ...[
                    Icon(switch (result.ownership) {
                      AddressOwnership.external => Icons.verified_outlined,
                      AddressOwnership.internal => Icons.info_outline,
                      AddressOwnership.notOwned => Icons.error_outline,
                    }, size: 44),
                    const SizedBox(height: 24),
                    Text(switch (result.ownership) {
                      AddressOwnership.external => 'Receive address verified',
                      AddressOwnership.internal => 'Internal change address',
                      AddressOwnership.notOwned =>
                        'Address does not belong to this account',
                    }, style: Theme.of(context).textTheme.headlineSmall),
                    const SizedBox(height: 12),
                    Text(switch (result.ownership) {
                      AddressOwnership.external => 'This signer derived the address from this vault. Compare the full address with Vizor before receiving.',
                      AddressOwnership.internal => 'This address belongs to the vault’s internal change scope. Use an external receive address shown by Vizor and check it again.',
                      AddressOwnership.notOwned => 'Do not receive to this address for this vault. Check the account selected in Vizor and scan a new address.',
                    }),
                    const SizedBox(height: 28),
                    Text(
                      'Full address',
                      style: Theme.of(context).textTheme.labelLarge,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      result.address,
                      textDirection: TextDirection.ltr,
                      style: Theme.of(context).textTheme.bodyMedium
                          ?.copyWith(fontFamily: 'Geist Mono', height: 1.6),
                    ),
                    const SizedBox(height: 24),
                    const Text('Zcash testnet · Account 0 · Orchard'),
                    const SizedBox(height: 12),
                    const Text(
                      'Ownership does not authenticate Vizor or the QR source. This phone cannot check balances or confirmations.',
                    ),
                    const SizedBox(height: 28),
                    FilledButton(
                      onPressed: onExit,
                      child: const Text('Hide and return home'),
                    ),
                  ] else if (handle != null && id != null) ...[
                    Text(
                      'Scan your receive address in Vizor',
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
                            onResult: (result) => controller.acceptCameraResult(
                              id,
                              handle,
                              result,
                            ),
                          ),
                    ),
                  ] else ...[
                    const Icon(Icons.shield_outlined, size: 48),
                    const SizedBox(height: 28),
                    Text(
                      controller.phase == AddressPhase.authenticating
                          ? 'Checking ownership'
                          : 'Check before receiving',
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Scan a receive address shown by Vizor. This signer will use fresh native authentication to check it against the local vault.',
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
      );
    },
  );
}
