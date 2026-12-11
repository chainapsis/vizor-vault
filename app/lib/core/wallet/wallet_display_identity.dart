import '../native/native_client.dart';

/// Display metadata only. It carries no selection kind or authority.
final class WalletDisplayIdentity {
  const WalletDisplayIdentity._(this.shortId, this.avatar);
  final String shortId;
  final int avatar;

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
    final id = value?['shortId'];
    final avatar = value?['avatar'];
    if (value == null ||
        value.length != 3 ||
        value['version'] is! int ||
        value['version'] != 2 ||
        id is! String ||
        id.length != 9 ||
        !RegExp(r'^[0-9A-F]{4} [0-9A-F]{4}$').hasMatch(id) ||
        avatar is! int ||
        avatar < 1 ||
        avatar > 15) {
      throw const NativeFailure('invalid_wallet_presentation');
    }
    return WalletDisplayIdentity._(id, avatar);
  }
}
