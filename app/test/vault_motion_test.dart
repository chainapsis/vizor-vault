import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/design_tokens.dart';
import 'package:vizor_vault/core/design/motion/vault_motion.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';

void main() {
  _homeEntryMotionTests();
  testWidgets('reduced motion follows its settings, not a moving keyboard', (
    t,
  ) async {
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final built = <bool>[];
    await t.pumpWidget(
      Builder(
        builder: (context) {
          built.add(VaultMotion.reduced(context));
          return const SizedBox();
        },
      ),
    );
    for (final inset in [80.0, 200.0, 320.0, 0.0]) {
      t.view.viewInsets = FakeViewPadding(bottom: inset);
      await t.pump();
    }
    expect(built, [false]);

    for (final (features, reduced) in [
      (const FakeAccessibilityFeatures(disableAnimations: true), true),
      (const FakeAccessibilityFeatures(), false),
      (const FakeAccessibilityFeatures(accessibleNavigation: true), true),
      (const FakeAccessibilityFeatures(), false),
      (const FakeAccessibilityFeatures(reduceMotion: true), true),
    ]) {
      t.platformDispatcher.accessibilityFeaturesTestValue = features;
      await t.pump();
      expect(built.removeLast(), reduced);
    }
    expect(built, [false]);
  });
  group('iOS edge back', () {
    Future<void> pump(
      WidgetTester t, {
      TargetPlatform platform = TargetPlatform.iOS,
      TextDirection direction = TextDirection.ltr,
      bool enabled = true,
      required VoidCallback onBack,
      Widget child = const ColoredBox(color: Colors.white),
    }) => t.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light, platform: platform),
        home: Directionality(
          textDirection: direction,
          child: VaultIosEdgeBack(
            key: ValueKey(platform),
            enabled: enabled,
            onBack: onBack,
            child: child,
          ),
        ),
      ),
    );

    testWidgets('commits at source travel or a shorter forward flick', (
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

    testWidgets('uses exact release displacement at the 64 point boundary', (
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

      await slowDrag(63);
      expect(backs, 0);
      await slowDrag(65);
      expect(backs, 1);

      final returning = await t.startGesture(const Offset(10, 300));
      await returning.moveBy(const Offset(-8, 0));
      await t.pump(const Duration(milliseconds: 500));
      await returning.moveBy(const Offset(71, 0));
      await t.pump(const Duration(milliseconds: 500));
      await returning.up();
      expect(backs, 1, reason: 'release displacement is 63, not 71');
    });

    testWidgets('rejects short, outside-edge and vertical drags', (t) async {
      var backs = 0;
      await pump(t, onBack: () => backs++);
      final short = await t.startGesture(const Offset(10, 200));
      await short.moveBy(const Offset(20, 0));
      await t.pump(const Duration(milliseconds: 500));
      await short.moveBy(const Offset(40, 0));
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

    testWidgets('a reversed release cancels after sufficient outward travel', (
      t,
    ) async {
      var backs = 0;
      await pump(t, onBack: () => backs++);
      final gesture = await t.startGesture(const Offset(10, 200));
      await gesture.moveBy(
        const Offset(160, 0),
        timeStamp: const Duration(milliseconds: 500),
      );
      for (var step = 1; step <= 6; step++) {
        await gesture.moveBy(
          const Offset(-12, 0),
          timeStamp: Duration(milliseconds: 500 + step * 10),
        );
      }
      await gesture.up(timeStamp: const Duration(milliseconds: 565));
      expect(backs, 0, reason: 'moving back to the edge changes the intent');
    });

    testWidgets('cancelled and disabled gestures do not invoke Back', (
      t,
    ) async {
      var backs = 0;
      await pump(t, onBack: () => backs++);
      final cancelled = await t.startGesture(const Offset(10, 200));
      await cancelled.moveBy(const Offset(180, 0));
      await cancelled.cancel();
      expect(backs, 0);
      final disabled = await t.startGesture(const Offset(10, 200));
      await disabled.moveBy(const Offset(180, 0));
      await pump(t, enabled: false, onBack: () => backs++);
      await disabled.up();
      expect(backs, 0);
    });

    testWidgets('RTL uses the trailing physical edge and outward direction', (
      t,
    ) async {
      t.view.physicalSize = const Size(390, 844);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      var backs = 0;
      await pump(t, direction: TextDirection.rtl, onBack: () => backs++);
      final gesture = await t.startGesture(const Offset(380, 200));
      await gesture.moveBy(const Offset(-65, 0));
      await t.pump(const Duration(milliseconds: 500));
      await gesture.up();
      expect(backs, 1);
      await t.dragFrom(const Offset(10, 200), const Offset(100, 0));
      expect(backs, 1);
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

    testWidgets('focused secret input blocks edge-back admission', (t) async {
      var backs = 0;
      final controller = VaultPasswordController();
      final focus = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focus.dispose);
      await pump(
        t,
        onBack: () => backs++,
        child: Material(
          child: Align(
            alignment: Alignment.topCenter,
            child: VaultSecretTextField(
              label: 'Password',
              controller: controller,
              enabled: true,
              focusNode: focus,
              useVaultKeyboard: true,
            ),
          ),
        ),
      );
      focus.requestFocus();
      await t.pump();
      expect(focus.hasFocus, isTrue);
      await t.dragFrom(const Offset(10, 300), const Offset(320, 0));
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

  testWidgets('a cut drops outgoing controls and their semantics immediately', (
    t,
  ) async {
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
                    child: Text(value == 0 ? 'Home action' : 'Settings action'),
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
      expect(find.text('Home action', skipOffstage: false), findsNothing);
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
  });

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
    expect(t.hasRunningAnimations, isTrue);
    await t.pumpAndSettle();
  });

  testWidgets(
    'enabling reduced motion during entry ends the in-flight reveal',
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

              child: Text('Page $value'),
            ),
          ),
        ),
      );
      page.value = 1;
      await t.pump();
      await t.pump(const Duration(milliseconds: 70));
      expect(find.text('Page 0'), findsNothing);
      t.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(reduceMotion: true);
      await t.pump();
      expect(find.text('Page 0', skipOffstage: false), findsNothing);
      expect(t.hasRunningAnimations, isFalse);
    },
  );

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
  for (final reduced in [false, true]) {
    testWidgets(
      'route cuts and reveals in reading order, reduce motion=$reduced',
      (t) async {
        final page = ValueNotifier(0);
        addTearDown(page.dispose);
        await t.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(disableAnimations: reduced),
              child: ValueListenableBuilder(
                valueListenable: page,
                builder: (_, value, _) => VaultPageTransition(
                  identity: value,
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Builder(
                          builder: (context) => Text(
                            '$value:${VaultPageTransition.entryCompleteOf(context)}',
                            key: ValueKey('page-$value'),
                          ),
                        ),
                        for (var i = 0; i < 3; i++)
                          VaultEntryRegion(index: i, child: Text('Section $i')),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        final origin = t.getTopLeft(find.text('Section 0'));
        page.value = 1;
        await t.pump();
        expect(find.text('0:true', skipOffstage: false), findsNothing);
        expect(find.text('1:true'), findsOneWidget);
        expect(
          t.getTopLeft(find.text('Section 0')),
          origin + Offset(0, reduced ? 0 : 10),
        );
        await t.pump(const Duration(milliseconds: 16));
        await t.pump(const Duration(milliseconds: 16));
        final first = t.getTopLeft(find.text('Section 0'));
        final lastDy = t.getTopLeft(find.text('Section 2')).dy;
        if (reduced) {
          expect(first, origin);
        } else {
          expect(first.dy, lessThan(origin.dy + 10));
          expect(lastDy, greaterThan(first.dy));
        }
        page.notifyListeners();
        await t.pump();
        expect(t.getTopLeft(find.text('Section 0')), first);
        await t.pumpAndSettle();
        expect(t.getTopLeft(find.text('Section 0')), origin);
      },
    );
  }

  testWidgets('private continuation cuts without waiting for page motion', (
    t,
  ) async {
    final page = ValueNotifier(0);
    addTearDown(page.dispose);
    await t.pumpWidget(
      MaterialApp(
        home: ValueListenableBuilder(
          valueListenable: page,
          builder: (_, value, _) => VaultPageTransition(
            identity: value,
            instant: value == 1,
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
    expect(find.text('0:true'), findsNothing);
    expect(t.hasRunningAnimations, isFalse);
  });

  testWidgets('neither a cut nor its reverse retains obsolete visual state', (
    t,
  ) async {
    final page = ValueNotifier(0);
    addTearDown(page.dispose);
    var mounts = 0, disposals = 0;
    await t.pumpWidget(
      MaterialApp(
        home: ValueListenableBuilder(
          valueListenable: page,
          builder: (_, value, _) => VaultPageTransition(
            identity: value,
            child: value == 0
                ? _MountProbe(
                    onStart: () => mounts++,
                    onDispose: () => disposals++,
                  )
                : const Text('Private scan'),
          ),
        ),
      ),
    );
    page.value = 1;
    await t.pump();
    expect(disposals, 1);
    expect(find.text('Home', skipOffstage: false), findsNothing);
    page.value = 0;
    await t.pump();
    expect(mounts, 2);
    expect(find.text('Private scan', skipOffstage: false), findsNothing);
    await t.pumpAndSettle();
  });

  testWidgets(
    'ordinary pages keep their layout origin until the reveal settles',
    (t) async {
      final page = ValueNotifier(0);
      addTearDown(page.dispose);
      await t.pumpWidget(
        MaterialApp(
          home: ValueListenableBuilder(
            valueListenable: page,
            builder: (_, value, _) => VaultPageTransition(
              identity: value,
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
      expect(t.getTopLeft(find.text('Page 1')), origin);
      await t.pump(VaultMotion.entrance);
      expect(t.getTopLeft(find.text('Page 1')), origin);
    },
  );
}
