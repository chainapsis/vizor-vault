import 'dart:async';

import 'package:flutter/services.dart';

import 'credential_operation_contract.dart';
import 'secret_payload.dart';
import 'word_display_contract.dart';
import 'quiz_display_contract.dart';

abstract interface class CredentialOperationRunner {
  Future<void> revoke(String operation);
  Future<CredentialResult> run(
    String operation,
    CredentialFlow flow,
    Future<CredentialStep> Function() start,
  );
}

abstract interface class CredentialOperationClient {
  Stream<PrivacyCover> get privacyCovers;
  Stream<OperationRevoked> get revocations;
  Future<void> attach();
  Future<PrivacyReadyResult> ready(PrivacyCover cover);
  Future<CredentialStep> submit(
    String operation,
    CredentialToken token,
    SecretPayload payload, {
    required bool commit,
  });
  Future<CredentialStep> revoke(String operation);
}

/// Sole bounded secret-channel handler. Events never wait for a rendered frame.
final class PlatformCredentialOperationClient
    implements CredentialOperationClient, WordDisplayClient, QuizDisplayClient {
  PlatformCredentialOperationClient({BinaryMessenger? messenger})
    : _messenger =
          messenger ?? ServicesBinding.instance.defaultBinaryMessenger {
    if (_owners[_messenger] != null) {
      throw const CredentialFailure(CredentialFailureCode.busy);
    }
    _owners[_messenger] = this;
    _messenger.setMessageHandler(credentialChannelName, _receive);
  }
  static final _owners = Expando<PlatformCredentialOperationClient>();
  static const _codec = StandardMethodCodec();
  final BinaryMessenger _messenger;
  final _covers = StreamController<PrivacyCover>.broadcast(sync: true);
  final _revocations = StreamController<OperationRevoked>.broadcast(sync: true);
  bool _disposed = false;
  PrivacyCover? _lastWordPrivacy;
  @override
  PrivacyCover? get wordPrivacy => _lastWordPrivacy;
  @override
  Stream<PrivacyCover> get privacyCovers => _covers.stream;
  @override
  Stream<OperationRevoked> get revocations => _revocations.stream;

  @override
  Future<void> attach() async {
    final value = await _call('privacyAttach', const {'version': 1});
    if (value is! Map ||
        !credentialKeys(value, {'version', 'attached'}) ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['attached'] != true) {
      throw const CredentialFailure(CredentialFailureCode.transport);
    }
  }

  @override
  Future<PrivacyReadyResult> ready(PrivacyCover cover) async {
    final value = PrivacyReadyResult.parse(
      await _call('privacyReady', cover.fields),
    );
    if (value == null) {
      throw const CredentialFailure(CredentialFailureCode.transport);
    }
    return value;
  }

  @override
  Future<CredentialStep> submit(
    String operation,
    CredentialToken token,
    SecretPayload payload, {
    required bool commit,
  }) {
    ByteData packet;
    Uint8List? capability;
    try {
      if (_disposed || !credentialOperationId(operation)) {
        throw const CredentialFailure(CredentialFailureCode.staleOperation);
      }
      capability = token.take();
      packet = payload.encodeOnce(
        (primary, confirmation) => _codec.encodeMethodCall(
          MethodCall(commit ? 'commit' : 'verify', {
            'version': 1,
            'operation': operation,
            'token': capability,
            'method': payload.method.name,
            'primary': primary,
            'confirmation': confirmation,
          }),
        ),
      );
    } finally {
      payload.dispose();
      capability?.fillRange(0, capability.length, 0);
    }
    return _step(_send(packet), operation);
  }

  @override
  Future<CredentialStep> revoke(String operation) {
    if (!credentialOperationId(operation)) {
      throw const CredentialFailure(CredentialFailureCode.invalidRequest);
    }
    return _step(
      _call('revoke', {'version': 1, 'operation': operation}),
      operation,
    );
  }

  Future<CredentialStep> _step(
    Future<Object?> pending,
    String operation,
  ) async {
    final step = CredentialStep.parse(await pending);
    if (step == null || step.operation != operation) {
      if (step is NeedCredential) step.token.dispose();
      throw const CredentialFailure(CredentialFailureCode.transport);
    }
    return step;
  }

  Future<Object?> _call(String method, Map<String, Object> fields) =>
      _send(_codec.encodeMethodCall(MethodCall(method, fields)));
  Future<Object?> _send(ByteData owned) =>
      _exchange(owned, _codec.decodeEnvelope);

  @override
  Future<WordDisplayReply> awaitWordTerminal(WordDisplayRequest request) =>
      _wordCall(request, terminal: true);

  @override
  Future<WordDisplayReply> consumeWords(WordDisplayRequest request) =>
      _wordCall(request, terminal: false);

  Future<WordDisplayReply> _wordCall(
    WordDisplayRequest request, {
    required bool terminal,
  }) {
    if (!request.valid) {
      throw const CredentialFailure(CredentialFailureCode.invalidRequest);
    }
    // send is invoked synchronously, so a parked terminal reply cannot hold the
    // next consume/credential send. Native must preserve FIFO admission too.
    return _exchange(
      _codec.encodeMethodCall(
        MethodCall(
          request.method(terminal ? 'awaitTerminal' : 'consume'),
          request.fields,
        ),
      ),
      (reply) => WordDisplayReply.parse(
        _codec.decodeEnvelope(reply),
        request,
        terminal: terminal,
      ),
      wipeReply: true,
    );
  }

  @override
  Future<QuizDisplayReply> retireSetupWords(WordDisplayRequest request) {
    if (!request.setup || !request.valid) {
      throw const CredentialFailure(CredentialFailureCode.invalidRequest);
    }
    return _quizCall(
      'wordDisplay.setup.advance',
      request.fields,
      QuizReplyKind.retireWords,
    );
  }

  @override
  Future<QuizDisplayReply> advanceQuiz(QuizDisplayRequest request) {
    if (!request.valid) {
      throw const CredentialFailure(CredentialFailureCode.invalidRequest);
    }
    return _quizCall(
      'wordDisplay.setup.advance',
      request.fields,
      QuizReplyKind.advance,
    );
  }

  @override
  Future<QuizDisplayReply> chooseQuiz(QuizDisplayRequest request, int slot) {
    if (!request.valid || slot < 1 || slot > 5) {
      throw const CredentialFailure(CredentialFailureCode.invalidRequest);
    }
    return _quizCall(
      'quizDisplay.setup.choose',
      request.fields,
      QuizReplyKind.answer,
      slot: slot,
    );
  }

  Future<QuizDisplayReply> _quizCall(
    String method,
    Map<String, Object> fields,
    QuizReplyKind kind, {
    int? slot,
  }) => _exchange(
    _codec.encodeMethodCall(MethodCall(method, {...fields, 'slot': ?slot})),
    (reply) =>
        QuizDisplayReply.parse(_codec.decodeEnvelope(reply), fields, kind),
    wipeReply: true,
  );

  Future<T> _exchange<T>(
    ByteData owned,
    T Function(ByteData) decode, {
    bool wipeReply = false,
  }) async {
    ByteData? ownedReply;
    try {
      if (_disposed || owned.lengthInBytes > credentialEnvelopeLimit) {
        throw const CredentialFailure(CredentialFailureCode.transport);
      }
      final reply = await _messenger.send(credentialChannelName, owned);
      // Error-envelope provider strings/details must never be decoded.
      if (_disposed ||
          reply == null ||
          reply.lengthInBytes < 2 ||
          reply.lengthInBytes > credentialEnvelopeLimit ||
          reply.getUint8(0) != 0) {
        throw const CredentialFailure(CredentialFailureCode.transport);
      }
      if (wipeReply) {
        // Engine replies are borrowed and may be immutable. Only this bounded
        // copy is ours to wipe; the engine allocation has no erasure guarantee.
        ownedReply = ByteData.sublistView(
          Uint8List.fromList(
            reply.buffer.asUint8List(reply.offsetInBytes, reply.lengthInBytes),
          ),
        );
      }
      return decode(ownedReply ?? reply);
    } catch (_) {
      throw const CredentialFailure(CredentialFailureCode.transport);
    } finally {
      if (ownedReply != null) {
        ownedReply.buffer
            .asUint8List(ownedReply.offsetInBytes, ownedReply.lengthInBytes)
            .fillRange(0, ownedReply.lengthInBytes, 0);
      }
      owned.buffer
          .asUint8List(owned.offsetInBytes, owned.lengthInBytes)
          .fillRange(0, owned.lengthInBytes, 0);
    }
  }

  Future<ByteData?> _receive(ByteData? message) async {
    if (!_disposed &&
        message != null &&
        message.lengthInBytes <= credentialEnvelopeLimit) {
      try {
        final call = _codec.decodeMethodCall(message);
        if (call.method == 'privacyCover') {
          final cover = PrivacyCover.parse(call.arguments);
          if (cover != null) {
            if (_lastWordPrivacy == null ||
                cover.supersedes(_lastWordPrivacy!)) {
              _lastWordPrivacy = cover;
            }
            _covers.add(cover);
          }
        } else if (call.method == 'operationRevoked') {
          final revoked = OperationRevoked.parse(call.arguments);
          if (revoked != null) _revocations.add(revoked);
        }
      } catch (_) {
        /* Malformed events cannot admit or release protection. */
      }
    }
    return _codec.encodeSuccessEnvelope(null);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (identical(_owners[_messenger], this)) {
      _owners[_messenger] = null;
      _messenger.setMessageHandler(credentialChannelName, null);
    }
    unawaited(_covers.close());
    unawaited(_revocations.close());
  }
}
