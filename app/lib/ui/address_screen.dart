import 'package:flutter/material.dart';

import '../data/account_display_name.dart';
import '../data/address_service.dart';
import '../data/signer_network.dart';
import 'address_controller.dart';
import 'scan_presentation_commit.dart';
import 'action_dock.dart';
import 'app_theme.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'task_components.dart';

class AddressScreen extends StatelessWidget {
  const AddressScreen({
    super.key,
    required this.controller,
    required this.onExit,
    required this.accountName,
  });
  final AddressController controller;
  final Future<void> Function() onExit;
  final AccountDisplayName accountName;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      if (controller.covered) {
        return const Scaffold(body: Center(child: Text('Address hidden')));
      }
      final result = controller.verification;
      final verifying = controller.phase == AddressPhase.verifying;
      return ScanPresentationCommit(
        binding: controller.presentationPending ? result : null,
        onRendered: () => controller.acknowledgeRenderedResult(result!),
        child: Scaffold(
        appBar: hazeAppBar(
          context,
          title: const Text('Check receive address'),
          trailing:
              verifying
                  ? null
                  : IconButton(
                    tooltip: 'Close address check',
                    onPressed: onExit,
                    icon: const Icon(Icons.close),
                  ),
        ),
        body: AbsorbPointer(
          absorbing: controller.presentationPending,
          child: SafeArea(
          child: HazePage(
            child: LayoutBuilder(
              builder:
                  (context, bounds) => SingleChildScrollView(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(minHeight: bounds.maxHeight),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (result != null) ...[
                            HazeScopeLine(
                              labels: [
                                accountName.signingLabel,
                                kSignerNetworkLabel,
                              ],
                              cautionLabels:
                                  kSignerNetwork == 'testnet'
                                      ? {kSignerNetworkLabel}
                                      : const {},
                            ),
                            const SizedBox(height: 20),
                            HazeNotice(
                              tone: switch (result.ownership) {
                                AddressOwnership.external =>
                                  HazeNoticeTone.verified,
                                AddressOwnership.internal =>
                                  HazeNoticeTone.info,
                                AddressOwnership.notOwned =>
                                  HazeNoticeTone.caution,
                              },
                              title: switch (result.ownership) {
                                AddressOwnership.external =>
                                  'Receive address verified',
                                AddressOwnership.internal =>
                                  'This is a change address',
                                AddressOwnership.notOwned =>
                                  'Not from this wallet',
                              },
                              body: switch (result.ownership) {
                                AddressOwnership.external =>
                                  'This address belongs to ${accountName.signingLabel}. Compare every group with your wallet app.',
                                AddressOwnership.internal =>
                                  'Ask your wallet app for a receiving address instead.',
                                AddressOwnership.notOwned =>
                                  'Check the account selected in your wallet app before receiving funds.',
                              },
                            ),
                            const SizedBox(height: 20),
                            _AddressWell(address: result.address),
                            const SizedBox(height: 12),
                            const HazeDetailsRow(
                              label: 'What this check confirms',
                              child: Text(
                                'This phone checks whether the address belongs to this account. It cannot verify your wallet app, balances or confirmations.',
                              ),
                            ),
                          ] else if (verifying) ...[
                            HazeScanViewport(
                              camera: const ColoredBox(color: Colors.black),
                              verifying: true,
                              message: 'Checking this address…',
                            ),
                          ] else ...[
                            const HazeStatusBlock(
                              icon: Icons.shield_outlined,
                              title: 'Address check unavailable',
                              body: 'Return home and scan the address again.',
                            ),
                          ],
                          if (controller.message case final message?) ...[
                            const SizedBox(height: 16),
                            Semantics(liveRegion: true, child: Text(message)),
                          ],
                        ],
                      ),
                    ),
                  ),
            ),
          ),
        ),
        ),
        bottomNavigationBar: HazeActionDock(
          key: ValueKey(
            result != null
                ? 'address-result-decision-dock'
                : 'address-check-action-dock',
          ),
          child:
              result != null
                  ? HazeButton(label: 'Hide and return home',
                      onPressed: controller.presentationPending ? null : onExit)
                  : verifying || controller.busy
                  ? HazeButton(
                    label: 'Cancel',
                    kind: HazeButtonKind.secondary,
                    onPressed: onExit,
                  )
                  : HazeButton(label: 'Close', onPressed: onExit),
        ),
        ),
      );
    },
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
          'Shielded address',
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: context.secondaryText),
        ),
        const SizedBox(height: 14),
        HazeChunkedValue(address, style: HazeType.value),
      ],
    ),
  );
}
