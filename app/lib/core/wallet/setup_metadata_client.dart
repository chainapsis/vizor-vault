import 'signer_network_client.dart';
import 'wallet_selection_controller.dart';

import 'package:flutter/services.dart';

import '../native/native_client.dart';
import '../native/presentation_preferences_client.dart'
    show PresentationNetwork;

enum VaultSetupOrigin { created, restored }

enum VaultWalletStartKind { none, month, height }

final class VaultSetupMetadata {
  const VaultSetupMetadata({
    required this.origin,
    required this.month,
    this.startKind = VaultWalletStartKind.none,
    this.startValue,
    this.effectiveHeight,
    this.session,
    this.network,
  });

  final VaultSetupOrigin? origin;
  // This is the setup month, not the restored wallet's first-use month.
  final String? month;
  final VaultWalletStartKind startKind;
  final int? startValue;
  final int? effectiveHeight;
  final String? session;
  final PresentationNetwork? network;

  String? get chosenMonth => startKind == VaultWalletStartKind.month
      ? '${startValue! ~/ 100}-${(startValue! % 100).toString().padLeft(2, '0')}'
      : null;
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
          value.length != 8 ||
          !value.keys.every(
            const {
              'version',
              'network',
              'origin',
              'month',
              'startKind',
              'startValue',
              'effectiveHeight',
              'session',
            }.contains,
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
      final kind = value['startKind'];
      final start = value['startValue'];
      final height = value['effectiveHeight'];
      final session = value['session'];
      if ([
        origin,
        month,
        kind,
        start,
        height,
        session,
      ].every((v) => v == null)) {
        return null; // Hidden context: no base metadata or session.
      }
      final parsedOrigin = switch (origin) {
        'created' => VaultSetupOrigin.created,
        'restored' => VaultSetupOrigin.restored,
        _ => null,
      };
      final parsedKind = switch (kind) {
        int value when value == 0 => VaultWalletStartKind.none,
        int value when value == 1 => VaultWalletStartKind.month,
        int value when value == 2 => VaultWalletStartKind.height,
        _ => null,
      };
      bool heightValue(Object? v) => v is int && v >= 419200 && v <= 0xffffffff;
      bool monthValue(Object? v) =>
          v is int &&
          v >= 201810 &&
          v <= 999912 &&
          v % 100 >= 1 &&
          v % 100 <= 12;
      final validStart = switch (parsedKind) {
        VaultWalletStartKind.none => start == null,
        VaultWalletStartKind.month =>
          monthValue(start) &&
              parsedOrigin == VaultSetupOrigin.restored &&
              month is String &&
              _canonicalMonth(month) &&
              (start as int) <= int.parse(month.replaceAll('-', '')),
        VaultWalletStartKind.height =>
          heightValue(start) && parsedOrigin == VaultSetupOrigin.restored,
        null => false,
      };
      if ((origin != null && parsedOrigin == null) ||
          (month != null && (month is! String || !_canonicalMonth(month))) ||
          !validStart ||
          (height != null && !heightValue(height)) ||
          (network == PresentationNetwork.testnet && height != null) ||
          (parsedOrigin == null && height != null) ||
          (height != null &&
              parsedKind == VaultWalletStartKind.none &&
              (parsedOrigin != VaultSetupOrigin.created || month == null)) ||
          (parsedKind == VaultWalletStartKind.height &&
              network == PresentationNetwork.mainnet &&
              height != start) ||
          (session is! String ||
              !RegExp(r'^[0-9a-f]{16}$').hasMatch(session) ||
              session == '0000000000000000')) {
        throw const NativeFailure('invalid_setup_metadata_response');
      }
      WalletSelectionController.observe(session);
      return VaultSetupMetadata(
        origin: parsedOrigin,
        month: month as String?,
        startKind: parsedKind!,
        startValue: start as int?,
        effectiveHeight: height as int?,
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
