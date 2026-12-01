import 'package:flutter/services.dart';

import '../../core/wallet/signer_network_client.dart';
import '../app_controller.dart';

const _channel = MethodChannel('com.keplr.vizor.vault/fixture-network');

/// Installed only in Debug. The isolated native E2E host is the only sender.
void bindFixtureNetwork(AppController controller) {
  _channel.setMethodCallHandler((call) async {
    final target = call.arguments;
    if (call.method != 'activate' ||
        target is! int ||
        !{1, 2}.contains(target)) {
      throw MissingPluginException();
    }
    if (signerNetworkState.network != target) {
      final epoch = controller.walletPresentationEpoch;
      final session = await controller.captureNetworkEdit();
      await controller.switchNetwork(
        target == 2,
        session: session,
        presentationEpoch: epoch,
      );
    }
    if (signerNetworkState.network != target ||
        controller.busy ||
        controller.stage != AppStage.shell ||
        !controller.hasViewingContext) {
      throw PlatformException(code: 'fixture_network_not_ready');
    }
    return target;
  });
}

void unbindFixtureNetwork() => _channel.setMethodCallHandler(null);
