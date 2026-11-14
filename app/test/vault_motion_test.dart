import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/ui/vault_motion.dart';

void main() {
  _homeEntryMotionTests();
  group('iOS edge back', () {
    Future<void> pump(
      WidgetTester t, {
      TargetPlatform platform = TargetPlatform.iOS,
      bool enabled = true,
      required VoidCallback onBack,
      Widget child = const ColoredBox(color: Colors.white),
    }) => t.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: platform),
        home: VaultIosEdgeBack(
          key: ValueKey(platform),
          enabled: enabled,
          onBack: onBack,
          child: child,
        ),
      ),
    );

    testWidgets('commits at one third width or sufficient right velocity', (
      t,
    ) async {
      var backs = 0;
      await pump(t, onBack: () => backs++);
      final slow = await t.startGesture(const Offset(10, 200));
      await slow.moveBy(
        const Offset(280, 0),
        timeStamp: const Duration(seconds: 1),
      );
      await slow.up(timeStamp: const Duration(seconds: 2));
      expect(backs, 1);

      await t.flingFrom(const Offset(10, 300), const Offset(70, 0), 1200);
      expect(backs, 2);
    });

    testWidgets('uses exact release displacement at the slow one-third edge', (
      t,
    ) async {
      t.view.physicalSize = const Size(390, 844);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      var backs = 0;
      await pump(t, onBack: () => backs++);

      Future<void> slowDrag(double dx) async {
        final gesture = await t.startGesture(const Offset(10, 200));
        for (var step = 0; step < 10; step++) {
          await gesture.moveBy(Offset(dx / 10, 0));
          await t.pump(const Duration(milliseconds: 100));
        }
        await gesture.up();
      }

      await slowDrag(129);
      expect(backs, 0);
      await slowDrag(131);
      expect(backs, 1);

      final returning = await t.startGesture(const Offset(10, 300));
      await returning.moveBy(const Offset(-8, 0));
      await t.pump(const Duration(milliseconds: 500));
      await returning.moveBy(const Offset(137, 0));
      await t.pump(const Duration(milliseconds: 500));
      await returning.up();
      expect(backs, 1, reason: 'release displacement is 129, not 137');
    });

    testWidgets('rejects short, outside-edge and vertical drags', (t) async {
      var backs = 0;
      await pump(t, onBack: () => backs++);
      final short = await t.startGesture(const Offset(10, 200));
      await short.moveBy(const Offset(20, 0));
      await t.pump(const Duration(milliseconds: 500));
      await short.moveBy(const Offset(60, 0));
      await t.pump(const Duration(milliseconds: 500));
      await short.up();
      await t.dragFrom(const Offset(40, 200), const Offset(320, 0));
      expect(backs, 0);

      await pump(
        t,
        onBack: () => backs++,
        child: ListView(children: const [SizedBox(height: 1200)]),
      );
      await t.dragFrom(const Offset(10, 200), const Offset(20, 300));
      expect(backs, 0);
    });

    testWidgets('does not install edge back behavior on Android', (t) async {
      var backs = 0;
      await pump(t, platform: TargetPlatform.android, onBack: () => backs++);
      await t.dragFrom(const Offset(10, 200), const Offset(320, 0));
      expect(backs, 0);
    });

    testWidgets('outside-edge controls keep horizontal drag ownership', (
      t,
    ) async {
      var backs = 0, controlUpdates = 0;
      await pump(
        t,
        onBack: () => backs++,
        child: Align(
          alignment: Alignment.centerRight,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onHorizontalDragUpdate: (_) => controlUpdates++,
            child: const SizedBox(width: 200, height: 200),
          ),
        ),
      );
      await t.dragFrom(const Offset(700, 300), const Offset(-120, 0));
      expect(controlUpdates, greaterThan(0));
      expect(backs, 0);
    });

    testWidgets('focused text input blocks edge-back admission', (t) async {
      var backs = 0;
      await pump(
        t,
        onBack: () => backs++,
        child: const Material(
          child: Align(
            alignment: Alignment.topCenter,
            child: TextField(autofocus: true),
          ),
        ),
      );
      await t.pump();
      expect(FocusManager.instance.primaryFocus, isNotNull);
      await t.dragFrom(const Offset(10, 300), const Offset(320, 0));
      expect(backs, 0);
    });
  });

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
                  builder: (_, value, _) => VaultBodyReveal(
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
          child: VaultDelayedIndicator(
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
            builder: (_, value, _) => VaultPageTransition(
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
              builder: (_, value, _) => VaultPageTransition(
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
        expect(find.semantics.byLabel('Home action'), findsNothing);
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
            builder: (_, value, _) => VaultPageTransition(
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
            builder: (_, value, _) => VaultPageTransition(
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
            child: VaultDelayedIndicator(child: Text('Checking')),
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
            builder: (_, value, _) => VaultSectionStack(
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
            builder: (_, value, _) => VaultPageTransition(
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

void _homeEntryMotionTests() {
  for (final offset in [Offset.zero, const Offset(0, 24)]) {
    testWidgets(
      'Home entry uses specific offset $offset and completion fence',
      (t) async {
        final page = ValueNotifier(0);
        addTearDown(page.dispose);
        await t.pumpWidget(
          MaterialApp(
            home: ValueListenableBuilder(
              valueListenable: page,
              builder: (_, value, _) => VaultPageTransition(
                identity: value,
                retainOutgoing: value == 0,
                animate: value == 0,
                animateFrom: value == 1 ? 0 : null,
                entryOffset: offset,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: Builder(
                    builder: (context) => Text(
                      '$value:${VaultPageTransition.entryCompleteOf(context)}',
                      key: ValueKey('page-$value'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        final origin = t.getTopLeft(find.byKey(const ValueKey('page-0')));
        page.value = 1;
        await t.pump();
        expect(
          t.getTopLeft(find.byKey(const ValueKey('page-1'))),
          origin + offset,
        );
        expect(find.text('1:false'), findsOneWidget);
        await t.pump(const Duration(milliseconds: 110));
        final midpoint = t.getTopLeft(find.byKey(const ValueKey('page-1')));
        expect(midpoint.dx, origin.dx);
        expect(midpoint.dy, inInclusiveRange(origin.dy, origin.dy + offset.dy));
        expect(find.text('1:false'), findsOneWidget);
        // Same-identity model updates must not restart or change this entry.
        page.notifyListeners();
        await t.pump();
        expect(t.getTopLeft(find.byKey(const ValueKey('page-1'))), midpoint);
        await t.pump(const Duration(milliseconds: 110));
        expect(t.getTopLeft(find.byKey(const ValueKey('page-1'))), origin);
        expect(find.text('1:true'), findsOneWidget);
        await t.pumpAndSettle();
        expect(find.byKey(const ValueKey('page-0')), findsNothing);
      },
    );
  }

  testWidgets(
    'non-Home private continuation stays instant despite entry configuration',
    (t) async {
      final page = ValueNotifier(2);
      addTearDown(page.dispose);
      await t.pumpWidget(
        MaterialApp(
          home: ValueListenableBuilder(
            valueListenable: page,
            builder: (_, value, _) => VaultPageTransition(
              identity: value,
              retainOutgoing: false,
              animate: false,
              animateFrom: value == 1 ? 0 : null,
              entryOffset: const Offset(0, 24),
              child: Builder(
                builder: (context) => Text(
                  '$value:${VaultPageTransition.entryCompleteOf(context)}',
                ),
              ),
            ),
          ),
        ),
      );
      page.value = 1;
      await t.pump();
      expect(find.text('1:true'), findsOneWidget);
      expect(find.text('2:true'), findsNothing);
      expect(t.hasRunningAnimations, isFalse);
    },
  );

  testWidgets(
    'ordinary Home state survives its outgoing fade and quick reversal',
    (t) async {
      final page = ValueNotifier(0);
      addTearDown(page.dispose);
      await t.pumpWidget(
        MaterialApp(
          home: ValueListenableBuilder(
            valueListenable: page,
            builder: (_, value, _) => VaultPageTransition(
              identity: value,
              retainOutgoing: value == 0,
              animate: value == 0,
              animateFrom: value == 1 ? 0 : null,
              entryOffset: const Offset(0, 24),
              child: value == 0
                  ? StatefulBuilder(
                      key: const ValueKey('ordinary-state'),
                      builder: (_, _) => const Text('Home'),
                    )
                  : const Text('Private scan'),
            ),
          ),
        ),
      );
      final before = t.state(find.byKey(const ValueKey('ordinary-state')));
      page.value = 1;
      await t.pump();
      await t.pump(const Duration(milliseconds: 60));
      expect(
        t.state(find.byKey(const ValueKey('ordinary-state'))),
        same(before),
      );
      page.value = 0;
      await t.pump();
      expect(
        t.state(find.byKey(const ValueKey('ordinary-state'))),
        same(before),
      );
      expect(find.text('Private scan', skipOffstage: false), findsNothing);
      await t.pumpAndSettle();
    },
  );

  testWidgets('ordinary pages retain their horizontal default', (t) async {
    final page = ValueNotifier(0);
    addTearDown(page.dispose);
    await t.pumpWidget(
      MaterialApp(
        home: ValueListenableBuilder(
          valueListenable: page,
          builder: (_, value, _) => VaultPageTransition(
            identity: value,
            retainOutgoing: true,
            child: Align(
              alignment: Alignment.topLeft,
              child: Text('Page $value'),
            ),
          ),
        ),
      ),
    );
    final origin = t.getTopLeft(find.text('Page 0'));
    page.value = 1;
    await t.pump();
    expect(t.getTopLeft(find.text('Page 1')), origin + const Offset(24, 0));
    await t.pumpAndSettle();
  });
}
