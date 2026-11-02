import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/privacy_events.dart';
import 'package:vault/data/qr_auto_close_service.dart';
import 'package:vault/ui/qr_auto_close_controller.dart';

const _off = QrAutoClosePreference(
  enabled: false,
  revision: 0,
  retryRequired: false,
);
const _on = QrAutoClosePreference(
  enabled: true,
  revision: 1,
  retryRequired: false,
);

final class _Service implements QrAutoCloseService {
  QrAutoClosePreference value = _off;
  int reads = 0;
  final requests = <({String id, bool enabled, int revision})>[];
  final cancelled = <String>[];
  Future<QrAutoCloseResult> Function()? pending;
  Completer<void>? cancelBarrier;

  @override
  Future<QrAutoClosePreference> read() async {
    reads++;
    return value;
  }

  @override
  Future<QrAutoCloseResult> set(
    String id, {
    required bool enabled,
    required int expectedRevision,
  }) async {
    requests.add((id: id, enabled: enabled, revision: expectedRevision));
    if (pending case final handler?) return handler();
    value = enabled
        ? _on
        : const QrAutoClosePreference(
            enabled: false,
            revision: 2,
            retryRequired: false,
          );
    return QrAutoCloseResult(value, QrAutoCloseOutcome.committed);
  }

  @override
  Future<void> cancel(String id) async {
    cancelled.add(id);
    await cancelBarrier?.future;
  }
}

void main() {
  late _Service service;
  late QrAutoCloseController controller;
  setUp(() {
    service = _Service();
    controller = QrAutoCloseController(service);
  });
  tearDown(() => controller.dispose());

  test('unknown preference is not painted as enabled', () {
    expect(controller.available, isFalse);
    expect(controller.enabled, isFalse);
    expect(controller.retryRequired, isTrue);
  });

  test(
    'verified absence is off and loading never changes the preference',
    () async {
      await controller.load();
      expect(controller.enabled, isFalse);
      expect(service.requests, isEmpty);
      expect(service.reads, 1);
    },
  );

  test('enable publishes only the native committed value', () async {
    await controller.load();
    await controller.set(true);
    expect(controller.enabled, isTrue);
    expect(service.requests.single.enabled, isTrue);
    expect(service.requests.single.revision, 0);
  });

  test(
    'pending disable remains on and duplicate actions do not reprompt',
    () async {
      service.value = _on;
      await controller.load();
      final reply = Completer<QrAutoCloseResult>();
      service.pending = () => reply.future;
      final pending = controller.set(false);
      await controller.set(false);
      expect(controller.enabled, isTrue);
      expect(service.requests, hasLength(1));
      reply.complete(
        const QrAutoCloseResult(_on, QrAutoCloseOutcome.cancelled),
      );
      await pending;
      expect(controller.enabled, isTrue);
      expect(controller.busy, isFalse);
    },
  );

  test(
    'lost commit reply is resolved by one read without replaying approval',
    () async {
      service.value = _on;
      await controller.load();
      service.pending = () async {
        service.value = _off;
        throw StateError('lost reply');
      };
      await controller.set(false);
      expect(controller.enabled, isFalse);
      expect(service.requests, hasLength(1));
      expect(service.reads, 2);
    },
  );

  test(
    'cancel waits for native barrier and ignores the old successful callback',
    () async {
      service.value = _on;
      await controller.load();
      final reply = Completer<QrAutoCloseResult>();
      service.pending = () => reply.future;
      final pending = controller.set(false);
      service.cancelBarrier = Completer<void>();
      final closing = controller.cancel();
      expect(controller.busy, isTrue);
      await controller.set(false);
      expect(service.requests, hasLength(1));
      service.cancelBarrier!.complete();
      await closing;
      reply.complete(
        const QrAutoCloseResult(_off, QrAutoCloseOutcome.committed),
      );
      await pending;
      expect(controller.enabled, isTrue);
      expect(service.cancelled, hasLength(1));
    },
  );

  test(
    'exact credential handoff survives inactive and result waits for resume',
    () async {
      service.value = _on;
      await controller.load();
      final reply = Completer<QrAutoCloseResult>();
      service.pending = () => reply.future;
      final pending = controller.set(false);
      final id = controller.operationId!;
      final event = CredentialHandoffEvent.parse({
        'version': 1,
        'phase': 'begin',
        'purpose': 'qrPreference',
        'id': id,
        'token': 'ab' * 32,
        'remainingMs': 120000,
      })!;
      expect(controller.acceptCredentialHandoff(event), isTrue);
      controller.onLifecycle(AppLifecycleState.inactive);
      reply.complete(
        const QrAutoCloseResult(_off, QrAutoCloseOutcome.committed),
      );
      await Future<void>.delayed(Duration.zero);
      expect(controller.enabled, isTrue);
      controller.onLifecycle(AppLifecycleState.resumed);
      await pending;
      expect(controller.enabled, isFalse);
      expect(service.cancelled, isEmpty);
    },
  );

  for (final launched in [false, true]) {
    test(
      'a QR setting reservation exempts background only after launch=$launched',
      () async {
        service.value = _on;
        await controller.load();
        final reply = Completer<QrAutoCloseResult>();
        service.pending = () => reply.future;
        final pending = controller.set(false);
        Map<String, Object?> event(String phase) => {
          'version': 1,
          'phase': phase,
          'purpose': 'qrPreference',
          'id': controller.operationId,
          'token': 'ab' * 32,
          'remainingMs': 120000,
        };
        expect(
          controller.acceptCredentialHandoff(
            CredentialHandoffEvent.parse(event('begin'))!,
          ),
          isTrue,
        );
        expect(controller.hasLaunchedCredentialHandoff, isFalse);
        if (launched) {
          expect(
            controller.acceptCredentialHandoff(
              CredentialHandoffEvent.parse(event('launched'))!,
            ),
            isTrue,
          );
        }
        controller.onLifecycle(AppLifecycleState.hidden);
        controller.onLifecycle(AppLifecycleState.paused);
        expect(service.cancelled.isEmpty, launched);
        if (launched) {
          controller.onLifecycle(AppLifecycleState.resumed);
          controller.onLifecycle(AppLifecycleState.hidden);
          expect(service.cancelled, hasLength(1));
        }
        reply.complete(
          const QrAutoCloseResult(_on, QrAutoCloseOutcome.cancelled),
        );
        await pending;
        expect(controller.hasLaunchedCredentialHandoff, isFalse);
      },
    );
  }

  testWidgets('a launch cannot extend the original QR setting deadline', (
    tester,
  ) async {
    controller.dispose();
    var now = Duration.zero;
    controller = QrAutoCloseController(service, now: () => now);
    service.value = _on;
    await controller.load();
    final reply = Completer<QrAutoCloseResult>();
    service.pending = () => reply.future;
    final pending = controller.set(false);
    final id = controller.operationId!;
    Map<String, Object?> event(String phase, int remaining) => {
      'version': 1,
      'phase': phase,
      'purpose': 'qrPreference',
      'id': id,
      'token': 'ab' * 32,
      'remainingMs': remaining,
    };
    expect(
      controller.acceptCredentialHandoff(
        CredentialHandoffEvent.parse(event('begin', 100))!,
      ),
      isTrue,
    );
    now = const Duration(milliseconds: 60);
    await tester.pump(now);
    expect(
      controller.acceptCredentialHandoff(
        CredentialHandoffEvent.parse(event('launched', 100))!,
      ),
      isTrue,
    );
    now = const Duration(milliseconds: 100);
    await tester.pump(const Duration(milliseconds: 40));
    expect(service.cancelled, [id]);
    expect(controller.hasLaunchedCredentialHandoff, isFalse);
    expect(
      controller.acceptCredentialHandoff(
        CredentialHandoffEvent.parse(event('launched', 100))!,
      ),
      isFalse,
    );
    reply.complete(const QrAutoCloseResult(_on, QrAutoCloseOutcome.cancelled));
    await pending;
  });

  test('actual teardown cancels even an accepted handoff', () async {
    service.value = _on;
    await controller.load();
    final reply = Completer<QrAutoCloseResult>();
    service.pending = () => reply.future;
    final pending = controller.set(false);
    final event = CredentialHandoffEvent.parse({
      'version': 1,
      'phase': 'begin',
      'purpose': 'qrPreference',
      'id': controller.operationId,
      'token': 'ab' * 32,
      'remainingMs': 120000,
    })!;
    expect(controller.acceptCredentialHandoff(event), isTrue);
    controller.onLifecycle(AppLifecycleState.detached);
    reply.complete(const QrAutoCloseResult(_on, QrAutoCloseOutcome.cancelled));
    await pending;
    expect(controller.enabled, isTrue);
    expect(service.cancelled, hasLength(1));
  });
}
