import 'dart:convert';

import '../../../core/native/credential_operation_contract.dart';

/// Verified public context owned by the caller, never a native screen command.
final class CredentialVaultLabel {
  CredentialVaultLabel(this.name, this.number) {
    if (utf8.encode(name).length > 128 ||
        number < 1 ||
        number > 5 ||
        name.runes.any((r) => r < 32 || r == 127)) {
      throw const CredentialFailure(CredentialFailureCode.invalidRequest);
    }
  }
  final String name;
  final int number;
}

final class CredentialSigningHeader {
  const CredentialSigningHeader.request()
    : kind = CredentialSigningKind.request,
      display = null;
  const CredentialSigningHeader.vote()
    : kind = CredentialSigningKind.vote,
      display = null;
  const CredentialSigningHeader.publicKeys()
    : kind = CredentialSigningKind.publicKeys,
      display = null;
  CredentialSigningHeader.amount(String value)
    : kind = CredentialSigningKind.amount,
      display = value {
    if (value.length > 32 ||
        !RegExp(r'^[0-9]+(?:\.[0-9]{1,8})? (?:ZEC|TAZ)$').hasMatch(value)) {
      throw const CredentialFailure(CredentialFailureCode.invalidRequest);
    }
  }
  final CredentialSigningKind kind;
  final String? display;
}

final class CredentialContext {
  const CredentialContext(
    this.flow, {
    this.vault,
    this.signing,
    this.accept,
    this.resultPresentation,
    this.hiddenVault = false,
  });
  final CredentialFlow flow;
  final CredentialVaultLabel? vault;
  final bool hiddenVault;
  final CredentialSigningHeader? signing;
  final bool Function(CredentialResult)? accept;

  /// Settles after the caller adopts the result or its existing failure page.
  /// This retains cleared paint only; it grants no native or input authority.
  final Future<void>? resultPresentation;
}

/// An empty local form instance. Identity has no native authority or revision.
final class CredentialFormState {
  CredentialFormState({
    required this.context,
    required this.purpose,
    required this.method,
    this.feedback = CredentialFeedback.none,
    this.remainingMs = 0,
  }) : identity = Object();
  final Object identity;
  final CredentialContext context;
  final CredentialPurpose purpose;
  final CredentialMethod method;
  final CredentialFeedback feedback;
  final int remainingMs;
  CredentialFlow get flow => context.flow;
  CredentialVaultLabel? get vault => context.vault;
  CredentialSigningHeader? get signing => context.signing;
  bool get isSetup =>
      flow == CredentialFlow.setupCreate || flow == CredentialFlow.setupRestore;
  bool get combinedPassword =>
      method == CredentialMethod.password && purpose == CredentialPurpose.set;
  Set<CredentialAction> get actions => {
    if (flow != CredentialFlow.unlock)
      isSetup ||
              (flow == CredentialFlow.change &&
                  purpose == CredentialPurpose.confirm)
          ? CredentialAction.back
          : CredentialAction.cancel,
    if (flow == CredentialFlow.unlock)
      method == CredentialMethod.pin
          ? CredentialAction.switchToPassword
          : CredentialAction.switchToPin,
  };
}
