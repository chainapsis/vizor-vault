import '../../../core/native/credential_operation_contract.dart';
import '../../../core/native/secret_payload.dart';

enum ExtraWordFeedback { none, mismatch, invalid, limit }

final class ExtraWordInput {
  const ExtraWordInput(this.token, this.feedback);
  final CredentialToken token;
  final ExtraWordFeedback feedback;
}

abstract interface class ExtraWordInputClient {
  Future<ExtraWordInput> begin(String id);

  /// Null means Rust accepted input; terminal publication is independent.
  Future<ExtraWordInput?> submit(
    String id,
    CredentialToken token,
    ExtraWordPayload payload,
  );
  Future<bool> awaitOpened(String id);
  Future<void> cancelInput(String id);
}
