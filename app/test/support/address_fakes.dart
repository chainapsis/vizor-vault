import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:vizor_vault/features/address_check/native/address_check_client.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';

Map<String, dynamic> addressFields([String name = 'rotated_external']) {
  // Both native-vault address fixtures are generated from public synthetic keys.
  final path = kSignerNetwork == 'mainnet'
      ? '../fixtures/native-vault-v2/mainnet/mainnet-receive-addresses.json'
      : '../fixtures/native-vault/receive-addresses.json';
  final fixture =
      jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
  return (fixture['cases'] as List).cast<Map<String, dynamic>>().singleWhere(
    (entry) => entry['name'] == name,
  );
}

AddressVerification addressResult(
  String id,
  String handle, {
  String name = 'rotated_external',
}) {
  final item = addressFields(name);
  final ownership = item['ownership'];
  final verdict = ownership == 'internal'
      ? 'ownedChange'
      : ownership == 'not_owned'
      ? 'foreign'
      : 'ownedReceive';
  return AddressVerification.fromReply(
    {
      'version': 3,
      'id': id,
      'verification': {
        'handle': handle,
        'accountIndex': 0,
        'verdict': verdict,
        'addressKind': 'UA',
        'activeNetwork': kSignerNetwork,
        'detectedNetwork': kSignerNetwork,
        'receiverMask': 1,
        'orchardState': ownership == 'internal'
            ? 'ownedChange'
            : ownership == 'not_owned'
            ? 'foreign'
            : 'ownedReceive',
        // These public vectors come from the canonical UFVK keys.
        'orchardKeys': ownership == 'not_owned' ? 'absent' : 'legacy',
        'saplingState': 'absent',
        'transparentState': 'absent',
        'unsupportedMask': 0,
        'searchLimit': 0,
        'address': item['address'],
      },
    },
    id: id,
    handle: handle,
  );
}

class RecordingAddressService implements AddressCheckClient {
  final privacy = StreamController<String>.broadcast(sync: true);
  final starts = <String>[],
      verifications = <String>[],
      cancellations = <String>[],
      acknowledgements = <String>[];
  final retiring = <String>{};
  Future<AddressScanSession> Function(String)? onStart;
  Future<AddressVerification> Function(String, String)? onVerify;
  Future<void> Function(String)? onCancel, onAcknowledge;
  @override
  Stream<String> get privacyRevocations => privacy.stream;
  @override
  Future<AddressScanSession> start(String id) async {
    starts.add(id);
    return onStart == null ? session(id, starts.length) : await onStart!(id);
  }

  static AddressScanSession session(String id, int ordinal) =>
      AddressScanSession.fromReply({
        'version': 1,
        'id': id,
        'handle': ordinal.toRadixString(16).padLeft(64, '0'),
      }, id);
  @override
  Future<AddressVerification> verify(String id, String handle) async {
    verifications.add(id);
    return onVerify == null
        ? addressResult(id, handle)
        : await onVerify!(id, handle);
  }

  @override
  Future<void> cancel(String id) async {
    cancellations.add(id);
    await onCancel?.call(id);
    retiring.add(id);
  }

  @override
  Future<void> acknowledgeHidden(String id) async {
    acknowledgements.add(id);
    await onAcknowledge?.call(id);
    retiring.remove(id);
  }
}
