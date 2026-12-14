import '../../features/wallet/state/account_display_name_controller.dart';

import '../native/native_client.dart';

/// Display metadata only. It carries no selection kind or authority.
final class WalletDisplayIdentity {
  const WalletDisplayIdentity._(this.shortId, this.avatar, this.name);
  final String shortId;
  final int avatar;

  /// Current-context paint only; never persisted as a profile or retained paint.
  final String name;

  static Future<WalletDisplayIdentity> read(
    String session, {
    required String viewingGeneration,
  }) async {
    final value = await PlatformCapabilityClient.channel
        .invokeMapMethod<String, Object?>('selectedWalletDisplayIdentity', {
          'version': 2,
          'session': session,
          'viewingGeneration': viewingGeneration,
        });
    return WalletDisplayIdentity.fromNative(value);
  }

  /// The canonical native display shape, without selection or custody authority.
  factory WalletDisplayIdentity.fromNative(Map<String, Object?>? value) {
    final id = value?['shortId'];
    final avatar = value?['avatar'];
    final name = value?['name'];
    if (value == null ||
        value.length != 4 ||
        value['version'] is! int ||
        value['version'] != 2 ||
        id is! String ||
        id.length != 9 ||
        !RegExp(r'^[0-9A-F]{4} [0-9A-F]{4}$').hasMatch(id) ||
        avatar is! int ||
        avatar < 1 ||
        avatar > 15 ||
        name is! String ||
        name.isEmpty) {
      throw const NativeFailure('invalid_wallet_presentation');
    }
    try {
      AccountDisplayName.precheck(name);
    } on FormatException {
      throw const NativeFailure('invalid_wallet_presentation');
    }
    return WalletDisplayIdentity._(id, avatar, name);
  }
}
