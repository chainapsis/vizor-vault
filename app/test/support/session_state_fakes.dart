import 'dart:async';

import 'package:vizor_vault/core/native/session_state.dart';
import 'package:vizor_vault/core/wallet/wallet_context.dart';

export 'package:vizor_vault/core/native/session_state.dart';

/// Explicit native-owner fixture. No Flutter lifecycle callback changes this
/// state; tests must publish the native transition they intend to exercise.
class RecordingSessionStates implements SessionStateEventClient {
  final events = StreamController<SessionState>.broadcast(sync: true);
  SessionState? current;
  int _revision = 0;
  int _generation = 0;
  int _retirement = 0;
  SessionState? _retirementReceipt;
  @override
  Stream<SessionState> get sessionStates => events.stream;

  SessionState publish({
    required SessionSelection selection,
    SessionHidden hidden = SessionHidden.none,
    WalletContextIdentity context = const WalletContextIdentity.unavailable(),
    bool storageFault = false,
    bool lockFailed = false,
    bool addition = false,
  }) {
    storageFault = storageFault || current?.storageFault == true;
    if (storageFault) context = const WalletContextIdentity.unavailable();
    final state = SessionState(
      revision: ++_revision,
      selection: selection,
      hidden: hidden,
      context: context,
      storageFault: storageFault,
      lockFailed: lockFailed,
      addition: addition,
    );
    current = state;
    if (!events.isClosed) events.add(state);
    return state;
  }

  void ensureInitial() {
    if (current == null) {
      locked();
    } else if (!events.isClosed) {
      events.add(current!);
    }
  }

  SessionState openBase() => publish(
    selection: SessionSelection.open,
    context: WalletContextIdentity(
      WalletContextKind.base,
      (++_generation).toString(),
    ),
  );
  SessionState openHidden() => publish(
    selection: SessionSelection.open,
    hidden: SessionHidden.open,
    context: WalletContextIdentity(
      WalletContextKind.passphrase,
      (++_generation).toString(),
    ),
  );
  SessionState opening() =>
      publish(selection: SessionSelection.open, hidden: SessionHidden.opening);
  SessionState closing() =>
      publish(selection: SessionSelection.open, hidden: SessionHidden.closing);
  SessionState locking({bool failed = false}) =>
      publish(selection: SessionSelection.locking, lockFailed: failed);
  SessionState locked({bool addition = false}) {
    if (current != null) _generation++;
    return publish(selection: SessionSelection.locked, addition: addition);
  }

  SessionState fault() => publish(
    selection: current?.selection ?? SessionSelection.locked,
    storageFault: true,
  );
  SessionState retire(int epoch, {bool forAddition = false}) {
    if (current case final state? when state.storageFault || state.lockFailed) {
      return state;
    }
    if (epoch <= _retirement && _retirementReceipt != null) {
      return _retirementReceipt!;
    }
    _retirement = epoch;
    if (!forAddition) locking();
    return _retirementReceipt = locked(addition: forAddition);
  }

  Future<void> close() => events.close();
}
