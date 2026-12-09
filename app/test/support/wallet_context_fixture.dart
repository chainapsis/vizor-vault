import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/wallet/wallet_context.dart';

WalletContextIdentity fixtureWalletContext() =>
    const WalletContextIdentity(WalletContextKind.base, '1');

const walletContextMethods = {
  'revealAccount',
  'revealReceiveAddress',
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
  if (value['next'] == 'done' && value['result'] is Map) {
    final result = value['result'] as Map;
    final purpose = result['value'];
    return {
      ...value,
      'result': {
        ...result,
        'value': purpose is Map
            ? {...purpose, 'context': fixtureWalletContext().fields}
            : purpose,
      },
    };
  }
  return {...value, 'context': fixtureWalletContext().fields};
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
