import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/copy/app_copy.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/copy/controller_copy.dart';
import 'package:vizor_vault/core/copy/controller_messages.dart';
import 'package:vizor_vault/core/design/widgets/vault_toast_notice.dart';

enum _OtherCode { vaultCredentialChanged }

void main() {
  const neutral = <Enum>{
    AppMessage.closeHiddenVaultFirst,
    AppMessage.vaultCredentialChanged,
    ControllerMessageCode.connectionCleared,
    ControllerMessageCode.connectionClearedWithLocation,
    ControllerMessageCode.addressCheckClosed,
    ControllerMessageCode.requestClosed,
    ControllerMessageCode.scanStopped,
    ControllerMessageCode.responseHidden,
  };
  const errors = <Enum>{
    AppMessage.vaultCredentialChangeFailed,
    AppMessage.vaultSigningPolicyChangeFailed,
    AppMessage.securityChangeExpired,
    AppMessage.securityChangeCapture,
    AppMessage.securityChangeScreenshot,
    AppMessage.securityChangeInvalid,
    AppMessage.vaultBiometricsChangeFailed,
    AppMessage.vaultFaceIdChangeFailed,
    AppMessage.vaultTouchIdChangeFailed,
    ControllerMessageCode.experimentalSettingSaveFailed,
    ControllerMessageCode.connectionSettingsOpenFailed,
    ControllerMessageCode.applicationSettingsOpenFailed,
  };

  test(
    'approved outcomes preserve their catalog code, fixed copy and tone',
    () {
      for (final code in {...neutral, ...errors}) {
        final notice = VaultToastNotice.fromCode(code)!;
        expect(notice.code, same(code));
        expect(
          notice.tone,
          neutral.contains(code)
              ? VaultToastTone.neutral
              : VaultToastTone.error,
        );
        final expected = switch (code) {
          AppMessage value => AppCopy.message(value),
          ControllerMessageCode value => controllerMessageText(
            ControllerMessage(value),
          ),
          _ => throw StateError('Unexpected test code'),
        };
        expect(notice.text, expected);
        expect(notice.text, isNotEmpty);
        expect(isVaultToastCode(code), isTrue);
      }
      expect(
        VaultToastNotice.fromCode(AppMessage.vaultCredentialChanged)!.text,
        'Vault unlock credential changed.',
      );
      expect(
        VaultToastNotice.fromCode(ControllerMessageCode.requestClosed)!.text,
        'Request closed. Start a new scan when you are ready.',
      );
    },
  );

  test('catalog codes outside the approved set do not become toasts', () {
    for (final code in <Enum>[
      ...AppMessage.values,
      ...ControllerMessageCode.values,
    ]) {
      if (neutral.contains(code) || errors.contains(code)) continue;
      expect(VaultToastNotice.fromCode(code), isNull, reason: code.toString());
      expect(isVaultToastCode(code), isFalse, reason: code.toString());
    }
  });

  test('safety, retry, expiry and capability messages never become toasts', () {
    for (final code in <Enum>[
      AppMessage.removalCancelled,
      AppMessage.setupCompleted,
      AppMessage.walletRemoved,
      AppMessage.passphraseExpired,
      AppMessage.accountDisplayExpired,
      AppMessage.passphraseUnavailable,
      AppMessage.walletChangeFailed,
      AppMessage.walletChangeBusy,
      AppMessage.custodyCleanupUncertain,
      AppMessage.removalUnconfirmed,
      AppMessage.recoveryScreenshotExposure,
      AppMessage.recoveryScreenCaptureActive,
      ControllerMessageCode.requestCleanupUnconfirmed,
      ControllerMessageCode.unconfirmedSigningResponse,
      ControllerMessageCode.unconfirmedVotingSignature,
      ControllerMessageCode.signedResponseUnavailable,
      ControllerMessageCode.experimentalSettingUnchecked,
      ControllerMessageCode.cameraPermissionRequired,
      ControllerMessageCode.externalSaplingRecipient,
      ControllerMessageCode.addressTooLongWrongNetwork,
    ]) {
      expect(VaultToastNotice.fromCode(code), isNull, reason: code.toString());
    }
  });

  test(
    'null and another enum with a matching name cannot supply toast copy',
    () {
      expect(VaultToastNotice.fromCode(null), isNull);
      expect(isVaultToastCode(null), isFalse);
      expect(
        VaultToastNotice.fromCode(_OtherCode.vaultCredentialChanged),
        isNull,
      );
      expect(isVaultToastCode(_OtherCode.vaultCredentialChanged), isFalse);
    },
  );
}
