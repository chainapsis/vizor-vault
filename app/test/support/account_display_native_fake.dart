import 'wallet_display_lookup_fake.dart';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';

const defaultAccountDisplayName = 'Moonlit Envoy';

/// Successful public presentation for tests unrelated to account names.
/// Explicit handlers remain responsible for unavailable and hidden projections.
Object? accountDisplayNativeReply(
  MethodCall call, {
  String name = defaultAccountDisplayName,
}) => switch (call.method) {
  'walletSelectionSession' => {
    'version': 1,
    'session': WalletSelectionController.latest ?? '0100000000000000',
  },
  'selectedWalletSummary' => {'version': 2, 'number': 1, 'count': 1},
  'selectedWalletDisplayIdentity' => DisplayProjectionFixture.defaultReply(
    name: name,
  ).wire,
  _ => null,
};

void installDefaultAccountDisplayNativeFake() {
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        channel,
        (call) async =>
            accountDisplayNativeReply(call) ??
            (throw MissingPluginException(call.method)),
      );
}

/// Public display DTO only; test custody/session owners remain independent.
void installAccountDisplayNativeFake({required String Function() name}) {
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    channel,
    (call) async =>
        accountDisplayNativeReply(call, name: name()) ??
        (throw MissingPluginException(call.method)),
  );
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
}
