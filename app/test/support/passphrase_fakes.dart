import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';

class PassphraseFake implements PassphraseClient {
  WalletContextKind selected = WalletContextKind.base;
  final launches = <String>[],
      cancellations = <String>[],
      closures = <String>[];
  Future<PassphraseOutcome> Function()? onLaunch;
  Future<void> Function()? onClose;
  Future<void> Function()? onCancel;
  Future<WalletContextKind> Function()? onContext;
  @override
  Future<WalletContextKind> context() async =>
      onContext == null ? selected : await onContext!();
  @override
  Future<PassphraseOutcome> launch(String id) async {
    launches.add(id);
    if (onLaunch != null) return onLaunch!();
    selected = WalletContextKind.passphrase;
    return PassphraseOutcome.opened;
  }

  @override
  Future<void> cancel(String id) async {
    cancellations.add(id);
    await onCancel?.call();
  }

  @override
  Future<void> close(String id) async {
    closures.add(id);
    if (onClose != null) return onClose!();
    selected = WalletContextKind.base;
  }
}
