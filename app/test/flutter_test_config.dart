import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/signer_network.dart';

/// Existing presentation fixtures describe Testnet, after a native activation.
/// This host-only precondition neither changes the app's Mainnet startup nor
/// authenticates custody. Runtime-network tests explicitly exercise both states;
/// native tests verify the real cold-process default and activation boundary.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
    call,
  ) async {
    if (call.method != 'networkState' || call.arguments != null) {
      throw MissingPluginException();
    }
    return {'version': 1, 'network': 2, 'epoch': 2};
  });
  await verifyNativeSignerNetwork();
  binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  await testMain();
}
