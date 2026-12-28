import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/app_privacy_host.dart';
import 'package:vizor_vault/app/privacy_cover_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_entry_public_screen.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/credential_operation_actor.dart';
import 'support/design_capture.dart';

class RetryHarness {
  final rig = RetirementRig();
  final native = CredentialOperationActor();
  late final privacy = PrivacyCoverController(native, clearInput: () {});
  void forward() {
    final cover = privacy.current;
    if (cover != null) rig.app.onNativePrivacyCover(cover);
  }

  Future<void> start(WidgetTester tester) async {
    privacy.addListener(forward);
    await rig.app.refreshInventory();
    native.covers.add(const PrivacyCover(5, 1, PrivacyState.open));
    rig.vault.onLock = () async =>
        throw const NativeFailure('wallet_lock_unconfirmed');
    await rig.app.lockWallet();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: ListenableBuilder(
          listenable: rig.app,
          builder: (context, _) => AppPrivacyHost(
            privacy: privacy,
            lockFailure: rig.app.privacyLockFailure,
            retrying: rig.app.failureRetryChecking,
            retryFailed: rig.app.failureRetryFailed,
            onRetry: rig.app.canRetryFailure ? rig.app.retryFailure : null,
            child: ProductShell(controller: rig.app),
          ),
        ),
      ),
    );
    await turns(tester);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    privacy.removeListener(forward);
    privacy.dispose();
    await native.dispose();
    await rig.dispose();
  }
}

Future<void> turns(WidgetTester tester) async {
  for (var i = 0; i < 16; i++) {
    await tester.pump();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  test(
    'a later retry failure cannot reuse a prior cancelled entry classification',
    () async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      rig.app.onNativePrivacyCover(const PrivacyCover(5, 1, PrivacyState.open));
      rig.vault.onLock = () async =>
          throw const NativeFailure('wallet_lock_unconfirmed');
      await rig.app.lockWallet();
      rig.vault.onLock = null;
      rig.vault.onEntry = () async => const VaultEntryCancelled();
      await rig.app.retryFailure();
      expect(rig.app.failureRetryFailed, isFalse);
      rig.walletSelections.locking(failed: true);
      rig.app.onNativePrivacyCover(
        const PrivacyCover(6, 2, PrivacyState.unavailable),
      );
      expect(rig.app.canRetryFailure, isTrue);
      rig.vault.onVerifyNetwork = () async =>
          throw const NativeFailure('vault_unavailable');
      await rig.app.retryFailure();
      expect(
        rig.app.failureRetryFailed,
        isTrue,
        reason: 'A cancellation from the prior check cannot classify this failed check.',
      );
    },
  );
  testWidgets(
    'retry is visible above released privacy; Lock ACK then fresh entry decide success',
    (tester) async {
      final h = RetryHarness();
      addTearDown(() => h.close(tester));
      await h.start(tester);
      expect(h.privacy.covered, isFalse);
      expect(find.text(ScreenCopy.tryAgain), findsOneWidget);
      final lock = Completer<void>();
      final entry = Completer<VaultEntryResult>();
      final selected = h.rig.app.inventory!;
      h.rig.vault.onLock = () => lock.future;
      h.rig.vault.onEntry = () => entry.future;
      await tester.tap(find.text(ScreenCopy.tryAgain));
      await turns(tester);
      await h.rig.app.retryFailure();
      expect(h.rig.vault.walletLocks, 2);
      expect(h.rig.vault.authenticatedInspections, 1);
      expect(h.rig.app.hasViewingContext, isFalse);
      expect(find.text(ScreenCopy.checkingAgain), findsOneWidget);
      expect(
        tester.widget<VaultButton>(find.byType(VaultButton).first).onPressed,
        isNull,
      );
      expect(find.byType(EditableText), findsNothing);
      // A separate event/Ready is not the pending operation's ACK.
      h.native.covers.add(const PrivacyCover(6, 2, PrivacyState.locked));
      await turns(tester);
      expect(h.privacy.covered, isFalse);
      expect(find.text(ScreenCopy.checkingAgain), findsOneWidget);
      expect(h.rig.vault.authenticatedInspections, 1);
      lock.complete();
      await turns(tester);
      expect(h.rig.vault.authenticatedInspections, 2);
      expect(h.rig.app.hasViewingContext, isFalse);
      expect(h.rig.app.failureRetryChecking, isFalse);
      entry.complete(VaultEntryOpened(selected));
      await turns(tester);
      expect(h.rig.app.stage, AppStage.shell);
      expect(h.rig.app.hasViewingContext, isTrue);
      expect(find.byType(WalletEntryPublicScreen), findsNothing);
      expect(h.rig.app.failureRetryFailed, isFalse);
    },
  );
  testWidgets(
    'a second Lock failure removes retry and keeps opaque restart guidance',
    (tester) async {
      final h = RetryHarness();
      addTearDown(() => h.close(tester));
      await h.start(tester);
      await tester.tap(find.text(ScreenCopy.tryAgain));
      await turns(tester);
      expect(h.rig.vault.walletLocks, 2);
      expect(h.rig.vault.authenticatedInspections, 1);
      expect(find.text(ScreenCopy.reopenApp), findsOneWidget);
      expect(find.text(ScreenCopy.closeCheckStillFailed), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(WalletEntryPublicScreen),
          matching: find.byType(VaultButton),
        ),
        findsNothing,
      );
      h.native.covers.add(const PrivacyCover(7, 3, PrivacyState.locked));
      await turns(tester);
      await h.rig.app.retryFailure();
      expect(h.rig.vault.walletLocks, 2);
      expect(h.rig.app.hasViewingContext, isFalse);
      expect(find.byType(EditableText), findsNothing);
      expect(find.text(ScreenCopy.reopenApp), findsOneWidget);
    },
  );
  testWidgets(
    'a persistent entry fault after confirmed Lock keeps restart guidance',
    (tester) async {
      final h = RetryHarness();
      addTearDown(() => h.close(tester));
      await h.start(tester);
      h.rig.vault.onLock = null;
      h.rig.vault.onEntry = () async =>
          throw const NativeFailure('vault_unavailable');
      await tester.tap(find.text(ScreenCopy.tryAgain));
      await turns(tester);
      expect(h.rig.vault.walletLocks, 2);
      expect(h.rig.vault.authenticatedInspections, 2);
      expect(h.rig.app.failureRetryFailed, isTrue);
      expect(find.text(ScreenCopy.reopenApp), findsOneWidget);
      expect(h.rig.app.hasViewingContext, isFalse);
    },
  );
  testWidgets('cancelled fresh entry follows the existing normal entry path', (
    tester,
  ) async {
    final h = RetryHarness();
    addTearDown(() => h.close(tester));
    await h.start(tester);
    h.rig.vault.onLock = null;
    h.rig.vault.onEntry = () async => const VaultEntryCancelled();
    await tester.tap(find.text(ScreenCopy.tryAgain));
    await turns(tester);
    expect(h.rig.app.failureRetryFailed, isFalse);
    expect(h.rig.app.privacyLockFailure, isFalse);
    expect(find.byType(WalletEntryPublicScreen), findsNothing);
    expect(h.rig.app.hasViewingContext, isFalse);
  });
  testWidgets(
    'public failure alone admits focus and taps while the private underlay stays fenced',
    (tester) async {
      final native = CredentialOperationActor();
      final privacy = PrivacyCoverController(native, clearInput: () {});
      final checking = ValueNotifier(false);
      final input = TextEditingController(text: 'PUBLIC_UNDERLAY_CANARY');
      final semantics = tester.ensureSemantics();
      var publicTaps = 0, privateTaps = 0;
      try {
        native.covers.add(const PrivacyCover(5, 1, PrivacyState.locked));
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: ValueListenableBuilder<bool>(
              valueListenable: checking,
              builder: (_, busy, _) => AppPrivacyHost(
                privacy: privacy,
                lockFailure: true,
                retrying: busy,
                onRetry: () {
                  publicTaps++;
                  checking.value = true;
                },
                child: Scaffold(
                  body: Column(
                    children: [
                      TextField(controller: input),
                      TextButton(
                        onPressed: () => privateTaps++,
                        child: const Text('Private action'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await turns(tester);
        expect(privacy.covered, isFalse);
        expect(find.bySemanticsLabel('Private action'), findsNothing);
        expect(find.bySemanticsLabel('PUBLIC_UNDERLAY_CANARY'), findsNothing);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await turns(tester);
        expect(publicTaps, 1);
        expect(privateTaps, 0);
        await tester.tapAt(tester.getCenter(find.text('Private action')));
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        expect(publicTaps, 1);
        expect(privateTaps, 0);
        expect(find.bySemanticsLabel('PUBLIC_UNDERLAY_CANARY'), findsNothing);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        semantics.dispose();
        input.dispose();
        checking.dispose();
        privacy.dispose();
        await native.dispose();
      }
    },
  );
  testWidgets(
    'one deliberate keyboard action can retry without admitting underlay focus',
    (tester) async {
      final h = RetryHarness();
      addTearDown(() => h.close(tester));
      await h.start(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await turns(tester);
      expect(h.rig.vault.walletLocks, 2);
      expect(find.text(ScreenCopy.reopenApp), findsOneWidget);
    },
  );
}
