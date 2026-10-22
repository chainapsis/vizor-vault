import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:vault/data/address_service.dart';
import 'package:vault/data/signer_network.dart';

Map<String, dynamic> addressFields([String name = 'rotated_external']) {
  final fixture = jsonDecode(
    File('../fixtures/native-vault/receive-addresses.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  final item = (fixture['cases'] as List)
      .cast<Map<String, dynamic>>()
      .singleWhere((entry) => entry['name'] == name);
  if (kSignerNetwork == 'mainnet') {
    final address = item['address'] as String;
    item['address'] = 'u1${address.substring('utest1'.length)}';
  }
  return item;
}

AddressVerification addressResult(
  String id,
  String handle, {
  String name = 'rotated_external',
}) {
  final item = addressFields(name);
  return AddressVerification.fromReply(
    {
      'version': 1,
      'id': id,
      'verification': {
        'handle': handle,
        'network': kSignerNetwork,
        'accountIndex': 0,
        'ownership': item['ownership'] == 'not_owned'
            ? 'notOwned'
            : item['ownership'],
        'address': item['address'],
      },
    },
    id: id,
    handle: handle,
  );
}

class RecordingAddressService implements AddressService {
  final privacy = StreamController<String>.broadcast(sync: true);
  final starts = <String>[],
      verifications = <String>[],
      cancellations = <String>[],
      acknowledgements = <String>[];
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
        'lifetime': {'kind': 'timed', 'remainingMs': 120000},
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
  }

  @override
  Future<void> acknowledgeHidden(String id) async {
    acknowledgements.add(id);
    await onAcknowledge?.call(id);
  }
}
