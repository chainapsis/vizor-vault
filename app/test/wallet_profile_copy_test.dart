import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';
import 'package:vizor_vault/core/copy/vault_copy.dart';

void main() {
  test('Avatar labels retain their accepted literal bytes', () {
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
  });

  test('Profile copy retains the accepted screen literals', () {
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
    expect(ShellCopy.defaultProfileImage, 'Default');
    expect(
      ShellCopy.imageUnavailableTapToRetry,
      'Image unavailable. Tap for options.',
    );
    expect(ShellCopy.changingQRSetting, 'Changing QR setting');
  });

  test('R5 name counter keeps both visible and accessibility text', () {
    expect(ScreenCopy.accountNameCounter(5, 20), '5/20');
    expect(ScreenCopy.accountNameCounterSemantics(5, 20), '5 of 20 characters');
  });
}
