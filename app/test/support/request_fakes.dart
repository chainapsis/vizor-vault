import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';

class RequestCamera implements CameraPermissionClient {
  int permissions = 0;
  Future<bool> Function()? onPermission;
  @override
  Future<bool> requestPermission() async {
    permissions++;
    return onPermission == null ? true : await onPermission!();
  }
}
