import 'dart:async';

import '../wallet/wallet_context.dart';

enum SessionSelection { locked, open, switching, locking }

enum SessionHidden { none, opening, open, closing }

/// Value-free Rust facts for rendering. This projection grants no custody.
final class SessionState {
  const SessionState({
    required this.revision,
    required this.selection,
    required this.hidden,
    required this.context,
    required this.storageFault,
    required this.lockFailed,
    required this.addition,
  });

  final int revision;
  final SessionSelection selection;
  final SessionHidden hidden;
  final WalletContextIdentity context;
  final bool storageFault;
  final bool lockFailed;
  final bool addition;

  static SessionState? parse(Object? value) {
    if (value is! Map ||
        value.length != 8 ||
        !value.keys.every(
          const {
            'version',
            'revision',
            'selection',
            'hidden',
            'context',
            'fault',
            'lockFailed',
            'addition',
          }.contains,
        ) ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['revision'] is! String ||
        value['lockFailed'] is! bool ||
        value['addition'] is! bool ||
        !const {'none', 'storage'}.contains(value['fault'])) {
      return null;
    }
    final revision = int.tryParse(value['revision'] as String);
    final selection = SessionSelection.values
        .where((v) => v.name == value['selection'])
        .firstOrNull;
    final hidden = SessionHidden.values
        .where((v) => v.name == value['hidden'])
        .firstOrNull;
    if (revision == null ||
        revision <= 0 ||
        revision.toString() != value['revision'] ||
        selection == null ||
        hidden == null) {
      return null;
    }
    try {
      final context = WalletContextIdentity.parse(value['context']);
      if (context.available &&
              (selection != SessionSelection.open ||
                  value['fault'] != 'none') ||
          context.kind == WalletContextKind.base &&
              hidden != SessionHidden.none ||
          context.kind == WalletContextKind.passphrase &&
              hidden != SessionHidden.open) {
        return null;
      }
      return SessionState(
        revision: revision,
        selection: selection,
        hidden: hidden,
        context: context,
        storageFault: value['fault'] == 'storage',
        lockFailed: value['lockFailed'] as bool,
        addition: value['addition'] as bool,
      );
    } catch (_) {
      return null;
    }
  }

  Map<String, Object> get fields => {
    'version': 1,
    'revision': revision.toString(),
    'selection': selection.name,
    'hidden': hidden.name,
    'context': context.fields,
    'fault': storageFault ? 'storage' : 'none',
    'lockFailed': lockFailed,
    'addition': addition,
  };
}

abstract interface class SessionStateEventClient {
  Stream<SessionState> get sessionStates;
}

/// Transport only; AppController adopts the monotone snapshot for its paint.
final class PlatformSessionStateEvents implements SessionStateEventClient {
  PlatformSessionStateEvents._();
  static final instance = PlatformSessionStateEvents._();
  final _events = StreamController<SessionState>.broadcast(sync: true);
  @override
  Stream<SessionState> get sessionStates => _events.stream;
  void publish(SessionState state) => _events.add(state);
}
