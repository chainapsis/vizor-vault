import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_service.dart';
import 'package:vault/data/address_service.dart';
import 'package:vault/data/custody_fault.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/native_support_diagnostic.dart';
import 'package:vault/data/phrase_service.dart';
import 'package:vault/data/review.dart';
import 'package:vault/data/review_scan_service.dart';

import 'support/request_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.chainapsis.seal/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final id = 'ab' * 32, handle = 'cd' * 32;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'address custody errors retain only admitted typed diagnostics',
    () async {
      for (final details in <Object?>[
        {
          'version': 1,
          'phase': 'signing-protected-read',
          'reason': 'item-not-found',
          'osStatus': -25300,
        },
        {'version': 1, 'phase': 'private-provider-detail', 'reason': 'missing'},
        {
          'version': 1,
          'phase': 'protected-read',
          'reason': 'missing',
          'private': 1,
        },
        null,
      ]) {
        messenger.setMockMethodCallHandler(channel, (_) async {
          throw PlatformException(
            code: 'vault_custody_missing',
            details: details,
            message: 'never-forward-provider-text',
          );
        });
        final admitted = NativeSupportDiagnostic.tryParse(details);
        await expectLater(
          PlatformAddressService().verify(id, handle),
          throwsA(
            isA<CustodyFault>()
                .having((fault) => fault.code, 'code', 'vault_custody_missing')
                .having(
                  (fault) => fault.diagnostic?.phase,
                  'phase',
                  admitted?.phase,
                )
                .having(
                  (fault) => fault.diagnostic?.osStatus,
                  'status',
                  admitted?.osStatus,
                ),
          ),
        );
      }
    },
  );

  List<Future<Object?> Function()> protectedActions() {
    final review = TransactionReview.fromNative(requestReviewFixture(handle));
    return [
      () => PlatformAccountService().reveal(id),
      () => PlatformPhraseService().launch(id),
      () => PlatformAddressService().verify(id, handle),
      () => PlatformReviewScanService().start(id),
      () => PlatformReviewScanService().approve(id, review),
    ];
  }

  test(
    'only exact protected-storage codes enter the typed custody domain',
    () async {
      for (final (code, kind) in [
        ('vault_custody_missing', CustodyFaultKind.missing),
        ('vault_custody_corrupt', CustodyFaultKind.corrupt),
      ]) {
        messenger.setMockMethodCallHandler(channel, (_) async {
          throw PlatformException(
            code: code,
            message: 'provider-private-detail',
          );
        });
        for (final action in protectedActions()) {
          await expectLater(
            action(),
            throwsA(
              isA<CustodyFault>().having((fault) => fault.kind, 'kind', kind),
            ),
          );
        }
      }
    },
  );

  test(
    'draft, operation and lookalike errors never classify a stored key fault',
    () async {
      for (final code in [
        'vault_missing',
        'vault_corrupt',
        'vault_native',
        'vault_denied',
        'vault_custody_corrupt_extra',
        'vault_custody_missing\n',
        'private-provider-code',
      ]) {
        messenger.setMockMethodCallHandler(channel, (_) async {
          throw PlatformException(
            code: code,
            message: 'provider-private-detail',
          );
        });
        for (final action in protectedActions()) {
          await expectLater(
            action(),
            throwsA(
              isA<NativeFailure>().having(
                (failure) => failure is CustodyFault,
                'custody classification',
                false,
              ),
            ),
          );
        }
      }
    },
  );
}
