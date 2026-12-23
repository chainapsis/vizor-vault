import 'package:flutter/services.dart';

import '../../../core/native/native_client.dart';

/// The platform owns the fixed destination. No wallet data crosses the channel.
Future<bool> openPrivacyPolicy() async {
  try {
    return await PlatformCapabilityClient.channel.invokeMethod<bool>(
          'openPrivacyPolicy',
        ) ??
        false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}
