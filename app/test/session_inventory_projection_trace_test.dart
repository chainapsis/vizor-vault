import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';

import 'support/account_avatar_fakes.dart';
import 'support/account_name_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/wallet_display_lookup_fake.dart';

const _channel = MethodChannel('com.keplr.vizor.vault/native');
const _traceDirectory = String.fromEnvironment(
  'VAULT_PROJECTION_TRACE_DIRECTORY',
);

String _nextSelection(String current) {
  final bytes = List.generate(8, (i) => current.substring(i * 2, i * 2 + 2));
  final next = (BigInt.parse(bytes.reversed.join(), radix: 16) + BigInt.one)
      .toRadixString(16)
      .padLeft(16, '0');
  return List.generate(
    8,
    (i) => next.substring(i * 2, i * 2 + 2),
  ).reversed.join();
}

final class _Rig {
  final boundary = GlobalKey();
  final calls = <String>[];
  final snapshots = <Map<String, Object?>>[];
  final vault = MemoryVaultService(
    state: VaultState.locked,
    profile: 'android-strongbox',
  );
  final signer = VaultController(CustodyObservationNative());
  late final AppController app;
  late final WalletDisplayLookupFake lookup;
  final inventory = VaultInventory.fromNative({
    'version': 1,
    'state': 'locked',
    'profile': 'android-strongbox',
    'recoveryEligible': true,
  });
  String selection = WalletSelectionController.latest ?? '0100000000000000';
  Future<VaultInventory> Function()? onInventory;
  Future<VaultEntryResult> Function()? onEntry;
  Future<Map<String, Object>> Function()? onSummary;
  bool disposed = false;

  _Rig() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      if (call.method == 'walletSelectionSession') {
        calls.add('selection');
        return {'version': 1, 'session': selection};
      }
      if (call.method == 'selectedWalletSummary') {
        calls.add('summary');
        return onSummary == null
            ? {'version': 2, 'number': 1, 'count': 1}
            : await onSummary!();
      }
      throw MissingPluginException(call.method);
    });
    vault.onVerifyNetwork = () async => calls.add('verifyNetwork');
    vault.onInventory = () async {
      calls.add('inventory');
      return onInventory == null ? inventory : await onInventory!();
    };
    vault.onEntry = () async {
      calls.add('inspect');
      return onEntry == null ? VaultEntryOpened(inventory) : await onEntry!();
    };
    lookup =
        WalletDisplayLookupFake.withNativeSelection(
            reply: const DisplayProjectionFixture.namedBase(),
          )
          ..onRead = (_) async {
            calls.add('display');
            return const DisplayProjectionFixture.namedBase().identity;
          };
    app = AppController(
      signer,
      vaultService: vault,
      passphraseService: PassphraseFake(sessions: vault.sessions),
      accountDisplayNameStore: EditorStore()
        ..stored = AccountDisplayName.fromLocalInput('Public Alias'),
      accountAvatarStore: MemoryAvatarStore(),
      displayLookupClient: lookup,
    )..addListener(() => observe('notify'));
    addTearDown(() {
      if (!disposed) app.dispose();
      signer.dispose();
      messenger.setMockMethodCallHandler(_channel, null);
    });
  }

  void observe(String event) => snapshots.add({
    'event': event,
    'stage': app.stage.name,
    'entry': app.walletEntryState.name,
    'inventory': app.inventory?.state.name,
    'busy': app.inventoryBusy,
    'viewing': app.hasViewingContext,
    'lockedVault': app.hasLockedVault,
    'number': app.selectedWalletNumber,
    'count': app.savedWalletCount,
    'authenticationRequired': app.requiresInventoryAuthentication,
    'privacyFault': app.privacyLockFailure,
    'walletEpoch': app.walletPresentationEpoch,
  });

  Future<void> open(WidgetTester tester) async {
    await app.refreshInventory();
    await tester.pump();
    app.selectSection(AppSection.settings);
    observe('opened');
  }

  Future<void> mount(WidgetTester tester) async {
    configureCaptureViewport(tester, captureViewports[1], safeArea: true);
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: app),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> capture(
    WidgetTester tester,
    String scenario,
  ) => captureDesignSurface(
    tester,
    boundaryKey: boundary,
    scenario: 'session-$scenario',
    viewport: captureViewports[1],
    primaryControls: const [],
    evidence: const {
      'scope':
          'Public synthetic widget state; no native rendering or custody claim',
    },
  );

  void save(String name) {
    if (_traceDirectory.isEmpty) return;
    final directory = Directory(_traceDirectory)..createSync(recursive: true);
    File('${directory.path}/$name.json').writeAsStringSync(
      const JsonEncoder.withIndent('  ')
          .convert({'calls': calls, 'snapshots': snapshots}),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);

  testWidgets('disposed session ignores a newer native snapshot', (t) async {
    final r = _Rig();
    await r.open(t);
    r.app.dispose();
    r.disposed = true;
    final newer = r.vault.sessions.openHidden();
    expect(() => r.app.onNativeSessionState(newer), returnsNormally);
    expect(r.app.hasPassphraseWallet, isFalse);
    r.observe('disposed-newer-session');
    r.save('disposed-session');
  });

  testWidgets(
    'inactive read generation never paints an old empty observation',
    (t) async {
      final r = _Rig();
      await r.open(t);
      final old = Completer<VaultInventory>();
      final fresh = Completer<VaultInventory>();
      r.onInventory = () => old.future;
      final reading = r.app.refreshInventory();
      await t.pump();
      r.app.setActive(false);
      r.app.setActive(true);
      r.onInventory = () => fresh.future;
      old.complete(
        VaultInventory.fromNative({
          'version': 1,
          'state': 'empty',
          'recoveryEligible': false,
        }),
      );
      await t.pump();
      expect(r.app.inventory?.state, VaultState.locked);
      expect(r.app.stage, AppStage.shell);
      expect(r.snapshots.where((row) => row['inventory'] == 'empty'), isEmpty);
      fresh.complete(r.inventory);
      await reading;
      await t.pump();
      expect(r.app.walletEntryState, WalletEntryState.opened);
      r.observe('fresh-generation');
      r.save('inactive-generation');
    },
  );

  testWidgets('cold entry publishes one opened proof and usable Settings', (
    t,
  ) async {
    final r = _Rig();
    await r.open(t);
    await r.mount(t);
    expect(r.calls.where((v) => v == 'inspect'), hasLength(1));
    expect(r.calls.where((v) => v == 'inventory'), hasLength(1));
    expect(r.calls.where((v) => v == 'display'), hasLength(1));
    expect(r.calls.where((v) => v == 'summary'), hasLength(1));
    expect(r.app.walletEntryState, WalletEntryState.opened);
    expect(r.app.hasLockedVault, isTrue);
    expect(find.text('Public Alias'), findsOneWidget);
    expect(find.text('3BBB E910'), findsOneWidget);
    await r.capture(t, 'settings');
    r.observe('settings-painted');
    r.save('cold-settings');
  });

  testWidgets('cancelled entry cannot adopt occupied inventory as opened', (
    t,
  ) async {
    final r = _Rig()..onEntry = () async => const VaultEntryCancelled();
    await r.app.refreshInventory();
    await t.pump();
    expect(r.app.inventory?.state, VaultState.locked);
    expect(r.app.walletEntryState, WalletEntryState.closed);
    expect(r.app.hasLockedVault, isFalse);
    expect(r.app.requiresInventoryAuthentication, isTrue);
    expect(r.calls.where((v) => v == 'inspect'), hasLength(1));
    expect(r.calls.where((v) => v == 'display'), isEmpty);
    await r.mount(t);
    await r.capture(t, 'cancelled-entry');
    r.observe('cancelled');
    r.save('cancelled-entry');
  });

  for (final replacement in ['context', 'selection']) {
    testWidgets('late summary cannot cross $replacement replacement', (
      t,
    ) async {
      final r = _Rig();
      final summary = Completer<Map<String, Object>>();
      r.onSummary = () => summary.future;
      await r.open(t);
      expect(r.app.savedWalletCount, isNull);
      if (replacement == 'context') {
        r.vault.sessions.openBase();
      } else {
        r.selection = _nextSelection(r.selection);
        WalletSelectionController.observe(r.selection);
      }
      summary.complete({'version': 2, 'number': 2, 'count': 2});
      await t.pump();
      expect(r.app.savedWalletCount, isNull);
      expect(r.app.selectedWalletNumber, isNull);
      r.observe('late-summary-rejected');
      r.save('summary-$replacement');
    });
  }

  for (final failed in [false, true]) {
    testWidgets('public Lock follows the native outcome failed=$failed', (
      t,
    ) async {
      final r = _Rig();
      await r.open(t);
      final close = Completer<void>();
      r.vault.onLock = () => close.future;
      final locking = r.app.lockWallet();
      await t.pump();
      expect(r.vault.walletLocks, 1);
      expect(r.app.hasLockedVault, isFalse);
      await r.mount(t);
      await r.capture(t, 'lock-waiting-$failed');
      if (failed) {
        close.completeError(const NativeFailure('vault_storage'));
      } else {
        close.complete();
      }
      await locking;
      await t.pumpAndSettle();
      expect(r.app.privacyLockFailure, failed);
      expect(r.app.hasLockedVault, !failed);
      await r.capture(t, 'lock-result-$failed');
      r.observe('lock-result');
      r.save('lock-$failed');
    });
  }

  testWidgets('new trigger during a held observation drains exactly once', (
    t,
  ) async {
    final r = _Rig();
    await r.open(t);
    await r.mount(t);
    final pending = Completer<VaultInventory>();
    r.onInventory = () => pending.future;
    final before = r.vault.inspections;
    final first = r.app.refreshInventory();
    await t.pump();
    final second = r.app.refreshInventory();
    await t.pump();
    expect(r.vault.inspections, before + 1);
    expect(r.app.inventoryBusy, isTrue);
    r.onInventory = null;
    pending.complete(r.inventory);
    await first;
    await second;
    await t.pumpAndSettle();
    expect(r.vault.inspections, before + 2);
    expect(r.vault.authenticatedInspections, 1);
    expect(r.app.inventoryBusy, isFalse);
    expect(r.app.section, AppSection.settings);
    expect(find.text('Public Alias'), findsOneWidget);
    r.observe('pending-drained');
    r.save('held-observation');
  });

  testWidgets('disposed observation cannot publish or notify', (t) async {
    final r = _Rig();
    await r.open(t);
    final pending = Completer<VaultInventory>();
    r.onInventory = () => pending.future;
    final read = r.app.refreshInventory();
    await t.pump();
    r.app.dispose();
    r.disposed = true;
    final notifications = r.snapshots.length;
    pending.complete(
      VaultInventory.fromNative({
        'version': 1,
        'state': 'empty',
        'recoveryEligible': false,
      }),
    );
    await read;
    await t.pump();
    expect(r.app.isActive, isFalse);
    expect(r.app.inventory?.state, VaultState.locked);
    expect(r.snapshots, hasLength(notifications));
    r.observe('disposed-late-read');
    r.save('disposed-observation');
  });
}
