import '../../../core/native/native_client.dart';
import '../../../core/wallet/wallet_selection_controller.dart';

enum OnboardingReminderAction {
  read(0),
  signed(2);

  const OnboardingReminderAction(this.nativeCode);
  final int nativeCode;
}

abstract interface class WalletOnboardingClient {
  Future<bool> update(
    OnboardingReminderAction action, {
    required String session,
  });
}

class PlatformWalletOnboardingClient implements WalletOnboardingClient {
  const PlatformWalletOnboardingClient();
  static const _channel = PlatformCapabilityClient.channel;

  @override
  Future<bool> update(
    OnboardingReminderAction action, {
    required String session,
  }) async {
    final reply = await _channel.invokeMapMethod<String, dynamic>(
      'walletOnboardingReminder',
      {
        'version': 2,
        'session': WalletSelectionController.parse(session),
        'action': action.nativeCode,
      },
    );
    if (reply == null ||
        reply.length != 2 ||
        reply['version'] is! int ||
        reply['version'] != 2 ||
        reply['pending'] is! bool) {
      throw const NativeFailure('invalid_wallet_onboarding_reply');
    }
    return reply['pending'] as bool;
  }
}
