import 'dart:async';

import 'package:flutter/services.dart';

import 'secret_payload.dart';
import 'secret_route_contract.dart';

sealed class SecretRouteEvent {
  SecretRouteEvent(this.ticket);
  final SecretRouteTicket ticket;
  final _ack = Completer<bool>();
  Future<bool> get acknowledgement => _ack.future;
  void acknowledge(bool accepted) {
    if (!_ack.isCompleted) _ack.complete(accepted);
  }

  Map<String, Object> reply(bool accepted);
}

final class CredentialPresentation extends SecretRouteEvent {
  CredentialPresentation(this.frame) : super(frame.ticket);
  final CredentialRouteFrame frame;
  @override
  Map<String, Object> reply(bool accepted) => {
    ...ticket.fields,
    'surface': frame.method.name,
    'rendered': accepted,
  };
}

final class CredentialActivation extends SecretRouteEvent {
  CredentialActivation(super.ticket);
  @override
  Map<String, Object> reply(bool accepted) => {
    ...ticket.fields,
    'accepted': accepted,
  };
}

final class CredentialConcealment extends SecretRouteEvent {
  CredentialConcealment(super.ticket, this.reason);
  final CredentialConcealReason reason;
  @override
  Map<String, Object> reply(bool accepted) => {
    ...ticket.fields,
    'surface': 'hidden',
    'rendered': accepted,
  };
}

final class CredentialRelease extends SecretRouteEvent {
  CredentialRelease(super.ticket);
  @override
  Map<String, Object> reply(bool accepted) => {
    ...ticket.fields,
    'surface': 'released',
    'rendered': accepted,
  };
}

/// Owns the sole handler for the bounded credential channel. It grants no custody.
final class PlatformSecretRouteClient {
  PlatformSecretRouteClient({BinaryMessenger? messenger})
    : _messenger =
          messenger ?? ServicesBinding.instance.defaultBinaryMessenger {
    if (_owners[_messenger] != null) {
      throw const SecretRouteFailure(SecretRouteError.invalidFrame);
    }
    _owners[_messenger] = this;
    _messenger.setMessageHandler(secretRouteChannelName, _handle);
  }

  static final _owners = Expando<PlatformSecretRouteClient>();
  static final _uncertainRenderers = Expando<bool>();
  static const _codec = StandardMethodCodec();
  final BinaryMessenger _messenger;
  final _events = StreamController<SecretRouteEvent>.broadcast(sync: true);
  final _pending = <SecretRouteEvent>{};
  bool _disposed = false;

  bool get rendererCleanupUncertain => _uncertainRenderers[_messenger] == true;
  void markRendererCleanupUncertain() => _uncertainRenderers[_messenger] = true;

  Stream<SecretRouteEvent> get events => _events.stream;

  Future<SecretRouteStatus> attach() =>
      _control('attach', const {'version': 1});
  Future<SecretRouteStatus> detach() =>
      _control('detach', const {'version': 1});

  /// Requests native revocation only; no input or hidden proof is transferred.
  Future<SecretRouteStatus> retire(SecretRouteTicket ticket) =>
      _control('retireCredential', ticket.fields);

  Future<SecretRouteStatus> action(
    SecretRouteTicket ticket,
    CredentialAction action,
  ) => _control('credentialAction', {...ticket.fields, 'action': action.name});

  /// Seals and clears the payload synchronously, before returning the Future.
  Future<SecretRouteStatus> submit(
    SecretRouteTicket ticket,
    SecretPayload payload,
  ) {
    if (_disposed) {
      payload.dispose();
      throw const SecretRouteFailure(SecretRouteError.disposed);
    }
    final encoded = payload.encodeOnce(
      (primary, confirmation) => _codec.encodeMethodCall(
        MethodCall('submitCredential', {
          ...ticket.fields,
          'primary': primary,
          'confirmation': confirmation,
        }),
      ),
    );
    return _send(encoded);
  }

  Future<SecretRouteStatus> _control(
    String method,
    Map<String, Object> arguments,
  ) {
    if (_disposed) throw const SecretRouteFailure(SecretRouteError.disposed);
    return _send(_codec.encodeMethodCall(MethodCall(method, arguments)));
  }

  Future<SecretRouteStatus> _send(ByteData ownedPacket) async {
    try {
      if (_disposed || ownedPacket.lengthInBytes > secretRouteEnvelopeLimit) {
        throw const SecretRouteFailure(SecretRouteError.transport);
      }
      final response = await _messenger.send(
        secretRouteChannelName,
        ownedPacket,
      );
      // Never decode a provider error/details/stack or materialize its values.
      // The entire permitted native response is a fixed five-byte envelope.
      if (response == null ||
          response.lengthInBytes != 5 ||
          response.getUint8(0) != 0 ||
          response.getUint8(1) != 8 ||
          response.getUint8(2) != 2 ||
          response.getUint8(3) != 1 ||
          response.getUint8(4) >= SecretRouteStatus.values.length) {
        throw const SecretRouteFailure(SecretRouteError.transport);
      }
      return SecretRouteStatus.values[response.getUint8(4)];
    } catch (_) {
      throw const SecretRouteFailure(SecretRouteError.transport);
    } finally {
      // Only our explicit encoder allocation, never a borrowed engine view.
      ownedPacket.buffer
          .asUint8List(ownedPacket.offsetInBytes, ownedPacket.lengthInBytes)
          .fillRange(0, ownedPacket.lengthInBytes, 0);
    }
  }

  Future<ByteData?> _handle(ByteData? message) async {
    if (_disposed ||
        message == null ||
        message.lengthInBytes > secretRouteEnvelopeLimit) {
      return _codec.encodeSuccessEnvelope(null);
    }
    SecretRouteEvent? event;
    try {
      final call = _codec.decodeMethodCall(message);
      final arguments = call.arguments;
      if (arguments is! Map) return _codec.encodeSuccessEnvelope(null);
      final ticket = SecretRouteTicket.parseFields(arguments);
      if (ticket == null) return _codec.encodeSuccessEnvelope(null);
      if (call.method == 'presentCredential') {
        final frame = CredentialRouteFrame.parse(arguments);
        if (frame != null) event = CredentialPresentation(frame);
      } else if (call.method == 'activateCredential' &&
          exactSecretKeys(arguments, SecretRouteTicket.keys)) {
        event = CredentialActivation(ticket);
      } else if (call.method == 'concealCredential' &&
          exactSecretKeys(arguments, {...SecretRouteTicket.keys, 'reason'})) {
        final reason = parseCredentialConcealReason(arguments['reason']);
        if (reason != null) event = CredentialConcealment(ticket, reason);
      } else if (call.method == 'releaseCredential' &&
          exactSecretKeys(arguments, SecretRouteTicket.keys)) {
        event = CredentialRelease(ticket);
      }
      if (event == null) return _codec.encodeSuccessEnvelope(null);
      if (!_events.hasListener) {
        return _codec.encodeSuccessEnvelope(event.reply(false));
      }
      _pending.add(event);
      _events.add(event);
      final accepted = await event.acknowledgement;
      return _codec.encodeSuccessEnvelope(event.reply(accepted && !_disposed));
    } catch (_) {
      event?.acknowledge(false);
      return _codec.encodeSuccessEnvelope(null);
    } finally {
      if (event != null) _pending.remove(event);
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final event in _pending.toList()) {
      event.acknowledge(false);
    }
    if (identical(_owners[_messenger], this)) {
      _owners[_messenger] = null;
      _messenger.setMessageHandler(secretRouteChannelName, null);
    }
    unawaited(_events.close());
  }
}
