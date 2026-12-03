import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';
import 'package:vizor_vault/features/wallet/screens/account_avatar_picker.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

void main() {
  test('profile image identifiers admit only the shipped choices', () {
    expect(
      AccountAvatar.values
          .map(
            (avatar) => VaultSemanticIds.settingsProfileImageOption(avatar.id),
          )
          .toSet(),
      hasLength(15),
    );
    expect(
      () => VaultSemanticIds.settingsProfileImageOption('16'),
      throwsArgumentError,
    );
  });

  testWidgets('avatar decoder uses display DPR and fixed maximum dimensions', (
    t,
  ) async {
    await t.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(devicePixelRatio: 3),
          child: const AccountAvatarImage(
            avatar: AccountAvatar.profile06,
            size: 40,
          ),
        ),
      ),
    );
    final image = t.widget<Image>(find.byType(Image)).image as ResizeImage;
    expect(t.widget<Image>(find.byType(Image)).gaplessPlayback, isTrue);
    expect(image.width, 120);
    expect(image.height, 120);
    expect(
      (image.imageProvider as AssetImage).assetName,
      AccountAvatar.profile06.assetPath,
    );
    await t.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(devicePixelRatio: 8),
          child: const AccountAvatarImage(size: 200),
        ),
      ),
    );
    expect(
      (t.widget<Image>(find.byType(Image)).image as ResizeImage).width,
      512,
    );
  });
}
