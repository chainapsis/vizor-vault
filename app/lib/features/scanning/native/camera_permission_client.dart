import 'package:flutter/services.dart';

import '../../../core/native/privacy_event_client.dart';

abstract interface class CameraPermissionClient {
  Future<bool> requestPermission();
}

class PlatformCameraPermissionClient implements CameraPermissionClient {
  static const channel = MethodChannel('com.keplr.vizor.vault/camera');

  @override
  Future<bool> requestPermission() async {
    final events = PlatformPrivacyEventClient.instance;
    events.beginCameraPermissionRequest();
    try {
      return await channel.invokeMethod<bool>('permission') == true;
    } finally {
      events.endCameraPermissionRequest();
    }
  }
}
