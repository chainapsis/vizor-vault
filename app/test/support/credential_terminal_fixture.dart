import 'wallet_context_fixture.dart';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/credential_operation_client.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';

import 'credential_operation_actor.dart';

/// Purpose-decoder fixtures skip input by returning a native terminal envelope.
/// Interactive credential behavior is covered separately by the native actor.
class TerminalCredentialRunner implements CredentialOperationRunner {
  const TerminalCredentialRunner();
  @override
  Future<void> revoke(String operation) async {}
  @override
  Future<CredentialResult> run(
    String operation,
    CredentialFlow flow,
    Future<CredentialStep> Function() start,
  ) async {
    final step = await start();
    if (step is CredentialDone) return step.result;
    if (step is NeedCredential) step.token.dispose();
    throw const CredentialFailure(CredentialFailureCode.invalidRequest);
  }
}

Object terminalCredentialReply(MethodCall call, Object? value) => {
  'version': 1,
  'operation': (call.arguments as Map)['operation'],
  'next': 'done',
  'result': {
    'outcome': 'completed',
    'selectionSession': '0100000000000000',
    'biometricEnrollmentRetired': false,
    'value': value,
  },
};

CredentialOperationActor appCredentialClient() {
  final native = CredentialOperationActor();
  native.onAttach = () =>
      native.covers.add(const PrivacyCover(1, 1, PrivacyState.open));
  addTearDown(native.dispose);
  return native;
}

void mockCredentialMethods(
  TestDefaultBinaryMessenger messenger,
  MethodChannel channel,
  Future<Object?> Function(MethodCall)? handler,
) {
  final reveals = <String, Object?>{};
  messenger.setMockMethodCallHandler(
    channel,
    handler == null
        ? null
        : (call) async {
            final fields = call.arguments;
            final cleanCall = withoutWalletContext(call);
            final cleanFields = cleanCall.arguments;
            if (call.method == 'readAccountReveal' && fields is Map) {
              return reveals[fields['id']];
            }
            final publicCall =
                cleanFields is Map && cleanFields.containsKey('operation')
                ? MethodCall(
                    call.method,
                    Map<Object?, Object?>.from(cleanFields)
                      ..remove('operation'),
                  )
                : cleanCall;
            final value = withWalletContext(call, await handler(publicCall));
            if (const {
                  'revealAccount',
                  'revealReceiveAddress',
                  'revealQuantumSafeAddress',
                  'revealQuantumSafeAccount',
                }.contains(call.method) &&
                fields is Map) {
              reveals[fields['id'] as String] = value;
              return terminalCredentialReply(call, null);
            }
            return fields is Map && fields.containsKey('operation')
                ? terminalCredentialReply(call, value)
                : value;
          },
  );
}
