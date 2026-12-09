import 'dart:convert';
import 'dart:io';

import 'package:vizor_vault/core/wallet/signer_network_client.dart';

Map<String, dynamic> currentAccountDisplayFixture() => jsonDecode(
  File('../fixtures/app/account-display-current-$kSignerNetwork.json')
      .readAsStringSync(),
) as Map<String, dynamic>;
