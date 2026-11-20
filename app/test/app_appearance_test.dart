import 'package:vault/ui/copy/app_copy.dart';
import 'package:vault/ui/copy/app_messages.dart';

import 'dart:async';
import 'dart:ui' show SemanticsAction, Tristate;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/app_appearance.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/main.dart';
import 'package:vault/ui/vault_controller.dart';

import 'support/custody_fakes.dart';
import 'support/vault_semantic_finders.dart';

import 'package:vault/ui/app_appearance_controller.dart';
import 'package:vault/ui/app_appearance_sheet.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

class _Store implements AppAppearanceStore {
  AppAppearance value = AppAppearance.system;
  Completer<void>? pending;
  bool fails = false;
  int writes = 0;
  @override
  Future<AppAppearance> read() async => value;
  @override
  Future<void> write(AppAppearance next) async {
    writes++;
    await pending?.future;
    if (fails) throw StateError('public test storage failure');
    value = next;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  testWidgets(
    'VaultApp leaves an injected appearance controller owned by its caller',
    (tester) async {
      final appearance = AppAppearanceController(_Store());
      await appearance.load();
      final signer = VaultController(CustodyObservationNative());
      addTearDown(signer.dispose);
      await tester.pumpWidget(
        VaultApp(
          controller: signer,
          appearance: appearance,
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: RecoveryProfile.androidStrongBox.wireId,
          ),
        ),
      );
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      expect(await appearance.select(AppAppearance.dark), isTrue);
      appearance.dispose();
    },
  );

  test('platform methods use the exact app-wide contract and ACK', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return {
        'version': 1,
        'theme': call.method == 'appAppearanceRead' ? 'system' : 'dark',
      };
    });
    final store = PlatformAppAppearanceStore();
    expect(await store.read(), AppAppearance.system);
    await store.write(AppAppearance.dark);
    expect(calls.map((call) => call.method), [
      'appAppearanceRead',
      'appAppearanceWrite',
    ]);
    expect(calls[0].arguments, {'version': 1});
    expect(calls[1].arguments, {'version': 1, 'theme': 'dark'});
  });

  test('malformed or mismatched replies never acknowledge a choice', () async {
    for (final reply in <Object?>[
      null,
      {'version': true, 'theme': 'dark'},
      {'version': 1.0, 'theme': 'dark'},
      {'version': 1, 'theme': 'dark', 'network': 0},
      {'version': 1, 'theme': 'other'},
      {'version': 1, 'theme': 'light'},
    ]) {
      messenger.setMockMethodCallHandler(channel, (_) async => reply);
      await expectLater(
        PlatformAppAppearanceStore().write(AppAppearance.dark),
        throwsFormatException,
      );
    }
  });

  test('theme changes only after one successful native ACK', () async {
    final store = _Store()..pending = Completer<void>();
    final controller = AppAppearanceController(store);
    addTearDown(controller.dispose);
    await controller.load();
    final selected = controller.select(AppAppearance.dark);
    expect(controller.value, AppAppearance.system);
    expect(controller.busy, isTrue);
    expect(await controller.select(AppAppearance.light), isFalse);
    expect(store.writes, 1);
    store.pending!.complete();
    expect(await selected, isTrue);
    expect(controller.value, AppAppearance.dark);
    expect(controller.busy, isFalse);
    final reopened = AppAppearanceController(store);
    addTearDown(reopened.dispose);
    await reopened.load();
    expect(reopened.value, AppAppearance.dark);
  });

  test(
    'failed write retains the last acknowledged mode and can retry',
    () async {
      final store = _Store()..value = AppAppearance.light;
      final controller = AppAppearanceController(store);
      addTearDown(controller.dispose);
      await controller.load();
      store.fails = true;
      expect(await controller.select(AppAppearance.dark), isFalse);
      expect(controller.value, AppAppearance.light);
      expect(controller.message, AppMessage.appearanceSaveFailed);
      expect(
        AppCopy.optional(controller.message),
        'Theme could not be saved. Try again.',
      );
      store.fails = false;
      expect(await controller.select(AppAppearance.dark), isTrue);
      expect(controller.message, isNull);
    },
  );

  testWidgets('pending theme ACK disables real and accessible option actions', (
    tester,
  ) async {
    final semanticsHandle = tester.ensureSemantics();
    try {
      final store = _Store()..pending = Completer<void>();
      final controller = AppAppearanceController(store);
      await controller.load();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                key: const ValueKey('open-theme-test-control'),
                onPressed: () => showAppAppearanceSheet(context, controller),
                child: const Text('Choose theme'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('open-theme-test-control')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.bySemanticsIdentifier(VaultSemanticIds.settingsThemeDark),
      );
      await tester.pump();
      expect(controller.value, AppAppearance.system);
      final progress = find.byType(LinearProgressIndicator);
      final progressContext = tester.element(progress);
      expect(
        tester.widget<LinearProgressIndicator>(progress).color,
        progressContext.plumForeground,
      );
      final track = ProgressIndicatorTheme.of(progressContext).linearTrackColor;
      expect(track, progressContext.raisedSurface);
      expect(track, isNot(progressContext.seal));
      expect(find.text('Light'), findsOneWidget);
      final light = vaultControlDescendant<ListTile>(
        VaultSemanticIds.settingsThemeLight,
      );
      final semantics = tester.getSemantics(light).getSemanticsData();
      expect(semantics.flagsCollection.isEnabled, Tristate.isFalse);
      expect(semantics.hasAction(SemanticsAction.tap), isFalse);
      await tester.tap(
        find.bySemanticsIdentifier(VaultSemanticIds.settingsThemeLight),
      );
      await tester.pump();
      expect(store.writes, 1);
      store.pending!.complete();
      await tester.pumpAndSettle();
      expect(controller.value, AppAppearance.dark);
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    } finally {
      semanticsHandle.dispose();
    }
  });

  testWidgets('sheet applies explicit modes and System follows OS brightness', (
    tester,
  ) async {
    final semanticsHandle = tester.ensureSemantics();
    try {
      final store = _Store();
      final controller = AppAppearanceController(store);
      await controller.load();
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await tester.pumpWidget(
        ListenableBuilder(
          listenable: controller,
          builder: (context, _) => AppAppearanceScope(
            controller: controller,
            child: MaterialApp(
              theme: buildAppTheme(Brightness.light),
              darkTheme: buildAppTheme(Brightness.dark),
              themeMode: controller.themeMode,
              home: Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    key: const ValueKey('open-theme-test-control'),
                    onPressed: () =>
                        showAppAppearanceSheet(context, controller),
                    child: const Text('Choose theme'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      Brightness rendered() =>
          Theme.of(tester.element(find.byType(Scaffold).first)).brightness;
      expect(rendered(), Brightness.light);
      await tester.tap(find.byKey(const ValueKey('open-theme-test-control')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.bySemanticsIdentifier(VaultSemanticIds.settingsThemeDark),
      );
      await tester.pumpAndSettle();
      expect(rendered(), Brightness.dark);
      expect(store.value, AppAppearance.dark);
      await controller.select(AppAppearance.light);
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      await tester.pumpAndSettle();
      expect(rendered(), Brightness.light);
      await controller.select(AppAppearance.system);
      await tester.pumpAndSettle();
      expect(rendered(), Brightness.dark);
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      await tester.pumpAndSettle();
      expect(rendered(), Brightness.light);
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    } finally {
      semanticsHandle.dispose();
    }
  });
}
