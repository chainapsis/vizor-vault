import 'package:flutter/services.dart';

/// Public package and signing-support metadata; never custody authority.
final class AppVersionMetadata {
  const AppVersionMetadata(this.name, this.build, this.supportedNetworkUpgrade);
  final String name;
  final String build;
  final String supportedNetworkUpgrade;

  static AppVersionMetadata? fromReply(Object? value) {
    if (value is! Map ||
        value.length != 4 ||
        value['version'] is! int ||
        value['version'] != 1 ||
        !value.keys.every(
          const {
            'version',
            'name',
            'build',
            'supportedNetworkUpgrade',
          }.contains,
        )) {
      return null;
    }
    bool valid(Object? text) =>
        text is String &&
        text.isNotEmpty &&
        text.length <= 80 &&
        text.codeUnits.every((unit) => unit >= 32 && unit <= 126);
    return valid(value['name']) &&
            valid(value['build']) &&
            valid(value['supportedNetworkUpgrade'])
        ? AppVersionMetadata(
            value['name'] as String,
            value['build'] as String,
            value['supportedNetworkUpgrade'] as String,
          )
        : null;
  }
}

final class AppVersionService {
  static const channel = MethodChannel('com.keplr.vizor.vault/native');
  Future<AppVersionMetadata?> read() async {
    try {
      return AppVersionMetadata.fromReply(
        await channel.invokeMethod<Object?>('appVersion'),
      );
    } catch (_) {
      return null;
    }
  }
}
