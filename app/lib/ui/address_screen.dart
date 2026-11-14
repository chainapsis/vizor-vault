import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../data/account_display_name.dart';
import '../data/address_service.dart';
import '../data/signer_network.dart';
import 'address_controller.dart';
import 'scan_presentation_commit.dart';
import 'action_dock.dart';
import 'app_theme.dart';
import 'balanced_title.dart';
import 'copy/controller_copy.dart';
import 'copy/model_copy.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'vault_motion.dart';
import 'vault_components.dart';
import 'scroll_affordance.dart';
import 'task_components.dart';
import 'vault_semantic_ids.dart';
import 'vault_icon.dart';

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
      final unavailable = result == null && !verifying;
      return ScanPresentationCommit(
        binding: controller.presentationPending ? result : null,
        onRendered: () => controller.acknowledgeRenderedResult(result!),
        child: Semantics(
          identifier: VaultSemanticIds.screenAddressScan,
          container: true,
          child: Scaffold(
            appBar: vaultAppBar(
              context,
              title: const Text(ScreenCopy.checkReceiveAddress),
              trailing: VaultCloseButton(
                label: verifying
                    ? ScreenCopy.cancel
                    : ScreenCopy.closeAddressCheck,
                identifier: verifying
                    ? VaultSemanticIds.actionCancel
                    : VaultSemanticIds.actionClose,
                onPressed: onExit,
              ),
            ),
            body: AbsorbPointer(
              absorbing: controller.presentationPending,
              child: SafeArea(
                child: VaultPage(
                  verticalInset: result != null
                      ? 20
                      : unavailable
                      ? 0
                      : VaultSpacing.lg,
                  child: LayoutBuilder(
                    builder: (context, bounds) => ScrollAffordance(
                      fadeEnabled: result != null || unavailable,
                      builder: (scroll) => SingleChildScrollView(
                        controller: scroll,
                        padding: unavailable
                            ? const EdgeInsets.only(
                                top: 20,
                                bottom: VaultSpacing.lg,
                              )
                            : EdgeInsets.zero,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            minHeight: unavailable
                                ? math.max(
                                    0.0,
                                    bounds.maxHeight - 20 - VaultSpacing.lg,
                                  )
                                : bounds.maxHeight,
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.start,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Center(
                                child: _AddressScopeLine(
                                  account: accountName.signingLabel,
                                  network:
                                      signerNetworkState.signerNetworkLabel,
                                ),
                              ),
                              const SizedBox(height: 20),
                              if (result != null) ...[
                                _AddressVerdictHeading(
                                  result: result,
                                  account: accountName.signingLabel,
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
                                VaultSurface(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: VaultSpacing.md,
                                  ),
                                  child: VaultDetailsRow(
                                    label: ScreenCopy.addressCheckConfirms,
                                    child: Text(_details(result)),
                                  ),
                                ),
                              ] else if (verifying) ...[
                                _AddressCheckingCard(
                                  height: math.min(420.0, bounds.maxWidth),
                                ),
                              ] else ...[
                                VaultStatusBlock(
                                  icon: VaultGlyph.shield,
                                  title: ScreenCopy.addressCheckUnavailable,
                                  body: controller.message == null
                                      ? ScreenCopy.scanAddressAgain
                                      : controllerMessageText(
                                          controller.message!,
                                        ),
                                  liveRegion: controller.message != null,
                                ),
                              ],
                              if (!unavailable &&
                                  controller.message != null) ...[
                                const SizedBox(height: 16),
                                Semantics(
                                  liveRegion: true,
                                  child: Text(
                                    controllerMessageText(controller.message!),
                                  ),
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
            ),
            bottomNavigationBar: VaultActionDock(
              key: ValueKey(
                result != null
                    ? 'address-result-decision-dock'
                    : 'address-check-action-dock',
              ),
              child: result != null
                  ? VaultButton(
                      label: ScreenCopy.hideAndReturnHome,
                      onPressed: controller.presentationPending ? null : onExit,
                      semanticsIdentifier: VaultSemanticIds.responseHideHome,
                    )
                  : verifying
                  ? const SizedBox(height: VaultSizing.primaryAction)
                  : controller.busy
                  ? VaultButton(
                      label: ScreenCopy.cancel,
                      kind: VaultButtonKind.secondary,
                      onPressed: onExit,
                      semanticsIdentifier: VaultSemanticIds.actionCancel,
                    )
                  : VaultButton(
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

class _AddressScopeLine extends StatelessWidget {
  const _AddressScopeLine({required this.account, required this.network});

  final String account;
  final String network;

  @override
  Widget build(BuildContext context) => Semantics(
    label: '$account · $network',
    excludeSemantics: true,
    child: Text.rich(
      key: const ValueKey('address-account-network'),
      TextSpan(
        children: [
          TextSpan(
            text: account,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurface,
              fontWeight: FontWeight.w500,
            ),
          ),
          TextSpan(
            text: ' · $network',
            style: TextStyle(color: context.secondaryText),
          ),
        ],
      ),
      textAlign: TextAlign.center,
      style: Theme.of(context).textTheme.bodyMedium
          ?.copyWith(fontSize: 14, height: 20 / 14),
    ),
  );
}

class _AddressCheckingCard extends StatelessWidget {
  const _AddressCheckingCard({required this.height});
  final double height;

  @override
  Widget build(BuildContext context) => Container(
    height: height,
    decoration: BoxDecoration(
      color: AppColors.darkBase,
      borderRadius: BorderRadius.circular(VaultRadii.cameraQr),
    ),
    padding: const EdgeInsets.all(VaultSpacing.lg),
    child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        SizedBox.square(
          dimension: 28,
          child: const VaultDelayedIndicator(
            reducedChild: VaultIcon(
              VaultGlyph.hourglass,
              color: AppColors.lightGround,
            ),
            child: CircularProgressIndicator(
              strokeWidth: 3,
              color: AppColors.lightGround,
              backgroundColor: AppColors.cameraTrack,
            ),
          ),
        ),
        const SizedBox(height: VaultSpacing.md),
        Text(
          ScreenCopy.checkingAddress,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodyMedium
              ?.copyWith(color: AppColors.darkBody),
        ),
      ],
    ),
  );
}

class _AddressVerdictHeading extends StatelessWidget {
  const _AddressVerdictHeading({required this.result, required this.account});
  final AddressVerification result;
  final String account;

  @override
  Widget build(BuildContext context) {
    final tone = result.verdict == AddressVerdict.ownedReceive
        ? VaultNoticeTone.verified
        : result.verdict == AddressVerdict.ownedChange ||
              result.verdict == AddressVerdict.ownedMixed
        ? VaultNoticeTone.info
        : VaultNoticeTone.caution;
    final color = switch (tone) {
      VaultNoticeTone.verified => context.positiveMark,
      VaultNoticeTone.info => context.secondaryText,
      VaultNoticeTone.caution => context.warningMark,
    };
    final body = _verdictBody(result, account);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: VaultSpacing.xxs),
      child: Semantics(
        container: true,
        liveRegion: true,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Theme.of(context).colorScheme.surface,
                border: Border.all(color: Theme.of(context).dividerColor),
              ),
              child: VaultIcon(
                switch (tone) {
                  VaultNoticeTone.verified => VaultGlyph.check,
                  VaultNoticeTone.info => VaultGlyph.info,
                  VaultNoticeTone.caution => VaultGlyph.warning,
                },
                color: color,
                size: 20,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  LayoutBuilder(
                    builder: (context, bounds) {
                      final title = _verdictTitle(result, account);
                      final direction = Directionality.of(context);
                      final scaler = MediaQuery.textScalerOf(context);
                      final locale = Localizations.maybeLocaleOf(context);
                      final layout = balancedTitleLayout(
                        title: title,
                        style: DefaultTextStyle.of(context).style.merge(
                          Theme.of(context).textTheme.headlineMedium
                              ?.copyWith(height: 30 / 24),
                        ),
                        scaler: scaler,
                        direction: direction,
                        locale: locale,
                        maxWidth: bounds.maxWidth,
                        bold: MediaQuery.boldTextOf(context),
                      );
                      return Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: SizedBox(
                          width: layout.width,
                          child: Text(
                            title,
                            style: layout.style,
                            textAlign: TextAlign.start,
                            textDirection: direction,
                            textScaler: scaler,
                            locale: locale,
                          ),
                        ),
                      );
                    },
                  ),
                  if (body != null) ...[
                    const SizedBox(height: VaultSpacing.xxs),
                    Text(
                      body,
                      style: Theme.of(context).textTheme.bodyMedium
                          ?.copyWith(color: context.secondaryText),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _verdictTitle(AddressVerification result, String account) =>
    _shieldedOwnershipUnconfirmed(result)
    ? ScreenCopy.addressNotConfirmed
    : switch (result.verdict) {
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
    _shieldedOwnershipUnconfirmed(result)
    ? ScreenCopy.addressShieldedOwnershipUnconfirmedBody(account)
    : switch (result.verdict) {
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
    // Existing Orchard checks cannot distinguish a foreign receiver from a
    // one-time address without the purpose/index metadata the scan omits.
    AddressComponentState.foreign => ScreenCopy.notConfirmed,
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

bool _shieldedOwnershipUnconfirmed(AddressVerification result) =>
    result.verdict == AddressVerdict.foreign &&
    result.receiverMask == 1 &&
    result.orchardState == AddressComponentState.foreign;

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
  AddressKind.p2pkh || AddressKind.p2sh => ScreenCopy.transparentAddress,
  AddressKind.tex => ScreenCopy.texAddress,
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
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surface,
      borderRadius: BorderRadius.circular(VaultRadii.surface),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        VaultFactRow(
          label: ScreenCopy.checkedAddress,
          value: kind,
          labelStyle: Theme.of(context).textTheme.bodySmall
              ?.copyWith(fontSize: 14, color: context.secondaryText),
          valueStyle: Theme.of(context).textTheme.bodySmall
              ?.copyWith(fontSize: 14, color: context.secondaryText),
        ),
        const SizedBox(height: VaultSpacing.xs),
        VaultChunkedValue(
          address,
          semanticsLabel: ScreenCopy.fullAddress(address),
          style: VaultType.value.copyWith(
            fontSize: 15,
            height: 24 / 15,
            color: Theme.of(context).colorScheme.onSurface,
          ),
        ),
      ],
    ),
  );
}
