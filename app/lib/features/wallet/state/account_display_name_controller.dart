import 'dart:async';
import 'dart:convert';

import 'package:characters/characters.dart';
import 'package:flutter/foundation.dart';

import 'vault_name_policy.g.dart' as policy;

/// A display-only local label. Saved base aliases and the native, transient
/// persona of a hidden or base-empty context are presentation only. A derived
/// persona must never be saved through AccountDisplayNameClient or retained
/// presentation storage; it belongs to the live native display projection.
///
/// It is never an account identity, commitment, authorization input, or
/// host-provided label.
/// The stored name or native derived persona is also sent as a bounded
/// informational account QR label.
final class AccountDisplayName {
  /// Check bounds and hidden characters before projecting a Rust-validated label.
  factory AccountDisplayName.fromStoredName(String input) {
    _validateContents(input);
    final prefix = input.characters
        .take(maximumCharacters)
        .toString()
        .trimRight();
    return prefix.isEmpty ? defaultAccount0 : AccountDisplayName._(prefix);
  }

  factory AccountDisplayName.fromLocalInput(String input) {
    precheck(input);
    return input.isEmpty ? defaultAccount0 : AccountDisplayName._(input);
  }

  /// Rust makes the final decision, including NFC, on the exact submitted text.
  static void precheck(String input) {
    _validateContents(input);
    if (input.characters.length > maximumCharacters) {
      throw const FormatException(tooLongFormatError);
    }
  }

  static void _validateContents(String input) {
    if (input.length > maximumUtf8Bytes ||
        utf8.encode(input).length > maximumUtf8Bytes) {
      throw const FormatException(tooLongFormatError);
    }
    if (input.trim() != input || policy.forbidden.hasMatch(input)) {
      throw const FormatException(invalidFormatError);
    }
  }

  const AccountDisplayName._(this.customLabel);

  static const maximumCharacters = policy.maximumCharacters;
  static const maximumUtf8Bytes = policy.maximumUtf8Bytes;
  static const tooLongFormatError = 'Account display name is too long';
  static const invalidFormatError = 'Invalid account display name';
  static const defaultAccount0 = AccountDisplayName._(null);
  final String? customLabel;

  bool get isDefault => customLabel == null;

  @override
  bool operator ==(Object other) =>
      other is AccountDisplayName && other.customLabel == customLabel;

  @override
  int get hashCode => customLabel.hashCode;
}

/// Persistence boundary for a display-only alias of the current local vault.
///
/// An implementation must be explicitly bound to the currently opened vault
/// and use reviewed device-local, backup-excluded storage. It must not use
/// generic preferences, cloud storage, logs, analytics, or a host-provided
/// name. The default `Account 0` value is represented by no stored alias.
///
/// This module deliberately provides no platform or MethodChannel adapter.
abstract interface class AccountDisplayNameClient {
  Future<AccountDisplayName?> load();

  /// Saves a custom alias. Controllers never pass the default value here.
  Future<void> save(AccountDisplayName name);

  /// Removes only the alias bound to this store's current local vault.
  Future<void> clear();
}

/// Native adapters freeze the exact selected session when an editor opens.
abstract interface class SelectedAccountNameClient {
  bool get canBindSelection;
  AccountDisplayNameClient bindSelection();
}

/// Commits both locally edited fields under one exact native selection.
abstract interface class AccountProfileClient
    implements AccountDisplayNameClient {
  Future<void> saveProfile(AccountDisplayName name, {required String avatarId});
}

final class AccountNameEdit {
  const AccountNameEdit._(this.generation, this.store);
  final int generation;
  final AccountDisplayNameClient store;
}

/// Coordinates display-name reads and mutations without exposing uncommitted
/// input as the current account name.
final class AccountDisplayNameController extends ChangeNotifier {
  AccountDisplayNameController(this._store);

  final AccountDisplayNameClient _store;
  AccountDisplayName _committed = AccountDisplayName.defaultAccount0;
  Future<void> _tail = Future<void>.value();
  int _loadGeneration = 0;
  int _sessionGeneration = 0;
  int _pendingOperations = 0;
  bool _disposed = false;

  AccountDisplayName get value => _committed;
  bool get busy => _pendingOperations != 0;
  bool get canBeginEdit =>
      !_disposed &&
      (_store is! SelectedAccountNameClient ||
          (_store as SelectedAccountNameClient).canBindSelection);
  AccountNameEdit beginEdit() => AccountNameEdit._(
    _sessionGeneration,
    _store is SelectedAccountNameClient
        ? (_store as SelectedAccountNameClient).bindSelection()
        : _store,
  );

  Future<void> load() {
    final generation = ++_loadGeneration;
    return _enqueue(() async {
      final loaded = await _store.load() ?? AccountDisplayName.defaultAccount0;
      if (!_disposed && generation == _loadGeneration) {
        _publish(loaded);
      }
    });
  }

  Future<void> saveLocalInput(String input, {AccountNameEdit? edit}) =>
      _saveLocalInput(input, edit: edit);

  Future<void> saveLocalProfile(
    String input, {
    required String avatarId,
    required AccountNameEdit edit,
  }) => _saveLocalInput(input, edit: edit, avatarId: avatarId);

  Future<void> _saveLocalInput(
    String input, {
    AccountNameEdit? edit,
    String? avatarId,
  }) {
    final captured = edit ?? beginEdit();
    if (_disposed || captured.generation != _sessionGeneration) {
      return Future.error(StateError('Wallet edit session retired'));
    }
    final next = AccountDisplayName.fromLocalInput(input);
    ++_loadGeneration;
    return _enqueue(() async {
      if (_disposed || captured.generation != _sessionGeneration) {
        throw StateError('Wallet edit session retired');
      }
      if (avatarId != null) {
        final store = captured.store;
        if (store is! AccountProfileClient) {
          throw StateError('The profile edit was not bound');
        }
        await store.saveProfile(next, avatarId: avatarId);
      } else if (next.isDefault) {
        await captured.store.clear();
      } else {
        await captured.store.save(next);
      }
      if (!_disposed && captured.generation == _sessionGeneration) {
        _publish(next);
      }
    });
  }

  Future<void> clear() {
    final selectedStore = beginEdit().store;
    ++_loadGeneration;
    final session = _sessionGeneration;
    return _enqueue(() async {
      if (_disposed || session != _sessionGeneration) {
        throw StateError('Wallet edit session retired');
      }
      await selectedStore.clear();
      if (!_disposed && session == _sessionGeneration) {
        _publish(AccountDisplayName.defaultAccount0);
      }
    });
  }

  /// Ends only this process's presentation; it never edits a stored wallet.
  void invalidate() {
    ++_loadGeneration;
    ++_sessionGeneration;
    _committed = AccountDisplayName.defaultAccount0;
    _notify();
  }

  Future<void> _enqueue(Future<void> Function() operation) {
    _pendingOperations++;
    _notify();
    final result = _tail.then((_) => operation());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result.whenComplete(() {
      _pendingOperations--;
      _notify();
    });
  }

  void _publish(AccountDisplayName value) {
    _committed = value;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    ++_loadGeneration;
    ++_sessionGeneration;
    super.dispose();
  }
}
