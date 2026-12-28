import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final names = PlatformAccountDisplayNameClient(
    expectedNetwork: PresentationNetwork.testnet,
  );
  final qr = PlatformQrPresentationClient();
  final id = 'ab' * 32;

  Matcher fails(String code) =>
      throwsA(isA<NativeFailure>().having((error) => error.code, 'code', code));

  setUp(() => WalletSelectionController.observe('0100000000000000'));
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('stored long names project 20 graphemes without a write', () async {
    final calls = <String>[];
    for (final (stored, expected) in [
      ('a' * 21, 'a' * 20),
      ('a' * 48, 'a' * 20),
      ('${'a' * 19}👨‍👩‍👧‍👦b', '${'a' * 19}👨‍👩‍👧‍👦'),
      ('${'a' * 19} b', 'a' * 19),
    ]) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return {
          'version': 2,
          'network': 1,
          'accountName': stored,
          'session': '0100000000000000',
        };
      });
      expect((await names.load())!.customLabel, expected);
      expect(
        () => AccountDisplayName.fromLocalInput(stored),
        throwsFormatException,
      );
    }
    expect(calls, everyElement('vaultPresentationRead'));
  });

  test(
    'reads the native vault name without retaining a previous alias',
    () async {
      var reply = <String, Object?>{
        'version': 2,
        'network': 1,
        'accountName': 'Main',
        'session': '0100000000000000',
      };
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls++;
        expect(call.method, 'vaultPresentationRead');
        expect(call.arguments, {'version': 2});
        return reply;
      });

      expect((await names.load())!.customLabel, 'Main');
      reply = {
        'version': 2,
        'network': 1,
        'accountName': null,
        'session': '0100000000000000',
      };
      expect(await names.load(), isNull);
      reply = {
        'version': 2,
        'network': 1,
        'accountName': 7,
        'session': '0100000000000000',
      };
      await expectLater(names.load(), fails('invalid_presentation_response'));
      expect(calls, 3);
    },
  );

  test('writes an exact custom name and clears with an empty name', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      final arguments = call.arguments! as Map<Object?, Object?>;
      final requested = arguments['name']! as String;
      return {
        'version': 2,
        'network': 1,
        'accountName': requested.isEmpty ? null : requested,
        'session': '0100000000000000',
      };
    });

    await names.save(AccountDisplayName.fromLocalInput('Main'));
    await names.clear();

    expect(calls.map((call) => call.method), [
      'vaultPresentationWrite',
      'vaultPresentationWrite',
    ]);
    expect(calls[0].arguments, {
      'version': 2,
      'session': '0100000000000000',
      'name': 'Main',
    });
    expect(calls[1].arguments, {
      'version': 2,
      'session': '0100000000000000',
      'name': '',
    });
  });

  test('one cross-platform vault-name rule maps to the name error', () async {
    final sent = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      final name =
          (call.arguments! as Map<Object?, Object?>)['name']! as String;
      sent.add(name);
      if (name == 'Bad') {
        throw PlatformException(code: 'vault_invalid_input');
      }
      return {
        'version': 2,
        'network': 1,
        'accountName': name,
        'session': '0100000000000000',
      };
    });
    // Emoji, variation selectors and Thai/Hindi marks reach the native rule
    // and round-trip unchanged on either platform.
    for (final name in [
      '\u{1F600}',
      '\u2764\uFE0F',
      '\u{1F468}\u200D\u{1F469}\u200D\u{1F467}',
      '\u0E2A\u0E27\u0E31\u0E2A\u0E14\u0E35',
      '\u0928\u092E\u0938\u094D\u0924\u0947',
    ]) {
      await names.save(AccountDisplayName.fromLocalInput(name));
    }
    await expectLater(
      names.save(AccountDisplayName.fromLocalInput('Bad')),
      fails('invalid_account_display_name'),
    );
    expect(sent, hasLength(6));
  });

  test('rejects changed write replies and invalid default writes', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (_) async {
      calls++;
      return {
        'version': 2,
        'network': 1,
        'accountName': 'Changed',
        'session': '0100000000000000',
      };
    });

    await expectLater(
      names.save(AccountDisplayName.fromLocalInput('Requested')),
      fails('invalid_presentation_response'),
    );
    await expectLater(
      names.save(AccountDisplayName.defaultAccount0),
      fails('invalid_account_display_name'),
    );
    expect(calls, 1);
  });

  test(
    'profile writes acknowledge both fields in one selection-bound call',
    () async {
      final calls = <MethodCall>[];
      final bound = names.bindSelection() as AccountProfileClient;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        expect(call.arguments, {
          'version': 2,
          'session': '0100000000000000',
          'name': 'Main',
          'avatar': '02',
        });
        return {
          'version': 2,
          'network': 1,
          'session': '0100000000000000',
          'accountName': 'Main',
          'avatar': '02',
        };
      });
      await bound.saveProfile(
        AccountDisplayName.fromLocalInput('Main'),
        avatarId: '02',
      );
      expect(calls.map((call) => call.method), ['vaultPresentationWrite']);
    },
  );

  test(
    'profile writes require an exact name and avatar acknowledgement',
    () async {
      final valid = <String, Object?>{
        'version': 2,
        'network': 1,
        'session': '0100000000000000',
        'accountName': 'Main',
        'avatar': '02',
      };
      for (final reply in [
        {...valid}..remove('avatar'),
        {...valid, 'avatar': '03'},
        {...valid, 'avatar': null},
        {...valid, 'accountName': 'Other'},
        {...valid, 'extra': true},
      ]) {
        messenger.setMockMethodCallHandler(channel, (_) async => reply);
        await expectLater(
          names.saveProfile(
            AccountDisplayName.fromLocalInput('Main'),
            avatarId: '02',
          ),
          fails('invalid_presentation_response'),
        );
      }
    },
  );

  test('profile rejects invalid picture IDs before a native write', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (_) async {
      calls++;
      return null;
    });
    for (final id in ['', '2', '00', '16', '02 ']) {
      await expectLater(
        names.saveProfile(
          AccountDisplayName.fromLocalInput('Main'),
          avatarId: id,
        ),
        fails('invalid_account_display_name'),
      );
    }
    expect(calls, 0);
  });

  test('retirement discards a late combined profile acknowledgement', () async {
    final pending = Completer<Object?>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'vaultPresentationWrite') return pending.future;
      return {
        'version': 2,
        'network': 1,
        'session': '0100000000000000',
        'accountName': 'Old',
      };
    });
    final controller = AccountDisplayNameController(names);
    addTearDown(controller.dispose);
    await controller.load();
    final edit = controller.beginEdit();
    final save = controller.saveLocalProfile(
      'Main',
      avatarId: '02',
      edit: edit,
    );
    await Future<void>.delayed(Duration.zero);
    controller.invalidate();
    pending.complete({
      'version': 2,
      'network': 1,
      'session': '0100000000000000',
      'accountName': 'Main',
      'avatar': '02',
    });
    await save;
    expect(controller.value, AccountDisplayName.defaultAccount0);
    expect(controller.busy, isFalse);
  });

  test('strict presentation replies reject keys, types and networks', () async {
    for (final reply in <Object?>[
      null,
      {},
      {
        'version': 2.0,
        'network': 1,
        'accountName': null,
        'session': '0100000000000000',
      },
      {
        'version': 2,
        'network': 2,
        'accountName': null,
        'session': '0100000000000000',
      },
      {
        'version': 2,
        'network': 1,
        'accountName': '',
        'session': '0100000000000000',
      },
      {
        'version': 2,
        'network': 1,
        'accountName': null,
        'generation': 'private',
        'session': '0100000000000000',
      },
    ]) {
      messenger.setMockMethodCallHandler(channel, (_) async => reply);
      await expectLater(names.load(), fails('invalid_presentation_response'));
    }
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {
        'version': 2,
        'network': 0,
        'accountName': null,
        'session': '0100000000000000',
      },
    );
    await expectLater(names.load(), fails('vault_network_mismatch'));
  });

  test('QR begin and end accept only exact method receipts', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return {
        'version': 1,
        'id': id,
        'status': call.method == 'beginQrPresentation' ? 'active' : 'ended',
      };
    });

    await qr.begin(id);
    await qr.end(id);
    expect(calls[0].arguments, {
      'version': 1,
      'id': id,
      'boostBrightness': true,
    });
    expect(calls[1].arguments, {'version': 1, 'id': id});

    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {'version': 1, 'id': id, 'status': 'absent'},
    );
    await qr.end(id);
    await expectLater(
      qr.begin(id, boostBrightness: false),
      fails('invalid_qr_presentation_response'),
    );
  });

  test(
    'QR rejects invalid input and malformed replies without retrying',
    () async {
      var calls = 0;
      Object? reply = {'version': 1, 'id': id, 'status': 'active'};
      messenger.setMockMethodCallHandler(channel, (_) async {
        calls++;
        return reply;
      });
      for (final invalid in ['', 'a' * 63, 'A' * 64, 'g' * 64]) {
        await expectLater(
          qr.begin(invalid, boostBrightness: false),
          fails('invalid_qr_presentation_id'),
        );
        await expectLater(qr.end(invalid), fails('invalid_qr_presentation_id'));
      }
      expect(calls, 0);

      for (final invalidReply in <Object?>[
        null,
        {'version': 1, 'id': 'cd' * 32, 'status': 'active'},
        {'version': 1, 'id': id, 'status': 'unknown'},
        {'version': 1, 'id': id, 'status': 'active', 'extra': true},
      ]) {
        reply = invalidReply;
        await expectLater(
          qr.begin(id, boostBrightness: false),
          fails('invalid_qr_presentation_response'),
        );
      }
      expect(calls, 4);
    },
  );

  test('platform failures expose only safe payload-free codes', () async {
    for (final code in ['vault_storage', 'vault_inactive', 'provider-secret']) {
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => throw PlatformException(
          code: code,
          message: 'private provider payload',
          details: {'secret': true},
        ),
      );
      await expectLater(
        names.load(),
        fails(
          {'vault_storage', 'vault_inactive'}.contains(code)
              ? code
              : 'presentation_unavailable',
        ),
      );
      await expectLater(
        qr.begin(id, boostBrightness: false),
        fails(
          {'vault_storage', 'vault_inactive'}.contains(code)
              ? code
              : 'qr_presentation_unconfirmed',
        ),
      );
    }
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => throw MissingPluginException('private plugin payload'),
    );
    await expectLater(names.load(), fails('presentation_unavailable'));
    await expectLater(qr.end(id), fails('qr_presentation_unconfirmed'));
  });
}
