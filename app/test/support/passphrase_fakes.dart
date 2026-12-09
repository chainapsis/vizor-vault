import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';

class PassphraseFake implements PassphraseClient {
  int generation = 1;
  WalletContextKind selected = WalletContextKind.base;
  final launches = <String>[],
      cancellations = <String>[],
      closures = <String>[];
  Future<PassphraseOutcome> Function()? onLaunch;
  Future<void> Function()? onClose;
  Future<void> Function()? onCancel;
  Future<WalletContextKind> Function()? onContext;
  @override
  Future<WalletContextIdentity> context() async {
    final kind = onContext == null ? selected : await onContext!();
    return kind == WalletContextKind.unavailable
        ? const WalletContextIdentity.unavailable()
        : WalletContextIdentity(kind, generation.toString());
  }

  @override
  Future<PassphraseOutcome> launch(String id) async {
    launches.add(id);
    if (onLaunch != null) return onLaunch!();
    generation++;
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
    generation++;
    selected = WalletContextKind.base;
  }
}
