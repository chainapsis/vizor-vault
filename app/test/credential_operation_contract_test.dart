import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';

void main() {
  final fixture = jsonDecode(
    File('../fixtures/app/credential_operation_v1.json').readAsStringSync(),
  ) as Map;
  Map wire(Map value) => Map.of(value)
    ..update(
      'token',
      (bytes) => Uint8List.fromList((bytes as List).cast<int>()),
      ifAbsent: () => null,
    );
  // Do not add a token field to terminal envelopes.
  Map step(Map value) => value.containsKey('token') ? wire(value) : value;
  test(
    'canonical native step fixtures parse and rejection fixtures fail closed',
    () {
      for (final value in fixture['validSteps'] as List) {
        final parsed = CredentialStep.parse(step(value as Map));
        expect(parsed, isNotNull, reason: '${value['next']}');
        if (parsed is NeedCredential) parsed.token.dispose();
      }
      for (final value in fixture['invalidSteps'] as List) {
        expect(CredentialStep.parse(step(value as Map)), isNull);
      }
      expect(
        CredentialStep.parse((fixture['validSteps'] as List).first),
        isNull,
        reason: 'ordinary JSON lists are not byte-array transport',
      );
    },
  );
  test('tokens own a copy, are consumed once and never print their bytes', () {
    final bytes = Uint8List.fromList(List.filled(32, 7));
    final token = CredentialToken.parse(bytes)!;
    final owned = token.take();
    owned.fillRange(0, owned.length, 0);
    expect(bytes, everyElement(7));
    expect(() => token.take(), throwsA(isA<CredentialFailure>()));
    expect(token.toString(), 'CredentialToken');
  });
  test('privacy identities and responses are closed and independent of Rust sessions', () {
    final cover = PrivacyCover.parse(fixture['privacyCover'])!;
    expect(
      PrivacyCover.parse({
        ...cover.fields,
        'selectionEpoch': '0200000000000000',
      }),
      isNull,
    );
    expect(PrivacyCover.parse({...cover.fields, 'coverEpoch': true}), isNull);
    expect(PrivacyCover.parse({...cover.fields, 'state': 'home'}), isNull);
    expect(PrivacyCover.parse({...cover.fields, 'extra': 1}), isNull);
    for (final value in fixture['privacyResults'] as List) {
      expect(PrivacyReadyResult.parse(value), isNotNull);
    }
    expect(
      PrivacyReadyResult.parse({
        'version': 1,
        'status': 'released',
        'extra': 1,
      }),
      isNull,
    );
    expect(
      OperationRevoked.parse({
        ...fixture['operationRevoked'] as Map,
        'reason': 'user',
      })?.reason,
      CredentialRevocationReason.user,
    );
    expect(OperationRevoked.parse(fixture['operationRevoked']), isNotNull);
    expect(
      OperationRevoked.parse({
        ...fixture['operationRevoked'] as Map,
        'reason': 'screenshot',
      })?.reason,
      CredentialRevocationReason.screenshot,
    );
    expect(
      OperationRevoked.parse({
        ...fixture['operationRevoked'] as Map,
        'reason': 'present',
      }),
      isNull,
    );
  });
}
