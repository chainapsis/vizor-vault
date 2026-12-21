import 'package:vizor_vault/core/copy/app_messages.dart';

import 'support/credential_terminal_fixture.dart';
import 'support/credential_operation_actor.dart';

import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/retirement_client.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/features/setup/screens/welcome_screen.dart';

import 'support/vault_semantic_finders.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/account_avatar_fakes.dart';

import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';

void main() {
  WalletSelectionController.observe('0100000000000000');
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  late int network, epoch;
  late List<MethodCall> calls;
  Future<Object?> Function(MethodCall)? switchReply;

  setUp(() async {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    network = 1;
    epoch = signerNetworkState.epoch + 1;
    calls = [];
    switchReply = null;
    mockCredentialMethods(binding.defaultBinaryMessenger, channel, (
      call,
    ) async {
      calls.add(call);
      if (call.method == 'networkState') {
        return {'version': 1, 'network': network, 'epoch': epoch};
      }
      if (call.method == 'walletSelectionSession') {
        return {'version': 1, 'session': '0100000000000000'};
      }
      if (call.method == 'networkSwitch') {
        if (switchReply != null) return switchReply!(call);
        network = (call.arguments as Map)['target'] as int;
        return {'version': 1, 'network': network, 'epoch': ++epoch};
      }
      throw MissingPluginException();
    });
    await verifyNativeSignerNetwork();
    calls.clear();
  });
  tearDown(
    () =>
        binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null),
  );

  AppController controller(
    MemoryVaultService vault, {
    RetirementClient? retirement,
  }) {
    final signer = VaultController(CustodyObservationNative());
    final result = AppController(
      signer,
      vaultService: vault,

      credentialOperations: const TerminalCredentialRunner(),
      retirementService: retirement,
      passphraseService: PassphraseFake(),
    );
    addTearDown(result.dispose);
    addTearDown(signer.dispose);
    return result;
  }

  test(
    'native state requires an exact supported network and positive epoch',
    () {
      for (final invalid in [
        null,
        1,
        {'version': 1, 'network': 0, 'epoch': 1},
        {'version': 1, 'network': 1, 'epoch': 0},
        {'version': 1, 'network': 1, 'epoch': 1.0},
        {'version': 1, 'network': 1, 'epoch': 1, 'extra': true},
      ]) {
        expect(
          () => RuntimeNetworkState.parse(invalid),
          throwsA(isA<NativeFailure>()),
        );
      }
    },
  );

  test('empty wallet cannot switch networks or begin a second setup', () async {
    final vault = MemoryVaultService();
    final app = controller(vault);
    await app.refreshInventory();
    app.selectSection(AppSection.settings);
    expect(app.canSwitchNetwork, isFalse);
    await app.switchNetwork(true);
    expect(app.stage, AppStage.welcome);
    expect(kSignerNetwork, 'mainnet');
    expect(vault.authenticatedInspections, 0);
    expect(calls, isEmpty);
  });

  for (final code in ['vault_inactive', 'vault_busy']) {
    test(
      'post-commit $code retries inventory without repeating authorization',
      () async {
        final vault = MemoryVaultService(
          state: VaultState.locked,
          profile: 'ios-keychain-device-passcode',
        );
        final app = controller(vault);
        await app.refreshInventory();
        app.selectSection(AppSection.settings);
        app.walletSecurityMessage = AppMessage.passphraseUnavailable;
        final before = app.inventory!;
        var observations = 0;
        vault.onInventory = () async {
          if (++observations == 1) {
            if (code == 'vault_inactive') {
              app.onLifecycle(AppLifecycleState.inactive);
              Future<void>.delayed(
                Duration.zero,
                () => app.onLifecycle(AppLifecycleState.resumed),
              );
            }
            throw NativeFailure(code);
          }
          expect(app.isActive, isTrue);
          return before;
        };
        await app.switchNetwork(true);
        expect(observations, 2);
        expect(calls.where((c) => c.method == 'networkSwitch'), hasLength(1));
        expect(app.stage, AppStage.shell);
        expect(app.networkSwitchFailed, isFalse);
        expect(app.walletSecurityMessage, isNull);
      },
    );
  }

  test('successful target preserves Settings', () async {
    final vault = MemoryVaultService(
      state: VaultState.locked,
      profile: 'ios-keychain-device-passcode',
    );
    final app = controller(vault);
    await app.refreshInventory();
    app.selectSection(AppSection.settings);
    await app.switchNetwork(true);
    expect(app.stage, AppStage.shell);
    expect(app.section, AppSection.settings);
    expect(app.hasLockedVault, isTrue);
    expect(kSignerNetwork, 'testnet');
    await app.switchNetwork(false);
    expect(app.stage, AppStage.shell);
    expect(app.section, AppSection.settings);
    expect(app.hasLockedVault, isTrue);
    expect(kSignerNetwork, 'mainnet');
  });

  test('cancelled target preserves Settings and inventory', () async {
    final vault = MemoryVaultService(
      state: VaultState.locked,
      profile: 'ios-keychain-device-passcode',
    );
    final app = controller(vault);
    await app.refreshInventory();
    app.selectSection(AppSection.settings);
    final original = app.inventory;
    switchReply = (_) => throw PlatformException(code: 'vault_cancelled');
    await app.switchNetwork(true);
    expect(app.stage, AppStage.shell);
    expect(app.section, AppSection.settings);
    expect(identical(app.inventory, original), isTrue);
    expect(app.hasLockedVault, isTrue);
    expect(kSignerNetwork, 'mainnet');
    expect(app.networkSwitchFailed, isFalse);
  });

  for (final method in CredentialMethod.values) {
    for (final cancel in [false, true]) {
      test('Testnet waits for $method authorization; cancel=$cancel', () async {
        final actor = CredentialOperationActor();
        late AppController app;
        final credentials = CredentialRouteController(
          actor,
          initiallyActive: true,
          contextFor: (flow) => app.credentialContext(flow),
        );
        final signer = VaultController(CustodyObservationNative());
        final vault = MemoryVaultService(
          state: VaultState.locked,
          profile: 'ios-keychain-device-passcode',
        );
        app = AppController(
          signer,
          vaultService: vault,

          passphraseService: PassphraseFake(sessions: vault.sessions),
          credentialOperations: credentials,
        );
        addTearDown(() async {
          credentials.dispose();
          app.dispose();
          signer.dispose();
          await actor.dispose();
        });
        var authorizations = 0;
        actor.onSubmit = (operation, _) async {
          authorizations++;
          network = 2;
          return CredentialDone(
            operation,
            CredentialResult(CredentialOutcome.completed, null, false, {
              'version': 1,
              'network': network,
              'epoch': ++epoch,
            }),
          );
        };
        binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
          call,
        ) async {
          if (call.method == 'networkState') {
            return {'version': 1, 'network': network, 'epoch': epoch};
          }
          if (call.method == 'networkSwitch') {
            final fields = call.arguments as Map;
            if (fields['target'] == 1) {
              network = 1;
              return terminalCredentialReply(call, {
                'version': 1,
                'network': 1,
                'epoch': ++epoch,
              });
            }
            return {
              'version': 1,
              'operation': fields['operation'],
              'next': 'needCredential',
              'method': method.name,
              'purpose': 'authorize',
              'feedback': 'none',
              'remainingDelayMs': 0,
              'token': Uint8List.fromList(List.filled(32, 7)),
            };
          }
          throw MissingPluginException();
        });
        await app.refreshInventory();
        app.selectSection(AppSection.settings);
        final original = app.inventory;
        final pending = app.switchNetwork(true);
        for (var i = 0; i < 10 && credentials.frame == null; i++) {
          await Future<void>.delayed(Duration.zero);
        }
        expect(credentials.frame?.flow, CredentialFlow.networkSwitch);
        expect(credentials.frame?.method, method);
        expect(credentials.frame?.purpose, CredentialPurpose.authorize);
        expect(kSignerNetwork, 'mainnet');
        expect(app.networkBusy, isTrue);
        expect(authorizations, 0);
        if (cancel) {
          await credentials.perform(CredentialAction.cancel);
        } else {
          // Public synthetic credential fixture; no value is retained or logged.
          await credentials.submit(
            method == CredentialMethod.pin
                ? SecretPayload.pin(Uint8List.fromList('123456'.codeUnits))
                : SecretPayload.password(
                    Uint8List.fromList('Public9!'.codeUnits),
                  ),
          );
        }
        await pending;
        expect(app.section, AppSection.settings);
        expect(app.networkBusy, isFalse);
        expect(app.networkSwitchFailed, isFalse);
        expect(kSignerNetwork, cancel ? 'mainnet' : 'testnet');
        if (cancel) {
          expect(identical(app.inventory, original), isTrue);
          expect(authorizations, 0);
        } else {
          expect(authorizations, 1);
          await app.switchNetwork(false);
          expect(kSignerNetwork, 'mainnet');
          expect(credentials.frame, isNull);
          expect(
            authorizations,
            1,
            reason: 'Returning to Mainnet needs no credential',
          );
        }
      });
    }
  }

  test('cancelled biometric switch refreshes the same profile after foreground return', () async {
    final signer = VaultController(CustodyObservationNative());
    final avatars = MemoryAvatarStore()..stored = AccountAvatar.profile06;
    final app = AppController(
      signer,
      vaultService: MemoryVaultService(
        state: VaultState.locked,
        profile: 'ios-keychain-device-passcode',
      ),
      passphraseService: PassphraseFake(),
      credentialOperations: const TerminalCredentialRunner(),
      accountAvatarStore: avatars,
    );
    addTearDown(() {
      app.dispose();
      signer.dispose();
    });
    await app.refreshInventory();
    expect(app.accountAvatar, AccountAvatar.profile06);
    switchReply = (_) async {
      app.onLifecycle(AppLifecycleState.inactive);
      throw PlatformException(code: 'vault_cancelled');
    };
    final pending = app.switchNetwork(true);
    for (var turn = 0; turn < 20; turn++) {
      await Future<void>.delayed(Duration.zero);
    }
    app.onLifecycle(AppLifecycleState.resumed);
    await pending;
    await Future<void>.delayed(Duration.zero);
    expect(kSignerNetwork, 'mainnet');
    expect(app.networkSwitchFailed, isFalse);
    expect(app.accountAvatar, AccountAvatar.profile06);
    expect(avatars.stored, AccountAvatar.profile06);
    expect(avatars.saves, 0);
  });

  test(
    'busy preserves selection but a shared custody fault blocks the wallet',
    () async {
      final app = controller(
        MemoryVaultService(
          state: VaultState.locked,
          profile: 'ios-keychain-device-passcode',
        ),
      );
      await app.refreshInventory();
      app.selectSection(AppSection.settings);
      for (final code in ['vault_busy', 'vault_custody_corrupt']) {
        switchReply = (_) => throw PlatformException(
          code: code,
          details: {
            'version': 1,
            'phase': 'protected-attributes',
            'reason': 'IOS-A03',
          },
        );
        await app.switchNetwork(true);
        expect(kSignerNetwork, 'mainnet');
        if (code == 'vault_custody_corrupt') {
          expect(app.stage, AppStage.storageBlocked);
          expect(app.hasLockedVault, isFalse);
          expect(app.custodyFault?.diagnostic?.reason, 'IOS-A03');
        } else {
          expect(app.stage, AppStage.shell);
          expect(app.section, AppSection.settings);
          expect(app.hasLockedVault, isTrue);
        }
      }
    },
  );

  test('a non-blocking failure preserves Settings', () async {
    final vault = MemoryVaultService(
      state: VaultState.locked,
      profile: 'ios-keychain-device-passcode',
    );
    final app = controller(vault);
    await app.refreshInventory();
    app.selectSection(AppSection.settings);
    switchReply = (_) => throw PlatformException(code: 'vault_unavailable');
    await app.switchNetwork(true);
    expect(kSignerNetwork, 'mainnet');
    expect(app.stage, AppStage.shell);
    expect(app.section, AppSection.settings);
    expect(app.hasLockedVault, isTrue);
  });

  test('an empty target still leaves the shell for Welcome', () async {
    final vault = MemoryVaultService(
      state: VaultState.locked,
      profile: 'ios-keychain-device-passcode',
    );
    final app = controller(vault);
    await app.refreshInventory();
    app.selectSection(AppSection.settings);
    switchReply = (_) async {
      network = 2;
      vault.state = VaultState.empty;
      vault.profile = null;
      vault.recoveryEligible = false;
      return {'version': 1, 'network': network, 'epoch': ++epoch};
    };
    await app.switchNetwork(true);
    expect(kSignerNetwork, 'testnet');
    expect(app.stage, AppStage.welcome);
    expect(app.hasLockedVault, isFalse);
  });

  test('an unverifiable activation reply blocks the wallet until native state is checked', () async {
    final app = controller(
      MemoryVaultService(
        state: VaultState.locked,
        profile: 'ios-keychain-device-passcode',
      ),
    );
    await app.refreshInventory();
    switchReply = (_) async => {'version': 1, 'network': 2};
    await app.switchNetwork(true);
    expect(app.stage, AppStage.storageBlocked);
    expect(app.hasLockedVault, isFalse);
    expect(app.canViewRecoveryWords, isFalse);
  });

  test(
    'a real selected-target inventory failure is fail closed after commit',
    () async {
      final vault = MemoryVaultService(
        state: VaultState.locked,
        profile: 'ios-keychain-device-passcode',
      );
      final app = controller(vault);
      await app.refreshInventory();
      vault.onInventory = () => throw const NativeFailure('vault_storage');
      await app.switchNetwork(true);
      expect(kSignerNetwork, 'testnet');
      expect(app.stage, AppStage.storageBlocked);
      expect(app.hasLockedVault, isFalse);
    },
  );

  for (final retired in [false, true]) {
    test(
      'confirmed last removal refreshes Mainnet before ${retired ? "Welcome" : "close"}',
      () async {
        final vault = MemoryVaultService(
          state: VaultState.locked,
          profile: 'ios-keychain-device-passcode',
        );
        final retirement = RecordingRetirementService();
        final app = controller(vault, retirement: retirement);
        await app.refreshInventory();
        await app.switchNetwork(true);
        expect(kSignerNetwork, 'testnet');
        vault.onVerifyNetwork = verifyNativeSignerNetwork;
        vault.onInventory = () async {
          expect(kSignerNetwork, 'mainnet');
          expect(signerNetworkState.epoch, epoch);
          return VaultInventory.fromNative({
            'version': 1,
            'state': 'empty',
            'recoveryEligible': false,
          });
        };
        final reads = vault.inspections;
        retirement.onLaunch = (_) async {
          if (retired) vault.sessions.retire(1);
          vault.state = VaultState.empty;
          vault.profile = null;
          vault.recoveryEligible = false;
          network = 1;
          epoch++;
          return RetirementStatus.removed;
        };
        app.openRetirement();
        await app.launchRetirement();
        expect(app.stage, retired ? AppStage.welcome : AppStage.walletRemoved);
        expect(vault.inspections, reads + (retired ? 1 : 0));
        expect(kSignerNetwork, 'mainnet');
        expect(signerNetworkState.epoch, epoch);
        expect(app.canSwitchNetwork, isFalse);
        expect(
          calls.where((call) => call.method == 'networkState'),
          hasLength(1),
        );
      },
    );
  }

  test('failed network refresh keeps the removal receipt for retry', () async {
    final vault = MemoryVaultService(
      state: VaultState.locked,
      profile: 'ios-keychain-device-passcode',
    );
    final retirement = RecordingRetirementService();
    final app = controller(vault, retirement: retirement);
    await app.refreshInventory();
    await app.switchNetwork(true);
    final reads = vault.inspections;
    retirement.onLaunch = (_) async {
      network = 1;
      epoch++;
      return RetirementStatus.removed;
    };
    vault.onVerifyNetwork = () =>
        throw const NativeFailure('vault_network_mismatch');
    app.openRetirement();
    await app.launchRetirement();
    expect(app.stage, AppStage.retirement);
    expect(app.canSwitchNetwork, isFalse);
    vault.onVerifyNetwork = verifyNativeSignerNetwork;
    await app.checkRetirementAgain();
    expect(app.stage, AppStage.walletRemoved);
    expect(kSignerNetwork, 'mainnet');
    expect(signerNetworkState.epoch, epoch);
    expect(vault.inspections, reads);
  });

  test(
    'removal with remaining wallets keeps the verified Testnet selection',
    () async {
      final vault = MemoryVaultService(
        state: VaultState.locked,
        profile: 'ios-keychain-device-passcode',
      );
      final retirement = RecordingRetirementService();
      final app = controller(vault, retirement: retirement);
      await app.refreshInventory();
      await app.switchNetwork(true);
      vault.onVerifyNetwork = verifyNativeSignerNetwork;
      final reads = vault.inspections;
      retirement.onLaunch = (_) async => RetirementStatus.removed;
      app.openRetirement();
      await app.launchRetirement();
      expect(app.stage, AppStage.walletRemoved);
      expect(vault.inspections, reads);
      expect(kSignerNetwork, 'testnet');
      expect(signerNetworkState.epoch, epoch);
      expect(
        calls.where((call) => call.method == 'networkState'),
        hasLength(1),
      );
    },
  );

  test(
    'cancelled removal preserves Testnet and never reads a reset selection',
    () async {
      final vault = MemoryVaultService(
        state: VaultState.locked,
        profile: 'ios-keychain-device-passcode',
      );
      final retirement = RecordingRetirementService();
      final app = controller(vault, retirement: retirement);
      await app.refreshInventory();
      await app.switchNetwork(true);
      vault.onVerifyNetwork = verifyNativeSignerNetwork;
      app.openRetirement();
      await app.launchRetirement();
      expect(kSignerNetwork, 'testnet');
      expect(calls.where((call) => call.method == 'networkState'), isEmpty);
    },
  );

  testWidgets('empty Welcome has no Settings route', (tester) async {
    final app = controller(MemoryVaultService());
    await app.refreshInventory();
    app.selectSection(AppSection.settings);
    await tester.pumpWidget(MaterialApp(home: ProductShell(controller: app)));
    await tester.pumpAndSettle();
    expect(app.stage, AppStage.welcome);
    expect(find.byType(WelcomeScreen), findsOneWidget);
    expect(find.byType(SettingsScreen), findsNothing);
    expect(
      find.bySemanticsIdentifier(VaultSemanticIds.settingsEntry),
      findsNothing,
    );
    expect(vaultControl(VaultSemanticIds.setupCreate), findsOneWidget);
    expect(vaultControl(VaultSemanticIds.setupRestore), findsOneWidget);
  });
}
