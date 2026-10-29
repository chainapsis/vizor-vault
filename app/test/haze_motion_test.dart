import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/ui/haze_motion.dart';

void main() {
  testWidgets('body changes keep the header dock and current scroll offset', (
    t,
  ) async {
    final state = ValueNotifier(0);
    final scroll = ScrollController();
    addTearDown(state.dispose);
    addTearDown(scroll.dispose);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          appBar: AppBar(title: const Text('Fixed header')),
          bottomNavigationBar: const SizedBox(
            height: 56,
            child: Text('Fixed dock'),
          ),
          body: SingleChildScrollView(
            controller: scroll,
            child: Column(
              children: [
                const SizedBox(height: 600),
                ValueListenableBuilder(
                  valueListenable: state,
                  builder: (_, value, _) => HazeBodyReveal(
                    identity: value,
                    child: Text('Status $value'),
                  ),
                ),
                const SizedBox(height: 600),
              ],
            ),
          ),
        ),
      ),
    );
    scroll.jumpTo(400);
    await t.pump();
    final header = t.getRect(find.text('Fixed header'));
    final dock = t.getRect(find.text('Fixed dock'));
    state.value = 1;
    await t.pump();
    expect(find.text('Status 0', skipOffstage: false), findsNothing);
    expect(find.text('Status 1'), findsOneWidget);
    expect(scroll.offset, 400);
    expect(t.getRect(find.text('Fixed header')), header);
    expect(t.getRect(find.text('Fixed dock')), dock);
    await t.pumpAndSettle();
  });
  testWidgets('loading switches to a static indicator when motion is reduced', (
    t,
  ) async {
    addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await t.pumpWidget(
      const MaterialApp(
        home: SizedBox.square(
          dimension: 36,
          child: HazeDelayedIndicator(
            reducedChild: Text('Static activity'),
            child: Text('Animated activity'),
          ),
        ),
      ),
    );
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('Animated activity'), findsOneWidget);
    t.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    await t.pump();
    expect(find.text('Animated activity'), findsNothing);
    expect(find.text('Static activity'), findsOneWidget);
  });
  testWidgets(
    'private departure removes its subtree in the first changed frame',
    (t) async {
      final page = ValueNotifier(0);
      addTearDown(page.dispose);
      await t.pumpWidget(
        MaterialApp(
          home: ValueListenableBuilder(
            valueListenable: page,
            builder: (_, value, _) => HazePageTransition(
              identity: value,
              retainOutgoing: value != 0,
              animate: value != 0,
              child: Text(value == 0 ? 'Public address fixture' : 'Home'),
            ),
          ),
        ),
      );
      page.value = 1;
      await t.pump();
      expect(
        find.text('Public address fixture', skipOffstage: false),
        findsNothing,
      );
      expect(find.text('Home'), findsOneWidget);
      await t.pumpAndSettle();
    },
  );

  testWidgets(
    'ordinary outgoing controls lose input and semantics during reversal',
    (t) async {
      final semantics = t.ensureSemantics();
      final page = ValueNotifier(0);
      var homeTaps = 0, settingsTaps = 0;
      try {
        await t.pumpWidget(
          MaterialApp(
            home: ValueListenableBuilder(
              valueListenable: page,
              builder: (_, value, _) => HazePageTransition(
                identity: value,
                retainOutgoing: true,
                reverse: value == 0,
                child: Scaffold(
                  body: Align(
                    alignment: value == 0
                        ? Alignment.topLeft
                        : Alignment.bottomRight,
                    child: TextButton(
                      onPressed: () {
                        if (value == 0) {
                          homeTaps++;
                        } else {
                          settingsTaps++;
                        }
                      },
                      child: Text(
                        value == 0 ? 'Home action' : 'Settings action',
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        final oldPoint = t.getCenter(find.text('Home action'));
        page.value = 1;
        await t.pump();
        await t.pump(const Duration(milliseconds: 80));
        expect(find.text('Home action'), findsOneWidget);
        expect(find.bySemanticsLabel('Home action'), findsNothing);
        await t.tapAt(oldPoint);
        expect(homeTaps, 0);
        await t.tap(find.text('Settings action'));
        expect(settingsTaps, 1);
        page.value = 0;
        await t.pump();
        page.value = 1;
        await t.pump();
        await t.pumpAndSettle();
        expect(find.text('Home action', skipOffstage: false), findsNothing);
        await t.tap(find.text('Settings action'));
        expect(settingsTaps, 2);
        expect(t.takeException(), isNull);
      } finally {
        semantics.dispose();
        page.dispose();
      }
    },
  );

  testWidgets('reduced motion has no outgoing ordinary page or translation', (
    t,
  ) async {
    final page = ValueNotifier(0);
    addTearDown(page.dispose);
    await t.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: ValueListenableBuilder(
            valueListenable: page,
            builder: (_, value, _) => HazePageTransition(
              identity: value,
              retainOutgoing: true,
              child: Text('Page $value'),
            ),
          ),
        ),
      ),
    );
    page.value = 1;
    await t.pump();
    expect(find.text('Page 0', skipOffstage: false), findsNothing);
    expect(find.text('Page 1'), findsOneWidget);
    expect(t.hasRunningAnimations, isFalse);
  });

  testWidgets(
    'reduced motion enabled during navigation retires the outgoing page',
    (t) async {
      final page = ValueNotifier(0);
      addTearDown(page.dispose);
      addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
      await t.pumpWidget(
        MaterialApp(
          home: ValueListenableBuilder(
            valueListenable: page,
            builder: (_, value, _) => HazePageTransition(
              identity: value,
              retainOutgoing: true,
              child: Text('Page $value'),
            ),
          ),
        ),
      );
      page.value = 1;
      await t.pump();
      await t.pump(const Duration(milliseconds: 70));
      expect(find.text('Page 0'), findsOneWidget);
      t.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(reduceMotion: true);
      await t.pump();
      expect(find.text('Page 0', skipOffstage: false), findsNothing);
      expect(t.hasRunningAnimations, isFalse);
    },
  );

  testWidgets('indicator waits 300ms without moving its reserved slot', (
    t,
  ) async {
    await t.pumpWidget(
      const MaterialApp(
        home: Center(
          child: SizedBox.square(
            key: ValueKey('reserved-slot'),
            dimension: 36,
            child: HazeDelayedIndicator(child: Text('Checking')),
          ),
        ),
      ),
    );
    final rect = t.getRect(find.byKey(const ValueKey('reserved-slot')));
    expect(find.text('Checking'), findsNothing);
    await t.pump(const Duration(milliseconds: 299));
    expect(find.text('Checking'), findsNothing);
    await t.pump(const Duration(milliseconds: 1));
    expect(find.text('Checking'), findsOneWidget);
    expect(t.getRect(find.byKey(const ValueKey('reserved-slot'))), rect);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'Home and Settings keep mounted state after navigation and reversal',
    (t) async {
      final index = ValueNotifier(0);
      var starts = 0, disposals = 0;
      addTearDown(index.dispose);
      await t.pumpWidget(
        MaterialApp(
          home: ValueListenableBuilder(
            valueListenable: index,
            builder: (_, value, _) => HazeSectionStack(
              index: value,
              children: [
                _MountProbe(
                  onStart: () => starts++,
                  onDispose: () => disposals++,
                ),
                const Text('Settings'),
              ],
            ),
          ),
        ),
      );
      expect(starts, 1);
      index.value = 1;
      await t.pump();
      await t.pump(const Duration(milliseconds: 70));
      index.value = 0;
      await t.pump();
      await t.pumpAndSettle();
      expect(starts, 1);
      expect(disposals, 0);
      await t.pumpWidget(const SizedBox.shrink());
      expect(disposals, 1);
    },
  );

  testWidgets(
    'inactive navigation finishes without retaining an outgoing page',
    (t) async {
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final page = ValueNotifier(0);
      addTearDown(page.dispose);
      addTearDown(
        () =>
            t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
      );
      await t.pumpWidget(
        MaterialApp(
          home: ValueListenableBuilder(
            valueListenable: page,
            builder: (_, value, _) => HazePageTransition(
              identity: value,
              retainOutgoing: true,
              child: Text('Page $value'),
            ),
          ),
        ),
      );
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      page.value = 1;
      await t.pump();
      expect(find.text('Page 0', skipOffstage: false), findsNothing);
      expect(find.text('Page 1'), findsOneWidget);
    },
  );
}

class _MountProbe extends StatefulWidget {
  const _MountProbe({required this.onStart, required this.onDispose});
  final VoidCallback onStart, onDispose;
  @override
  State<_MountProbe> createState() => _MountProbeState();
}

class _MountProbeState extends State<_MountProbe> {
  @override
  void initState() {
    super.initState();
    widget.onStart();
  }

  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const Text('Home');
}
