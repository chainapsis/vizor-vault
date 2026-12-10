import 'dart:async';

import 'credential_operation_contract.dart';
import 'native_client.dart';

enum WordDisplayFailureCode {
  invalidRequest,
  denied,
  staleRead,
  busy,
  inactive,
  capture,
  exposure,
  expired,
  unavailable,
  cleanupUncertain,
}

enum WordDisplayEnd {
  closed,
  cancelled,
  continued,
  suspended,
  interrupted,
  capture,
  exposure,
  expired,
}

/// A settled setup display, whose exact parent is still retained by native.
final class SetupDisplaySuspended implements Exception {
  const SetupDisplaySuspended();
}

/// Correlation with the existing purpose, never a read grant or display ticket.
final class WordDisplayRequest {
  const WordDisplayRequest.phrase(this.id) : generation = null, revision = null;
  const WordDisplayRequest.setup(this.id, this.generation, this.revision);
  final String id;
  final int? generation, revision;
  bool get setup => generation != null;
  bool get valid =>
      credentialOperationId(id) &&
      (setup ? _positive(generation) && _positive(revision) : revision == null);
  Map<String, Object> get fields => {
    'version': 1,
    'id': id,
    if (setup) 'generation': generation!,
    if (setup) 'revision': revision!,
  };
  String method(String action) =>
      'wordDisplay.${setup ? 'setup' : 'phrase'}.$action';
}

bool _positive(int? value) =>
    value != null && value > 0 && value <= 0x7fffffffffffffff;

sealed class WordDisplayReply {
  const WordDisplayReply();

  /// Decodes a reply inside the bounded transport.
  ///
  /// Drops decoded container references before returning; immutable strings
  /// and engine/text copies cannot be wiped.
  static WordDisplayReply parse(
    Object? value,
    WordDisplayRequest request, {
    required bool terminal,
  }) {
    List? words;
    try {
      if (value is! Map || !request.valid) {
        throw const NativeFailure('phrase_unavailable');
      }
      words = value['words'] is List ? value['words'] as List : null;
      final base = request.fields;
      if (!base.entries.every(
        (e) =>
            (e.value is int ? value[e.key] is int : value[e.key] is String) &&
            value[e.key] == e.value,
      )) {
        throw const NativeFailure('phrase_unavailable');
      }
      final status = value['status'];
      final keys = {
        ...base.keys,
        'status',
        switch (status) {
          'words' => 'words',
          'failed' => 'code',
          'ended' => 'reason',
          _ => '',
        },
        if (status == 'ended') 'cleanup',
      };
      if (value.length != keys.length || !value.keys.every(keys.contains)) {
        throw const NativeFailure('phrase_unavailable');
      }
      if (status == 'words' &&
          !terminal &&
          words?.length == 24 &&
          words!.every(
            (w) => w is String && RegExp(r'^[a-z]{1,8}$').hasMatch(w),
          )) {
        return OwnedWordDisplay._(
          List<String?>.generate(24, (i) => words![i] as String),
        );
      }
      if (status == 'failed') {
        final code = WordDisplayFailureCode.values
            .where((c) => c.name == value['code'])
            .firstOrNull;
        if (code != null) return WordDisplayFailure(code);
      }
      if (status == 'ended') {
        final reason = WordDisplayEnd.values
            .where((c) => c.name == value['reason'])
            .firstOrNull;
        if (reason != null &&
            (request.setup ||
                !{
                  WordDisplayEnd.continued,
                  WordDisplayEnd.suspended,
                }.contains(reason)) &&
            const {'settled', 'uncertain'}.contains(value['cleanup'])) {
          return WordDisplayTerminal(
            reason,
            uncertain: value['cleanup'] == 'uncertain',
          );
        }
      }
      throw const NativeFailure('phrase_unavailable');
    } finally {
      // StandardMethodCodec creates mutable decoded maps/lists. Never retain
      // that generic map in a completed Future or a credential purpose value.
      words?.fillRange(0, words.length, null);
      if (value is Map) value.clear();
    }
  }
}

/// One route owns the mutable references; disposal is not String zeroization.
final class OwnedWordDisplay extends WordDisplayReply {
  OwnedWordDisplay._(this._words);
  final List<String?> _words;
  bool get disposed => _words.isEmpty;
  String word(int position) => disposed ? '' : _words[position]!;
  void dispose() {
    _words.fillRange(0, _words.length, null);
    _words.clear();
  }
}

final class WordDisplayFailure extends WordDisplayReply {
  const WordDisplayFailure(this.code);
  final WordDisplayFailureCode code;
  NativeFailure get failure => NativeFailure(switch (code) {
    WordDisplayFailureCode.exposure => 'vault_recovery_screenshot_exposure',
    WordDisplayFailureCode.capture => 'vault_screen_capture_active',
    WordDisplayFailureCode.expired => 'vault_expired',
    WordDisplayFailureCode.inactive => 'vault_phrase_interrupted',
    WordDisplayFailureCode.cleanupUncertain => 'vault_storage',
    _ => 'phrase_unavailable',
  });
}

final class WordDisplayTerminal extends WordDisplayReply {
  const WordDisplayTerminal(this.reason, {this.uncertain = false});
  final WordDisplayEnd reason;
  final bool uncertain;
  NativeFailure? get failure => switch (reason) {
    WordDisplayEnd.exposure => WordDisplayTerminationFailure(
      'vault_recovery_screenshot_exposure',
      uncertain,
    ),
    WordDisplayEnd.capture => WordDisplayTerminationFailure(
      'vault_screen_capture_active',
      uncertain,
    ),
    WordDisplayEnd.expired => WordDisplayTerminationFailure(
      'vault_expired',
      uncertain,
    ),
    WordDisplayEnd.interrupted => WordDisplayTerminationFailure(
      'vault_phrase_interrupted',
      uncertain,
    ),
    _ =>
      uncertain
          ? const WordDisplayTerminationFailure('vault_storage', true)
          : null,
  };
}

/// Retain both the native cause and its cleanup fence; never echo a payload.
final class WordDisplayTerminationFailure extends NativeFailure {
  const WordDisplayTerminationFailure(super.code, this.cleanupUncertain);
  final bool cleanupUncertain;
}

abstract interface class WordDisplayClient {
  PrivacyCover? get wordPrivacy;
  Stream<PrivacyCover> get privacyCovers;
  Future<WordDisplayReply> awaitWordTerminal(WordDisplayRequest request);
  Future<WordDisplayReply> consumeWords(WordDisplayRequest request);
}
