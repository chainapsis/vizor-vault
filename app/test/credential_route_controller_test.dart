import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/core/native/secret_route_client.dart';
import 'package:vizor_vault/core/native/secret_route_contract.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';

const _codec = StandardMethodCodec();
late TestDefaultBinaryMessenger _engine;

Map<String, Object?> _frame({int id = 1, int revision = 1}) => {
  'version': 1,
  'id': id,
  'generation': 1,
  'revision': revision,
  'flow': 'unlock',
  'purpose': 'unlock',
  'method': 'pin',
  'actions': ['cancel', 'switchToPassword'],
  'feedback': 'none',
  'remainingMs': 0,
  'vault': null,
  'signing': null,
};

Map<String, Object> _identity(int id, int revision) => {
  'version': 1,
  'id': id,
  'generation': 1,
  'revision': revision,
};

Future<Object?> _native(String method, Object? args) async {
  final response = Completer<ByteData?>();
  _engine.handlePlatformMessage(
    secretRouteChannelName,
    _codec.encodeMethodCall(MethodCall(method, args)),
    response.complete,
  );
  final bytes = await response.future;
  return bytes == null ? null : _codec.decodeEnvelope(bytes);
}

Future<void> _flush() => Future<void>.delayed(Duration.zero);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late PlatformSecretRouteClient client;
  late CredentialRouteController controller;
  final calls = <String>[];

  setUp(() {
    // Each test models a fresh engine, including its sticky cleanup latch.
    _engine = TestDefaultBinaryMessenger(
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger,
    );
    calls.clear();
    _engine.setMockMessageHandler(secretRouteChannelName, (packet) async {
      calls.add(_codec.decodeMethodCall(packet!).method);
      return _codec.encodeSuccessEnvelope(Uint8List.fromList([1, 0]));
    });
    client = PlatformSecretRouteClient(messenger: _engine);
    controller = CredentialRouteController(client);
  });
  tearDown(() {
    controller.dispose();
    client.dispose();
    _engine.setMockMessageHandler(secretRouteChannelName, null);
  });

  Future<void> present({
    int id = 1,
    int revision = 1,
    Map<String, Object?>? value,
  }) async {
    final response = _native(
      'presentCredential',
      value ?? _frame(id: id, revision: revision),
    );
    await _flush();
    expect(controller.phase, CredentialRoutePhase.armed);
    expect(controller.inputEnabled, isFalse);
    controller.acknowledgeFrame(controller.pendingFrame!);
    expect((await response as Map)['rendered'], isTrue);
  }

  Future<void> activate([int id = 1, int revision = 1]) async {
    expect(
      (await _native('activateCredential', _identity(id, revision))
          as Map)['accepted'],
      isTrue,
    );
    expect(controller.inputEnabled, isTrue);
  }

  Future<void> hide([int id = 1, int revision = 2]) async {
    final response = _native('concealCredential', {
      ..._identity(id, revision),
      'reason': 'biometric',
    });
    await _flush();
    expect(controller.phase, CredentialRoutePhase.hidden);
    controller.acknowledgeFrame(controller.pendingFrame!);
    expect((await response as Map)['rendered'], isTrue);
  }

  test('native activation needs the exact armed opaque frame first', () async {
    expect(
      (await _native('activateCredential', _identity(1, 1)) as Map)['accepted'],
      isFalse,
    );
    final pending = _native('presentCredential', _frame());
    await _flush();
    expect(
      (await _native('activateCredential', _identity(1, 1)) as Map)['accepted'],
      isFalse,
    );
    controller.acknowledgeFrame(controller.pendingFrame!);
    await pending;
    await activate();
    expect(
      (await _native('activateCredential', _identity(1, 1)) as Map)['accepted'],
      isFalse,
    );
  });

  test('unadopted inactive presentation reconciles only an empty monotonic barrier', () async {
    controller.setForeground(false);
    expect(
      (await _native('presentCredential', _frame()) as Map)['rendered'],
      isFalse,
    );
    expect(controller.ticket, isNull);
    controller.setForeground(true);
    final hidden = _native('concealCredential', {
      ..._identity(1, 2),
      'reason': 'background',
    });
    await _flush();
    expect(controller.phase, CredentialRoutePhase.hidden);
    expect(controller.frame, isNull);
    expect(controller.inputEnabled, isFalse);
    controller.acknowledgeFrame(controller.pendingFrame!);
    expect((await hidden as Map)['rendered'], isTrue);
    expect(
      (await _native('activateCredential', _identity(1, 2)) as Map)['accepted'],
      isFalse,
    );
    final release = _native('releaseCredential', _identity(1, 2));
    await _flush();
    controller.acknowledgeFrame(controller.pendingFrame!);
    expect((await release as Map)['rendered'], isTrue);
    expect(
      (await _native('concealCredential', {
        ..._identity(1, 3),
        'reason': 'background',
      }) as Map)['rendered'],
      isFalse,
    );
    expect(controller.phase, CredentialRoutePhase.absent);
  });

  test(
    'one complete submit fences edits and acceptance never opens a route',
    () async {
      await present();
      await activate();
      var retired = 0;
      controller.registerInputRetirement(controller.ticket!, () => retired++);
      final a = Uint8List.fromList([48, 49, 50, 51, 52, 53]);
      final work = controller.submit(SecretPayload.pin(a));
      expect(controller.phase, CredentialRoutePhase.checking);
      expect(controller.inputEnabled, isFalse);
      expect(a, everyElement(0));
      expect(retired, 1);
      await work;
      final duplicate = Uint8List.fromList([48, 49, 50, 51, 52, 53]);
      await controller.submit(SecretPayload.pin(duplicate));
      expect(duplicate, everyElement(0));
      expect(calls, ['submitCredential']);
      expect(controller.phase, CredentialRoutePhase.checking);
      await hide();
      final release = _native('releaseCredential', _identity(1, 2));
      await _flush();
      expect(controller.phase, CredentialRoutePhase.releasing);
      controller.acknowledgeFrame(controller.pendingFrame!);
      expect((await release as Map)['surface'], 'released');
      expect(controller.phase, CredentialRoutePhase.absent);
    },
  );

  test(
    'hidden proof is separate from worker adoption and barrier release',
    () async {
      await present();
      await activate();
      final hidden = _native('concealCredential', {
        ..._identity(1, 2),
        'reason': 'capture',
      });
      await _flush();
      expect(
        (await _native('releaseCredential', _identity(1, 2))
            as Map)['rendered'],
        isFalse,
      );
      expect(controller.hasOpaquePresentation, isTrue);
      controller.acknowledgeFrame(controller.pendingFrame!);
      await hidden;
      final release = _native('releaseCredential', _identity(1, 2));
      await _flush();
      controller.acknowledgeFrame(controller.pendingFrame!);
      expect((await release as Map)['rendered'], isTrue);
    },
  );

  test(
    'new owner rejects old hide/release and drops a stale armed ACK',
    () async {
      await present();
      await activate();
      await hide();
      final next = _native('presentCredential', _frame(id: 2));
      await _flush();
      final current = controller.pendingFrame!;
      expect(
        (await _native('releaseCredential', _identity(1, 2))
            as Map)['rendered'],
        isFalse,
      );
      expect(
        (await _native('concealCredential', {
          ..._identity(1, 3),
          'reason': 'replaced',
        }) as Map)['rendered'],
        isFalse,
      );
      expect(controller.ticket!.id, 2);
      controller.acknowledgeFrame(current);
      await next;
      await activate(2);
    },
  );

  test(
    'only native allowed actions can switch; previous input retires first',
    () async {
      await present();
      await activate();
      var retired = false;
      controller.registerInputRetirement(
        controller.ticket!,
        () => retired = true,
      );
      await controller.perform(CredentialAction.back);
      expect(controller.inputEnabled, isTrue);
      expect(calls, isEmpty);
      final work = controller.perform(CredentialAction.switchToPassword);
      expect(retired, isTrue);
      expect(controller.inputEnabled, isFalse);
      await work;
      expect(calls, ['credentialAction']);
      expect(controller.frame!.method, CredentialMethod.pin);
    },
  );

  for (final action in [CredentialAction.back, CredentialAction.cancel]) {
    test(
      'painted cooldown permits one advertised ${action.name} without input admission',
      () async {
        final shown = _native('presentCredential', {
          ..._frame(),
          'actions': [action.name, 'switchToPassword'],
          'feedback': 'delayed',
          'remainingMs': 60000,
        });
        await _flush();
        expect(controller.canPerform(action), isFalse);
        await controller.perform(action);
        expect(calls, isEmpty);
        controller.acknowledgeFrame(controller.pendingFrame!);
        expect((await shown as Map)['rendered'], isTrue);
        expect(controller.canPerform(action), isTrue);
        expect(controller.inputEnabled, isFalse);
        expect(
          controller.canPerform(CredentialAction.switchToPassword),
          isFalse,
        );
        await controller.perform(CredentialAction.switchToPassword);
        final rejected = Uint8List.fromList([49, 50, 51, 52, 53, 54]);
        await controller.submit(SecretPayload.pin(rejected));
        expect(rejected, everyElement(0));
        expect(calls, isEmpty);
        var retired = false;
        controller.registerInputRetirement(
          controller.ticket!,
          () => retired = true,
        );
        await controller.perform(action);
        expect(retired, isTrue);
        expect(calls, ['credentialAction']);
        expect(controller.inputEnabled, isFalse);
        expect(controller.canPerform(action), isFalse);
        await controller.perform(action);
        expect(calls, ['credentialAction']);
      },
    );
  }

  test(
    'cooldown exit remains fenced by lifecycle and cleanup uncertainty',
    () async {
      final delayed = {
        ..._frame(),
        'feedback': 'delayed',
        'remainingMs': 60000,
      };
      await present(value: delayed);
      controller.registerInputRetirement(
        controller.ticket!,
        () => throw StateError('Fixture cleanup failure'),
      );
      await controller.perform(CredentialAction.cancel);
      expect(controller.phase, CredentialRoutePhase.faulted);
      expect(controller.canPerform(CredentialAction.cancel), isFalse);
      expect(calls, isEmpty);
      controller.setForeground(false);
      controller.setForeground(true);
      expect(controller.canPerform(CredentialAction.cancel), isFalse);
      await controller.perform(CredentialAction.cancel);
      expect(calls, ['retireCredential']);
    },
  );

  test(
    'background revokes painted cooldown navigation until a new native frame',
    () async {
      await present(
        value: {..._frame(), 'feedback': 'delayed', 'remainingMs': 60000},
      );
      expect(controller.canPerform(CredentialAction.cancel), isTrue);
      controller.setForeground(false);
      expect(controller.canPerform(CredentialAction.cancel), isFalse);
      controller.setForeground(true);
      expect(controller.canPerform(CredentialAction.cancel), isFalse);
      await controller.perform(CredentialAction.cancel);
      expect(calls, ['retireCredential']);
      expect(controller.inputEnabled, isFalse);
    },
  );

  test(
    'delay countdown cannot activate input without a native ready revision',
    () async {
      await present(
        value: {..._frame(), 'feedback': 'delayed', 'remainingMs': 1000},
      );
      expect(
        (await _native('activateCredential', _identity(1, 1))
            as Map)['accepted'],
        isFalse,
      );
      expect(controller.inputEnabled, isFalse);
      await hide();
      await present(revision: 3);
      await activate(1, 3);
    },
  );

  test(
    'lifecycle drops current input and old activation cannot restore it',
    () async {
      await present();
      await activate();
      var retired = false;
      controller.registerInputRetirement(
        controller.ticket!,
        () => retired = true,
      );
      controller.setForeground(false);
      expect(retired, isTrue);
      expect(controller.frame, isNull);
      controller.setForeground(true);
      expect(
        (await _native('activateCredential', _identity(1, 1))
            as Map)['accepted'],
        isFalse,
      );
      await hide();
      await present(revision: 3);
      await activate(1, 3);
    },
  );

  for (final checking in [false, true]) {
    test('local inactivity notifies native once, checking=$checking', () async {
      await present();
      await activate();
      if (checking) {
        await controller.submit(
          SecretPayload.pin(Uint8List.fromList([49, 49, 49, 49, 49, 49])),
        );
        expect(controller.phase, CredentialRoutePhase.checking);
      }
      controller.setForeground(false);
      controller.setForeground(false);
      controller.setForeground(true);
      controller.setForeground(false);
      await _flush();
      expect(calls.where((x) => x == 'retireCredential'), hasLength(1));
      expect(controller.frame, isNull);
      expect(controller.phase, CredentialRoutePhase.hidden);
      expect(controller.inputEnabled, isFalse);
      controller.setForeground(true);
      expect(
        (await _native('activateCredential', _identity(1, 1))
            as Map)['accepted'],
        isFalse,
      );
    });
  }

  test(
    'local cleanup failure still revokes without claiming hidden proof',
    () async {
      await present();
      await activate();
      controller.registerInputRetirement(
        controller.ticket!,
        () => throw StateError('public fixture'),
      );
      controller.setForeground(false);
      await _flush();
      expect(calls.where((x) => x == 'retireCredential'), hasLength(1));
      expect(client.rendererCleanupUncertain, isTrue);
      expect(controller.phase, CredentialRoutePhase.faulted);
      controller.setForeground(true);
      expect(
        (await _native('concealCredential', {
          ..._identity(1, 2),
          'reason': 'background',
        }) as Map)['rendered'],
        isFalse,
      );
      expect(controller.inputEnabled, isFalse);
    },
  );

  test(
    'OS prompt inactivity preserves an already acknowledged empty hidden frame',
    () async {
      await present();
      await activate();
      await hide();
      controller.setForeground(false);
      controller.setForeground(true);
      await _flush();
      expect(calls, isNot(contains('retireCredential')));
      final release = _native('releaseCredential', _identity(1, 2));
      await _flush();
      controller.acknowledgeFrame(controller.pendingFrame!);
      expect((await release as Map)['rendered'], isTrue);
    },
  );

  test(
    'uncertain input retirement cannot produce a secret-hidden proof',
    () async {
      await present();
      await activate();
      controller.registerInputRetirement(
        controller.ticket!,
        () => throw StateError('public fixture'),
      );
      final reply = await _native('concealCredential', {
        ..._identity(1, 2),
        'reason': 'capture',
      }) as Map;
      expect(reply['rendered'], isFalse);
      expect(controller.phase, CredentialRoutePhase.faulted);
      expect(controller.hasOpaquePresentation, isTrue);
      for (final revision in [3, 4]) {
        expect(
          (await _native('concealCredential', {
            ..._identity(1, revision),
            'reason': 'background',
          }) as Map)['rendered'],
          isFalse,
        );
        controller.setForeground(false);
        controller.setForeground(true);
        expect(controller.phase, CredentialRoutePhase.faulted);
        expect(
          (await _native('releaseCredential', _identity(1, revision))
              as Map)['rendered'],
          isFalse,
        );
      }
      controller.dispose();
      client.dispose();
      client = PlatformSecretRouteClient(messenger: _engine);
      controller = CredentialRouteController(client);
      expect(client.rendererCleanupUncertain, isTrue);
      expect(
        (await _native('concealCredential', {
          ..._identity(2, 1),
          'reason': 'replaced',
        }) as Map)['rendered'],
        isFalse,
      );
      expect(controller.phase, CredentialRoutePhase.faulted);
      expect(
        (await _native('releaseCredential', _identity(2, 1))
            as Map)['rendered'],
        isFalse,
      );
    },
  );
}
