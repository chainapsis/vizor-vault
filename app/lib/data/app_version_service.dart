import 'package:flutter/services.dart';

/// Public package metadata only; unavailable metadata never affects custody.
final class AppVersionMetadata {
  const AppVersionMetadata(this.name, this.build);
  final String name;
  final String build;
  String get label => '$name ($build)';

  static AppVersionMetadata? fromReply(Object? value) {
    if (value is! Map ||
        value.length != 3 ||
        value['version'] is! int ||
        value['version'] != 1 ||
        !value.keys.every(const {'version', 'name', 'build'}.contains)) {
      return null;
    }
    bool valid(Object? text) =>
        text is String &&
        text.isNotEmpty &&
        text.length <= 80 &&
        text.codeUnits.every((unit) => unit >= 32 && unit <= 126);
    return valid(value['name']) && valid(value['build'])
        ? AppVersionMetadata(value['name'] as String, value['build'] as String)
        : null;
  }
}

final class AppVersionService {
  static const channel = MethodChannel('com.chainapsis.seal/native');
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
