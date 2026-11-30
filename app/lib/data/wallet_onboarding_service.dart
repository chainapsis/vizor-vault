import 'package:flutter/services.dart';

import 'native_service.dart';
import 'wallet_selection_session.dart';

enum OnboardingReminderAction { read, deferConnection, signed }

abstract interface class WalletOnboardingService {
  Future<bool> update(
    OnboardingReminderAction action, {
    required String session,
  });
}

class PlatformWalletOnboardingService implements WalletOnboardingService {
  const PlatformWalletOnboardingService();
  static const _channel = MethodChannel('com.keplr.vizor.vault/native');

  @override
  Future<bool> update(
    OnboardingReminderAction action, {
    required String session,
  }) async {
    final reply = await _channel.invokeMapMethod<String, dynamic>(
      'walletOnboardingReminder',
      {
        'version': 2,
        'session': WalletSelectionSession.parse(session),
        'action': action.index,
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
