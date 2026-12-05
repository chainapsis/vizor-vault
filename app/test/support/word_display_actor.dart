import 'dart:async';

import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/word_display_contract.dart';

/// Public, non-mnemonic canary. Never substitute generated or device words.
OwnedWordDisplay publicWordDisplay(WordDisplayRequest request) =>
    WordDisplayReply.parse(
      {
        ...request.fields,
        'status': 'words',
        'words': List<Object?>.filled(24, 'fixture'),
      },
      request,
      terminal: false,
    ) as OwnedWordDisplay;

class WordDisplayActor implements WordDisplayClient {
  @override
  PrivacyCover? wordPrivacy;
  final covers = StreamController<PrivacyCover>.broadcast(sync: true);
  final terminal = Completer<WordDisplayReply>();
  final requests = <String>[];
  final reads = <WordDisplayRequest>[];
  Completer<WordDisplayReply>? heldConsume;
  OwnedWordDisplay? delivered;
  int cancellations = 0;
  WordDisplayEnd cancelReason = WordDisplayEnd.closed;
  bool uncertain = false;
  @override
  Stream<PrivacyCover> get privacyCovers => covers.stream;
  @override
  Future<WordDisplayReply> awaitWordTerminal(WordDisplayRequest request) {
    requests.add(request.method('awaitTerminal'));
    return terminal.future;
  }

  @override
  Future<WordDisplayReply> consumeWords(WordDisplayRequest request) {
    requests.add(request.method('consume'));
    reads.add(request);
    delivered = publicWordDisplay(request);
    return heldConsume?.future ?? Future.value(delivered);
  }

  Future<void> cancel() async {
    cancellations++;
    if (!terminal.isCompleted) {
      terminal.complete(
        WordDisplayTerminal(cancelReason, uncertain: uncertain),
      );
    }
  }

  void end(WordDisplayEnd reason, {bool uncertain = false}) {
    if (!terminal.isCompleted) {
      terminal.complete(WordDisplayTerminal(reason, uncertain: uncertain));
    }
  }

  Future<void> dispose() => covers.close();
}
