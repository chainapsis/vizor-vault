import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/screens/pending_unlock_screen.dart';

import 'retirement_controller_test.dart' show RetirementRig, settle;
import 'support/custody_fakes.dart';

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
    expect(rig.app.hasViewingContext, isFalse);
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
