import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_account_contract.dart';
import 'package:vizor_vault/features/wallet/state/passphrase_account_route_controller.dart';

final class _Client implements PassphraseAccountInputClient {
  final admission = Completer<PassphraseAccountInput>();
  final terminal = Completer<bool>();
  final submitted = Completer<PassphraseAccountInput?>();
  Completer<void>? cancellation;
  int submits = 0, cancels = 0;
  @override
  Future<PassphraseAccountInput> begin(String id) => admission.future;
  @override
  Future<bool> awaitOpened(String id) => terminal.future;
  @override
  Future<PassphraseAccountInput?> submit(
    String id,
    CredentialToken token,
    PassphraseAccountPayload payload,
  ) {
    ++submits;
    final bytes = token.take();
    bytes.fillRange(0, bytes.length, 0);
    return submitted.future;
  }

  @override
  Future<void> cancelInput(String id) async {
    ++cancels;
    await cancellation?.future;
  }
}

CredentialToken _token() =>
    CredentialToken.parse(Uint8List.fromList(List.filled(32, 1)))!;
PassphraseAccountInput _input([
  PassphraseAccountFeedback feedback = PassphraseAccountFeedback.none,
]) => PassphraseAccountInput(_token(), feedback);
PassphraseAccountPayload _payload() => PassphraseAccountPayload(
  Uint8List.fromList([65]),
  Uint8List.fromList([65]),
);
Future<void> _flush() => Future<void>.delayed(Duration.zero);

void main() {
  late PassphraseAccountRouteController route;
  late _Client client;
  setUp(() {
    route = PassphraseAccountRouteController();
    client = _Client();
  });
  tearDown(() => route.dispose());

  test(
    'accepted input keeps empty checking form until destination adoption',
    () async {
      final opened = route.run('operation', client);
      route.admit();
      expect(route.phase, PassphraseAccountPhase.preparing);
      client.admission.complete(_input());
      await _flush();
      var retired = false;
      route.registerInputRetirement(route.revision, () => retired = true);
      final submit = route.submit(_payload());
      expect(retired, isTrue);
      expect(route.phase, PassphraseAccountPhase.checking);
      expect(route.inputEnabled, isFalse);
      client.submitted.complete(null);
      await submit;
      client.terminal.complete(true);
      expect(await opened, isTrue);
      expect(route.presented, isTrue);
      expect(route.phase, PassphraseAccountPhase.checking);
      route.release();
      expect(route.presented, isFalse);
    },
  );

  test('retry admits a fresh revision after editors retired', () async {
    final opened = route.run('operation', client);
    route.admit();
    client.admission.complete(_input());
    await _flush();
    final revision = route.revision;
    final submit = route.submit(_payload());
    client.submitted.complete(_input(PassphraseAccountFeedback.mismatch));
    await submit;
    expect(route.revision, revision + 1);
    expect(route.feedback, PassphraseAccountFeedback.mismatch);
    expect(route.inputEnabled, isTrue);
    await route.cancel();
    expect(await opened, isFalse);
  });

  test(
    'privacy retirement rejects late admission and disposes its capability',
    () async {
      final opened = route.run('operation', client);
      route.admit();
      route.clearForPrivacy();
      expect(await opened, isFalse);
      final late = _input();
      client.admission.complete(late);
      await _flush();
      expect(route.inputEnabled, isFalse);
      expect(() => late.token.take(), throwsA(isA<CredentialFailure>()));
      expect(client.cancels, 1);
    },
  );

  test(
    'duplicate cancellation waits for native cleanup before release',
    () async {
      final opened = route.run('operation', client);
      route.admit();
      client.cancellation = Completer<void>();
      final first = route.cancel();
      final second = route.cancelAndRelease();
      await _flush();
      expect(route.presented, isTrue);
      expect(client.cancels, 1);
      client.cancellation!.complete();
      await Future.wait([first, second]);
      expect(await opened, isFalse);
      expect(route.presented, isFalse);
    },
  );

  test(
    'failed editor retirement blocks submission and still cancels native',
    () async {
      final opened = route.run('operation', client);
      route.admit();
      final failed = expectLater(opened, throwsA(isA<NativeFailure>()));
      client.admission.complete(_input());
      await _flush();
      route.registerInputRetirement(
        route.revision,
        () => throw StateError('public failure'),
      );
      await route.submit(_payload());
      await failed;
      expect(client.submits, 0);
      expect(client.cancels, 1);
      expect(route.cleanupUncertain, isTrue);
      route.release();
      await expectLater(
        route.run('replacement', _Client()),
        throwsA(isA<NativeFailure>()),
      );
    },
  );

  test('native cancellation failure remains a custody cleanup fault', () async {
    final opened = route.run('operation', client);
    route.admit();
    final failed = expectLater(opened, throwsA(isA<NativeFailure>()));
    client.cancellation = Completer<void>();
    final cancel = route.cancelAndRelease();
    client.cancellation!.completeError(const NativeFailure('vault_storage'));
    await cancel;
    await failed;
    expect(route.cleanupUncertain, isTrue);
    expect(route.inputEnabled, isFalse);
  });

  test('late retry after cancellation cannot recreate editors', () async {
    final opened = route.run('operation', client);
    route.admit();
    client.admission.complete(_input());
    await _flush();
    final submit = route.submit(_payload());
    await route.cancelAndRelease();
    expect(await opened, isFalse);
    final retry = _input();
    client.submitted.complete(retry);
    await submit;
    expect(route.presented, isFalse);
    expect(() => retry.token.take(), throwsA(isA<CredentialFailure>()));
  });

  test(
    'late opened result cannot override cancellation waiting for cleanup',
    () async {
      final opened = route.run('operation', client);
      route.admit();
      client.admission.complete(_input());
      await _flush();
      client.cancellation = Completer<void>();
      final cancelling = route.cancel();
      client.terminal.complete(true);
      await _flush();
      var settled = false;
      unawaited(opened.then((_) => settled = true));
      await _flush();
      expect(settled, isFalse);
      client.cancellation!.complete();
      await cancelling;
      expect(await opened, isFalse);
    },
  );
}
