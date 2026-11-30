import 'package:flutter/services.dart';

import 'privacy_events.dart';

abstract interface class CameraService {
  Future<bool> requestPermission();
}

class PlatformCameraService implements CameraService {
  static const channel = MethodChannel('com.keplr.vizor.vault/camera');

  @override
  Future<bool> requestPermission() async {
    final events = PlatformPrivacyEvents.instance;
    events.beginCameraPermissionRequest();
    try {
      return await channel.invokeMethod<bool>('permission') == true;
    } finally {
      events.endCameraPermissionRequest();
    }
  }
}
