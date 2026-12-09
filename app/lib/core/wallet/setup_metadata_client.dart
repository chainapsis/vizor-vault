import 'signer_network_client.dart';
import 'wallet_selection_controller.dart';

import 'package:flutter/services.dart';

import '../native/native_client.dart';
import '../native/presentation_preferences_client.dart'
    show PresentationNetwork;

enum VaultSetupOrigin { created, restored }

final class VaultSetupMetadata {
  const VaultSetupMetadata({
    required this.origin,
    required this.month,
    this.session,
    this.network,
  });

  final VaultSetupOrigin? origin;
  // This is the setup month, not the restored wallet's first-use month.
  final String? month;
  final String? session;
  final PresentationNetwork? network;
}

abstract interface class SetupMetadataClient {
  Future<VaultSetupMetadata?> load();
}

final class PlatformSetupMetadataClient implements SetupMetadataClient {
  PlatformSetupMetadataClient({this.expectedNetwork});

  static const _channel = PlatformCapabilityClient.channel;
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
        const {'version': 2},
      );
      if (value is! Map ||
          value.length != 5 ||
          !value.keys.every(
            const {'version', 'network', 'origin', 'month', 'session'}.contains,
          ) ||
          value['version'] is! int ||
          value['version'] != 2 ||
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
      final session = value['session'];
      if ([origin, month, session].every((v) => v == null)) {
        return null; // Hidden context: no base metadata or session.
      }
      final parsedOrigin = switch (origin) {
        'created' => VaultSetupOrigin.created,
        'restored' => VaultSetupOrigin.restored,
        _ => null,
      };
      if ((origin != null && parsedOrigin == null) ||
          (month != null && (month is! String || !_canonicalMonth(month))) ||
          (session is! String ||
              !RegExp(r'^[0-9a-f]{16}$').hasMatch(session) ||
              session == '0000000000000000')) {
        throw const NativeFailure('invalid_setup_metadata_response');
      }
      WalletSelectionController.observe(session);
      return VaultSetupMetadata(
        origin: parsedOrigin,
        month: month as String?,
        session: WalletSelectionController.parse(session),
        network: network,
      );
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
