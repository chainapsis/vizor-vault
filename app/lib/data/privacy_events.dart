import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';

import 'native_service.dart';

enum PrivateOperation { account, reviewScan, addressScan }

String newPrivateOperationId() {
  final random = Random.secure();
  return hexBytes(
    Uint8List.fromList(List.generate(32, (_) => random.nextInt(256))),
  );
}

bool isPrivateOperationId(Object? value) =>
    value is String && RegExp(r'^[0-9a-f]{64}$').hasMatch(value);

class PrivacyRevocation {
  const PrivacyRevocation(this.kind, this.id);
  final PrivateOperation kind;
  final String id;

  static PrivacyRevocation? parse(Object? arguments) {
    if (arguments is! Map ||
        arguments.length != 3 ||
        !arguments.keys.every(const {'version', 'kind', 'id'}.contains) ||
        arguments['version'] is! int ||
        arguments['version'] != 1 ||
        !isPrivateOperationId(arguments['id'])) {
      return null;
    }
    final kind = switch (arguments['kind']) {
      'account' => PrivateOperation.account,
      'reviewScan' => PrivateOperation.reviewScan,
      'addressScan' => PrivateOperation.addressScan,
      _ => null,
    };
    return kind == null
        ? null
        : PrivacyRevocation(kind, arguments['id'] as String);
  }
}

/// The sole incoming handler for the shared native channel. Services subscribe
/// by purpose and controllers match the exact current operation before hiding.
class PlatformPrivacyEvents {
  PlatformPrivacyEvents._() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'privacyRevoked') {
        final event = PrivacyRevocation.parse(call.arguments);
        if (event != null) _events.add(event);
      } else if (call.method == 'sharedSpendEvent') {
        _sharedSpendEvents.add(call.arguments);
      }
    });
  }
  static final instance = PlatformPrivacyEvents._();
  static const _channel = MethodChannel('com.chainapsis.seal/native');
  final _events = StreamController<PrivacyRevocation>.broadcast(sync: true);
  final _sharedSpendEvents = StreamController<Object?>.broadcast(sync: true);

  Stream<String> forOperation(PrivateOperation kind) => _events.stream
      .where((event) => event.kind == kind)
      .map((event) => event.id);

  Stream<Object?> get sharedSpendEvents => _sharedSpendEvents.stream;
}
