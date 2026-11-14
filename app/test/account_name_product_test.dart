import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/passphrase_service.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/main.dart';
import 'package:vault/ui/account_name_editor.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/task_components.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/custody_fakes.dart';
import 'support/uiux_round1_capture.dart' show loadCaptureFonts;
import 'support/passphrase_fakes.dart';

final class ProductAccountDisplayNameStore implements AccountDisplayNameStore {
  ProductAccountDisplayNameStore({this.stored});

  AccountDisplayName? stored;
  bool failLoads = false;
  bool failSavesAfterApplying = false;
  int loads = 0;
  int saves = 0;
  int clears = 0;
  AccountDisplayName? lastSaved;

  @override
  Future<AccountDisplayName?> load() async {
    loads++;
    if (failLoads) throw const NativeFailure('private_read_detail');
    return stored;
  }

  @override
  Future<void> save(AccountDisplayName name) async {
    saves++;
    lastSaved = name;
    stored = name;
    if (failSavesAfterApplying) {
      throw const NativeFailure('private_write_detail');
    }
  }

  @override
  Future<void> clear() async {
    clears++;
    stored = null;
  }
}

Future<void> pumpLockedProduct(
  WidgetTester tester,
  ProductAccountDisplayNameStore names, {
  PassphraseFake? passphrase,
}) async {
  final signer = VaultController(CustodyObservationNative());
  addTearDown(signer.dispose);
  await tester.pumpWidget(
    VaultApp(
      passphraseService: passphrase ?? PassphraseFake(),
      controller: signer,
      vaultService: MemoryVaultService(
        state: VaultState.locked,
        profile: RecoveryProfile.androidStrongBox.wireId,
      ),
      accountDisplayNameStore: names,
    ),
  );
  await pumpProductFrames(tester);
}

Future<void> pumpProductFrames(WidgetTester tester) async {
  for (var frame = 0; frame < 8; frame++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> openAccountNameEditor(WidgetTester tester) async {
  await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
  await pumpProductFrames(tester);
  await tester.scrollUntilVisible(find.text('Name'), 180);
  await tester.tap(vaultControl(VaultSemanticIds.settingsName));
  await pumpProductFrames(tester);
  expect(find.byType(AccountNameEditor), findsOneWidget);
}

Future<void> closeEditorAndReturnHome(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('account-name-cancel')));
  await pumpProductFrames(tester);
  await tester.tap(vaultControl(VaultSemanticIds.actionBack));
  await pumpProductFrames(tester);
}

void main() {
  setUpAll(loadCaptureFonts);
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  testWidgets('Home renders only the saved local alias', (tester) async {
    final names = ProductAccountDisplayNameStore(
      stored: AccountDisplayName.fromLocalInput('Main'),
    );

    await pumpLockedProduct(tester, names);

    expect(find.text('Main'), findsOneWidget);
    expect(names.loads, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'passphrase wallet name is fixed and cannot retry the base alias',
    (tester) async {
      final names = ProductAccountDisplayNameStore(
        stored: AccountDisplayName.fromLocalInput('Base alias'),
      );
      final native = PassphraseFake()..selected = WalletContextKind.passphrase;
      await pumpLockedProduct(tester, names, passphrase: native);
      await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
      await pumpProductFrames(tester);
      await tester.scrollUntilVisible(find.text('Name'), 180);
      expect(find.text('Passphrase wallet'), findsOneWidget);
      expect(find.text('Couldn’t load. Tap to retry.'), findsNothing);
      expect(find.text('Base alias'), findsNothing);
      final row = tester.widget<VaultListRow>(
        find.ancestor(
          of: find.text('Name'),
          matching: find.byType(VaultListRow),
        ),
      );
      expect(row.onTap, isNull);
      final loads = names.loads;
      await tester.tap(vaultControl(VaultSemanticIds.settingsName));
      await pumpProductFrames(tester);
      expect(names.loads, loads);
      expect(find.byType(AccountNameEditor), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Settings saves a custom alias and Home uses it', (tester) async {
    final names = ProductAccountDisplayNameStore();
    await pumpLockedProduct(tester, names);
    await openAccountNameEditor(tester);

    await tester.enterText(
      find.byKey(const ValueKey('account-name-input')),
      'Main',
    );
    await tester.tap(find.byKey(const ValueKey('account-name-save')));
    await pumpProductFrames(tester);

    expect(find.byType(AccountNameEditor), findsNothing);
    expect(names.saves, 1);
    expect(names.clears, 0);
    expect(names.lastSaved?.customLabel, 'Main');
    expect(find.text('Main'), findsOneWidget);

    await tester.tap(vaultControl(VaultSemanticIds.actionBack));
    await pumpProductFrames(tester);
    expect(find.text('Main'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'failed read shows fallback and retries before showing an alias',
    (tester) async {
      final names = ProductAccountDisplayNameStore(
        stored: AccountDisplayName.fromLocalInput('Main'),
      )..failLoads = true;

      await pumpLockedProduct(tester, names);

      expect(find.text('Account 0'), findsOneWidget);
      expect(find.textContaining('Main'), findsNothing);
      await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
      await pumpProductFrames(tester);
      expect(find.text('Couldn’t load. Tap to retry.'), findsOneWidget);
      expect(find.textContaining('Main'), findsNothing);

      names.failLoads = false;
      await tester.scrollUntilVisible(find.text('Name'), 180);
      await tester.tap(vaultControl(VaultSemanticIds.settingsName));
      await pumpProductFrames(tester);

      expect(names.loads, 2);
      expect(find.byType(AccountNameEditor), findsOneWidget);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('account-name-input')))
            .controller!
            .text,
        'Main',
      );
      await closeEditorAndReturnHome(tester);
      expect(find.text('Main'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'failed write keeps input and confirmed Home paint until a fresh read',
    (tester) async {
      final names = ProductAccountDisplayNameStore(
        stored: AccountDisplayName.fromLocalInput('Main'),
      )..failSavesAfterApplying = true;
      await pumpLockedProduct(tester, names);
      await openAccountNameEditor(tester);

      const attempted = 'Updated locally';
      final input = find.byKey(const ValueKey('account-name-input'));
      await tester.enterText(input, attempted);
      await tester.tap(find.byKey(const ValueKey('account-name-save')));
      await pumpProductFrames(tester);

      expect(find.byType(AccountNameEditor), findsOneWidget);
      expect(
        find.text('Account name could not be saved. Try again.'),
        findsOneWidget,
      );
      expect(tester.widget<TextField>(input).controller!.text, attempted);
      expect(find.textContaining('private_write_detail'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('account-name-cancel')));
      await pumpProductFrames(tester);
      expect(find.text('Couldn’t load. Tap to retry.'), findsOneWidget);
      await tester.tap(vaultControl(VaultSemanticIds.actionBack));
      await pumpProductFrames(tester);
      expect(
        find.text('Account 0'),
        findsNothing,
        reason: 'an unknown write must not invent a default account label',
      );
      expect(find.text('Main'), findsOneWidget);
      expect(find.textContaining(attempted), findsNothing);

      names.failSavesAfterApplying = false;
      await openAccountNameEditor(tester);
      expect(names.loads, 2);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('account-name-input')))
            .controller!
            .text,
        attempted,
      );
      await closeEditorAndReturnHome(tester);
      expect(find.text(attempted), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('successful save retry restores the authoritative home alias', (
    tester,
  ) async {
    final names = ProductAccountDisplayNameStore(
      stored: AccountDisplayName.fromLocalInput('Main'),
    )..failSavesAfterApplying = true;
    await pumpLockedProduct(tester, names);
    await openAccountNameEditor(tester);
    await tester.enterText(
      find.byKey(const ValueKey('account-name-input')),
      'Travel',
    );
    await tester.tap(find.byKey(const ValueKey('account-name-save')));
    await pumpProductFrames(tester);
    expect(find.byType(AccountNameEditor), findsOneWidget);

    names.failSavesAfterApplying = false;
    await tester.tap(find.byKey(const ValueKey('account-name-save')));
    await pumpProductFrames(tester);
    expect(find.byType(AccountNameEditor), findsNothing);
    expect(names.loads, 2);
    await tester.tap(vaultControl(VaultSemanticIds.actionBack));
    await pumpProductFrames(tester);
    expect(find.text('Travel'), findsOneWidget);
    expect(find.text('Account 0'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'account name controls remain reachable with compact large text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      tester.view.viewInsets = const FakeViewPadding(bottom: 220);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      final names = ProductAccountDisplayNameStore();
      await pumpLockedProduct(tester, names);
      await openAccountNameEditor(tester);

      expect(tester.takeException(), isNull);

      for (final key in const [
        ValueKey('account-name-save'),
        ValueKey('account-name-cancel'),
      ]) {
        await tester.ensureVisible(find.byKey(key));
        await tester.pump();
        expect(find.byKey(key).hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    },
  );
}
