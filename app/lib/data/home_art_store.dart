import 'package:flutter/services.dart';

import 'home_art.dart';
import 'native_service.dart';
import 'presentation_preferences_service.dart' show PresentationNetwork;
import 'signer_network.dart';

/// Generation-bound local presentation metadata, separate from wallet keys.
abstract interface class HomeArtStore {
  Future<HomeArt> read();
  Future<void> write(HomeArt value);
}

final class PlatformHomeArtStore implements HomeArtStore {
  PlatformHomeArtStore({this.expectedNetwork});

  final PresentationNetwork? expectedNetwork;
  static const _channel = MethodChannel('com.chainapsis.seal/native');

  PresentationNetwork get _network =>
      expectedNetwork ??
      (kSignerNetwork == 'mainnet'
          ? PresentationNetwork.mainnet
          : PresentationNetwork.testnet);

  @override
  Future<HomeArt> read() async {
    final expected = _network;
    final selection = signerNetworkState;
    final reply = await _invoke('vaultHomeImageRead', const {'version': 1});
    if (expectedNetwork == null && !identical(selection, signerNetworkState)) {
      throw const NativeFailure('vault_network_mismatch');
    }
    return _parse(reply, expected);
  }

  @override
  Future<void> write(HomeArt value) async {
    final expected = _network;
    final selection = signerNetworkState;
    final reply = await _invoke('vaultHomeImageWrite', {
      'version': 1,
      'homeImage': value.name,
    });
    if (expectedNetwork == null && !identical(selection, signerNetworkState)) {
      throw const NativeFailure('vault_network_mismatch');
    }
    if (_parse(reply, expected) != value) {
      throw const NativeFailure('invalid_home_image_response');
    }
  }

  HomeArt _parse(Object? value, PresentationNetwork expected) {
    if (value is! Map ||
        value.length != 3 ||
        !value.keys.every(const {'version', 'network', 'homeImage'}.contains) ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['network'] is! int ||
        !const {0, 1}.contains(value['network'])) {
      throw const NativeFailure('invalid_home_image_response');
    }
    if (value['network'] != expected.wireValue || expected != _network) {
      throw const NativeFailure('vault_network_mismatch');
    }
    for (final art in HomeArt.values) {
      if (value['homeImage'] == art.name) return art;
    }
    throw const NativeFailure('invalid_home_image_response');
  }

  Future<Object?> _invoke(String method, Map<String, Object> arguments) async {
    try {
      return await _channel.invokeMethod<Object?>(method, arguments);
    } on PlatformException catch (failure) {
      throw NativeFailure(
        const {
              'vault_storage',
              'vault_busy',
              'vault_inactive',
              'vault_unavailable',
            }.contains(failure.code)
            ? failure.code
            : 'home_image_unavailable',
      );
    } catch (_) {
      throw const NativeFailure('home_image_unavailable');
    }
  }
}
