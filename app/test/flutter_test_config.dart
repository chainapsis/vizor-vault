import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/core/design/widgets/liquid_metal.dart';
import 'package:vizor_vault/core/design/widgets/ascii_field.dart';

import 'support/material_symbols_test_font.dart';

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
  // flutter_tester has no Android system font catalog. Load the SDK's
  // Roboto faces for host geometry checks of the platform type roles.
  final artifacts = File(Platform.resolvedExecutable).parent.parent.parent;
  final fonts = FontLoader('Roboto');
  for (final weight in ['Regular', 'Medium', 'Bold']) {
    final bytes = File('${artifacts.path}/material_fonts/Roboto-$weight.ttf');
    fonts.addFont(bytes.readAsBytes().then(ByteData.sublistView));
  }
  await fonts.load();
  await loadMaterialSymbolsTestFont();
  LiquidMetal.debugDisableMotion = true;
  AsciiField.debugDisableMotion = true;
  await testMain();
}
