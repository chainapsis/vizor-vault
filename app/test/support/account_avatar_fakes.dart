import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';

final class MemoryAvatarStore implements AccountAvatarClient {
  AccountAvatar? stored;
  int loads = 0, saves = 0;
  Future<AccountAvatar?> Function()? onLoad;
  Future<void> Function(AccountAvatar)? onSave;
  @override
  Future<AccountAvatar?> load() async {
    loads++;
    return onLoad == null ? stored : onLoad!();
  }

  @override
  Future<void> save(AccountAvatar avatar) async {
    saves++;
    if (onSave != null) await onSave!(avatar);
    stored = avatar;
  }
}
