import 'dart:convert';
import 'dart:io';

import 'package:vizor_vault/core/wallet/signer_network_client.dart';

Map<String, dynamic> currentAccountDisplayFixture({int? walletStartHeight}) {
  final source = jsonDecode(
    File('../fixtures/app/account-display-current-$kSignerNetwork.json')
        .readAsStringSync(),
  ) as Map<String, dynamic>;
  source['walletStartHeight'] = walletStartHeight;
  return source;
}
