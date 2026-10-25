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
            trailing: verifying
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
                  builder: (context, bounds) => SingleChildScrollView(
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
                              cautionLabels: kSignerNetwork == 'testnet'
                                  ? {kSignerNetworkLabel}
                                  : const {},
                            ),
                            const SizedBox(height: 20),
                            HazeNotice(
                              tone:
                                  result.verdict == AddressVerdict.ownedReceive
                                  ? HazeNoticeTone.verified
                                  : result.verdict ==
                                            AddressVerdict.ownedChange ||
                                        result.verdict ==
                                            AddressVerdict.ownedMixed
                                  ? HazeNoticeTone.info
                                  : HazeNoticeTone.caution,
                              title: _verdictTitle(
                                result,
                                accountName.signingLabel,
                              ),
                              body: _verdictBody(
                                result,
                                accountName.signingLabel,
                              ),
                            ),
                            if (_componentLines(result) case final lines
                                when lines.isNotEmpty) ...[
                              const SizedBox(height: 12),
                              for (final line in lines)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 4),
                                  child: Text(line),
                                ),
                            ],
                            const SizedBox(height: 20),
                            _AddressWell(
                              address: result.address,
                              kind: _addressKindLabel(result.kind),
                            ),
                            const SizedBox(height: 12),
                            HazeDetailsRow(
                              label: 'What this check confirms',
                              child: Text(_details(result)),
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
            child: result != null
                ? HazeButton(
                    label: 'Hide and return home',
                    onPressed: controller.presentationPending ? null : onExit,
                  )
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

String _verdictTitle(AddressVerification result, String account) =>
    switch (result.verdict) {
      AddressVerdict.ownedReceive => 'Receive address verified',
      AddressVerdict.ownedChange => 'This is a change address',
      AddressVerdict.ownedMixed => 'Check this receiving address',
      AddressVerdict.foreign => 'Not from $account',
      AddressVerdict.inconclusive => 'Address not confirmed',
      AddressVerdict.partial => 'Address only partly checked',
      AddressVerdict.mixedMismatch => "Address doesn't fully match",
      AddressVerdict.unsupported => 'Address type not supported',
      AddressVerdict.wrongNetwork => 'Different network',
      AddressVerdict.unavailableNetwork => 'Network not supported',
    };

String? _verdictBody(
  AddressVerification result,
  String account,
) => switch (result.verdict) {
  AddressVerdict.ownedReceive => null,
  AddressVerdict.ownedChange =>
    'Ask your wallet app for a receiving address instead.',
  AddressVerdict.ownedMixed => 'It includes a change address. Ask your wallet app for a receiving address instead.',
  AddressVerdict.foreign =>
    'Check the account selected in your wallet app before receiving funds.',
  AddressVerdict.inconclusive when result.unsupportedMask != 0 =>
    "This phone couldn't confirm the public option and can't check every other option. "
        'Check the account and full address in your wallet app before using it.',
  AddressVerdict.inconclusive => "This phone couldn't confirm the public option. Check the account in your wallet app, or use a shielded receiving address.",
  AddressVerdict.partial => "This phone can't check every receiving option. Confirm the full address and account in your wallet app before using it.",
  AddressVerdict.mixedMismatch =>
    "Part of this address isn't from $account. Check the account in your wallet app before using it.",
  AddressVerdict.unsupported => "This phone can't check this address. Ask your wallet app for a supported receiving address.",
  AddressVerdict.wrongNetwork =>
    'This address is for ${_networkLabel(result.detectedNetwork)}. Switch to ${_networkLabel(result.detectedNetwork)} in Settings, then scan it again.',
  AddressVerdict.unavailableNetwork => "This address is for Regtest, which Vault can't check. Show a Mainnet or Testnet address in your wallet app.",
};

List<String> _componentLines(AddressVerification result) {
  if (!const {
    AddressVerdict.ownedMixed,
    AddressVerdict.inconclusive,
    AddressVerdict.partial,
    AddressVerdict.mixedMismatch,
  }.contains(result.verdict)) {
    return const [];
  }
  String state(AddressComponentState value) => switch (value) {
    AddressComponentState.ownedReceive => 'Matches this account',
    AddressComponentState.ownedChange => 'Change address',
    AddressComponentState.foreign => "Doesn't match this account",
    AddressComponentState.notFoundInWindow => 'Not confirmed',
    _ => 'Not checked',
  };
  return [
    if (result.receiverMask & 1 != 0)
      'Shielded option — ${state(result.orchardState)}',
    if (result.receiverMask & 2 != 0)
      'Public option — ${state(result.transparentState)}',
    if (result.unsupportedMask != 0) 'Other options — Not checked',
  ];
}

String _details(AddressVerification result) {
  final base =
      result.verdict == AddressVerdict.ownedReceive ||
          result.verdict == AddressVerdict.ownedChange ||
          result.verdict == AddressVerdict.ownedMixed
      ? 'This phone checked the supported address options against this account.'
      : 'This phone could not verify this whole address against this account.';
  final searched =
      result.transparentState == AddressComponentState.notFoundInWindow &&
          result.searchLimit == 256
      ? ' Checked the first 256 receiving and 256 change addresses.'
      : '';
  return '$base$searched It cannot verify your wallet app, balances or confirmations.';
}

String _addressKindLabel(AddressKind kind) => switch (kind) {
  AddressKind.ua => 'Unified address',
  AddressKind.p2pkh || AddressKind.p2sh || AddressKind.tex => 'Public address',
  AddressKind.sapling || AddressKind.sprout => 'Shielded address',
};

String _networkLabel(AddressNetwork network) => switch (network) {
  AddressNetwork.mainnet => 'Mainnet',
  AddressNetwork.testnet => 'Testnet',
  AddressNetwork.regtest => 'Regtest',
};

class _AddressWell extends StatelessWidget {
  const _AddressWell({required this.address, required this.kind});
  final String address;
  final String kind;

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
          kind,
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: context.secondaryText),
        ),
        const SizedBox(height: 14),
        HazeChunkedValue(address, style: HazeType.value),
      ],
    ),
  );
}
