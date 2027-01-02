part of 'address_screen.dart';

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
                  : VaultSpace.xs,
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
                  : context.type.body.copyWith(
                      color: context.colors.inkSecondary,
                    ),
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
        AddressVerdict.inconclusive when result.isHybrid =>
          ScreenCopy.addressHybridInconclusiveBody,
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

/// Rust names the keys that own a shielded receiver. Only the switched key is
/// new; the canonical key and every Sapling key are the old ones. An address
/// Rust could not match has no keys to name and stays unmarked.
String _shieldedKind(AddressVerification result) {
  final owned = const {
    AddressComponentState.ownedReceive,
    AddressComponentState.ownedChange,
  };
  final oldKeys = switch (result.orchardKeys) {
    AddressOrchardKeys.legacy => true,
    AddressOrchardKeys.switched => false,
    AddressOrchardKeys.absent => owned.contains(result.saplingState),
  };
  return oldKeys
      ? ScreenCopy.shieldedOldKeysKind
      : ScreenCopy.shieldedAddressKind;
}

String _addressKindLabel(AddressVerification result) => switch (result.kind) {
  AddressKind.ua when result.isHybrid => ScreenCopy.shieldedHybridKind,
  AddressKind.ua when result.isPqTransparent =>
    ScreenCopy.postQuantumAddressKind,
  AddressKind.ua when result.receiverMask & ~0x05 == 0 => _shieldedKind(result),
  AddressKind.ua => ScreenCopy.unifiedAddress,
  AddressKind.p2pkh || AddressKind.p2sh => ScreenCopy.transparent,
  AddressKind.tex => ScreenCopy.texAddress,
  AddressKind.sapling => _shieldedKind(result),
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

  /// False for every transparent kind, which shares one sign and warning ink.
  final bool? shielded;

  @override
  Widget build(BuildContext context) {
    final text = FoldableAddress(address);
    if (wallet case final owner?) {
      return GroupCard(
        key: const ValueKey('address-verified-facts'),
        dividerIndent: 16,
        children: [
          Padding(padding: const EdgeInsets.all(16), child: text),
          DetailRow(
            label: ScreenCopy.addressResultType,
            textStyle: context.type.callout,
            value: kind,
            valueLeading: shielded == null
                ? null
                : PoolIcon(shielded: shielded!),
            valueColor: shielded == false ? context.colors.warnInk : null,
          ),
          DetailRow(
            label: ScreenCopy.addressResultWallet,
            crossAxisAlignment: WrapCrossAlignment.center,
            textStyle: context.type.callout,
            valueContent: VaultIdentityValue(fallbackName: owner),
          ),
        ],
      );
    }
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(VaultRadius.row),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          VaultFactRow(
            label: ScreenCopy.checkedAddress,
            value: kind,
            labelStyle: Theme.of(context).textTheme.bodyLarge
                ?.copyWith(color: context.colors.inkSecondary),
            valueStyle: Theme.of(context).textTheme.bodyLarge
                ?.copyWith(color: context.colors.inkSecondary),
          ),
          const SizedBox(height: VaultSpace.xs),
          text,
        ],
      ),
    );
  }
}
