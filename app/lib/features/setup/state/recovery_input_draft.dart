import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../../../core/design/widgets/secret_text_field.dart';
import '../../../core/native/secret_payload.dart';
import '../model/recovery_dictionary.dart';

/// Transient input only. Native owns admission, checksum validation and storage.
/// Mutable indices are wiped, but Dart/framework copies cannot be erased reliably.
final class RecoveryInputDraft extends ChangeNotifier {
  RecoveryInputDraft() {
    _prefix.addListener(_prefixChanged);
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
      : _prefix.recoveryCandidates(recoveryDictionary).take(5).toList();

  String? wordAt(int position) =>
      !_retired && position >= 0 && position < _count
      ? recoveryDictionary[_indices[position]]
      : null;

  void _prefixChanged() {
    if (_retired || _changing) return;
    invalidPrefix = false;
    notifyListeners();
  }

  bool acceptTypedWord() {
    if (_retired || complete || _prefix.isComposing) return false;
    final candidates = _prefix.recoveryCandidates(recoveryDictionary);
    final index =
        _prefix.exactRecoveryWord(recoveryDictionary) ??
        (candidates.length == 1 ? candidates.single : null);
    if (index == null || !candidates.contains(index)) {
      invalidPrefix = true;
      notifyListeners();
      return false;
    }
    _accept(index);
    return true;
  }

  bool chooseSuggestion(int slot) {
    final choices = suggestions;
    if (_retired || slot < 0 || slot >= choices.length) return false;
    _accept(choices[slot]);
    return true;
  }

  void _accept(int index) {
    _changing = true;
    _indices[_count++] = index;
    _prefix.clear();
    invalidPrefix = false;
    _changing = false;
    notifyListeners();
  }

  void previous() {
    if (_retired || _count == 0) return;
    _changing = true;
    if (complete) {
      _prefix.removeListener(_prefixChanged);
      _prefix.dispose();
      _prefix = VaultPasswordController.recoveryWord()
        ..addListener(_prefixChanged);
    } else {
      _prefix.clear();
    }
    _indices[--_count] = 0;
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

  void retire() {
    if (_retired) return;
    _retired = true;
    _indices.fillRange(0, _indices.length, 0);
    _count = 0;
    _prefix.retire();
    _prefix.removeListener(_prefixChanged);
    _prefix.dispose();
    invalidPrefix = false;
    notifyListeners();
  }

  @override
  void dispose() {
    retire();
    super.dispose();
  }
}
