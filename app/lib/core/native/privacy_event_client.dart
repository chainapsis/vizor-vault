import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';

import 'native_client.dart';

enum PrivateOperation { account, addressScan, unifiedScan }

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
      'addressScan' => PrivateOperation.addressScan,
      'unifiedScan' => PrivateOperation.unifiedScan,
      _ => null,
    };
    return kind == null
        ? null
        : PrivacyRevocation(kind, arguments['id'] as String);
  }
}

/// The sole incoming handler for the shared native channel. Services subscribe
/// by purpose and controllers match the exact current operation before hiding.
class PlatformPrivacyEventClient {
  PlatformPrivacyEventClient._() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'cameraPermissionTicketArmed') {
        final args = call.arguments;
        final accepted =
            _cameraPermissionRequesting &&
            !hasCameraPermissionTicket &&
            args is Map &&
            args.length == 1 &&
            args['version'] is int &&
            args['version'] == 1;
        if (accepted) {
          _cameraPermissionDeadline =
              _cameraClock.elapsed + const Duration(seconds: 5);
        }
        return {'version': 1, 'accepted': accepted};
      }
      if (call.method == 'privacyRevoked') {
        final event = PrivacyRevocation.parse(call.arguments);
        if (event != null) _events.add(event);
      } else if (call.method == 'screenshotBlocked' ||
          call.method == 'storageFull') {
        final args = call.arguments;
        if (args is Map &&
            args.length == 1 &&
            args['version'] is int &&
            args['version'] == 1) {
          if (call.method == 'storageFull') {
            _storageFull.add(null);
          } else {
            _screenshotsBlocked.add(null);
          }
        }
      } else if (call.method == 'connectionPathChanged') {
        _connectionPathChanges.add(call.arguments);
      } else if (call.method == 'sharedSpendEvent') {
        _sharedSpendEvents.add(call.arguments);
      } else if (call.method == 'unifiedScanEvent') {
        _unifiedScanEvents.add(call.arguments);
      } else if (call.method == 'selectedScanStateChanged') {
        _selectedScanStateChanges.add(call.arguments);
      }
      return null;
    });
  }
  final _cameraClock = Stopwatch()..start();
  bool _cameraPermissionRequesting = false;
  Duration? _cameraPermissionDeadline;
  bool get hasCameraPermissionTicket =>
      _cameraPermissionRequesting &&
      _cameraPermissionDeadline != null &&
      _cameraClock.elapsed < _cameraPermissionDeadline!;
  void beginCameraPermissionRequest() {
    _cameraPermissionRequesting = true;
  }

  void endCameraPermissionRequest() {
    _cameraPermissionRequesting = false;
    _cameraPermissionDeadline = null;
  }

  static final instance = PlatformPrivacyEventClient._();
  static const _channel = PlatformCapabilityClient.channel;

  final _events = StreamController<PrivacyRevocation>.broadcast(sync: true);
  final _connectionPathChanges = StreamController<Object?>.broadcast(
    sync: true,
  );
  Stream<Object?> get connectionPathChanges => _connectionPathChanges.stream;

  final _sharedSpendEvents = StreamController<Object?>.broadcast(sync: true);
  final _storageFull = StreamController<void>.broadcast(sync: true);
  Stream<void> get storageFull => _storageFull.stream;

  final _screenshotsBlocked = StreamController<void>.broadcast(sync: true);

  /// iOS only: a screenshot was taken while the native screenshot shield was
  /// confirmed and no secret surface was open. Informational; native already
  /// kept the current flow.
  Stream<void> get screenshotsBlocked => _screenshotsBlocked.stream;
  final _unifiedScanEvents = StreamController<Object?>.broadcast(sync: true);
  final _selectedScanStateChanges = StreamController<Object?>.broadcast(
    sync: true,
  );

  Stream<String> forOperation(PrivateOperation kind) => _events.stream
      .where((event) => event.kind == kind)
      .map((event) => event.id);

  Stream<Object?> get sharedSpendEvents => _sharedSpendEvents.stream;

  Stream<Object?> get unifiedScanEvents => _unifiedScanEvents.stream;

  Stream<Object?> get selectedScanStateChanges =>
      _selectedScanStateChanges.stream;
}
