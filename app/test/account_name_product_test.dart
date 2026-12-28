import 'support/wallet_display_lookup_fake.dart';

import 'support/credential_terminal_fixture.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_name_screen.dart';
import 'package:vizor_vault/core/design/widgets/pressable.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/custody_fakes.dart';
import 'support/visual_capture_helpers.dart' show loadCaptureFonts;
import 'support/passphrase_fakes.dart';

final class ProductAccountDisplayNameStore implements AccountDisplayNameClient {
  ProductAccountDisplayNameStore({this.stored});

  AccountDisplayName? stored;
  bool failLoads = false;
  bool rejectName = false;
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
    if (rejectName) throw const NativeFailure('invalid_account_display_name');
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
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(PlatformCapabilityClient.channel, (
    call,
  ) async {
    if (call.method == 'vaultAvatarRead') {
      return {
        'version': 2,
        'network': kSignerNetwork == 'mainnet' ? 0 : 1,
        'avatar': null,
        'session': '0100000000000000',
      };
    }
    if (call.method == 'selectedWalletDisplayIdentity') {
      return DisplayProjectionFixture(
        shortId: 'ABCD EF01',
        avatar: 2,
        name: passphrase?.selected == WalletContextKind.passphrase
            ? 'Valiant Pioneer'
            : 'Moonlit Envoy',
      ).wire;
    }
    if (call.method == 'selectedWalletSummary') {
      return {'version': 2, 'number': 1, 'count': 1};
    }
    if (call.method == 'walletSelectionSession') {
      return {'version': 1, 'session': '0100000000000000'};
    }
    throw MissingPluginException();
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(
      PlatformCapabilityClient.channel,
      null,
    ),
  );
  final signer = VaultController(CustodyObservationNative());
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    // Startup may have briefly mounted Prepare and started public advice.
    await tester.pump(const Duration(milliseconds: 1500));
    signer.dispose();
  });
  await tester.pumpWidget(
    VaultApp(
      credentialClient: appCredentialClient(),
      passphraseService: passphrase ??= PassphraseFake(),
      controller: signer,
      vaultService: MemoryVaultService(
        // Real native replies publish into the same session stream as vault reads.
        sessions: passphrase.sessions,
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

final _nameInput = vaultControlDescendant<TextField>(
  VaultSemanticIds.settingsNameInput,
);
final _saveName = vaultControl(VaultSemanticIds.settingsNameSave);
final _settingsProfile = vaultControl(VaultSemanticIds.settingsName);

Future<void> openAccountNameEditor(WidgetTester tester) async {
  await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
  await pumpProductFrames(tester);
  await tester.ensureVisible(_settingsProfile);
  await tester.tap(vaultControl(VaultSemanticIds.settingsName));
  await tester.tap(vaultControl(VaultSemanticIds.settingsName));
  await pumpProductFrames(tester);
  expect(find.byType(WalletNamePage), findsOneWidget);
  final app = tester
      .widget<WalletNamePage>(find.byType(WalletNamePage))
      .controller;
  expect(app.accountAvatars.available, isTrue);
}

Future<void> closeEditorAndReturnHome(WidgetTester tester) async {
  await tester.tap(vaultControl(VaultSemanticIds.actionBack));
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

  testWidgets('a native name refusal uses the field warning', (tester) async {
    final names = ProductAccountDisplayNameStore(
      stored: AccountDisplayName.fromLocalInput('Main'),
    )..rejectName = true;
    await pumpLockedProduct(tester, names);
    await openAccountNameEditor(tester);
    await tester.enterText(_nameInput, 'Travel');
    await tester.tap(_saveName);
    await pumpProductFrames(tester);
    expect(names.saves, 1);
    expect(names.stored?.customLabel, 'Main');
    expect(find.text('Choose a different vault name.'), findsOneWidget);
    expect(find.text('Name or picture could not be saved.'), findsNothing);
  });

  for (final invalid in ['a\u200cb', ' Padded ']) {
    testWidgets(
      'invalid name stays editable without a write: ${invalid.codeUnits}',
      (tester) async {
        final names = ProductAccountDisplayNameStore(
          stored: AccountDisplayName.fromLocalInput('Main'),
        );
        await pumpLockedProduct(tester, names);
        await openAccountNameEditor(tester);
        await tester.enterText(_nameInput, invalid);
        await tester.tap(_saveName);
        await pumpProductFrames(tester);
        expect(names.saves, 0);
        expect(names.clears, 0);
        expect(tester.widget<TextField>(_nameInput).controller!.text, invalid);
        expect(find.text('Choose a different vault name.'), findsOneWidget);
        expect(find.text('Name or picture could not be saved.'), findsNothing);
        await tester.enterText(_nameInput, 'Café');
        await pumpProductFrames(tester);
        expect(find.text('Choose a different vault name.'), findsNothing);
        await tester.tap(_saveName);
        await pumpProductFrames(tester);
        expect(names.lastSaved?.customLabel, 'Café');
        expect(names.saves, 1);
      },
    );
  }

  testWidgets('name save rejects 21 graphemes without truncating the input', (
    tester,
  ) async {
    final names = ProductAccountDisplayNameStore(
      stored: AccountDisplayName.fromLocalInput('Main'),
    );
    await pumpLockedProduct(tester, names);
    await openAccountNameEditor(tester);
    final accepted = List.filled(20, 'q\u0301').join();
    final rejected = '${accepted}q\u0301';
    await tester.enterText(_nameInput, rejected);
    await tester.tap(_saveName);
    await pumpProductFrames(tester);
    expect(names.saves, 0);
    expect(names.stored?.customLabel, 'Main');
    expect(tester.widget<TextField>(_nameInput).controller!.text, rejected);
    expect(
      find.text('This name is too long. Try a shorter name.'),
      findsOneWidget,
    );

    await tester.enterText(_nameInput, accepted);
    await tester.tap(_saveName);
    await pumpProductFrames(tester);
    expect(names.saves, 1);
    expect(names.lastSaved?.customLabel, accepted);
    expect(find.byType(WalletNamePage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Home renders the saved generated vault name', (tester) async {
    final names = ProductAccountDisplayNameStore(
      stored: AccountDisplayName.fromLocalInput('Mistbound Trailguard'),
    );

    await pumpLockedProduct(tester, names);

    expect(find.text('Mistbound Trailguard'), findsOneWidget);
    expect(names.loads, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'passphrase-account profile uses its own name and neutral action',
    (tester) async {
      final names = ProductAccountDisplayNameStore(
        stored: AccountDisplayName.fromLocalInput('Base alias'),
      );
      final native = PassphraseFake()..selected = WalletContextKind.passphrase;
      await pumpLockedProduct(tester, names, passphrase: native);
      await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
      await pumpProductFrames(tester);
      await tester.ensureVisible(_settingsProfile);
      expect(
        find.descendant(
          of: _settingsProfile,
          matching: find.text('Valiant Pioneer'),
        ),
        findsOneWidget,
      );
      expect(find.text('Hidden vault'), findsNothing);
      expect(find.text('Couldn’t load. Tap to retry.'), findsNothing);
      expect(find.text('Base alias'), findsNothing);
      final row = tester.widget<Pressable>(
        vaultControlAncestor<Pressable>(VaultSemanticIds.settingsName),
      );
      expect(row.onPressed, isNotNull);
      final loads = names.loads;
      await tester.tap(vaultControl(VaultSemanticIds.settingsName));
      await pumpProductFrames(tester);
      expect(names.loads, loads);
      expect(find.byType(WalletNamePage), findsNothing);
      expect(find.text('Not available in this vault'), findsOneWidget);
      expect(
        find.text("This option can't be used in the current vault."),
        findsOneWidget,
      );
      await tester.tap(find.text('Done'));
      await pumpProductFrames(tester);
      expect(
        find.descendant(
          of: _settingsProfile,
          matching: find.text('Valiant Pioneer'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Settings renames a generated vault name and Home uses it', (
    tester,
  ) async {
    final names = ProductAccountDisplayNameStore(
      stored: AccountDisplayName.fromLocalInput('Mistbound Trailguard'),
    );
    await pumpLockedProduct(tester, names);
    expect(find.text('Mistbound Trailguard'), findsOneWidget);
    await openAccountNameEditor(tester);
    expect(
      tester.widget<TextField>(_nameInput).controller!.text,
      'Mistbound Trailguard',
    );

    await tester.enterText(_nameInput, 'Main');
    await tester.tap(_saveName);
    await pumpProductFrames(tester);

    expect(find.byType(WalletNamePage), findsNothing);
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

      expect(find.text('Moonlit Envoy'), findsOneWidget);
      expect(find.text('Main'), findsNothing);
      await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
      await pumpProductFrames(tester);
      expect(
        find.descendant(
          of: _settingsProfile,
          matching: find.text('Couldn’t load. Tap to retry.'),
        ),
        findsOneWidget,
      );
      expect(find.text('Main'), findsNothing);

      names.failLoads = false;
      await tester.ensureVisible(_settingsProfile);
      await tester.tap(vaultControl(VaultSemanticIds.settingsName));
      await pumpProductFrames(tester);

      expect(names.loads, 2);
      expect(find.byType(WalletNamePage), findsOneWidget);
      expect(tester.widget<TextField>(_nameInput).controller!.text, 'Main');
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
      final input = _nameInput;
      await tester.enterText(input, attempted);
      await tester.tap(_saveName);
      await pumpProductFrames(tester);

      expect(find.byType(WalletNamePage), findsOneWidget);
      expect(find.text('Name or picture could not be saved.'), findsOneWidget);
      expect(tester.widget<TextField>(input).controller!.text, attempted);
      expect(find.textContaining('private_write_detail'), findsNothing);

      await tester.tap(vaultControl(VaultSemanticIds.actionBack));
      await pumpProductFrames(tester);
      expect(
        find.descendant(
          of: _settingsProfile,
          matching: find.text('Couldn’t load. Tap to retry.'),
        ),
        findsOneWidget,
      );
      await tester.tap(vaultControl(VaultSemanticIds.actionBack));
      await pumpProductFrames(tester);
      expect(
        find.text('Wallet'),
        findsNothing,
        reason: 'an unknown write must not invent a default account label',
      );
      expect(find.text('Main'), findsOneWidget);
      expect(find.textContaining(attempted), findsNothing);

      names.failSavesAfterApplying = false;
      await openAccountNameEditor(tester);
      expect(names.loads, 2);
      expect(tester.widget<TextField>(_nameInput).controller!.text, attempted);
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
    await tester.enterText(_nameInput, 'Travel');
    await tester.tap(_saveName);
    await pumpProductFrames(tester);
    expect(find.byType(WalletNamePage), findsOneWidget);

    names.failSavesAfterApplying = false;
    await tester.tap(_saveName);
    await pumpProductFrames(tester);
    expect(find.byType(WalletNamePage), findsNothing);
    expect(names.loads, 2);
    await tester.tap(vaultControl(VaultSemanticIds.actionBack));
    await pumpProductFrames(tester);
    expect(find.text('Travel'), findsOneWidget);
    expect(find.text('Wallet'), findsNothing);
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

      for (final control in [
        _saveName,
        vaultControl(VaultSemanticIds.actionBack),
      ]) {
        await tester.ensureVisible(control);
        await tester.pump();
        expect(control.hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    },
  );

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final brightness in Brightness.values) {
      testWidgets('name read retry guidance is fully painted at 200% '
          '${platform.name} ${brightness.name}', (tester) async {
        tester.view.physicalSize = const Size(320, 740);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher
          ..textScaleFactorTestValue = 2
          ..platformBrightnessTestValue = brightness;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);

        debugDefaultTargetPlatformOverride = platform;
        try {
          final names = ProductAccountDisplayNameStore(
            stored: AccountDisplayName.fromLocalInput('Main'),
          )..failLoads = true;
          await pumpLockedProduct(tester, names);
          await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
          await pumpProductFrames(tester);

          final retry = find.descendant(
            of: _settingsProfile,
            matching: find.text('Couldn’t load. Tap to retry.'),
          );
          expect(retry, findsOneWidget);
          final paragraph = tester.renderObject<RenderParagraph>(retry);
          expect(
            paragraph.didExceedMaxLines,
            isFalse,
            reason:
                'the visible recovery instruction must include Tap to retry',
          );
          expect(tester.takeException(), isNull);

          names.failLoads = false;
          await Scrollable.ensureVisible(
            tester.element(_settingsProfile),
            alignment: .5,
          );
          await tester.pumpAndSettle();
          expect(_settingsProfile.hitTestable(), findsOneWidget);
          await tester.tap(_settingsProfile);
          await pumpProductFrames(tester);
          expect(names.loads, 2);
          expect(find.byType(WalletNamePage), findsOneWidget);
          expect(tester.widget<TextField>(_nameInput).controller!.text, 'Main');
          expect(tester.takeException(), isNull);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }
  }
}
