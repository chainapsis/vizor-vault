import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../../../core/design/widgets/secret_text_field.dart';
import '../../../core/native/secret_payload.dart';
import '../model/recovery_dictionary.dart';

/// Transient input only. Native owns admission, checksum validation and storage.
/// Listeners follow word changes, errors and retirement. Listen to [prefix]
/// directly for individual keystrokes and suggestion updates.
/// Mutable indices are wiped, but Dart/framework copies cannot be erased reliably.
final class RecoveryInputDraft extends ChangeNotifier {
  RecoveryInputDraft() {
    _prefix.addListener(_prefixChanged);
  }

  /// Returns a refused submission to a complete draft and erases [payload].
  /// The indices move; no additional retained copy is made.
  factory RecoveryInputDraft.restore(RecoveryWordsPayload payload) {
    final draft = RecoveryInputDraft();
    try {
      payload.borrow((bytes) {
        for (var i = 0; i < 24; i++) {
          draft._indices[i] = bytes[i * 2] << 8 | bytes[i * 2 + 1];
        }
      });
    } finally {
      payload.dispose();
    }
    draft
      .._count = 24
      .._prefix.retire();
    return draft;
  }

  final _indices = Uint16List(24);
  var _prefix = VaultPasswordController.recoveryWord();
  var _count = 0;
  var _retired = false;
  var _changing = false;
  var invalidPrefix = false;

  VaultPasswordController get prefix => _prefix;
  int get count => _count;
  bool get complete => !_retired && _count == 24;
  bool get retired => _retired;
  List<int> get suggestions => _retired || complete
      ? const []
      : _prefix.recoveryCandidates(recoveryDictionary);

  // An exact word can also be the prefix of a longer word. Resolve it
  // from the same bounded lookup used to populate the keyboard.
  ({List<int> suggestions, int? accepted}) get matches {
    final choices = suggestions;
    final first = choices.firstOrNull;
    final exact =
        first != null && recoveryDictionary[first].length == _prefix.length;
    return (
      suggestions: choices,
      accepted: exact || choices.length == 1 ? first : null,
    );
  }

  String? wordAt(int position) =>
      !_retired && position >= 0 && position < _count
      ? recoveryDictionary[_indices[position]]
      : null;

  void _prefixChanged() {
    if (_retired || _changing || !invalidPrefix) return;
    invalidPrefix = false;
    notifyListeners();
  }

  bool acceptTypedWord() {
    if (_retired || complete || _prefix.isComposing) return false;
    final index = matches.accepted;
    if (index == null) {
      invalidPrefix = true;
      notifyListeners();
      return false;
    }
    _accept(index);
    return true;
  }

  bool chooseSuggestion(int slot, {int? expectedIndex}) {
    final choices = suggestions;
    if (_retired ||
        slot < 0 ||
        slot >= choices.length ||
        (expectedIndex != null && choices[slot] != expectedIndex)) {
      return false;
    }
    _accept(choices[slot]);
    return true;
  }

  void _accept(int index) {
    _changing = true;
    _indices[_count++] = index;
    _prefix.clear();
    if (_count == 24) _prefix.retire();
    invalidPrefix = false;
    _changing = false;
    notifyListeners();
  }

  void previous() {
    if (_retired || _count == 0) return;
    editFrom(_count - 1);
  }

  void editFrom(int position) {
    if (_retired || position < 0 || position >= _count) return;
    _changing = true;
    if (complete) {
      _prefix.removeListener(_prefixChanged);
      _prefix.dispose();
      _prefix = VaultPasswordController.recoveryWord()
        ..addListener(_prefixChanged);
    } else {
      _prefix.clear();
    }
    _indices.fillRange(position, _indices.length, 0);
    _count = position;
    invalidPrefix = false;
    _changing = false;
    notifyListeners();
  }

  RecoveryWordsPayload takePayload() {
    if (!complete) throw StateError('Recovery input is not submittable');
    final bytes = Uint8List(48);
    for (var i = 0; i < 24; i++) {
      bytes[i * 2] = _indices[i] >> 8;
      bytes[i * 2 + 1] = _indices[i] & 255;
    }
    retire();
    return RecoveryWordsPayload(bytes);
  }

  /// Erase owned input immediately; a departing build can skip repaint notice.
  void retire({bool notify = true}) {
    if (_retired) return;
    _retired = true;
    _indices.fillRange(0, _indices.length, 0);
    _count = 0;
    _prefix.retire();
    _prefix.removeListener(_prefixChanged);
    _prefix.dispose();
    invalidPrefix = false;
    if (notify) notifyListeners();
  }

  @override
  void dispose() {
    retire();
    super.dispose();
  }
}
