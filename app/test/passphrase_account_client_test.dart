import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_account_contract.dart';
import 'package:vizor_vault/features/wallet/state/passphrase_account_route_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const codec = StandardMethodCodec();
  final id = 'a'.padLeft(64, '0');
  late PassphraseAccountRouteController route;
  late PlatformPassphraseClient client;
  setUp(() {
    route = PassphraseAccountRouteController();
    client = PlatformPassphraseClient(route);
  });
  tearDown(() {
    messenger.setMockMessageHandler(credentialChannelName, null);
    route.dispose();
  });
  Map<String, Object> input(int token, String feedback) => {
    'version': 1,
    'id': id,
    'status': 'input',
    'token': Uint8List.fromList(List.filled(32, token)),
    'feedback': feedback,
  };

  test(
    'begin adopts one-use capability before the bounded reply copy is wiped',
    () async {
      messenger.setMockMessageHandler(
        credentialChannelName,
        (_) async => codec.encodeSuccessEnvelope(input(1, 'none')),
      );
      final admitted = await client.begin(id);
      expect(admitted.feedback, PassphraseAccountFeedback.none);
      final owned = admitted.token.take();
      expect(owned, everyElement(1));
      owned.fillRange(0, owned.length, 0);
      expect(() => admitted.token.take(), throwsA(isA<CredentialFailure>()));
    },
  );

  test('retry adopts new capability before reply wipe and retires submitted buffers', () async {
    ByteData? packet;
    messenger.setMockMessageHandler(credentialChannelName, (value) async {
      packet = value;
      expect(codec.decodeMethodCall(value!).method, 'passphraseAccount.submit');
      return codec.encodeSuccessEnvelope(input(2, 'mismatch'));
    });
    final a = Uint8List.fromList([65]), b = Uint8List.fromList([66]);
    final reply = await client.submit(
      id,
      CredentialToken.parse(Uint8List.fromList(List.filled(32, 1)))!,
      PassphraseAccountPayload(a, b),
    );
    expect(reply!.feedback, PassphraseAccountFeedback.mismatch);
    final owned = reply.token.take();
    expect(owned, everyElement(2));
    owned.fillRange(0, owned.length, 0);
    expect(a, everyElement(0));
    expect(b, everyElement(0));
    expect(packet!.buffer.asUint8List(), everyElement(0));
  });
}
