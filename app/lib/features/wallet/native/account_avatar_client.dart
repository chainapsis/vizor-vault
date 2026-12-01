import '../../../core/copy/model_copy.dart';

import 'package:flutter/services.dart';

import '../../../core/native/native_client.dart';
import '../../../core/native/presentation_preferences_client.dart'
    show PresentationNetwork;
import '../../../core/wallet/signer_network_client.dart';
import '../../../core/wallet/wallet_selection_controller.dart';

enum AccountAvatar {
  profile01('01'),
  profile02('02'),
  profile03('03'),
  profile04('04'),
  profile05('05'),
  profile06('06'),
  profile07('07'),
  profile08('08'),
  profile09('09'),
  profile10('10'),
  profile11('11'),
  profile12('12'),
  profile13('13'),
  profile14('14'),
  profile15('15');

  const AccountAvatar(this.id);
  final String id;
  String get label => ModelCopy.accountAvatarLabel(this);
  String get assetPath =>
      'assets/artwork/profile-avatars/profile_picture_$id.webp';

  static AccountAvatar? fromId(String id) {
    for (final value in values) {
      if (value.id == id) return value;
    }
    return null;
  }
}

abstract interface class AccountAvatarClient {
  Future<AccountAvatar?> load();
  Future<void> save(AccountAvatar avatar);
}

abstract interface class SelectedAccountAvatarClient {
  bool get canBindSelection;
  AccountAvatarClient bindSelection();
}

/// Native generation-bound display metadata. No Flutter persistence or cache.
final class PlatformAccountAvatarClient
    implements AccountAvatarClient, SelectedAccountAvatarClient {
  PlatformAccountAvatarClient({this.expectedNetwork, this.selectedSession});
  final String? selectedSession;
  @override
  bool get canBindSelection => WalletSelectionController.latest != null;
  @override
  AccountAvatarClient bindSelection() => PlatformAccountAvatarClient(
    expectedNetwork: expectedNetwork,
    selectedSession: WalletSelectionController.parse(
      WalletSelectionController.latest,
    ),
  );
  final PresentationNetwork? expectedNetwork;
  static const _channel = PlatformCapabilityClient.channel;
  PresentationNetwork get _network =>
      expectedNetwork ??
      (kSignerNetwork == 'mainnet'
          ? PresentationNetwork.mainnet
          : PresentationNetwork.testnet);

  @override
  Future<AccountAvatar?> load() async {
    final expected = _network;
    final selection = signerNetworkState;
    final value = await _invoke('vaultAvatarRead', const {'version': 2});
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
      'version': 2,
      'session': WalletSelectionController.parse(
        selectedSession ?? WalletSelectionController.latest,
      ),
      'avatar': avatar.id,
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
        value.length != 4 ||
        !value.keys.every(
          const {'version', 'network', 'avatar', 'session'}.contains,
        ) ||
        value['version'] is! int ||
        value['version'] != 2 ||
        value['network'] is! int ||
        !const {0, 1}.contains(value['network'])) {
      throw const NativeFailure('invalid_avatar_response');
    }
    if (value['network'] != expected.wireValue || expected != _network) {
      throw const NativeFailure('vault_network_mismatch');
    }
    WalletSelectionController.observe(value['session']);
    final id = value['avatar'];
    if (id == null) return null;
    if (id is! String ||
        id.isEmpty ||
        id.length > 8 ||
        id.codeUnits.any((unit) => unit < 0x21 || unit > 0x7e)) {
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
