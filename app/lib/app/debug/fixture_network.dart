import 'package:flutter/services.dart';

import '../../core/copy/app_messages.dart';
import '../../core/wallet/signer_network_client.dart';
import '../../core/native/native_client.dart';
import '../../features/setup/native/recovery_client.dart';
import '../../features/wallet/native/vault_client.dart';
import '../app_controller.dart';

const _channel = MethodChannel('com.keplr.vizor.vault/fixture-network');

/// Installed only in Debug. The isolated native E2E host is the only sender.
void bindFixtureNetwork(AppController controller) {
  _channel.setMethodCallHandler((call) async {
    if (call.method == 'beginSetup') {
      return _beginSetup(controller, call.arguments);
    }
    if (call.method == 'beginWalletEntry' && call.arguments == null) {
      await controller.inspectStorage();
      if (!controller.hasViewingContext) {
        throw PlatformException(code: 'fixture_entry_not_opened');
      }
      return {'status': 'opened'};
    }
    if (call.method == 'beginRetirement' && call.arguments == null) {
      controller.openRetirement();
      if (!controller.canLaunchRetirement) {
        throw PlatformException(code: 'fixture_retirement_not_ready');
      }
      await controller.launchRetirement();
      if (controller.stage == AppStage.walletRemoved ||
          controller.inventory?.state == VaultState.empty) {
        return {'status': 'removed'};
      }
      if (controller.retirementMessage == AppMessage.removalCancelled) {
        return {'status': 'cancelled'};
      }
      throw PlatformException(code: 'fixture_retirement_unconfirmed');
    }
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

/// Fixture preparation follows the real public controller. It grants no native
/// addition authority and never selects, acknowledges or continues Lock.
Future<Map<String, String>> _beginSetup(
  AppController controller,
  Object? arguments,
) async {
  if (arguments is! Map ||
      arguments.length != 2 ||
      !arguments.keys.every(const {'mode', 'profile'}.contains)) {
    throw PlatformException(code: 'invalid_argument');
  }
  final mode = RecoveryMode.values
      .where((v) => v.name == arguments['mode'])
      .firstOrNull;
  final profile = const [
    RecoveryProfile.androidStrongBox,
    RecoveryProfile.androidTee,
  ].where((v) => v.wireId == arguments['profile']).firstOrNull;
  if (mode == null || profile == null) {
    throw PlatformException(code: 'invalid_argument');
  }
  if (controller.stage == AppStage.loading) await controller.refreshInventory();
  if (controller.stage == AppStage.welcome) {
    if (mode == RecoveryMode.create) {
      await controller.begin();
    } else {
      await controller.beginRestore();
    }
  }
  if (controller.stage == AppStage.checklist) {
    controller.continueSetupIntroduction();
    await controller.inspectProtection();
  }
  if (!controller.canAttemptRecovery ||
      controller.setupMode != mode ||
      controller.selectedProfile != profile) {
    throw PlatformException(code: 'fixture_setup_not_ready');
  }
  final launched = controller.launchRecovery(mode);
  final terminal = controller.setupFlow.result;
  if (terminal == null) {
    await launched;
    throw PlatformException(code: 'fixture_setup_not_ready');
  }
  try {
    final outcome = await terminal;
    await launched;
    if (outcome == RecoveryOutcome.capacityReached) {
      throw PlatformException(code: 'vault_wallet_full');
    }
    return {'status': outcome.name};
  } on NativeFailure catch (error) {
    await launched;
    throw PlatformException(
      code: setupFailureCodes.contains(error.code)
          ? error.code
          : 'vault_native',
    );
  }
}
