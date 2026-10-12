import 'package:flutter/services.dart';

abstract interface class CameraService {
  Future<bool> requestPermission();
}

class PlatformCameraService implements CameraService {
  static const channel = MethodChannel('com.chainapsis.seal/camera');

  @override
  Future<bool> requestPermission() async =>
      await channel.invokeMethod<bool>('permission') == true;
}
