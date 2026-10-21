import 'signer_network.dart';

import 'package:flutter/services.dart';

import 'native_service.dart';
import 'presentation_preferences_service.dart' show PresentationNetwork;

enum VaultSetupOrigin { created, restored }

final class VaultSetupMetadata {
  const VaultSetupMetadata({required this.origin, required this.month});

  final VaultSetupOrigin origin;
  final String month;
}

abstract interface class SetupMetadataService {
  Future<VaultSetupMetadata?> load();
}

final class PlatformSetupMetadataService implements SetupMetadataService {
  PlatformSetupMetadataService({this.expectedNetwork});

  static const _channel = MethodChannel('com.chainapsis.seal/native');
  final PresentationNetwork? expectedNetwork;
  PresentationNetwork get _currentNetwork =>
      expectedNetwork ??
      (kSignerNetwork == 'mainnet'
          ? PresentationNetwork.mainnet
          : PresentationNetwork.testnet);

  @override
  Future<VaultSetupMetadata?> load() async {
    try {
      final value = await _channel.invokeMethod<Object?>(
        'vaultSetupMetadataRead',
        const {'version': 1},
      );
      if (value is! Map ||
          value.length != 4 ||
          !value.keys.every(
            const {'version', 'network', 'origin', 'month'}.contains,
          ) ||
          value['version'] is! int ||
          value['version'] != 1 ||
          value['network'] is! int) {
        throw const NativeFailure('invalid_setup_metadata_response');
      }
      final network = switch (value['network']) {
        0 => PresentationNetwork.mainnet,
        1 => PresentationNetwork.testnet,
        _ => null,
      };
      if (network != _currentNetwork) {
        throw const NativeFailure('vault_network_mismatch');
      }
      final origin = value['origin'];
      final month = value['month'];
      if (origin == null && month == null) return null;
      final parsedOrigin = switch (origin) {
        'created' => VaultSetupOrigin.created,
        'restored' => VaultSetupOrigin.restored,
        _ => null,
      };
      if (parsedOrigin == null || month is! String || !_canonicalMonth(month)) {
        throw const NativeFailure('invalid_setup_metadata_response');
      }
      return VaultSetupMetadata(origin: parsedOrigin, month: month);
    } on NativeFailure {
      rethrow;
    } on PlatformException catch (error) {
      throw NativeFailure(
        const {'vault_storage', 'vault_inactive'}.contains(error.code)
            ? error.code
            : 'setup_metadata_unavailable',
      );
    } catch (_) {
      throw const NativeFailure('setup_metadata_unavailable');
    }
  }

  static bool _canonicalMonth(String value) {
    final match = RegExp(r'^(\d{4})-(\d{2})$').firstMatch(value);
    if (match == null) return false;
    final year = int.parse(match.group(1)!);
    final month = int.parse(match.group(2)!);
    return year >= 1 && month >= 1 && month <= 12;
  }
}
