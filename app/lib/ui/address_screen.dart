import 'package:flutter/material.dart';

import '../data/account_display_name.dart';
import '../data/address_service.dart';
import '../data/signer_network.dart';
import 'address_controller.dart';
import 'scan_presentation_commit.dart';
import 'action_dock.dart';
import 'app_theme.dart';
import 'copy/controller_copy.dart';
import 'copy/model_copy.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'task_components.dart';
import 'vault_semantic_ids.dart';
import 'vault_identified_semantics.dart';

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
        return const Scaffold(
          body: Center(child: Text(ScreenCopy.addressHidden)),
        );
      }
      final result = controller.verification;
      final verifying = controller.phase == AddressPhase.verifying;
      return ScanPresentationCommit(
        binding: controller.presentationPending ? result : null,
        onRendered: () => controller.acknowledgeRenderedResult(result!),
        child: Semantics(
          identifier: VaultSemanticIds.screenAddressScan,
          container: true,
          child: Scaffold(
            appBar: hazeAppBar(
              context,
              title: const Text(ScreenCopy.checkReceiveAddress),
              trailing: verifying
                  ? null
                  : VaultIdentifiedSemantics(
                      identifier: VaultSemanticIds.actionClose,
                      child: IconButton(
                        tooltip: ScreenCopy.closeAddressCheck,
                        onPressed: onExit,
                        icon: const Icon(Icons.close),
                      ),
                    ),
            ),
            body: AbsorbPointer(
              absorbing: controller.presentationPending,
              child: SafeArea(
                child: HazePage(
                  child: LayoutBuilder(
                    builder: (context, bounds) => SingleChildScrollView(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: bounds.maxHeight,
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (result != null) ...[
                              HazeScopeLine(
                                labels: [
                                  accountName.signingLabel,
                                  signerNetworkState.signerNetworkLabel,
                                ],
                                cautionLabels: kSignerNetwork == 'testnet'
                                    ? {signerNetworkState.signerNetworkLabel}
                                    : const {},
                              ),
                              const SizedBox(height: 20),
                              HazeNotice(
                                tone:
                                    result.verdict ==
                                        AddressVerdict.ownedReceive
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
                                label: ScreenCopy.addressCheckConfirms,
                                child: Text(_details(result)),
                              ),
                            ] else if (verifying) ...[
                              HazeScanViewport(
                                camera: const ColoredBox(color: Colors.black),
                                verifying: true,
                                message: ScreenCopy.checkingAddress,
                              ),
                            ] else ...[
                              const HazeStatusBlock(
                                icon: Icons.shield_outlined,
                                title: ScreenCopy.addressCheckUnavailable,
                                body: ScreenCopy.scanAddressAgain,
                              ),
                            ],
                            if (controller.message case final message?) ...[
                              const SizedBox(height: 16),
                              Semantics(
                                liveRegion: true,
                                child: Text(controllerMessageText(message)),
                              ),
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
                      label: ScreenCopy.hideAndReturnHome,
                      onPressed: controller.presentationPending ? null : onExit,
                      semanticsIdentifier: VaultSemanticIds.responseHideHome,
                    )
                  : verifying || controller.busy
                  ? HazeButton(
                      label: ScreenCopy.cancel,
                      kind: HazeButtonKind.secondary,
                      onPressed: onExit,
                      semanticsIdentifier: VaultSemanticIds.actionCancel,
                    )
                  : HazeButton(
                      label: ScreenCopy.close,
                      onPressed: onExit,
                      semanticsIdentifier: VaultSemanticIds.actionPageClose,
                    ),
            ),
          ),
        ),
      );
    },
  );
}

String _verdictTitle(AddressVerification result, String account) =>
    switch (result.verdict) {
      AddressVerdict.ownedReceive => ScreenCopy.receiveAddressVerified,
      AddressVerdict.ownedChange => ScreenCopy.changeAddress,
      AddressVerdict.ownedMixed => ScreenCopy.checkReceivingAddress,
      AddressVerdict.foreign => ScreenCopy.addressNotFrom(account),
      AddressVerdict.inconclusive => ScreenCopy.addressNotConfirmed,
      AddressVerdict.partial => ScreenCopy.addressPartlyChecked,
      AddressVerdict.mixedMismatch => ScreenCopy.addressDoesNotFullyMatch,
      AddressVerdict.unsupported => ScreenCopy.addressTypeUnsupported,
      AddressVerdict.wrongNetwork => ScreenCopy.differentNetwork,
      AddressVerdict.unavailableNetwork => ScreenCopy.networkUnsupported,
    };

String? _verdictBody(AddressVerification result, String account) =>
    switch (result.verdict) {
      AddressVerdict.ownedReceive => null,
      AddressVerdict.ownedChange => ScreenCopy.useReceivingAddressInstead,
      AddressVerdict.ownedMixed => ScreenCopy.addressOwnedMixedBody,
      AddressVerdict.foreign => ScreenCopy.checkSelectedAccount,
      AddressVerdict.inconclusive when result.unsupportedMask != 0 =>
        ScreenCopy.addressInconclusiveWithUnsupportedBody,
      AddressVerdict.inconclusive => ScreenCopy.addressInconclusiveBody,
      AddressVerdict.partial => ScreenCopy.addressPartialBody,
      AddressVerdict.mixedMismatch => ScreenCopy.addressMixedMismatchBody(
        account,
      ),
      AddressVerdict.unsupported => ScreenCopy.addressUnsupportedBody,
      AddressVerdict.wrongNetwork => ScreenCopy.wrongAddressNetworkBody(
        _networkLabel(result.detectedNetwork),
      ),
      AddressVerdict.unavailableNetwork => ScreenCopy.addressRegtestBody,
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
    AddressComponentState.ownedReceive => ScreenCopy.matchesThisAccount,
    AddressComponentState.ownedChange => ScreenCopy.changeAddressComponent,
    AddressComponentState.foreign => ScreenCopy.doesNotMatchThisAccount,
    AddressComponentState.notFoundInWindow => ScreenCopy.notConfirmed,
    _ => ScreenCopy.notChecked,
  };
  return [
    if (result.receiverMask & 1 != 0)
      ScreenCopy.shieldedOption(state(result.orchardState)),
    if (result.receiverMask & 2 != 0)
      ScreenCopy.publicOption(state(result.transparentState)),
    if (result.unsupportedMask != 0) ScreenCopy.otherOptionsNotChecked,
  ];
}

String _details(AddressVerification result) {
  final base =
      result.verdict == AddressVerdict.ownedReceive ||
          result.verdict == AddressVerdict.ownedChange ||
          result.verdict == AddressVerdict.ownedMixed
      ? ScreenCopy.addressCheckedWhole
      : ScreenCopy.addressNotCheckedWhole;
  final searched =
      result.transparentState == AddressComponentState.notFoundInWindow &&
          result.searchLimit == 256
      ? ScreenCopy.addressSearchWindow
      : '';
  return '$base$searched${ScreenCopy.addressCheckLimit}';
}

String _addressKindLabel(AddressKind kind) => switch (kind) {
  AddressKind.ua => ScreenCopy.unifiedAddress,
  AddressKind.p2pkh ||
  AddressKind.p2sh ||
  AddressKind.tex => ScreenCopy.publicAddress,
  AddressKind.sapling || AddressKind.sprout => ScreenCopy.shieldedAddress,
};

String _networkLabel(AddressNetwork network) => switch (network) {
  AddressNetwork.mainnet => ScreenCopy.mainnet,
  AddressNetwork.testnet => ScreenCopy.testnet,
  AddressNetwork.regtest => ScreenCopy.regtest,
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
        Text(
          ScreenCopy.checkedAddress,
          style: Theme.of(context).textTheme.labelLarge,
        ),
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
