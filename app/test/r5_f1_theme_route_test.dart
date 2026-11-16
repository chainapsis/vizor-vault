import 'support/design_capture.dart' show loadCaptureFonts;

import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/app_appearance.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/main.dart';
import 'package:vault/ui/vault_controller.dart';

import 'support/vault_semantic_finders.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'account_name_product_test.dart'
    show ProductAccountDisplayNameStore, pumpProductFrames;

import 'package:vault/ui/account_name_editor.dart';
import 'package:vault/ui/app_appearance_controller.dart';
import 'package:vault/ui/app_appearance_sheet.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/task_components.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'account_name_editor_test.dart' show EditorStore;

class AppearanceStore implements AppAppearanceStore {
  AppAppearance value = AppAppearance.system;
  Completer<void>? pending;
  @override
  Future<AppAppearance> read() async => value;
  @override
  Future<void> write(AppAppearance next) async {
    await pending?.future;
    value = next;
  }
}

final class F1NavigationObserver extends NavigatorObserver {
  int pops = 0;
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pops++;
    super.didPop(route, previousRoute);
  }
}

void main() {
  setUpAll(loadCaptureFonts);
  testWidgets('closing pending Theme cannot pop the underlying app on late ACK', (
    tester,
  ) async {
    final store = AppearanceStore();
    final appearance = AppAppearanceController(store);
    await appearance.load();
    addTearDown(appearance.dispose);
    final observer = F1NavigationObserver();
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [observer],
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              key: const ValueKey('open-theme-test-control'),
              onPressed: () =>
                  unawaited(showAppAppearanceSheet(context, appearance)),
              child: const Text('Open theme'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('open-theme-test-control')));
    await tester.pumpAndSettle();
    final pending = Completer<void>();
    store.pending = pending;
    await tester.tap(vaultControl(VaultSemanticIds.settingsThemeDark));
    await tester.pump();
    expect(appearance.busy, isTrue);
    final sheetElement = tester.element(
      vaultControl(VaultSemanticIds.settingsThemeDark),
    );
    final sheetRoute = ModalRoute.of(sheetElement)!;
    await tester.tap(vaultControl(VaultSemanticIds.actionClose));
    await tester.pump(const Duration(milliseconds: 16));
    debugPrint(
      'F1_ROUTE_TIMING ${jsonEncode({'sheetElementMounted': sheetElement.mounted, 'sheetRouteCurrent': sheetRoute.isCurrent, 'animationValue': sheetRoute.animation?.value, 'popsBeforeAck': observer.pops})}',
    );
    pending.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    expect(find.text('Open theme'), findsOneWidget);
    expect(observer.pops, 1);
  });
  testWidgets(
    'late Theme ACK after close keeps actual VaultApp Settings alive',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final store = AppearanceStore();
      final appearance = AppAppearanceController(store);
      final signer = VaultController(CustodyObservationNative());
      await appearance.load();
      addTearDown(appearance.dispose);
      addTearDown(signer.dispose);
      await tester.pumpWidget(
        VaultApp(
          controller: signer,
          appearance: appearance,
          passphraseService: PassphraseFake(),
          accountDisplayNameStore: ProductAccountDisplayNameStore(),
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: RecoveryProfile.iosKeychain.wireId,
          ),
        ),
      );
      await pumpProductFrames(tester);
      await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
      await pumpProductFrames(tester);
      await Scrollable.ensureVisible(
        tester.element(vaultControl(VaultSemanticIds.settingsName)),
        alignment: .3,
      );
      await tester.pump();
      await tester.tap(vaultControl(VaultSemanticIds.settingsName));
      await pumpProductFrames(tester);
      await tester.enterText(find.byType(TextField), 'Public name');
      await tester.tap(vaultControl(VaultSemanticIds.settingsNameCancel));
      await pumpProductFrames(tester);
      await Scrollable.ensureVisible(
        tester.element(vaultControl(VaultSemanticIds.settingsTheme)),
        alignment: .3,
      );
      await tester.pump();
      await tester.tap(vaultControl(VaultSemanticIds.settingsTheme));
      await pumpProductFrames(tester);
      var popCount = 0;
      final rootRoute = ModalRoute.of(
        tester.element(
          find.bySemanticsIdentifier(VaultSemanticIds.screenSettings),
        ),
      )!;
      final sheetRoute = ModalRoute.of(
        tester.element(vaultControl(VaultSemanticIds.settingsThemeDark)),
      )!;
      unawaited(
        rootRoute.popped.then((_) {
          popCount++;
        }),
      );
      unawaited(
        sheetRoute.popped.then((_) {
          popCount++;
        }),
      );
      final pending = Completer<void>();
      store.pending = pending;
      await tester.tap(vaultControl(VaultSemanticIds.settingsThemeDark));
      await tester.pump();
      await tester.tap(vaultControl(VaultSemanticIds.actionClose));
      await tester.pump(const Duration(milliseconds: 16));
      pending.complete();
      await pumpProductFrames(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('Settings'), findsOneWidget);
      expect(find.text('Theme'), findsOneWidget);
      expect(popCount, 1);
      expect(rootRoute.isCurrent, isTrue);
      await tester.tap(vaultControl(VaultSemanticIds.actionBack));
      await pumpProductFrames(tester);
      expect(find.text('Scan Request'), findsOneWidget);
    },
  );
  for (final replacement in ['Theme', 'Name', 'Details']) {
    testWidgets(
      'late Theme ACK preserves replacement $replacement on VaultApp',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        tester.view.physicalSize = const Size(375, 812);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final store = AppearanceStore();
        final appearance = AppAppearanceController(store);
        final signer = VaultController(CustodyObservationNative());
        final names = AccountDisplayNameController(EditorStore());
        await appearance.load();
        await names.load();
        addTearDown(appearance.dispose);
        addTearDown(signer.dispose);
        addTearDown(names.dispose);
        await tester.pumpWidget(
          VaultApp(
            controller: signer,
            appearance: appearance,
            passphraseService: PassphraseFake(),
            accountDisplayNameStore: ProductAccountDisplayNameStore(),
            vaultService: MemoryVaultService(
              state: VaultState.locked,
              profile: RecoveryProfile.iosKeychain.wireId,
            ),
          ),
        );
        await pumpProductFrames(tester);
        await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
        await pumpProductFrames(tester);
        final rootContext = tester.element(
          find.bySemanticsIdentifier(VaultSemanticIds.screenSettings),
        );
        final rootRoute = ModalRoute.of(rootContext)!;
        final navigator = Navigator.of(rootContext);
        await Scrollable.ensureVisible(
          tester.element(vaultControl(VaultSemanticIds.settingsTheme)),
          alignment: .3,
        );
        await tester.pump();
        await tester.tap(vaultControl(VaultSemanticIds.settingsTheme));
        await pumpProductFrames(tester);
        final outgoingElement = tester.element(
          vaultControl(VaultSemanticIds.settingsThemeDark),
        );
        var popCount = 0;
        unawaited(
          rootRoute.popped.then((_) {
            popCount++;
          }),
        );
        final outgoingRoute = ModalRoute.of(outgoingElement)!;
        unawaited(
          outgoingRoute.popped.then((_) {
            popCount++;
          }),
        );
        final pending = Completer<void>();
        store.pending = pending;
        await tester.tap(vaultControl(VaultSemanticIds.settingsThemeDark));
        await tester.pump();
        await tester.tap(vaultControl(VaultSemanticIds.actionClose));
        await tester.pump(const Duration(milliseconds: 16));
        expect(outgoingElement.mounted, isFalse);
        expect(outgoingRoute.isCurrent, isFalse);
        expect(outgoingRoute.animation!.status, AnimationStatus.reverse);
        // Model a caller opening a replacement before the exit transition ends.
        switch (replacement) {
          case 'Theme':
            unawaited(showAppAppearanceSheet(rootContext, appearance));
          case 'Name':
            unawaited(
              showAccountNameEditorSheet(rootContext, controller: names),
            );
          case 'Details':
            unawaited(
              showVaultDetailsSheet<void>(
                rootContext,
                title: 'Public details',
                child: const Text('Public fixture information'),
              ),
            );
        }
        await tester.pump();
        final replacementElement = tester.element(switch (replacement) {
          'Theme' => vaultControl(VaultSemanticIds.settingsThemeLight).last,
          'Name' => find.byType(AccountNameEditor),
          _ => find.text('Public fixture information'),
        });
        final replacementRoute = ModalRoute.of(replacementElement)!;
        unawaited(
          replacementRoute.popped.then((_) {
            popCount++;
          }),
        );
        expect(replacementRoute.isCurrent, isTrue);
        pending.complete();
        await pumpProductFrames(tester);
        expect(tester.takeException(), isNull);
        expect(appearance.value, AppAppearance.dark);
        expect(store.value, AppAppearance.dark);
        expect(replacementRoute.isCurrent, isTrue);
        expect(replacementElement.mounted, isTrue);
        expect(rootRoute.isActive, isTrue);
        expect(rootRoute.navigator, same(navigator));
        expect(popCount, 1);
        navigator.pop();
        await pumpProductFrames(tester);
        expect(find.text('Settings'), findsOneWidget);
        await tester.tap(vaultControl(VaultSemanticIds.actionBack));
        await pumpProductFrames(tester);
        expect(find.text('Scan Request'), findsOneWidget);
      },
    );
  }
  testWidgets(
    'actual VaultApp repeated Name Cancel Save then Theme remains rendered',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final names = ProductAccountDisplayNameStore(
        stored: AccountDisplayName.fromLocalInput('Public Main'),
      );
      final appearance = AppAppearanceController(AppearanceStore());
      await appearance.load();
      final signer = VaultController(CustodyObservationNative());
      addTearDown(appearance.dispose);
      addTearDown(signer.dispose);
      await tester.pumpWidget(
        VaultApp(
          controller: signer,
          appearance: appearance,
          passphraseService: PassphraseFake(),
          accountDisplayNameStore: names,
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: RecoveryProfile.androidStrongBox.wireId,
          ),
        ),
      );
      await pumpProductFrames(tester);
      await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
      await pumpProductFrames(tester);
      for (var round = 0; round < 6; round++) {
        await Scrollable.ensureVisible(
          tester.element(vaultControl(VaultSemanticIds.settingsName)),
          alignment: .3,
        );
        await tester.pump();
        await tester.tap(vaultControl(VaultSemanticIds.settingsName));
        await pumpProductFrames(tester);
        expect(find.byType(AccountNameEditor), findsOneWidget);
        await tester.enterText(find.byType(TextField), 'Public name $round');
        await tester.tap(
          find.byKey(
            ValueKey(
              round.isEven ? 'account-name-save' : 'account-name-cancel',
            ),
          ),
        );
        await pumpProductFrames(tester);
        await Scrollable.ensureVisible(
          tester.element(vaultControl(VaultSemanticIds.settingsTheme)),
          alignment: .3,
        );
        await tester.pump();
        await tester.tap(vaultControl(VaultSemanticIds.settingsTheme));
        await pumpProductFrames(tester);
        final themeControl = switch (round % 3) {
          0 => VaultSemanticIds.settingsThemeDark,
          1 => VaultSemanticIds.settingsThemeLight,
          _ => VaultSemanticIds.settingsThemeSystem,
        };
        await tester.tap(vaultControl(themeControl));
        await pumpProductFrames(tester);
        expect(tester.takeException(), isNull);
        expect(find.text('Settings'), findsOneWidget);
        expect(find.byType(AccountNameEditor), findsNothing);
      }
    },
  );
  testWidgets('name close during a theme rebuild keeps routes usable', (
    tester,
  ) async {
    final names = AccountDisplayNameController(EditorStore());
    final appearance = AppAppearanceController(AppearanceStore());
    await appearance.load();
    addTearDown(names.dispose);
    addTearDown(appearance.dispose);
    await tester.pumpWidget(
      ListenableBuilder(
        listenable: appearance,
        builder: (_, _) => AppAppearanceScope(
          controller: appearance,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            darkTheme: buildAppTheme(Brightness.dark),
            themeMode: appearance.themeMode,
            home: Scaffold(
              body: Builder(
                builder: (context) => Column(
                  children: [
                    TextButton(
                      key: const ValueKey('open-name-test-control'),
                      onPressed: () => unawaited(
                        showAccountNameEditorSheet(context, controller: names),
                      ),
                      child: const Text('Name editor'),
                    ),
                    TextButton(
                      key: const ValueKey('open-theme-test-control'),
                      onPressed: () => unawaited(
                        showAppAppearanceSheet(context, appearance),
                      ),
                      child: const Text('Theme editor'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    for (var round = 0; round < 3; round++) {
      await tester.tap(find.byKey(const ValueKey('open-name-test-control')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Public name $round');
      await tester.tap(vaultControl(VaultSemanticIds.settingsNameCancel));
      await tester.pump();
      // The route's pop Future completes before its exit transition does.
      await appearance.select(
        round.isEven ? AppAppearance.dark : AppAppearance.light,
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('open-theme-test-control')));
      await tester.pumpAndSettle();
      await tester.tap(vaultControl(VaultSemanticIds.settingsThemeSystem));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Name editor'), findsOneWidget);
    }
  });
}
