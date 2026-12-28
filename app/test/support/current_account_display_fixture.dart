import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:vizor_vault/core/wallet/signer_network_client.dart';

Uint8List packedDisplayFixture(
  Map<String, dynamic> metadata,
  List<int> matrices,
) {
  final json = utf8.encode(jsonEncode(metadata));
  final packet = Uint8List(4 + json.length + matrices.length);
  ByteData.sublistView(packet).setUint32(0, json.length);
  packet.setAll(4, json);
  packet.setAll(4 + json.length, matrices);
  return packet;
}

Uint8List currentAccountDisplayFixture([
  void Function(Map<String, dynamic>)? mutate,
]) {
  final packet = File(
    '../fixtures/app/account-display-current-$kSignerNetwork.bin',
  ).readAsBytesSync();
  if (mutate == null) return packet;
  final start = 4 + ByteData.sublistView(packet).getUint32(0);
  final metadata =
      jsonDecode(utf8.decode(packet.sublist(4, start))) as Map<String, dynamic>;
  mutate(metadata);
  return packedDisplayFixture(metadata, packet.sublist(start));
}
