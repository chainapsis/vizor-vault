import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';
import 'package:vizor_vault/core/design/appearance/app_appearance_client.dart';
import 'package:vizor_vault/core/copy/vault_copy.dart';

void main() {
  test(
    'R5 avatar and appearance labels retain their accepted literal bytes',
    () {
      expect(AccountAvatar.values.map(ModelCopy.accountAvatarLabel).toList(), [
        'Profile 01',
        'Profile 02',
        'Profile 03',
        'Profile 04',
        'Profile 05',
        'Profile 06',
        'Profile 07',
        'Profile 08',
        'Profile 09',
        'Profile 10',
        'Profile 11',
        'Profile 12',
        'Profile 13',
        'Profile 14',
        'Profile 15',
      ]);
      expect(AppAppearance.values.map(ModelCopy.appAppearanceLabel).toList(), [
        'System',
        'Light',
        'Dark',
      ]);
    },
  );

  test('R5 profile and theme copy retains the accepted screen literals', () {
    expect(ScreenCopy.accountNameTitle, 'Account name');
    expect(ScreenCopy.profileImage, 'Profile image');
    expect(
      ScreenCopy.replaceUnavailableProfileMetadata,
      'Your profile image could not be loaded. Choose a new image and save, or close and try again later.',
    );
    expect(ShellCopy.profileImage, 'Profile image');
    expect(
      ScreenCopy.profileImageSaveFailed,
      'Profile image could not be saved. Try again.',
    );
    expect(
      ScreenCopy.profileImagesUnavailable,
      'Profile images are unavailable in this vault. Close this sheet to continue.',
    );
    expect(
      ScreenCopy.profileImageReadFailed,
      'Your profile image could not be loaded. Try again, or close this sheet to continue.',
    );
    expect(ScreenCopy.loadingProfileImage, 'Loading profile image');
    expect(ScreenCopy.theme, 'Theme');
    expect(ScreenCopy.savingTheme, 'Saving theme');
    expect(ShellCopy.defaultProfileImage, 'Default');
    expect(
      ShellCopy.imageUnavailableTapToRetry,
      'Image unavailable. Tap for options.',
    );
    expect(ShellCopy.appearance, 'Appearance');
    expect(ShellCopy.changingQRSetting, 'Changing QR setting');
    expect(ShellCopy.networkTransitionPlaceholder, '—');
    expect(
      AppCopy.message(AppMessage.appearanceLoadFailed),
      'Theme could not be loaded. Choose it again.',
    );
    expect(
      AppCopy.message(AppMessage.appearanceSaveFailed),
      'Theme could not be saved. Try again.',
    );
  });

  test('R5 name counter keeps both visible and accessibility text', () {
    expect(ScreenCopy.accountNameCounter(5, 48), '5/48');
    expect(ScreenCopy.accountNameCounterSemantics(5, 48), '5 of 48 characters');
  });
}
