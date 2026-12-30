import 'dart:async';

import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/session_state.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/core/wallet/wallet_display_identity.dart';
import 'package:vizor_vault/core/wallet/wallet_display_lookup_client.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';

import 'device.dart';
import 'pin.dart';

/// One temporary base wallet. The inventory profile selects the mobile PIN
/// flow. Hardware-backed storage, biometrics and recovery are not emulated.
final class DesktopVault extends PlatformVaultClient
    implements WalletDisplayLookupClient {
  DesktopVault(this.device, this.credentials, this.lock);
  final Device device;
  final DesktopCredentials credentials;
  final void Function() lock;
  final _states = StreamController<SessionState>.broadcast(sync: true);
  bool _opened = false;

  @override
  Stream<SessionState> get sessionStates => _states.stream;

  @override
  Future<VaultInventory> inventory() async {
    if (device.closed) throw const NativeFailure('inactive');
    return VaultInventory.fromNative({
      'version': 1,
      'state': 'locked',
      'profile': 'ios-keychain-device-passcode',
      'recoveryEligible': true,
    });
  }

  @override
  Future<VaultEntryResult> inspect() async {
    if (_opened || device.closed || kSignerNetwork != 'testnet') {
      throw const NativeFailure('inactive');
    }
    await credentials.request(CredentialFlow.unlock, (pin) async {
      await device.unlock(pin);
      return device.state;
    });
    await publishSelection();
    if (device.closed || _states.isClosed) {
      throw const NativeFailure('inactive');
    }
    _opened = true;
    _states.add(device.state);
    return VaultEntryOpened(await inventory());
  }

  Future<void> publishSelection() async {
    await PlatformCapabilityClient.channel.invokeMethod<void>(
      'desktopSelection',
      {'session': device.session, 'upgrade': device.upgrade},
    );
  }

  @override
  String? get latestSelection =>
      _opened && !device.closed ? device.session : null;

  @override
  Future<String> captureSelection() async =>
      latestSelection ?? (throw const NativeFailure('inactive'));

  @override
  Future<WalletDisplayIdentity> readIdentity(
    String session, {
    required String viewingGeneration,
  }) async {
    if (session != latestSelection ||
        viewingGeneration != device.state.context.generation) {
      throw const NativeFailure('inactive');
    }
    return device.identity;
  }

  @override
  Future<void> lockWallet({bool publicFramePainted = false}) async {
    await device.close();
    lock();
  }

  @override
  Future<VaultUnlockSettings> readUnlockSettings() async =>
      const VaultUnlockSettings(
        usesPassword: false,
        biometricName: 'Biometrics',
        biometricEnabled: false,
        biometricAvailable: false,
      );

  @override
  Future<VaultSigningSettings> readSigningSettings() async =>
      const VaultSigningSettings(
        usesPassword: false,
        biometricName: 'Biometrics',
        biometricEnabled: false,
        biometricAvailable: false,
        policy: VaultSigningPolicy.credential,
      );

  void dispose() => unawaited(_states.close());
}

/// Like mobile, keep the saved base profile separate from the display
/// identity derived from the wallet fingerprint. A write advances the native
/// selection, so even a second editor in this process must rebind.
final class DesktopProfile
    implements AccountProfileClient, SelectedAccountNameClient {
  const DesktopProfile(this.vault, [this.selected]);
  final DesktopVault vault;
  final String? selected;

  @override
  bool get canBindSelection => vault.latestSelection != null;
  @override
  DesktopProfile bindSelection() =>
      DesktopProfile(vault, _checkedDevice.session);
  Device get _checkedDevice {
    final current = vault.latestSelection;
    if (current == null || (selected != null && selected != current)) {
      throw const NativeFailure('inactive');
    }
    return vault.device;
  }

  @override
  Future<AccountDisplayName?> load() async {
    final name = _checkedDevice.savedName;
    return name.isEmpty ? null : AccountDisplayName.fromStoredName(name);
  }

  Future<void> _write(String name, int avatar) async {
    final device = _checkedDevice;
    await device.updateProfile(device.session, name, avatar);
    await vault.publishSelection();
  }

  @override
  Future<void> saveProfile(
    AccountDisplayName name, {
    required String avatarId,
  }) async {
    final avatar = AccountAvatar.fromId(avatarId);
    if (avatar == null) {
      throw const NativeFailure('invalid_account_display_name');
    }
    await _write(name.customLabel ?? '', avatar.index + 1);
  }

  @override
  Future<void> save(AccountDisplayName name) =>
      _write(name.customLabel ?? '', _checkedDevice.savedAvatar);

  @override
  Future<void> clear() => _write('', _checkedDevice.savedAvatar);
}

final class DesktopAvatar
    implements AccountAvatarClient, SelectedAccountAvatarClient {
  const DesktopAvatar(this.profile);
  final DesktopProfile profile;

  @override
  bool get canBindSelection => profile.canBindSelection;

  @override
  DesktopAvatar bindSelection() => DesktopAvatar(profile.bindSelection());

  @override
  Future<AccountAvatar?> load() async {
    final index = profile._checkedDevice.savedAvatar;
    return index == 0 ? null : AccountAvatar.values[index - 1];
  }

  @override
  Future<void> save(AccountAvatar avatar) =>
      profile._write(profile._checkedDevice.savedName, avatar.index + 1);
}

final class DesktopAccounts
    implements ReceiveAddressAccountClient, QuantumStorageAccountClient {
  DesktopAccounts(this.device, this.credentials);
  final Device device;
  final DesktopCredentials credentials;
  @override
  Stream<String> get privacyRevocations => const Stream.empty();

  @override
  Future<AccountDisplay> revealReceiveAddress(String id) => device.receive();

  @override
  Future<AccountDisplay> reveal(String id) => _account(id, false);

  @override
  Future<AccountDisplay> revealPostQuantumAccount(String id) =>
      _account(id, true);

  Future<AccountDisplay> _account(String id, bool keys) async {
    await device.beginAccount(includeKeys: keys);
    return credentials.request(
      CredentialFlow.account,
      device.account,
      id: id,
      discard: (display) => display.close(),
    );
  }

  @override
  Future<void> cancel(String id) => credentials.routes.revoke(id);
}
