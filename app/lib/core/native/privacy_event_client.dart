import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';

import 'native_client.dart';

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

enum WalletEntrySurface { waiting, home, welcome, entryFailure, lockFailure }

final class WalletEntryPresentation {
  WalletEntryPresentation(
    this.epoch, {
    required this.revision,
    required this.surface,
  });
  final int epoch;
  final int revision;
  final WalletEntrySurface surface;
  final _frame = Completer<WalletEntrySurface?>();

  Future<WalletEntrySurface?> get rendered => _frame.future;

  bool acceptsRenderedSurface(WalletEntrySurface? actual) =>
      actual == surface ||
      (surface == WalletEntrySurface.home &&
          actual == WalletEntrySurface.entryFailure);

  void acknowledgeFrame({required WalletEntrySurface? surface}) {
    if (!_frame.isCompleted) {
      _frame.complete(acceptsRenderedSurface(surface) ? surface : null);
    }
  }

  static WalletEntryPresentation? parse(Object? value) {
    if (value is! Map ||
        value.length != 4 ||
        !value.keys.every(
          const {'version', 'epoch', 'revision', 'surface'}.contains,
        ) ||
        value['version'] is! int ||
        value['version'] != 2 ||
        value['epoch'] is! int ||
        (value['epoch'] as int) < 1 ||
        (value['epoch'] as int) > 0x7fffffffffffffff ||
        value['revision'] is! int ||
        (value['revision'] as int) < 1 ||
        (value['revision'] as int) > 0x7fffffffffffffff) {
      return null;
    }
    WalletEntrySurface? surface;
    for (final candidate in WalletEntrySurface.values) {
      if (candidate.name == value['surface']) surface = candidate;
    }
    if (surface == null) return null;
    return WalletEntryPresentation(
      value['epoch'] as int,
      revision: value['revision'] as int,
      surface: surface,
    );
  }
}

abstract interface class WalletEntryPresentationClient {
  Stream<WalletEntryPresentation> get walletEntryPresentations;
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
class PlatformPrivacyEventClient
    implements WalletSelectionEventClient, WalletEntryPresentationClient {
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
      } else if (call.method == 'connectionPathChanged') {
        _connectionPathChanges.add(call.arguments);
      } else if (call.method == 'sharedSpendEvent') {
        _sharedSpendEvents.add(call.arguments);
      } else if (call.method == 'unifiedScanEvent') {
        _unifiedScanEvents.add(call.arguments);
      } else if (call.method == 'selectedScanStateChanged') {
        _selectedScanStateChanges.add(call.arguments);
      } else if (call.method == 'walletEntryPresentation') {
        final event = WalletEntryPresentation.parse(call.arguments);
        if (event == null) return null;
        final hasListener = _walletEntryPresentations.hasListener;
        if (hasListener) _walletEntryPresentations.add(event);
        final surface = hasListener ? await event.rendered : null;
        return {
          'version': 2,
          'epoch': event.epoch,
          'revision': event.revision,
          'surface': (surface ?? event.surface).name,
          'rendered': surface != null,
        };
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

  /// Call only after the renderer/controller subscribers have been installed.
  Future<void> attachPublicPresentationClient() async {
    try {
      final result = await _channel.invokeMethod<Object?>(
        'attachPublicPresentationClient',
        const {'version': 2},
      );
      if (result is! Map ||
          result.length != 2 ||
          result['version'] is! int ||
          result['version'] != 2 ||
          result['attached'] != true) {
        throw const NativeFailure('entry_presentation_unavailable');
      }
    } catch (_) {
      throw const NativeFailure('entry_presentation_unavailable');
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

  final _walletEntryPresentations =
      StreamController<WalletEntryPresentation>.broadcast(sync: true);

  @override
  Stream<WalletEntryPresentation> get walletEntryPresentations =>
      _walletEntryPresentations.stream;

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
