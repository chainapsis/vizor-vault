import 'package:material_ui/material_ui.dart';

import '../native/account_avatar_client.dart';

/// Bundled assets decode at their actual display scale, never full source size.
class AccountAvatarImage extends StatelessWidget {
  const AccountAvatarImage({super.key, this.avatar, this.size = 40});
  final AccountAvatar? avatar;
  final double size;

  static int _decodePixels(double size, double pixelRatio) =>
      (size * pixelRatio).ceil().clamp(1, 512);

  @override
  Widget build(BuildContext context) {
    final pixels = _decodePixels(size, MediaQuery.devicePixelRatioOf(context));
    return ExcludeSemantics(
      child: ClipOval(
        child: Image.asset(
          (avatar ?? AccountAvatar.profile01).assetPath,
          width: size,
          height: size,
          fit: BoxFit.cover,
          cacheWidth: pixels,
          cacheHeight: pixels,
          gaplessPlayback: true,
        ),
      ),
    );
  }
}
