import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/recovery/native/phrase_view_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/setup/state/setup_flow_controller.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';

import 'support/credential_operation_actor.dart';

Future<void> flushParent() => Future<void>.delayed(Duration.zero);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late CredentialOperationActor native;
  late CredentialRouteController runner;
  setUp(() {
    native = CredentialOperationActor();
    runner = CredentialRouteController(native);
  });
  tearDown(() async {
    runner.dispose();
    await flushParent();
    await native.dispose();
    messenger.setMockMethodCallHandler(channel, null);
  });
  Map<String, Object> need(String operation, String purpose) => {
    'version': 1,
    'operation': operation,
    'next': 'needCredential',
    'purpose': purpose,
    'method': 'pin',
    'remainingDelayMs': 0,
    'token': Uint8List.fromList(List.filled(32, 1)),
    'feedback': 'none',
  };
  for (final purpose in ['set', 'confirm']) {
    test(
      'external Setup cancel joins idle $purpose after real parent settlement and exactly once',
      () async {
        final flow = SetupFlowController(
          PlatformRecoveryClient(credentialOperations: runner),
        );
        addTearDown(flow.dispose);
        final termination = Completer<Object>();
        final parentReply = Completer<Object>();
        final drain = Completer<CredentialStep>();
        late String parent, child;
        var parentSettled = false, cancels = 0, cleared = 0;
        Map<String, Object> frame(String phase, int revision) => {
          'version': 1,
          'id': parent,
          'generation': 1,
          'revision': revision,
          'phase': phase,
          if (phase == 'lockChoice') ...{
            'method': 'pin',
            'useBiometrics': false,
            'biometricName': 'Face ID',
            'biometricAvailability': 'available',
          },
        };
        messenger.setMockMethodCallHandler(channel, (call) async {
          final args = call.arguments as Map;
          switch (call.method) {
            case 'beginSetupFlow':
              parent = args['id'] as String;
              return frame('lockChoice', 1);
            case 'awaitSetupTermination':
              return termination.future;
            case 'continueSetupFlow':
              child = args['operation'] as String;
              return need(child, purpose);
            case 'cancelSetupFlow':
              cancels++;
              return parentReply.future;
          }
          throw StateError('unexpected public command');
        });
        native.onRevoke = (operation) {
          expect(operation, child);
          expect(parentSettled, isTrue);
          return drain.future;
        };
        final running = flow.run(
          RecoveryMode.create,
          RecoveryProfile.iosKeychain,
        );
        await flushParent();
        final advancing = flow.continueFlow();
        await flushParent();
        expect(runner.frame?.purpose.name, purpose);
        runner.registerInputRetirement(runner.frame!.identity, () => cleared++);
        final closing = flow.cancel();
        await flushParent();
        expect(
          native.revokes,
          0,
          reason: 'no secret Back before parent terminal reply',
        );
        parentSettled = true;
        final cancelled = frame('cancelled', 4);
        parentReply.complete(cancelled);
        termination.complete(cancelled);
        await flushParent();
        expect(runner.frame, isNull);
        expect(cleared, 1);
        expect(native.revokes, 1);
        // This is the iOS native parent's actual stored terminal child shape.
        drain.complete(
          CredentialDone(
            child,
            CredentialResult(
              CredentialOutcome.completed,
              null,
              false,
              cancelled,
            ),
          ),
        );
        await closing;
        expect(await running, RecoveryOutcome.cancelled);
        await advancing;
        expect(cancels, 1);
        expect(native.revokes, 1);
        expect(runner.phase, CredentialRoutePhase.absent);
      },
    );
  }
  test('unsolicited failed Setup parent preserves its cause while joining the idle child', () async {
    final flow = SetupFlowController(
      PlatformRecoveryClient(credentialOperations: runner),
    );
    addTearDown(flow.dispose);
    final termination = Completer<Object>();
    late String parent, child;
    var cancels = 0;
    Map<String, Object> frame(String phase, int revision) => {
      'version': 1,
      'id': parent,
      'generation': 1,
      'revision': revision,
      'phase': phase,
      if (phase == 'lockChoice') ...{
        'method': 'pin',
        'useBiometrics': false,
        'biometricName': 'Face ID',
        'biometricAvailability': 'available',
      },
      if (phase == 'failed') 'code': 'vault_screen_capture_active',
    };
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map;
      switch (call.method) {
        case 'beginSetupFlow':
          parent = args['id'] as String;
          return frame('lockChoice', 1);
        case 'awaitSetupTermination':
          return termination.future;
        case 'continueSetupFlow':
          child = args['operation'] as String;
          return need(child, 'set');
        case 'cancelSetupFlow':
          cancels++;
          return frame('failed', 4);
      }
      throw StateError('unexpected public command');
    });
    native.onRevoke = (operation) async => CredentialDone(
      operation,
      CredentialResult(
        CredentialOutcome.completed,
        null,
        false,
        frame('failed', 4),
      ),
    );
    final running = flow.run(RecoveryMode.create, RecoveryProfile.iosKeychain);
    final failed = expectLater(
      running,
      throwsA(
        isA<NativeFailure>().having(
          (e) => e.code,
          'code',
          'vault_screen_capture_active',
        ),
      ),
    );
    await flushParent();
    final advancing = flow.continueFlow();
    await flushParent();
    termination.complete(frame('failed', 4));
    await failed;
    await advancing;
    expect(native.revokes, 1);
    expect(cancels, 0);
    expect(runner.frame, isNull);
  });
  test('Phrase cancel before purpose observer joins exact authorization child, including rejected competing launch', () async {
    final client = PlatformPhraseViewClient(credentialOperations: runner);
    final id = 'a' * 64, other = 'b' * 64;
    late String child;
    var parentSettled = false, observations = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map;
      switch (call.method) {
        case 'launchPhraseView':
          child = args['operation'] as String;
          return need(child, 'authorize');
        case 'cancelPhraseView':
          parentSettled = true;
          return {'version': 1, 'id': args['id'], 'status': 'closed'};
        case 'awaitPhraseViewTerminal':
          observations++;
          throw StateError('observer cannot precede authorization');
      }
      throw StateError('unexpected public command');
    });
    native.onRevoke = (operation) async {
      expect(parentSettled, isTrue);
      expect(operation, child);
      return CredentialDone(
        operation,
        const CredentialResult(CredentialOutcome.cancelled, null, false, null),
      );
    };
    final launched = client.launch(id);
    await flushParent();
    await expectLater(client.launch(other), throwsA(isA<NativeFailure>()));
    await client.cancel(other);
    expect(native.revokes, 0);
    expect(runner.frame, isNotNull);
    await client.cancel(id);
    expect(await launched, PhraseOutcome.cancelled);
    expect(native.revokes, 1);
    expect(runner.frame, isNull);
    expect(observations, 0);
  });
  test('local exact revoke cannot retire a successor operation', () async {
    final old = 'a' * 64, next = 'b' * 64;
    final first = runner.run(
      old,
      CredentialFlow.phrase,
      () async => native.need(old, purpose: CredentialPurpose.authorize),
    );
    await flushParent();
    await runner.revoke(old);
    await first;
    final second = runner.run(
      next,
      CredentialFlow.phrase,
      () async => native.need(next, purpose: CredentialPurpose.authorize),
    );
    await flushParent();
    final frame = runner.frame;
    await runner.revoke(old);
    expect(runner.frame, same(frame));
    expect(native.revokes, 1);
    await runner.revoke(next);
    await second;
    expect(native.revokes, 2);
  });
}
