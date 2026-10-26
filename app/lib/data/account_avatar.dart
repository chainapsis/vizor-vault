import 'package:flutter/services.dart';

import 'native_service.dart';
import 'presentation_preferences_service.dart' show PresentationNetwork;
import 'signer_network.dart';

enum AccountAvatar {
  pine('Pine'),
  mountain('Mountain'),
  moon('Moon'),
  reeds('Reeds'),
  cairn('Cairn'),
  fern('Fern');

  const AccountAvatar(this.label);
  final String label;
  String get assetPath => 'assets/artwork/profile-avatars/$name.webp';

  static AccountAvatar? fromId(String id) {
    for (final value in values) {
      if (value.name == id) return value;
    }
    return null;
  }
}

abstract interface class AccountAvatarStore {
  Future<AccountAvatar?> load();
  Future<void> save(AccountAvatar avatar);
}

/// Native generation-bound display metadata. No Flutter persistence or cache.
final class PlatformAccountAvatarStore implements AccountAvatarStore {
  PlatformAccountAvatarStore({this.expectedNetwork});
  final PresentationNetwork? expectedNetwork;
  static const _channel = MethodChannel('com.chainapsis.seal/native');
  PresentationNetwork get _network =>
      expectedNetwork ??
      (kSignerNetwork == 'mainnet'
          ? PresentationNetwork.mainnet
          : PresentationNetwork.testnet);

  @override
  Future<AccountAvatar?> load() async {
    final expected = _network;
    final selection = signerNetworkState;
    final value = await _invoke('vaultAvatarRead', const {'version': 1});
    if (expectedNetwork == null && !identical(selection, signerNetworkState)) {
      throw const NativeFailure('vault_network_mismatch');
    }
    return _parse(value, expected);
  }

  @override
  Future<void> save(AccountAvatar avatar) async {
    final expected = _network;
    final selection = signerNetworkState;
    final value = await _invoke('vaultAvatarWrite', {
      'version': 1,
      'avatar': avatar.name,
    });
    if (expectedNetwork == null && !identical(selection, signerNetworkState)) {
      throw const NativeFailure('vault_network_mismatch');
    }
    if (_parse(value, expected) != avatar) {
      throw const NativeFailure('invalid_avatar_response');
    }
  }

  AccountAvatar? _parse(Object? value, PresentationNetwork expected) {
    if (value is! Map ||
        value.length != 3 ||
        !value.keys.every(const {'version', 'network', 'avatar'}.contains) ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['network'] is! int ||
        !const {0, 1}.contains(value['network'])) {
      throw const NativeFailure('invalid_avatar_response');
    }
    if (value['network'] != expected.wireValue || expected != _network) {
      throw const NativeFailure('vault_network_mismatch');
    }
    final id = value['avatar'];
    if (id == null) return null;
    if (id is! String || AccountAvatar.fromId(id) == null) {
      throw const NativeFailure('invalid_avatar_response');
    }
    return AccountAvatar.fromId(id);
  }

  Future<Object?> _invoke(String method, Map<String, Object> arguments) async {
    try {
      return await _channel.invokeMethod<Object?>(method, arguments);
    } on PlatformException catch (error) {
      throw NativeFailure(
        const {
              'vault_storage',
              'vault_busy',
              'vault_inactive',
              'vault_unavailable',
            }.contains(error.code)
            ? error.code
            : 'avatar_unavailable',
      );
    } catch (_) {
      throw const NativeFailure('avatar_unavailable');
    }
  }
}
