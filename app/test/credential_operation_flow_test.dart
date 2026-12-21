import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/features/wallet/state/credential_form_state.dart';

import 'support/credential_operation_actor.dart';

String id(int value) => value.toRadixString(16).padLeft(64, '0');
Future<void> flush() => Future<void>.delayed(Duration.zero);
SecretPayload pin() =>
    SecretPayload.pin(Uint8List.fromList([48, 49, 50, 51, 52, 53]));
void main() {
  late CredentialOperationActor native;
  late CredentialRouteController controller;
  setUp(() {
    native = CredentialOperationActor();
    controller = CredentialRouteController(native);
  });
  tearDown(() async {
    controller.dispose();
    await flush();
    await native.dispose();
  });
  test(
    'change confirm back requests a fresh set prompt without revoking',
    () async {
      final result = controller.run(
        id(21),
        CredentialFlow.change,
        () async => native.need(id(21), purpose: CredentialPurpose.confirm),
      );
      await flush();
      await controller.perform(CredentialAction.back);
      expect(controller.frame?.purpose, CredentialPurpose.set);
      expect(native.revokes, 0);
      await controller.perform(CredentialAction.cancel);
      await result;
    },
  );
  test(
    'observed inventory can complete unlock without a selected session',
    () async {
      const observed = CredentialResult(
        CredentialOutcome.completed,
        null,
        false,
        {'version': 2, 'status': 'observed', 'inventory': <String, dynamic>{}},
      );
      final result = await controller.run(
        id(22),
        CredentialFlow.unlock,
        () async => CredentialDone(id(22), observed),
      );
      expect(result.value, observed.value);
    },
  );
  for (final reject in [false, true]) {
    test(
      'terminal settlement clears input once before context acceptance, rejection=$reject',
      () async {
        controller.dispose();
        var cleared = 0, acceptedAfterCleanup = false;
        controller = CredentialRouteController(
          native,
          contextFor: (flow) => CredentialContext(
            flow,
            accept: (_) {
              acceptedAfterCleanup = cleared == 1;
              if (reject) return false;
              throw StateError('synthetic context failure');
            },
          ),
        );
        native.terminal = const CredentialResult(
          CredentialOutcome.completed,
          '0100000000000000',
          false,
          null,
        );
        final result = controller.run(
          id(11),
          CredentialFlow.unlock,
          () async => native.need(id(11)),
        );
        final assertion = expectLater(
          result,
          throwsA(
            isA<CredentialFailure>().having(
              (error) => error.code,
              'code',
              reject
                  ? CredentialFailureCode.staleOperation
                  : CredentialFailureCode.invalidRequest,
            ),
          ),
        );
        await flush();
        controller.registerInputRetirement(
          controller.frame!.identity,
          () => cleared++,
        );
        await controller.submit(pin());
        await assertion;
        expect(cleared, 1);
        expect(acceptedAfterCleanup, isTrue);
        expect(controller.frame, isNull);
        expect(controller.phase, CredentialRoutePhase.absent);
        expect(native.readyCalls, isEmpty);
        expect(native.revokes, 0);
      },
    );
  }
  test('inactive input cleanup failure drains the exact owner and never restores input', () async {
    final result = controller.run(
      id(10),
      CredentialFlow.unlock,
      () async => native.need(id(10)),
    );
    final assertion = expectLater(
      result,
      throwsA(
        isA<CredentialFailure>().having(
          (error) => error.code,
          'code',
          CredentialFailureCode.cleanupUncertain,
        ),
      ),
    );
    await flush();
    controller.registerInputRetirement(
      controller.frame!.identity,
      () => throw StateError('synthetic cleanup'),
    );
    controller.setForeground(false);
    await assertion;
    controller.setForeground(true);
    expect(controller.frame, isNull);
    expect(controller.phase, CredentialRoutePhase.faulted);
    expect(native.revokes, 1);
    expect(native.comparisons, 0);
  });

  test('method choice clears input locally without a native round trip or new token', () async {
    final result = controller.run(
      id(1),
      CredentialFlow.unlock,
      () async => native.need(id(1)),
    );
    await flush();
    var cleared = 0;
    final original = controller.frame!.identity;
    controller.registerInputRetirement(original, () => cleared++);
    await controller.perform(CredentialAction.switchToPassword);
    expect(controller.frame!.method, CredentialMethod.password);
    expect(controller.frame!.identity, isNot(same(original)));
    expect(cleared, 1);
    expect(native.issued, 1);
    expect(native.submissions, isEmpty);
    await controller.perform(CredentialAction.switchToPin);
    await controller.submit(pin());
    expect((await result).outcome, CredentialOutcome.cancelled);
    expect(native.comparisons, 1);
    expect(controller.frame, isNull);
  });
  test('PIN change terminal session rotation ends the form without any paint/ready ACK', () async {
    native.terminal = const CredentialResult(
      CredentialOutcome.completed,
      '0200000000000000',
      false,
      null,
    );
    native.onSubmit = (operation, commit) async => commit
        ? CredentialDone(operation, native.terminal)
        : native.need(operation, purpose: CredentialPurpose.set);
    final result = controller.run(
      id(2),
      CredentialFlow.change,
      () async => native.need(id(2), purpose: CredentialPurpose.current),
    );
    await flush();
    await controller.submit(pin());
    expect(controller.frame!.purpose, CredentialPurpose.set);
    await controller.submit(pin());
    expect((await result).selectionSession, '0200000000000000');
    expect(controller.frame, isNull);
    expect(controller.phase, CredentialRoutePhase.absent);
    expect(native.readyCalls, isEmpty);
    expect(native.revokes, 0);
  });
  test('temporary inactive clears input and resumes an empty local form with the same token', () async {
    final result = controller.run(
      id(3),
      CredentialFlow.unlock,
      () async => native.need(id(3)),
    );
    await flush();
    var cleared = 0;
    controller.registerInputRetirement(
      controller.frame!.identity,
      () => cleared++,
    );
    controller.setForeground(false);
    expect(controller.frame, isNull);
    expect(cleared, 1);
    expect(native.revokes, 0);
    controller.setForeground(true);
    expect(controller.inputEnabled, isTrue);
    expect(native.issued, 1);
    await controller.submit(pin());
    await result;
  });
  test('revocation retires chrome immediately but observes actual durable terminal truth', () async {
    final reply = Completer<CredentialStep>();
    final drain = Completer<CredentialStep>();
    native.onSubmit = (_, _) => reply.future;
    native.onRevoke = (_) => drain.future;
    final result = controller.run(
      id(4),
      CredentialFlow.change,
      () async => native.need(id(4), purpose: CredentialPurpose.current),
    );
    await flush();
    final submitting = controller.submit(pin());
    native.revoked.add(
      OperationRevoked(id(4), CredentialRevocationReason.background),
    );
    expect(controller.frame, isNull);
    drain.complete(
      CredentialDone(
        id(4),
        const CredentialResult(
          CredentialOutcome.completed,
          '0300000000000000',
          false,
          null,
        ),
      ),
    );
    expect((await result).outcome, CredentialOutcome.completed);
    final successor = controller.run(
      id(5),
      CredentialFlow.unlock,
      () async => native.need(id(5)),
    );
    await flush();
    final identity = controller.frame!.identity;
    reply.complete(native.need(id(4), purpose: CredentialPurpose.confirm));
    await submitting;
    expect(controller.frame!.identity, same(identity));
    native.onRevoke = null;
    await controller.revoke(id(5));
    await successor;
  });
  test('ambiguous transport is never automatically compared again', () async {
    native.onSubmit = (_, _) => Future.error(StateError('synthetic transport'));
    final result = controller.run(
      id(6),
      CredentialFlow.unlock,
      () async => native.need(id(6)),
    );
    await flush();
    await controller.submit(pin());
    await result;
    expect(native.comparisons, 1);
    expect(native.revokes, 1);
    expect(controller.frame, isNull);
  });
  test('wrong security purpose and concurrent callers cannot start another comparison', () async {
    final result = controller.run(
      id(7),
      CredentialFlow.unlock,
      () async => native.need(id(7), purpose: CredentialPurpose.set),
    );
    await expectLater(
      controller.run(
        id(8),
        CredentialFlow.change,
        () async => native.need(id(8)),
      ),
      throwsA(isA<CredentialFailure>()),
    );
    await result;
    expect(native.comparisons, 0);
    expect(native.revokes, 1);
  });
  test('late listener sees terminal completion without starting the operation again', () async {
    final result = controller.run(
      id(9),
      CredentialFlow.unlock,
      () async => CredentialDone(id(9), native.terminal),
    );
    await flush();
    await flush();
    expect((await result).outcome, CredentialOutcome.cancelled);
    expect(controller.frame, isNull);
    expect(native.comparisons, 0);
  });
  test('cleared terminal paint survives privacy clearing without reviving input or removing a successor', () async {
    controller.dispose();
    final presentation = Completer<void>();
    controller = CredentialRouteController(
      native,
      contextFor: (flow) =>
          CredentialContext(flow, resultPresentation: presentation.future),
    );
    native.terminal = const CredentialResult(
      CredentialOutcome.completed,
      '0100000000000000',
      false,
      null,
    );
    final first = controller.run(
      id(12),
      CredentialFlow.unlock,
      () async => native.need(id(12)),
    );
    await flush();
    var cleared = 0;
    controller.registerInputRetirement(
      controller.frame!.identity,
      () => cleared++,
    );
    await controller.submit(pin());
    await first;
    final paint = controller.frame;
    expect(paint, isNotNull);
    expect(cleared, 1);
    expect(controller.inputEnabled, isFalse);
    controller.setForeground(false);
    controller.clearForPrivacy();
    controller.setForeground(true);
    expect(controller.frame, same(paint));
    expect(controller.inputEnabled, isFalse);
    expect(cleared, 1);
    expect(native.revokes, 0);
    final next = controller.run(
      id(13),
      CredentialFlow.unlock,
      () async => native.need(id(13)),
    );
    await flush();
    final successor = controller.frame;
    expect(successor, isNot(same(paint)));
    presentation.complete();
    await flush();
    expect(controller.frame, same(successor));
    expect(controller.inputEnabled, isTrue);
    native.terminal = const CredentialResult(
      CredentialOutcome.cancelled,
      null,
      false,
      null,
    );
    await controller.revoke(id(13));
    await next;
    expect(native.comparisons, 1);
    expect(native.readyCalls, isEmpty);
  });
}
