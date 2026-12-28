import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/core/native/native_client.dart';

import 'session_state_fakes.dart';

class PassphraseFake implements PassphraseClient {
  PassphraseFake({RecordingSessionStates? sessions})
    : _sessions = sessions ?? RecordingSessionStates();
  RecordingSessionStates _sessions;
  RecordingSessionStates get sessions => _sessions;
  set sessions(RecordingSessionStates value) {
    _sessions = value;
    if (_selectionWrites != 0) _publishSelected();
  }

  WalletContextKind _selected = WalletContextKind.base;
  int _selectionWrites = 0;
  final _opening = <String, (SessionState?, int)>{};
  WalletContextKind get selected => _selected;

  /// An explicit observation from the test's native owner, never a status poll.
  set selected(WalletContextKind value) {
    _selected = value;
    _selectionWrites++;
    _publishSelected();
  }

  void _publishSelected() {
    if (sessions.current?.context.kind == selected &&
        sessions.current?.context.available == true) {
      return;
    }
    switch (selected) {
      case WalletContextKind.base:
        sessions.openBase();
      case WalletContextKind.passphrase:
        sessions.openHidden();
      case WalletContextKind.unavailable:
        sessions.publish(selection: SessionSelection.open);
    }
  }

  void _restore(SessionState? previous) {
    if (previous == null) return;
    sessions.publish(
      selection: previous.selection,
      hidden: previous.hidden,
      context: previous.context,
      storageFault: previous.storageFault,
      lockFailed: previous.lockFailed,
      addition: previous.addition,
    );
  }

  void _failed(Object error, SessionState? previous, int transitionRevision) {
    if (error is NativeFailure &&
        [
          // Busy is refused before native begins the transition.
          'vault_busy',
          'vault_inactive',
          'vault_cancelled',
          'vault_denied',
          'vault_expired',
          // Native non-storage refusal does not latch the session cleanup fault.
          'vault_unavailable',
          'passphrase_not_supported',
        ].contains(error.code)) {
      if (sessions.current?.revision == transitionRevision) _restore(previous);
    } else {
      sessions.fault();
    }
  }

  final launches = <String>[],
      cancellations = <String>[],
      closures = <String>[];
  Future<PassphraseOutcome> Function()? onLaunch;
  Future<void> Function()? onClose;
  Future<void> Function()? onCancel;

  @override
  Future<PassphraseOutcome> launch(String id) async {
    launches.add(id);
    final previous = sessions.current;
    final transition = sessions.opening();
    _opening[id] = (previous, transition.revision);
    final writes = _selectionWrites;
    try {
      final result = await onLaunch?.call() ?? PassphraseOutcome.opened;
      // A later native observation, including retirement or an intentionally
      // contradictory result, cannot be overwritten by this old reply.
      if (sessions.current?.revision == transition.revision &&
          writes == _selectionWrites) {
        if (result == PassphraseOutcome.opened) {
          selected = WalletContextKind.passphrase;
        } else {
          _restore(previous);
        }
      }
      return result;
    } catch (error) {
      _failed(error, previous, transition.revision);
      rethrow;
    } finally {
      _opening.remove(id);
    }
  }

  @override
  Future<void> cancel(String id) async {
    cancellations.add(id);
    await onCancel?.call();
    final pending = _opening[id];
    if (pending != null && sessions.current?.revision == pending.$2) {
      _restore(pending.$1);
    }
  }

  @override
  Future<void> close(String id) async {
    closures.add(id);
    final previous = sessions.current;
    final transition = sessions.closing();
    try {
      await onClose?.call();
      if (sessions.current?.revision == transition.revision) {
        selected = WalletContextKind.base;
      }
    } catch (error) {
      _failed(error, previous, transition.revision);
      rethrow;
    }
  }
}
