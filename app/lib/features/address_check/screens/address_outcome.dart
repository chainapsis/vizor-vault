part of 'address_screen.dart';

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

bool _designedAddressResult(AddressVerification result) =>
    result.verdict == AddressVerdict.ownedReceive ||
    (result.verdict == AddressVerdict.foreign &&
        !_shieldedOwnershipUnconfirmed(result));
