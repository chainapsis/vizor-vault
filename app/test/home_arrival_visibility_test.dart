import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/home/native/home_presentation_client.dart';
import 'package:vizor_vault/features/home/screens/home_content.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';

class _Effects implements HomePresentationClient {
  var consumed = false;
  var writes = 0;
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
  @override
  Future<bool> connectBannerConsumed() async => consumed;
  @override
  Future<void> consumeConnectBanner() async {
    consumed = true;
    writes++;
  }
}

void main() {
  testWidgets(
    'concealed first Home waits; warning precedes actual banner consumption',
    (tester) async {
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
      expect(effects.writes, 0);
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
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(completed, 1);
      expect(offers, 1);
      expect(
        vaultControl(VaultSemanticIds.homeConnectionWarning).hitTestable(),
        findsOneWidget,
      );
      expect(tester.getSize(find.byKey(const ValueKey('online'))), slot.size);
      expect(effects.writes, 0);
      warning.value = false;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(effects.writes, 1);
      active.value = false;
      await tester.pump();
      active.value = true;
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1)),
      );
      await tester.pump();
      expect(completed, 1);
      expect(effects.writes, 1);
      expect(effects.listens, greaterThanOrEqualTo(2));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('banner below the viewport waits until scrolled into view', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final effects = _Effects();
    addTearDown(effects.samples.close);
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
            onConnect: () {},
            onAddress: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(effects.writes, 0);
    final banner = find.byWidgetPredicate(
      (widget) =>
          widget is Semantics &&
          widget.properties.identifier == 'vault.home.connect_banner',
    );
    await tester.ensureVisible(banner);
    await tester.pumpAndSettle();
    expect(effects.writes, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('Reduce Motion consumes a visible banner with no idle ticker', (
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
    expect(effects.writes, 1);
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
    final effects = _Effects()..consumed = true;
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
