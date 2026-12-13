import 'package:vizor_vault/features/settings/native/app_appearance_client.dart';

final class MemoryAppAppearance implements AppAppearanceClient {
  AppAppearance value = AppAppearance.system;
  int reads = 0;
  int writes = 0;

  @override
  Future<AppAppearance> read() async {
    reads++;
    return value;
  }

  @override
  Future<AppAppearance> write(AppAppearance requested) async {
    writes++;
    return value = requested;
  }
}
