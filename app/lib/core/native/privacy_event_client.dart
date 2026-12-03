import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';

import 'native_client.dart';
import 'biometric_confirmation.dart';

enum PrivateOperation { account, addressScan, unifiedScan }

final class WalletSelectionRetirement {
  WalletSelectionRetirement(this.epoch, {this.forAddition = false});
  final bool forAddition;
  final int epoch;
  final _frame = Completer<bool>();

  Future<bool> get rendered => _frame.future;
  void acknowledgeFrame({required bool rendered}) {
    if (!_frame.isCompleted) _frame.complete(rendered);
  }

  static WalletSelectionRetirement? parse(
    Object? value, {
    bool forAddition = false,
  }) {
    if (value is! Map ||
        value.length != 2 ||
        !value.keys.every(const {'version', 'epoch'}.contains) ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['epoch'] is! int ||
        (value['epoch'] as int) < 1) {
      return null;
    }
    return WalletSelectionRetirement(
      value['epoch'] as int,
      forAddition: forAddition,
    );
  }
}

abstract interface class WalletSelectionEventClient {
  Stream<WalletSelectionRetirement> get walletSelectionsRetired;
}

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
class PlatformPrivacyEventClient implements WalletSelectionEventClient {
  PlatformPrivacyEventClient._() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'vaultBiometricConfirmation') {
        return _answerBiometricConfirmation(call.arguments);
      }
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
      } else if (call.method == 'connectionPathChanged') {
        _connectionPathChanges.add(call.arguments);
      } else if (call.method == 'sharedSpendEvent') {
        _sharedSpendEvents.add(call.arguments);
      } else if (call.method == 'unifiedScanEvent') {
        _unifiedScanEvents.add(call.arguments);
      } else if (call.method == 'selectedScanStateChanged') {
        _selectedScanStateChanges.add(call.arguments);
      } else if (call.method == 'walletSelectionRetired' ||
          call.method == 'walletAdditionRetired') {
        final event = WalletSelectionRetirement.parse(
          call.arguments,
          forAddition: call.method == 'walletAdditionRetired',
        );
        if (event == null) return null;
        final hasListener = _walletSelectionsRetired.hasListener;
        if (hasListener) _walletSelectionsRetired.add(event);
        return {
          'version': 1,
          'epoch': event.epoch,
          'rendered': hasListener && await event.rendered,
        };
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
  final _biometricConfirmations = <String, _BiometricConfirmationBinding>{};

  Future<T> withBiometricConfirmation<T>(
    String id,
    BiometricConfirmationHandler? handler,
    Future<T> Function() configure,
  ) async {
    if (!isPrivateOperationId(id) || _biometricConfirmations.containsKey(id)) {
      throw const NativeFailure('vault_busy');
    }
    final binding = _BiometricConfirmationBinding(handler);
    _biometricConfirmations[id] = binding;
    try {
      return await configure();
    } finally {
      if (identical(_biometricConfirmations[id], binding)) {
        _biometricConfirmations.remove(id);
      }
      binding.request?.invalidate();
    }
  }

  Future<Object?> _answerBiometricConfirmation(Object? arguments) async {
    final request = BiometricConfirmation.parse(arguments);
    if (request == null) return null;
    final binding = _biometricConfirmations[request.id];
    final handler = binding?.handler;
    if (binding == null || binding.seen || handler == null) {
      request.dispose();
      return {'version': 1, 'id': request.id, 'confirmed': false};
    }
    binding.seen = true;
    binding.request = request;
    Future<bool> present() async {
      try {
        return await handler(request);
      } catch (_) {
        return false;
      }
    }

    final presented = present();
    try {
      final accepted = await Future.any([presented, request.cancelled]);
      return {
        'version': 1,
        'id': request.id,
        'confirmed':
            accepted &&
            request.isCurrent &&
            identical(_biometricConfirmations[request.id], binding),
      };
    } finally {
      request.invalidate();
      if (identical(binding.request, request)) binding.request = null;
      // The route detaches its listener before this UI future settles.
      unawaited(presented.then<void>((_) => request.dispose()));
    }
  }

  final _events = StreamController<PrivacyRevocation>.broadcast(sync: true);
  final _connectionPathChanges = StreamController<Object?>.broadcast(
    sync: true,
  );
  Stream<Object?> get connectionPathChanges => _connectionPathChanges.stream;

  final _sharedSpendEvents = StreamController<Object?>.broadcast(sync: true);
  final _unifiedScanEvents = StreamController<Object?>.broadcast(sync: true);
  final _selectedScanStateChanges = StreamController<Object?>.broadcast(
    sync: true,
  );
  final _walletSelectionsRetired =
      StreamController<WalletSelectionRetirement>.broadcast(sync: true);

  Stream<String> forOperation(PrivateOperation kind) => _events.stream
      .where((event) => event.kind == kind)
      .map((event) => event.id);

  Stream<Object?> get sharedSpendEvents => _sharedSpendEvents.stream;

  Stream<Object?> get unifiedScanEvents => _unifiedScanEvents.stream;

  Stream<Object?> get selectedScanStateChanges =>
      _selectedScanStateChanges.stream;

  @override
  Stream<WalletSelectionRetirement> get walletSelectionsRetired =>
      _walletSelectionsRetired.stream;
}

final class _BiometricConfirmationBinding {
  _BiometricConfirmationBinding(this.handler);
  final BiometricConfirmationHandler? handler;
  BiometricConfirmation? request;
  bool seen = false;
}
