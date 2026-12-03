import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../native/address_check_client.dart';
import '../../../core/wallet/signer_network_client.dart';
import '../state/address_controller.dart';
import '../../../core/native/widgets/scan_presentation_commit.dart';
import '../../../core/design/widgets/action_dock.dart';
import '../../../core/design/widgets/step_scaffold.dart' show Dock;
import '../../../core/design/widgets/vault_button.dart' as foundation;
import '../../../core/design/widgets/pool_badge.dart';
import '../../../core/design/theme/app_theme.dart';
import '../../../core/design/widgets/balanced_title.dart';
import '../../../core/copy/controller_copy.dart';
import '../../../core/copy/controller_messages.dart';
import '../../../core/copy/model_copy.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/review_parts.dart'
    show AddressBlock, DetailRow;
import '../../../core/design/widgets/result_badge.dart';
import '../../../core/design/widgets/result_scaffold.dart';
import '../../../core/design/motion/vault_motion.dart';
import '../../../core/design/widgets/vault_components.dart';
import '../../../core/design/widgets/scroll_affordance.dart';
import '../../../core/design/widgets/task_components.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/widgets/vault_icon.dart';

class AddressScreen extends StatelessWidget {
  const AddressScreen({
    super.key,
    required this.controller,
    required this.onExit,
    required this.walletName,
  });
  final AddressController controller;
  final Future<void> Function() onExit;
  final String walletName;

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
      final currentPresentation =
          result == null || !_designedAddressResult(result);
      return ScanPresentationCommit(
        binding: controller.presentationPending ? result : null,
        onRendered: () => controller.acknowledgeRenderedResult(result!),
        child: Semantics(
          identifier: VaultSemanticIds.screenAddressScan,
          container: true,
          child: (result != null && currentPresentation) || unavailable
              ? AbsorbPointer(
                  absorbing: controller.presentationPending,
                  child: _AddressOutcome(
                    result: result,
                    account: walletName,
                    message: controller.message,
                    presentationPending: controller.presentationPending,
                    onExit: onExit,
                  ),
                )
              : Scaffold(
                  appBar: vaultAppBar(
                    context,
                    leadingWidth: currentPresentation ? 68 : 58,
                    leadingPadding: currentPresentation
                        ? const EdgeInsets.symmetric(horizontal: 10)
                        : const EdgeInsets.only(left: 10),
                    title: result == null
                        ? const Text(ScreenCopy.checkReceiveAddress)
                        : const SizedBox.shrink(),
                    trailing: result != null
                        ? null
                        : VaultCloseButton(
                            label: verifying
                                ? ScreenCopy.cancel
                                : ScreenCopy.closeAddressCheck,
                            identifier: verifying
                                ? VaultSemanticIds.actionCancel
                                : VaultSemanticIds.actionClose,
                            padding: EdgeInsets.only(
                              right: currentPresentation ? 16 : 10,
                            ),
                            onPressed: onExit,
                          ),
                  ),
                  body: AbsorbPointer(
                    absorbing: controller.presentationPending,
                    child: SafeArea(
                      child: VaultPage(
                        maxWidth: currentPresentation
                            ? VaultSizing.contentWidth
                            : double.infinity,
                        horizontalInset: currentPresentation ? 16 : null,
                        verticalInset: result != null ? 32 : VaultSpacing.lg,
                        child: LayoutBuilder(
                          builder: (context, bounds) => ScrollAffordance(
                            fadeEnabled: result != null,
                            builder: (scroll) => SingleChildScrollView(
                              controller: scroll,
                              padding: EdgeInsets.zero,
                              child: ConstrainedBox(
                                constraints: BoxConstraints(
                                  minHeight: bounds.maxHeight,
                                ),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.start,
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    if (result == null) ...[
                                      Center(
                                        child: _AddressScopeLine(
                                          account: walletName,
                                          network: signerNetworkState
                                              .signerNetworkLabel,
                                        ),
                                      ),
                                      const SizedBox(height: 20),
                                    ],
                                    if (result != null) ...[
                                      _AddressVerdictHeading(
                                        result: result,
                                        account: walletName,
                                      ),
                                      const SizedBox(height: 28),
                                      _AddressWell(
                                        address: result.address,
                                        kind: _addressKindLabel(result),
                                        shielded: switch (result.kind) {
                                          AddressKind.ua
                                              when result.receiverMask &
                                                      ~0x05 ==
                                                  0 =>
                                            true,
                                          AddressKind.sapling => true,
                                          AddressKind.p2pkh ||
                                          AddressKind.p2sh ||
                                          AddressKind.tex => false,
                                          _ => null,
                                        },
                                        wallet:
                                            result.verdict ==
                                                AddressVerdict.ownedReceive
                                            ? walletName
                                            : null,
                                      ),
                                      const SizedBox(height: 12),
                                      VaultSurface(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: VaultSpacing.md,
                                        ),
                                        child: VaultDetailsRow(
                                          label:
                                              ScreenCopy.addressCheckConfirms,
                                          child: Text(_details(result)),
                                        ),
                                      ),
                                    ] else ...[
                                      _AddressCheckingCard(
                                        height: math.min(
                                          420.0,
                                          bounds.maxWidth,
                                        ),
                                      ),
                                    ],
                                    if (controller.message != null) ...[
                                      const SizedBox(height: 16),
                                      Semantics(
                                        liveRegion: true,
                                        child: Text(
                                          controllerMessageText(
                                            controller.message!,
                                          ),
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
                  bottomNavigationBar: result == null
                      ? VaultActionDock(
                          key: const ValueKey('address-check-action-dock'),
                          child: const SizedBox(
                            height: VaultSizing.primaryAction,
                          ),
                        )
                      : Dock(
                          key: const ValueKey('address-result-decision-dock'),
                          children: [
                            foundation.VaultButton(
                              label: ScreenCopy.done,
                              onPressed: controller.presentationPending
                                  ? null
                                  : onExit,
                              identifier: VaultSemanticIds.responseHideHome,
                            ),
                          ],
                        ),
                ),
        ),
      );
    },
  );
}

class _AddressOutcome extends StatelessWidget {
  const _AddressOutcome({
    required this.result,
    required this.account,
    required this.message,
    required this.presentationPending,
    required this.onExit,
  });

  final AddressVerification? result;
  final String account;
  final ControllerMessage? message;
  final bool presentationPending;
  final Future<void> Function() onExit;

  @override
  Widget build(BuildContext context) {
    final value = result;
    return Semantics(
      liveRegion: value != null || message != null,
      child: ResultScaffold(
        showBack: false,
        handlesSystemBack: false,
        hero: ResultBadge(
          tone: value == null ? ResultTone.warn : _addressTone(value),
        ),
        title: value == null
            ? ScreenCopy.addressCheckUnavailable
            : _verdictTitle(value, account),
        detail: value == null
            ? message == null
                  ? ScreenCopy.scanAddressAgain
                  : controllerMessageText(message!)
            : _verdictBody(value, account) ?? '',
        supplement: value == null
            ? null
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final line in _componentLines(value))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(line, style: context.type.callout),
                    ),
                  _AddressWell(
                    address: value.address,
                    kind: _addressKindLabel(value),
                  ),
                  const SizedBox(height: 12),
                  VaultListRow(
                    label: ScreenCopy.addressCheckConfirms,
                    onTap: () => showVaultDetailsSheet<void>(
                      context,
                      title: ScreenCopy.addressCheckConfirms,
                      child: Text(_details(value)),
                    ),
                  ),
                  if (message != null) ...[
                    const SizedBox(height: 16),
                    Text(controllerMessageText(message!)),
                  ],
                ],
              ),
        actions: [
          foundation.VaultButton(
            key: ValueKey(
              value == null
                  ? 'address-check-action-dock'
                  : 'address-result-decision-dock',
            ),
            label: value == null ? ScreenCopy.close : ScreenCopy.done,
            identifier: value == null
                ? VaultSemanticIds.actionPageClose
                : VaultSemanticIds.responseHideHome,
            onPressed: presentationPending ? null : onExit,
          ),
        ],
      ),
    );
  }
}

ResultTone _addressTone(AddressVerification result) => switch (result.verdict) {
  AddressVerdict.ownedReceive => ResultTone.ok,
  AddressVerdict.ownedChange || AddressVerdict.ownedMixed => ResultTone.neutral,
  AddressVerdict.foreign when !_shieldedOwnershipUnconfirmed(result) =>
    ResultTone.danger,
  _ => ResultTone.warn,
};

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
      style: Theme.of(context).textTheme.bodyLarge
          ?.copyWith(fontSize: 16, height: 22 / 16),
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
          ScreenCopy.verifyingReceiveAddress,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodyLarge
              ?.copyWith(color: AppColors.darkBody),
        ),
      ],
    ),
  );
}

bool _designedAddressResult(AddressVerification result) =>
    result.verdict == AddressVerdict.ownedReceive ||
    (result.verdict == AddressVerdict.foreign &&
        !_shieldedOwnershipUnconfirmed(result));

class _AddressVerdictHeading extends StatelessWidget {
  const _AddressVerdictHeading({required this.result, required this.account});
  final AddressVerification result;
  final String account;

  @override
  Widget build(BuildContext context) {
    final designed = _designedAddressResult(result);
    final narrowLargeText =
        !designed &&
        MediaQuery.sizeOf(context).width <= 360 &&
        MediaQuery.textScalerOf(context).scale(1) > 1.5;
    final tone = _addressTone(result);
    final body = _verdictBody(result, account);
    return Semantics(
      container: true,
      liveRegion: true,
      child: Column(
        children: [
          ExcludeSemantics(
            child: ResultBadge(
              tone: tone,
              size: designed
                  ? 72
                  : narrowLargeText
                  ? 44
                  : 68,
            ),
          ),
          SizedBox(
            height: designed
                ? 24
                : narrowLargeText
                ? 12
                : 16,
          ),
          LayoutBuilder(
            builder: (context, bounds) {
              final title = _verdictTitle(result, account);
              final direction = Directionality.of(context);
              final scaler = MediaQuery.textScalerOf(context);
              final locale = Localizations.maybeLocaleOf(context);
              final layout = balancedTitleLayout(
                title: title,
                style: DefaultTextStyle.of(context).style.merge(
                  narrowLargeText ? context.type.headline : context.type.title,
                ),
                scaler: scaler,
                direction: direction,
                locale: locale,
                maxWidth: bounds.maxWidth,
                bold: MediaQuery.boldTextOf(context),
              );
              return SizedBox(
                width: layout.width,
                child: Text(
                  title,
                  style: layout.style,
                  textAlign: TextAlign.center,
                  textDirection: direction,
                  textScaler: scaler,
                  locale: locale,
                ),
              );
            },
          ),
          if (body != null) ...[
            SizedBox(
              height:
                  result.verdict == AddressVerdict.foreign &&
                      !_shieldedOwnershipUnconfirmed(result)
                  ? 20
                  : VaultSpacing.xs,
            ),
            Text(
              body,
              textAlign: TextAlign.center,
              style:
                  result.verdict == AddressVerdict.foreign &&
                      !_shieldedOwnershipUnconfirmed(result)
                  ? context.type.lead.copyWith(
                      color: context.colors.ink,
                      fontWeight: FontWeight.w500,
                    )
                  : context.type.body.copyWith(color: context.secondaryText),
            ),
          ],
        ],
      ),
    );
  }
}

String _verdictTitle(AddressVerification result, String account) =>
    _shieldedOwnershipUnconfirmed(result)
    ? ScreenCopy.addressNotConfirmed
    : switch (result.verdict) {
        AddressVerdict.ownedReceive => ScreenCopy.addressBelongsTo(account),
        AddressVerdict.ownedChange => ScreenCopy.changeAddress,
        AddressVerdict.ownedMixed => ScreenCopy.checkReceivingAddress,
        AddressVerdict.foreign => ScreenCopy.addressNotFromVault,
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
        AddressVerdict.foreign => ScreenCopy.doNotReceiveAtForeignAddress,
        AddressVerdict.inconclusive when result.unsupportedMask != 0 =>
          ScreenCopy.addressInconclusiveWithUnsupportedBody,
        AddressVerdict.inconclusive => ScreenCopy.addressInconclusiveBody,
        AddressVerdict.partial => ScreenCopy.addressPartialBody,
        AddressVerdict.mixedMismatch => ScreenCopy.addressMixedMismatchBody(
          account,
        ),
        AddressVerdict.unsupported => ScreenCopy.addressUnsupportedBody,
        AddressVerdict.wrongNetwork => ScreenCopy.wrongAddressNetworkBody,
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
    if (result.receiverMask & 4 != 0)
      '${ScreenCopy.sapling} — ${state(result.saplingState)}',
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

String _addressKindLabel(AddressVerification result) => switch (result.kind) {
  AddressKind.ua when result.receiverMask & ~0x05 == 0 =>
    ScreenCopy.addressResultShielded,
  AddressKind.ua => ScreenCopy.unifiedAddress,
  AddressKind.p2pkh || AddressKind.p2sh => ScreenCopy.transparentAddress,
  AddressKind.tex => ScreenCopy.texAddress,
  AddressKind.sapling => ScreenCopy.addressResultShielded,
  AddressKind.sprout => ScreenCopy.shieldedAddress,
};

class _AddressWell extends StatelessWidget {
  const _AddressWell({
    required this.address,
    required this.kind,
    this.wallet,
    this.shielded,
  });
  final String address;
  final String kind;
  final String? wallet;
  final bool? shielded;

  @override
  Widget build(BuildContext context) {
    final text = AddressBlock(address);
    if (wallet case final owner?) {
      return GroupCard(
        key: const ValueKey('address-verified-facts'),
        dividerIndent: 16,
        children: [
          Padding(padding: const EdgeInsets.all(16), child: text),
          DetailRow(
            label: ScreenCopy.addressResultType,
            value: kind,
            valueLeading: shielded == null
                ? null
                : PoolIcon(shielded: shielded!),
          ),
          DetailRow(label: ScreenCopy.addressResultWallet, value: owner),
        ],
      );
    }
    return Container(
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
            labelStyle: Theme.of(context).textTheme.bodyLarge
                ?.copyWith(color: context.secondaryText),
            valueStyle: Theme.of(context).textTheme.bodyLarge
                ?.copyWith(color: context.secondaryText),
          ),
          const SizedBox(height: VaultSpacing.xs),
          text,
        ],
      ),
    );
  }
}
