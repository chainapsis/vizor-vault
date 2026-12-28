import '../../../core/native/credential_operation_contract.dart';
import '../../../core/native/secret_payload.dart';

enum PassphraseAccountFeedback { none, mismatch, invalid, limit }

final class PassphraseAccountInput {
  const PassphraseAccountInput(this.token, this.feedback);
  final CredentialToken token;
  final PassphraseAccountFeedback feedback;
}

abstract interface class PassphraseAccountInputClient {
  Future<PassphraseAccountInput> begin(String id);

  /// Null means Rust accepted input; terminal publication is independent.
  Future<PassphraseAccountInput?> submit(
    String id,
    CredentialToken token,
    PassphraseAccountPayload payload,
  );
  Future<bool> awaitOpened(String id);
  Future<void> cancelInput(String id);
}
