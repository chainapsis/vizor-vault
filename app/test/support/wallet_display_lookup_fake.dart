import 'dart:async';

import 'package:vizor_vault/core/wallet/wallet_display_identity.dart';
import 'package:vizor_vault/core/wallet/wallet_display_lookup_client.dart';

/// Public fixtures state the selected display case; no custody data is read.
final class DisplayProjectionFixture {
  const DisplayProjectionFixture.defaultReply({this.name = 'Moonlit Envoy'})
    : shortId = 'ABCD EF01',
      avatar = 2;
  const DisplayProjectionFixture.namedBase()
    : name = 'Moonlit Envoy',
      shortId = '3BBB E910',
      avatar = 2;
  const DisplayProjectionFixture.hidden()
    : name = 'Valiant Pioneer',
      shortId = 'ABCD EF01',
      avatar = 3;
  const DisplayProjectionFixture.late()
    : name = 'Late Persona',
      shortId = '1111 2222',
      avatar = 4;
  const DisplayProjectionFixture({
    required this.name,
    required this.shortId,
    required this.avatar,
  });
  final String name, shortId;
  final int avatar;
  Map<String, Object> get wire => {
    'version': 2,
    'shortId': shortId,
    'avatar': avatar,
    'name': name,
  };
  WalletDisplayIdentity get identity => WalletDisplayIdentity.fromNative(wire);
}

typedef DisplayRead = ({String session, String viewingGeneration});

final class WalletDisplayLookupFake implements WalletDisplayLookupClient {
  WalletDisplayLookupFake({required this.reply}) : _selectionClient = null;

  /// App fixtures retain the real session capture/fence while isolating the DTO.
  WalletDisplayLookupFake.withNativeSelection({required this.reply})
    : _selectionClient = const PlatformWalletDisplayLookupClient();

  final WalletDisplayLookupClient? _selectionClient;
  DisplayProjectionFixture reply;
  final reads = <DisplayRead>[];
  int captures = 0;
  String selection = '0100000000000000';
  Future<WalletDisplayIdentity> Function(DisplayRead)? onRead;
  @override
  String? get latestSelection =>
      _selectionClient == null ? selection : _selectionClient.latestSelection;
  @override
  Future<String> captureSelection() async {
    captures++;
    return _selectionClient == null
        ? selection
        : await _selectionClient.captureSelection();
  }

  @override
  Future<WalletDisplayIdentity> readIdentity(
    String session, {
    required String viewingGeneration,
  }) async {
    final read = (session: session, viewingGeneration: viewingGeneration);
    reads.add(read);
    return onRead == null ? reply.identity : await onRead!(read);
  }
}

/// Each attempt remains independently controlled after its timeout.
final class HeldDisplayReplies {
  final attempts = <Completer<WalletDisplayIdentity>>[];
  Future<WalletDisplayIdentity> read(DisplayRead _) {
    final reply = Completer<WalletDisplayIdentity>();
    attempts.add(reply);
    return reply.future;
  }
}
