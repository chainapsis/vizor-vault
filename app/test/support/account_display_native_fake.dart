import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';

/// Public display DTO only; test custody/session owners remain independent.
void installAccountDisplayNativeFake({required String Function() name}) {
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    channel,
    (call) async => switch (call.method) {
      'walletSelectionSession' => {
        'version': 1,
        'session': WalletSelectionController.latest ?? '0100000000000000',
      },
      'selectedWalletSummary' => {'version': 2, 'number': 1, 'count': 1},
      'selectedWalletDisplayIdentity' => {
        'version': 2,
        'shortId': 'ABCD EF01',
        'avatar': 2,
        'name': name(),
      },
      _ => throw MissingPluginException(call.method),
    },
  );
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
}
