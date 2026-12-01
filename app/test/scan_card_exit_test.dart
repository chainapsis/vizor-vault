import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/motion/scan_card_transition.dart';

class _ExitHost extends StatefulWidget {
  const _ExitHost({super.key});
  @override
  State<_ExitHost> createState() => _ExitHostState();
}

class _ExitHostState extends State<_ExitHost> {
  final transition = GlobalKey<ScanCardTransitionState>();
  bool ticking = true;
  bool reduced = false;

  void pauseTicker() => setState(() => ticking = false);
  void reduceMotion() => setState(() => reduced = true);

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
        child: TickerMode(
          enabled: ticking,
          child: ScanCardTransition(
            key: transition,
            backdrop: const ColoredBox(color: Colors.white),
            card: (_, cameraReady) => ColoredBox(
              key: const ValueKey('exit-test-card'),
              color: cameraReady ? Colors.red : Colors.black,
            ),
          ),
        ),
      ),
    ),
  );
}

Future<_ExitHostState> _mount(WidgetTester tester) async {
  final host = GlobalKey<_ExitHostState>();
  await tester.pumpWidget(_ExitHost(key: host));
  await tester.pumpAndSettle();
  return host.currentState!;
}

double _opacity(WidgetTester tester, String key) =>
    tester.widget<FadeTransition>(find.byKey(ValueKey(key))).opacity.value;

void main() {
  setUp(
    () => TestWidgetsFlutterBinding.ensureInitialized()
        .handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  testWidgets('closing during entry never admits the camera surface', (
    tester,
  ) async {
    final key = GlobalKey<_ExitHostState>();
    await tester.pumpWidget(_ExitHost(key: key));
    await tester.pump(const Duration(milliseconds: 100));
    final card = find.byKey(const ValueKey('exit-test-card'));
    final bounds = tester.getRect(card);
    final opacity = _opacity(tester, 'scan-card-opacity');
    expect(tester.widget<ColoredBox>(card).color, Colors.black);
    final close = key.currentState!.transition.currentState!.close();
    await tester.pump();
    expect(_opacity(tester, 'scan-card-opacity'), opacity);
    await tester.pump(const Duration(milliseconds: 201));
    await close;
    expect(_opacity(tester, 'scan-card-opacity'), 0);
    expect(_opacity(tester, 'scan-card-scrim'), 0);
    expect(tester.getRect(card), bounds);
    expect(tester.widget<ColoredBox>(card).color, Colors.black);
    expect(tester.takeException(), isNull);
  });

  for (final elapsed in [80, 160]) {
    testWidgets('dispose at exit ${elapsed}ms completes the close hook', (
      tester,
    ) async {
      final host = await _mount(tester);
      var done = false;
      final close = host.transition.currentState!.close().then(
        (_) => done = true,
      );
      await tester.pump();
      await tester.pump(Duration(milliseconds: elapsed));
      expect(done, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(done, isTrue);
      await close;
      expect(tester.takeException(), isNull);
    });

    for (final lifecycle in [
      AppLifecycleState.inactive,
      AppLifecycleState.paused,
    ]) {
      testWidgets('$lifecycle at exit ${elapsed}ms completes the close hook', (
        tester,
      ) async {
        final host = await _mount(tester);
        var done = false;
        final close = host.transition.currentState!.close().then(
          (_) => done = true,
        );
        await tester.pump();
        await tester.pump(Duration(milliseconds: elapsed));
        expect(done, isFalse);
        tester.binding.handleAppLifecycleStateChanged(lifecycle);
        await tester.pump();
        expect(done, isTrue);
        await close;
        await tester.pumpWidget(const SizedBox.shrink());
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets(
      'reduced motion at exit ${elapsed}ms keeps fades and completes',
      (tester) async {
        final host = await _mount(tester);
        var done = false;
        final close = host.transition.currentState!.close().then(
          (_) => done = true,
        );
        await tester.pump();
        await tester.pump(Duration(milliseconds: elapsed));
        expect(done, isFalse);
        final card = _opacity(tester, 'scan-card-opacity');
        final scrim = _opacity(tester, 'scan-card-scrim');
        host.reduceMotion();
        await tester.pump();
        expect(_opacity(tester, 'scan-card-opacity'), card);
        expect(_opacity(tester, 'scan-card-scrim'), scrim);
        expect(scrim, card);
        await tester.pump(Duration(milliseconds: 200 - elapsed));
        expect(_opacity(tester, 'scan-card-opacity'), 0);
        expect(_opacity(tester, 'scan-card-scrim'), 0);
        await tester.pump(const Duration(milliseconds: 1));
        expect(done, isTrue);
        await close;
        expect(_opacity(tester, 'scan-card-opacity'), 0);
        expect(_opacity(tester, 'scan-card-scrim'), 0);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'muted ticker at exit ${elapsed}ms cannot extend the 440ms deadline',
      (tester) async {
        final host = await _mount(tester);
        var done = false;
        final close = host.transition.currentState!.close().then(
          (_) => done = true,
        );
        await tester.pump();
        await tester.pump(Duration(milliseconds: elapsed));
        host.pauseTicker();
        await tester.pump();
        try {
          await tester.pump(Duration(milliseconds: 439 - elapsed));
          expect(done, isFalse);
          await tester.pump(const Duration(milliseconds: 1));
          expect(done, isTrue);
          expect(_opacity(tester, 'scan-card-opacity'), 0);
          expect(_opacity(tester, 'scan-card-scrim'), 0);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await close;
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'a second close shares the first future and its original deadline',
    (tester) async {
      final host = await _mount(tester);
      final first = host.transition.currentState!.close();
      var done = false;
      first.then((_) => done = true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      final card = _opacity(tester, 'scan-card-opacity');
      final second = host.transition.currentState!.close();
      expect(identical(first, second), isTrue);
      await tester.pump();
      expect(_opacity(tester, 'scan-card-opacity'), card);
      await tester.pump(const Duration(milliseconds: 120));
      expect(_opacity(tester, 'scan-card-opacity'), 0);
      await tester.pump(const Duration(milliseconds: 1));
      expect(done, isTrue);
      await Future.wait([first, second]);
      expect(_opacity(tester, 'scan-card-scrim'), 0);
      expect(tester.takeException(), isNull);
    },
  );
}
