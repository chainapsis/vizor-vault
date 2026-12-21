import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/privacy_cover_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/screens/pending_unlock_screen.dart';

import 'retirement_controller_test.dart' show RetirementRig, settle;
import 'support/custody_fakes.dart';
import 'support/credential_operation_actor.dart';

class _FrameVault extends MemoryVaultService {
  _FrameVault() : super(state: VaultState.locked, profile: 'android-strongbox');
  final frames = <bool>[];
  @override
  Future<void> lockWallet({bool publicFramePainted = false}) {
    frames.add(publicFramePainted);
    return super.lockWallet(publicFramePainted: publicFramePainted);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'cold Lock publishes its native fact before initial unknown frame release',
    () async {
      final native = CredentialOperationActor();
      final frame = Completer<bool>();
      final vault = MemoryVaultService(state: VaultState.empty, profile: null);
      final rig = RetirementRig(
        vaultService: vault,

        prepareExplicitLock: () => frame.future,
      );
      final privacy = PrivacyCoverController(native, clearInput: () {});
      privacy.addListener(() {
        final tuple = privacy.current;
        if (tuple != null) rig.app.onNativePrivacyCover(tuple);
      });
      addTearDown(() async {
        privacy.dispose();
        rig.dispose();
        await native.dispose();
      });
      native.covers.add(const PrivacyCover(1, 1, PrivacyState.unavailable));
      vault.onLock = () async {
        native.covers.add(const PrivacyCover(2, 1, PrivacyState.locked));
      };
      final pending = rig.app.refreshInventory();
      await settle();
      // A ready reply notifies the existing global tuple again. During an
      // invented cold-start frame wait it would still be the initial unknown.
      await privacy.acknowledgeFrame(privacy.current!);
      await pending;
      expect(rig.app.stage, AppStage.welcome);
      expect(rig.app.privacyLockFailure, isFalse);
      if (!frame.isCompleted) frame.complete(false);
    },
  );

  test(
    'cold-entry cleanup does not wait for an explicit user Lock frame',
    () async {
      var requestedFrames = 0;
      final rig = RetirementRig(
        prepareExplicitLock: () async {
          requestedFrames++;
          return true;
        },
      );
      addTearDown(rig.dispose);
      rig.vault.onEntry = () async => const VaultEntryCancelled();
      rig.app.onNativePrivacyCover(
        const PrivacyCover(1, 1, PrivacyState.unavailable),
      );
      await rig.app.refreshInventory();
      expect(rig.vault.walletLocks, 0);
      expect(requestedFrames, 0);
    },
  );

  test('retirement is immediate; only the fresh public frame admits optimized Lock', () async {
    final frame = Completer<bool>();
    final native = _FrameVault();
    final rig = RetirementRig(
      vaultService: native,
      prepareExplicitLock: () => frame.future,
    );
    addTearDown(rig.dispose);
    await rig.app.refreshInventory();
    native.onEntry = () async => const VaultEntryCancelled();
    final pending = rig.app.lockWallet();
    // Only the subsequent native snapshot retires context. Public controls
    // are already disabled by this in-flight command.
    expect(rig.app.hasViewingContext, isTrue);
    expect(rig.app.canManageWallet, isFalse);
    expect(rig.app.preparingExplicitLock, isTrue);
    await settle();
    expect(native.walletLocks, 0);
    frame.complete(true);
    await pending;
    expect(native.frames, [true]);
    expect(native.walletLocks, 1);
    expect(rig.app.stage, AppStage.storageBlocked);
  });

  for (final result in ['timeout', 'unsafe', 'fault', 'inactive']) {
    testWidgets(
      '$result uses immediate-cover native Lock without a frame grant',
      (tester) async {
        final frame = Completer<bool>();
        final native = _FrameVault();
        final rig = RetirementRig(
          vaultService: native,
          prepareExplicitLock: () => frame.future,
        );
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        native.onEntry = () async => const VaultEntryCancelled();
        final pending = rig.app.lockWallet();
        await tester.pump();
        expect(native.walletLocks, 0);
        if (result == 'timeout') {
          await tester.pump(const Duration(milliseconds: 99));
          expect(native.walletLocks, 0);
          await tester.pump(const Duration(milliseconds: 1));
        } else if (result == 'fault') {
          frame.completeError(StateError('synthetic public frame failure'));
        } else {
          if (result == 'inactive') {
            rig.app.onLifecycle(AppLifecycleState.inactive);
          }
          frame.complete(result != 'unsafe');
        }
        // These test fakes use asynchronous channel cleanup on the real loop.
        for (var i = 0; i < 5; i++) {
          await tester.runAsync(settle);
          await tester.pump();
        }
        await pending;
        expect(native.walletLocks, 1);
        expect(native.frames, [false]);
        if (!frame.isCompleted) frame.complete(true);
        await tester.pump();
        expect(native.walletLocks, 1, reason: 'late paint cannot replay Lock');
      },
    );
  }

  testWidgets(
    'public PIN proof follows two frame boundaries and dies on removal',
    (tester) async {
      var painted = 0;
      Widget page() => MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: PendingUnlockScreen(onPresented: () => painted++),
      );
      await tester.pumpWidget(page());
      expect(painted, 0);
      await tester.pump();
      expect(painted, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(page());
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(painted, 1);
    },
  );
}
