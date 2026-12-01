import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';
import 'package:vizor_vault/features/scanning/widgets/qr_camera.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('camera result decoder accepts bounded typed JSON only', () {
    expect(
      decodeCameraResult(Uint8List.fromList(utf8.encode('{"ok":true}')))['ok'],
      isTrue,
    );
    for (final payload in [
      null,
      'payload',
      Uint8List(0),
      Uint8List(128 * 1024 + 1),
      Uint8List.fromList([255]),
      Uint8List.fromList(utf8.encode('[]')),
    ]) {
      expect(() => decodeCameraResult(payload), throwsFormatException);
    }
  });

  test('permission channel has no import payload', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(PlatformCameraPermissionClient.channel, (
      call,
    ) async {
      expect(call.method, 'permission');
      expect(call.arguments, isNull);
      return false;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        PlatformCameraPermissionClient.channel,
        null,
      ),
    );
    expect(await PlatformCameraPermissionClient().requestPermission(), isFalse);
  });
}
