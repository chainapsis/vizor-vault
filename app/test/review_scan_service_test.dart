import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_service.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/review_scan_service.dart';
import 'package:vault/data/review.dart';

import 'support/independent_batch_fakes.dart';
import 'support/request_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.chainapsis.seal/native');
  const codec = StandardMethodCodec();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final id = 'ab' * 32;
  final other = 'cd' * 32;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<void> event(Object? arguments, {String method = 'privacyRevoked'}) =>
      messenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(MethodCall(method, arguments)),
        (_) {},
      );

  test('one native handler routes only exact version, purpose and operation identities', () async {
    final accounts = <String>[];
    final scans = <String>[];
    final first = PlatformAccountService().privacyRevocations.listen(
      accounts.add,
    );
    final second = PlatformReviewScanService().privacyRevocations.listen(
      scans.add,
    );
    // Constructing more services cannot replace another service's handler.
    PlatformAccountService();
    PlatformReviewScanService();
    await event({'version': 1, 'kind': 'account', 'id': id});
    await event({'version': 1, 'kind': 'reviewScan', 'id': other});
    expect(accounts, [id]);
    expect(scans, [other]);
    for (final invalid in [
      null,
      {'version': true, 'kind': 'account', 'id': id},
      {'version': 1.0, 'kind': 'account', 'id': id},
      {'version': 2, 'kind': 'account', 'id': id},
      {'version': 1, 'kind': 'unknown', 'id': id},
      {'version': 1, 'kind': 'reviewScan', 'id': '$id\n'},
      {'version': 1, 'kind': 'reviewScan', 'id': id.toUpperCase()},
      {'version': 1, 'kind': 'reviewScan', 'id': id, 'extra': true},
    ]) {
      await event(invalid);
    }
    await event({
      'version': 1,
      'kind': 'account',
      'id': other,
    }, method: 'unknown');
    expect(accounts, [id]);
    expect(scans, [other]);
    await first.cancel();
    await second.cancel();
  });

  test(
    'multiple scan uses its distinct method and requires an exact profile echo',
    () async {
      final service = PlatformReviewScanService();
      var reply = <String, Object>{
        'version': 1,
        'id': id,
        'handle': other,
        'profile': 'multiple_recipient_v1',
        'lifetime': {'kind': 'untimed'},
      };
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls++;
        expect(call.method, 'startVaultMultipleRecipientReviewScan');
        expect(call.arguments, {'version': 1, 'id': id});
        return reply;
      });
      final session = await service.start(
        id,
        ReviewScanProfile.multipleRecipientV1,
      );
      expect(session.id, id);
      expect(session.handle, other);
      expect(session.profile, ReviewScanProfile.multipleRecipientV1);
      for (final malformed in <Map<String, Object>>[
        {
          'version': 1.0,
          'id': id,
          'handle': other,
          'profile': 'multiple_recipient_v1',
          'lifetime': {'kind': 'untimed'},
        },
        {
          'version': 1,
          'id': other,
          'handle': other,
          'profile': 'multiple_recipient_v1',
          'lifetime': {'kind': 'untimed'},
        },
        {
          'version': 1,
          'id': id,
          'handle': '$other\n',
          'profile': 'multiple_recipient_v1',
          'lifetime': {'kind': 'untimed'},
        },
        {
          'version': 1,
          'id': id,
          'handle': other.toUpperCase(),
          'profile': 'multiple_recipient_v1',
          'lifetime': {'kind': 'untimed'},
        },
        {
          'version': 1,
          'id': id,
          'handle': other,
          'profile': 'unknown',
          'lifetime': {'kind': 'untimed'},
        },
        {
          'version': 1,
          'id': id,
          'handle': other,
          'profile': 'ordinary_v1',
          'lifetime': {'kind': 'untimed'},
        },
        {
          'version': 1,
          'id': id,
          'handle': other,
          'profile': 'multiple_recipient_v1',
          'lifetime': {'kind': 'untimed'},
          'account': 'forbidden',
        },
        {'version': 1, 'id': id},
      ]) {
        reply = malformed;
        await expectLater(
          service.start(id, ReviewScanProfile.multipleRecipientV1),
          throwsA(isA<NativeFailure>()),
        );
      }
      final before = calls;
      await expectLater(
        service.start('invalid'),
        throwsA(isA<NativeFailure>()),
      );
      expect(calls, before);
    },
  );

  test('independent batch uses distinct start and approval methods with only its parent binding', () async {
    final service = PlatformReviewScanService();
    final review = IndependentBatchReview.fromNative(independentBatchReview());
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'startVaultIndependentTransactionBatchReviewScan' => {
          'version': 1,
          'id': id,
          'handle': review.handle,
          'profile': IndependentBatchReview.profileName,
          'lifetime': {'kind': 'untimed'},
        },
        'approveVaultIndependentTransactionBatchReview' => {
          'version': 1,
          'id': id,
          'lifetime': {'kind': 'untimed'},
          'display': Uint8List.fromList(
            utf8.encode(jsonEncode(responseDisplayFields(review))),
          ),
        },
        _ => throw StateError('Unexpected method'),
      };
    });

    final session = await service.start(
      id,
      ReviewScanProfile.independentTransactionBatchV1,
    );
    expect(session.profile, ReviewScanProfile.independentTransactionBatchV1);
    final display = await service.approve(id, review);
    expect(display.requestId, review.batchIdHex);
    expect(calls.map((call) => call.method), [
      'startVaultIndependentTransactionBatchReviewScan',
      'approveVaultIndependentTransactionBatchReview',
    ]);
    expect(calls.last.arguments, {
      'version': 1,
      'id': id,
      'handle': review.handle,
      'profile': IndependentBatchReview.profileName,
      'batchDigest': review.batchDigest,
      'reviewHash': review.reviewHash,
    });
    display.close();
  });

  test('cancellation and hidden ACK remain separate and bypass an unresolved auth reply', () async {
    final service = PlatformReviewScanService();
    final authentication = Completer<Map<String, Object>>();
    final methods = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.arguments, {'version': 1, 'id': id});
      methods.add(call.method);
      return switch (call.method) {
        'startVaultReviewScan' => authentication.future,
        'cancelVaultReviewScan' => {'version': 1, 'status': 'revoked'},
        'acknowledgeVaultReviewScanHidden' => {
          'version': 1,
          'status': 'closed',
        },
        _ => throw StateError('Unexpected method'),
      };
    });
    final pending = service.start(id);
    await service.cancel(id);
    expect(methods, ['startVaultReviewScan', 'cancelVaultReviewScan']);
    await service.acknowledgeHidden(id);
    expect(methods.last, 'acknowledgeVaultReviewScanHidden');
    authentication.complete({
      'version': 1,
      'id': id,
      'handle': other,
      'lifetime': {'kind': 'untimed'},
    });
    expect((await pending).handle, other);
  });

  test('wrong closure phases and provider details cannot become a successful cleanup', () async {
    final service = PlatformReviewScanService();
    for (final malformed in [
      {'version': 1, 'status': 'pending'},
      {'version': 1, 'status': 'revoked'},
      {'version': 1.0, 'status': 'closed'},
      {'version': 1, 'status': 'closed', 'extra': true},
    ]) {
      messenger.setMockMethodCallHandler(channel, (_) async => malformed);
      await expectLater(
        service.acknowledgeHidden(id),
        throwsA(isA<NativeFailure>()),
      );
    }
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {'version': 1, 'status': 'closed'},
    );
    await expectLater(service.cancel(id), throwsA(isA<NativeFailure>()));
    for (final code in [
      'vault_busy',
      'vault_storage',
      'private-provider-detail',
    ]) {
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => throw PlatformException(code: code),
      );
      await expectLater(
        service.start(id),
        throwsA(
          isA<NativeFailure>().having(
            (failure) => failure.code,
            'code',
            code == 'private-provider-detail' ? 'scan_unavailable' : code,
          ),
        ),
      );
    }
  });
}
