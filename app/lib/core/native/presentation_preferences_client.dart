import '../wallet/signer_network_client.dart';
import '../wallet/wallet_selection_controller.dart';

import 'package:flutter/services.dart';

import '../../features/wallet/state/account_display_name_controller.dart';
import 'native_client.dart';
import 'privacy_event_client.dart' show isPrivateOperationId;

enum PresentationNetwork {
  mainnet(0),
  testnet(1);

  const PresentationNetwork(this.wireValue);

  final int wireValue;
}

abstract interface class PresentationActivityClient {
  Future<void> noteUserActivity();
}

/// Native monotonic time and logical owners remain authoritative.
final class PlatformPresentationActivityClient
    implements PresentationActivityClient {
  const PlatformPresentationActivityClient();

  static const _channel = PlatformCapabilityClient.channel;

  @override
  Future<void> noteUserActivity() async {
    try {
      final reply = await _channel.invokeMethod<Object?>(
        'notePresentationActivity',
        const {'version': 1},
      );
      if (reply is! Map ||
          reply.length != 2 ||
          !reply.keys.every(const {'version', 'status'}.contains) ||
          reply['version'] is! int ||
          reply['version'] != 1 ||
          reply['status'] != 'noted') {
        throw const NativeFailure('invalid_presentation_response');
      }
    } on PlatformException {
      throw const NativeFailure('vault_unavailable');
    } on MissingPluginException {
      throw const NativeFailure('vault_unavailable');
    }
  }
}

/// Reads and writes the display-only name owned by the current native vault.
///
/// Native storage is authoritative. This adapter intentionally keeps no cache
/// and sends only the opaque selection generation acknowledged by native code.
final class PlatformAccountDisplayNameClient
    implements
        AccountDisplayNameClient,
        SelectedAccountNameClient,
        AccountProfileClient {
  PlatformAccountDisplayNameClient({
    this.expectedNetwork,
    this.selectedSession,
  });
  final String? selectedSession;
  @override
  bool get canBindSelection => WalletSelectionController.latest != null;
  @override
  AccountDisplayNameClient bindSelection() => PlatformAccountDisplayNameClient(
    expectedNetwork: expectedNetwork,
    selectedSession: WalletSelectionController.parse(
      WalletSelectionController.latest,
    ),
  );

  static const _channel = PlatformCapabilityClient.channel;
  final PresentationNetwork? expectedNetwork;
  PresentationNetwork get _currentNetwork =>
      expectedNetwork ??
      (kSignerNetwork == 'mainnet'
          ? PresentationNetwork.mainnet
          : PresentationNetwork.testnet);

  @override
  Future<AccountDisplayName?> load() async {
    final reply = await _invoke('vaultPresentationRead', const {'version': 2});
    final name = _parseReply(reply, expectedSession: selectedSession);
    if (name == null) return null;
    return _parseName(name);
  }

  @override
  Future<void> save(AccountDisplayName name) async {
    final requested = name.customLabel;
    if (requested == null) {
      throw const NativeFailure('invalid_account_display_name');
    }
    final reply = await _invoke('vaultPresentationWrite', {
      'version': 2,
      'session': WalletSelectionController.parse(
        selectedSession ?? WalletSelectionController.latest,
      ),
      'name': requested,
    });
    if (_parseReply(reply) != requested) {
      throw const NativeFailure('invalid_presentation_response');
    }
  }

  @override
  Future<void> saveProfile(
    AccountDisplayName name, {
    required String avatarId,
  }) async {
    final requested = name.customLabel;
    final avatar = int.tryParse(avatarId);
    if (requested == null ||
        avatar == null ||
        avatar < 1 ||
        avatar > 15 ||
        avatarId != avatar.toString().padLeft(2, '0')) {
      throw const NativeFailure('invalid_account_display_name');
    }
    final reply = await _invoke('vaultPresentationWrite', {
      'version': 2,
      'session': WalletSelectionController.parse(
        selectedSession ?? WalletSelectionController.latest,
      ),
      'name': requested,
      'avatar': avatarId,
    });
    if (_parseReply(reply, expectedAvatar: avatarId) != requested) {
      throw const NativeFailure('invalid_presentation_response');
    }
  }

  @override
  Future<void> clear() async {
    final reply = await _invoke('vaultPresentationWrite', {
      'version': 2,
      'session': WalletSelectionController.parse(
        selectedSession ?? WalletSelectionController.latest,
      ),
      'name': '',
    });
    if (_parseReply(reply) != null) {
      throw const NativeFailure('invalid_presentation_response');
    }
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
            }.contains(error.code)
            ? error.code
            : 'presentation_unavailable',
      );
    } catch (_) {
      throw const NativeFailure('presentation_unavailable');
    }
  }

  String? _parseReply(
    Object? value, {
    String? expectedSession,
    String? expectedAvatar,
  }) {
    final keys = {
      'version',
      'network',
      'accountName',
      'session',
      if (expectedAvatar != null) 'avatar',
    };
    if (value is! Map ||
        value.length != keys.length ||
        !value.keys.every(keys.contains) ||
        (expectedAvatar != null && value['avatar'] != expectedAvatar) ||
        value['version'] is! int ||
        value['version'] != 2 ||
        value['network'] is! int) {
      throw const NativeFailure('invalid_presentation_response');
    }
    final network = switch (value['network']) {
      0 => PresentationNetwork.mainnet,
      1 => PresentationNetwork.testnet,
      _ => null,
    };
    if (network == null) {
      throw const NativeFailure('invalid_presentation_response');
    }
    if (network != _currentNetwork) {
      throw const NativeFailure('vault_network_mismatch');
    }
    final session = value['session'];
    if (expectedSession != null && expectedSession != session) {
      throw const NativeFailure('vault_inactive');
    }
    WalletSelectionController.observe(session);
    final name = value['accountName'];
    if (name != null && name is! String) {
      throw const NativeFailure('invalid_presentation_response');
    }
    return name as String?;
  }

  AccountDisplayName _parseName(String value) {
    try {
      final name = AccountDisplayName.fromLocalInput(value);
      if (name.customLabel != value) {
        throw const NativeFailure('invalid_presentation_response');
      }
      return name;
    } on NativeFailure {
      rethrow;
    } catch (_) {
      throw const NativeFailure('invalid_presentation_response');
    }
  }
}

abstract interface class QrPresentationClient {
  Future<void> begin(String id, {bool boostBrightness = true});

  Future<void> end(String id);
}

final class PlatformQrPresentationClient implements QrPresentationClient {
  static const _channel = PlatformCapabilityClient.channel;

  @override
  Future<void> begin(String id, {bool boostBrightness = true}) => _invoke(
    'beginQrPresentation',
    id,
    arguments: {'version': 1, 'id': id, 'boostBrightness': boostBrightness},
    expectedStatuses: const {'active'},
  );

  @override
  Future<void> end(String id) => _invoke(
    'endQrPresentation',
    id,
    arguments: {'version': 1, 'id': id},
    expectedStatuses: const {'ended', 'absent'},
  );

  Future<void> _invoke(
    String method,
    String id, {
    required Map<String, Object> arguments,
    required Set<String> expectedStatuses,
  }) async {
    if (!isPrivateOperationId(id)) {
      throw const NativeFailure('invalid_qr_presentation_id');
    }
    try {
      final value = await _channel.invokeMethod<Object?>(method, arguments);
      if (value is! Map ||
          value.length != 3 ||
          !value.keys.every(const {'version', 'id', 'status'}.contains) ||
          value['version'] is! int ||
          value['version'] != 1 ||
          value['id'] != id ||
          value['status'] is! String) {
        throw const NativeFailure('invalid_qr_presentation_response');
      }
      if (!expectedStatuses.contains(value['status'])) {
        throw const NativeFailure('invalid_qr_presentation_response');
      }
    } on NativeFailure {
      rethrow;
    } on PlatformException catch (error) {
      throw NativeFailure(
        const {
              'vault_storage',
              'vault_busy',
              'vault_inactive',
              'vault_unavailable',
            }.contains(error.code)
            ? error.code
            : 'qr_presentation_unconfirmed',
      );
    } catch (_) {
      throw const NativeFailure('qr_presentation_unconfirmed');
    }
  }
}
