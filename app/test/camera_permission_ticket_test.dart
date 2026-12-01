import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';
import 'package:vizor_vault/core/native/privacy_event_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final events = PlatformPrivacyEventClient.instance;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const codec = StandardMethodCodec();
  Future<bool> arm([Object? args = const {'version': 1}]) async {
    Object? response;
    await messenger.handlePlatformMessage(
      'com.keplr.vizor.vault/native',
      codec.encodeMethodCall(MethodCall('cameraPermissionTicketArmed', args)),
      (data) => response = codec.decodeEnvelope(data!),
    );
    return (response! as Map)['accepted'] == true;
  }

  tearDown(() {
    events.endCameraPermissionRequest();
    messenger.setMockMethodCallHandler(
      PlatformCameraPermissionClient.channel,
      null,
    );
  });
  test(
    'permission phase alone or an unsolicited event cannot preserve a wallet',
    () async {
      expect(events.hasCameraPermissionTicket, isFalse);
      expect(await arm(), isFalse);
      expect(events.hasCameraPermissionTicket, isFalse);
    },
  );
  test(
    'already allowed camera never creates a presentation exception',
    () async {
      messenger.setMockMethodCallHandler(
        PlatformCameraPermissionClient.channel,
        (_) async {
          expect(events.hasCameraPermissionTicket, isFalse);
          return true;
        },
      );
      expect(
        await PlatformCameraPermissionClient().requestPermission(),
        isTrue,
      );
      expect(events.hasCameraPermissionTicket, isFalse);
    },
  );
  test(
    'only exact native armed event covers its outstanding permission call',
    () async {
      final finish = Completer<bool>();
      messenger.setMockMethodCallHandler(
        PlatformCameraPermissionClient.channel,
        (_) => finish.future,
      );
      final pending = PlatformCameraPermissionClient().requestPermission();
      await Future<void>.delayed(Duration.zero);
      expect(await arm({'version': 1, 'extra': true}), isFalse);
      expect(await arm(), isTrue);
      expect(events.hasCameraPermissionTicket, isTrue);
      expect(await arm(), isFalse);
      finish.complete(true);
      await pending;
      expect(events.hasCameraPermissionTicket, isFalse);
    },
  );
}
