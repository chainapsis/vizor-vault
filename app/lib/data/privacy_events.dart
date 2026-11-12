import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';

import 'native_service.dart';

enum PrivateOperation { account, reviewScan, addressScan, unifiedScan }

enum CredentialHandoffPurpose {
  entry,
  signing,
  qrPreference,
  creation,
  legacySigning,
  phraseReveal,
  passphraseOpen,
  retirement,
}

/// A native credential UI transition, never authorization to read or sign.
final class CredentialHandoffEvent {
  CredentialHandoffEvent._(
    this.purpose,
    this.id,
    this.token,
    this.begin,
    this.launched,
    this.remainingMs,
    this.revoked,
  );

  final CredentialHandoffPurpose purpose;
  final String? id;
  final String token;
  final bool begin;
  final bool launched;
  final int? remainingMs;
  final bool revoked;
  bool _accepted = false;
  bool get accepted => _accepted;

  void accept() => _accepted = true;

  static CredentialHandoffEvent? parse(Object? arguments) {
    if (arguments is! Map ||
        arguments['version'] is! int ||
        arguments['version'] != 1 ||
        !isPrivateOperationId(arguments['token'])) {
      return null;
    }
    final purpose = switch (arguments['purpose']) {
      'entry' => CredentialHandoffPurpose.entry,
      'signing' => CredentialHandoffPurpose.signing,
      'qrPreference' => CredentialHandoffPurpose.qrPreference,
      'creation' => CredentialHandoffPurpose.creation,
      'legacySigning' => CredentialHandoffPurpose.legacySigning,
      'phraseReveal' => CredentialHandoffPurpose.phraseReveal,
      'passphraseOpen' => CredentialHandoffPurpose.passphraseOpen,
      'retirement' => CredentialHandoffPurpose.retirement,
      _ => null,
    };
    if (purpose == null ||
        (const {
              CredentialHandoffPurpose.signing,
              CredentialHandoffPurpose.qrPreference,
            }.contains(purpose)
            ? !isPrivateOperationId(arguments['id'])
            : arguments['id'] != null)) {
      return null;
    }
    final begin = arguments['phase'] == 'begin';
    final launched = arguments['phase'] == 'launched';
    final keys = begin || launched
        ? const {'version', 'phase', 'purpose', 'id', 'token', 'remainingMs'}
        : const {'version', 'phase', 'purpose', 'id', 'token', 'reason'};
    if (arguments.length != keys.length ||
        !arguments.keys.every(keys.contains)) {
      return null;
    }
    if (begin || launched) {
      final remaining = arguments['remainingMs'];
      if (remaining is! int || remaining < 1 || remaining > 120000) return null;
    } else if (arguments['phase'] != 'end' ||
        !const {'completed', 'revoked'}.contains(arguments['reason'])) {
      return null;
    }
    return CredentialHandoffEvent._(
      purpose,
      arguments['id'] as String?,
      arguments['token'] as String,
      begin,
      launched,
      begin || launched ? arguments['remainingMs'] as int : null,
      arguments['reason'] == 'revoked',
    );
  }
}

abstract interface class CredentialHandoffEvents {
  Stream<CredentialHandoffEvent> get credentialHandoffs;
}

final class WalletSelectionRetirement {
  WalletSelectionRetirement(this.epoch);
  final int epoch;
  final _frame = Completer<bool>();

  Future<bool> get rendered => _frame.future;
  void acknowledgeFrame({required bool rendered}) {
    if (!_frame.isCompleted) _frame.complete(rendered);
  }

  static WalletSelectionRetirement? parse(Object? value) {
    if (value is! Map ||
        value.length != 2 ||
        !value.keys.every(const {'version', 'epoch'}.contains) ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['epoch'] is! int ||
        (value['epoch'] as int) < 1) {
      return null;
    }
    return WalletSelectionRetirement(value['epoch'] as int);
  }
}

abstract interface class WalletSelectionEvents {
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
      'reviewScan' => PrivateOperation.reviewScan,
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
class PlatformPrivacyEvents
    implements CredentialHandoffEvents, WalletSelectionEvents {
  PlatformPrivacyEvents._() {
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
      } else if (call.method == 'sharedSpendEvent') {
        _sharedSpendEvents.add(call.arguments);
      } else if (call.method == 'unifiedScanEvent') {
        _unifiedScanEvents.add(call.arguments);
      } else if (call.method == 'selectedScanStateChanged') {
        _selectedScanStateChanges.add(call.arguments);
      } else if (call.method == 'credentialHandoff') {
        final event = CredentialHandoffEvent.parse(call.arguments);
        if (event != null) _credentialHandoffs.add(event);
        return {'version': 1, 'accepted': event?.accepted ?? false};
      } else if (call.method == 'walletSelectionRetired') {
        final event = WalletSelectionRetirement.parse(call.arguments);
        if (event == null) return null;
        _walletSelectionsRetired.add(event);
        return {
          'version': 1,
          'epoch': event.epoch,
          'rendered': await event.rendered,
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

  static final instance = PlatformPrivacyEvents._();
  static const _channel = MethodChannel('com.chainapsis.seal/native');
  final _events = StreamController<PrivacyRevocation>.broadcast(sync: true);
  final _sharedSpendEvents = StreamController<Object?>.broadcast(sync: true);
  final _unifiedScanEvents = StreamController<Object?>.broadcast(sync: true);
  final _selectedScanStateChanges = StreamController<Object?>.broadcast(
    sync: true,
  );
  final _credentialHandoffs =
      StreamController<CredentialHandoffEvent>.broadcast(sync: true);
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
  Stream<CredentialHandoffEvent> get credentialHandoffs =>
      _credentialHandoffs.stream;

  @override
  Stream<WalletSelectionRetirement> get walletSelectionsRetired =>
      _walletSelectionsRetired.stream;
}
