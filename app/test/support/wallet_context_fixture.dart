import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/wallet/wallet_context.dart';

WalletContextIdentity fixtureWalletContext() =>
    const WalletContextIdentity(WalletContextKind.base, '1');

const walletContextMethods = {
  'revealAccount',
  'revealReceiveAddress',
  'revealQuantumSafeAddress',
  'revealQuantumSafeAccount',
  'readAccountReveal',
  'startUnifiedScan',
  'adoptUnifiedScan',
  'readSelectedScanState',
  'consumeSelectedScanState',
  'startSigningScan',
  'acknowledgeSigningScanHidden',
  'finishSharedSpend',
  'sharedSpendResponseFrame',
  'redisplaySharedSpendResponse',
  'startVaultAddressScan',
  'verifyVaultAddress',
};
MethodCall withoutWalletContext(MethodCall call) {
  final value = call.arguments;
  return value is Map && value.containsKey('contextKind')
      ? MethodCall(
          call.method,
          Map<Object?, Object?>.from(value)
            ..remove('contextKind')
            ..remove('contextGeneration'),
        )
      : call;
}

Object? withWalletContext(MethodCall call, Object? value) {
  if (!walletContextMethods.contains(call.method) || value is! Map) {
    return value;
  }
  final arguments = call.arguments;
  final context =
      arguments is Map &&
          arguments['contextKind'] is String &&
          arguments['contextGeneration'] is String
      ? {
          'kind': arguments['contextKind'],
          'generation': arguments['contextGeneration'],
        }
      : fixtureWalletContext().fields;
  if (value['next'] == 'done' && value['result'] is Map) {
    final result = value['result'] as Map;
    final purpose = result['value'];
    return {
      ...value,
      'result': {
        ...result,
        'value': purpose is Map
            ? {...purpose, 'context': purpose['context'] ?? context}
            : purpose,
      },
    };
  }
  return {...value, 'context': value['context'] ?? context};
}

void mockWalletMethods(
  TestDefaultBinaryMessenger messenger,
  MethodChannel channel,
  Future<Object?> Function(MethodCall)? handler,
) {
  messenger.setMockMethodCallHandler(
    channel,
    handler == null
        ? null
        : (call) async => withWalletContext(
            call,
            await handler(withoutWalletContext(call)),
          ),
  );
}
