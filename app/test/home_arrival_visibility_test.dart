import 'dart:async';

import 'package:vizor_vault/features/home/widgets/padlock_preload.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/home/native/home_presentation_client.dart';
import 'package:vizor_vault/features/home/screens/home_content.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';

class _Effects implements HomePresentationClient {
  var listens = 0;
  late final samples = StreamController<HomeRotation>.broadcast(
    onListen: () => listens++,
  );
  @override
  Future<bool> prepare() async => true;
  @override
  Stream<HomeRotation> get rotations => samples.stream;
  @override
  Future<void> playUnlock() async {}
  @override
  Future<void> stop() async {}
}

class _Lock extends Fake implements LoadedPadlock {
  int disposals = 0;
  @override
  void dispose() => disposals++;
}

void main() {
  testWidgets('discard serializes late loads and cannot retire a taken lock', (
    tester,
  ) async {
    PadlockPreload.debugReset();
    final previous = PadlockPreload.debugLoad;
    addTearDown(() {
      PadlockPreload.debugReset();
      PadlockPreload.debugLoad = previous;
    });
    final first = Completer<LoadedPadlock>();
    final abandoned = _Lock(), taken = _Lock();
    var loads = 0;
    PadlockPreload.debugLoad = () async => ++loads == 1 ? first.future : taken;
    final retire = PadlockPreload.start();
    await tester.pump();
    retire();
    final next = PadlockPreload.start();
    await tester.pump();
    expect(loads, 1);
    first.complete(abandoned);
    await tester.pump();
    expect(abandoned.disposals, 1);
    expect(loads, 2);
    retire();
    expect(await PadlockPreload.take(), same(taken));
    next();
    await tester.pump();
    expect(taken.disposals, 0);
    expect(abandoned.disposals, 1);
  });

  testWidgets('discard retires a delayed or paused start without loading', (
    tester,
  ) async {
    PadlockPreload.debugReset();
    final previous = PadlockPreload.debugLoad;
    addTearDown(() {
      PadlockPreload.debugReset();
      PadlockPreload.debugLoad = previous;
    });
    var loads = 0;
    final ready = _Lock();
    PadlockPreload.debugLoad = () async {
      loads++;
      return ready;
    };
    final cancelTimer = PadlockPreload.start(
      after: PadlockPreload.afterEntrance,
    );
    cancelTimer();
    await tester.pump(const Duration(seconds: 1));
    PadlockPreload.setCredentialChecking(true);
    final cancelCheck = PadlockPreload.start();
    await tester.pump();
    cancelCheck();
    PadlockPreload.setCredentialChecking(false);
    await tester.pump();
    expect(loads, 0);
    final retire = PadlockPreload.start();
    await tester.pump();
    expect(loads, 1);
    retire();
    await tester.pump();
    expect(ready.disposals, 1);
  });

  testWidgets('padlock preload waits for credential checks after entrance', (
    tester,
  ) async {
    PadlockPreload.debugReset();
    final previous = PadlockPreload.debugLoad;
    var loads = 0;
    PadlockPreload.debugLoad = () {
      loads++;
      return Completer<LoadedPadlock>().future;
    };
    addTearDown(() {
      PadlockPreload.debugReset();
      PadlockPreload.debugLoad = previous;
    });
    PadlockPreload.start(after: PadlockPreload.afterEntrance);
    await tester.pump(const Duration(milliseconds: 349));
    expect(loads, 0);
    PadlockPreload.setCredentialChecking(true);
    await tester.pump(const Duration(seconds: 1));
    expect(loads, 0);
    PadlockPreload.setCredentialChecking(false);
    await tester.pump();
    expect(loads, 1);
  });

  testWidgets(
    'concealed first Home waits before offering the network warning',
    (tester) async {
      // Exercise the late-load path without depending on host GPU/file I/O.
      PadlockPreload.debugReset();
      final previousLoader = PadlockPreload.debugLoad;
      final loading = Completer<LoadedPadlock>();
      PadlockPreload.debugLoad = () => loading.future;
      addTearDown(() {
        PadlockPreload.debugLoad = previousLoader;
        PadlockPreload.debugReset();
      });
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final effects = _Effects();
      addTearDown(effects.samples.close);
      final active = ValueNotifier(false);
      final warning = ValueNotifier(true);
      addTearDown(active.dispose);
      addTearDown(warning.dispose);
      var completed = 0;
      var offers = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ListenableBuilder(
            listenable: Listenable.merge([active, warning]),
            builder: (_, _) => HomeVisibility(
              active: active.value,
              child: HomeContent(
                firstRun: true,
                effects: effects,
                name: 'Vault 1',
                avatar: const SizedBox.square(dimension: 40),
                onArrivalComplete: () => completed++,
                onSettings: () {},
                onScan: () {},
                onConnect: () {},
                onAddress: () {},
                warning: warning.value ? () => offers++ : null,
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 4));
      expect(completed, 0);
      expect(
        vaultControl(VaultSemanticIds.homeConnectionWarning),
        findsNothing,
      );
      expect(offers, 0);
      active.value = true;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 710));
      // The headless renderer takes the bounded late-lock path. The action
      // slot is already laid out, but no warning action may arrive early.
      final slot = tester.getRect(find.byKey(const ValueKey('online')));
      expect(slot.height, 54);
      expect(
        vaultControl(VaultSemanticIds.homeConnectionWarning),
        findsNothing,
      );
      expect(completed, 0);
      expect(offers, 0);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(completed, 1);
      expect(offers, 0);
      expect(
        vaultControl(VaultSemanticIds.homeConnectionWarning).hitTestable(),
        findsOneWidget,
      );
      await tester.tap(vaultControl(VaultSemanticIds.homeConnectionWarning));
      expect(offers, 1);
      expect(tester.getSize(find.byKey(const ValueKey('online'))), slot.size);
      warning.value = false;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      active.value = false;
      await tester.pump();
      active.value = true;
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1)),
      );
      await tester.pump();
      expect(completed, 1);
      expect(effects.listens, greaterThanOrEqualTo(2));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('Connect remains only the permanent Home shortcut', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final effects = _Effects();
    addTearDown(effects.samples.close);
    var connects = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 568),
            textScaler: TextScaler.linear(2),
          ),
          child: HomeContent(
            effects: effects,
            name: 'Public vault',
            avatar: const SizedBox.square(dimension: 40),
            onSettings: () {},
            onScan: () {},
            onConnect: () => connects++,
            onAddress: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final connect = vaultControl(VaultSemanticIds.homeConnectWallet);
    expect(connect, findsOneWidget);
    await tester.ensureVisible(connect);
    await tester.pumpAndSettle();
    await tester.tap(connect);
    expect(connects, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('Reduce Motion leaves no motion subscription or idle ticker', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final effects = _Effects();
    addTearDown(effects.samples.close);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(393, 852),
            disableAnimations: true,
          ),
          child: HomeContent(
            effects: effects,
            name: 'Vault 1',
            avatar: const SizedBox.square(dimension: 40),
            onSettings: () {},
            onScan: () {},
            onConnect: () {},
            onAddress: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(effects.listens, 0);
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('late camera admission cannot reset a newer Home attempt', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final effects = _Effects();
    addTearDown(effects.samples.close);
    final active = ValueNotifier(true);
    addTearDown(active.dispose);
    final first = Completer<void>();
    final second = Completer<void>();
    var scans = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ValueListenableBuilder<bool>(
          valueListenable: active,
          builder: (_, shown, _) => HomeVisibility(
            active: shown,
            child: HomeContent(
              effects: effects,
              name: 'Vault 1',
              avatar: const SizedBox.square(dimension: 40),
              onSettings: () {},
              onConnect: () {},
              onAddress: () {},
              onScan: () {
                scans++;
                return scans == 1
                    ? first.future
                    : scans == 2
                    ? second.future
                    : Future<void>.value();
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final scan = vaultControl(VaultSemanticIds.actionScanRequest);
    await tester.tap(scan);
    await tester.pump();
    expect(scans, 1);
    active.value = false;
    await tester.pump();
    active.value = true;
    await tester.pumpAndSettle();
    await tester.tap(scan);
    await tester.pump();
    expect(scans, 2);
    first.complete();
    await tester.pumpAndSettle();
    await tester.tap(scan);
    await tester.pump();
    expect(
      scans,
      2,
      reason: 'An older completion must not reopen the current admission',
    );
    second.complete();
    await tester.pumpAndSettle();
    await tester.tap(scan);
    await tester.pumpAndSettle();
    expect(scans, 3);
    await tester.pumpWidget(const SizedBox());
  });
}
