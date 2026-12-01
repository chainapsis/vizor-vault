import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/design_tokens.dart';
import 'package:vizor_vault/features/scanning/widgets/shared_scan_layout.dart';

class _ViewfinderRig {
  double? progress;
  bool verifying = false, reduced = false, ticking = true;
  bool fullScreen = true, address = false;
  var cancellations = 0;
  var progressCompletions = 0;
  var configured = false;

  Future<void> mount(WidgetTester tester) async {
    if (!configured) {
      configured = true;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
    }
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: MediaQuery(
          data: MediaQueryData(
            size: const Size(390, 844),
            disableAnimations: reduced,
          ),
          child: TickerMode(
            enabled: ticking,
            child: SharedScanViewport(
              fullScreen: fullScreen,
              addressViewfinder: address,
              maxSide: 390,
              maxHeight: 844,
              title: 'Scan a request',
              message: 'Point your camera at the request',
              camera: Semantics(
                label: 'Private camera surface',
                child: const SizedBox.expand(key: ValueKey('camera-resource')),
              ),
              progress: progress,
              verifying: verifying,
              onProgressComplete: () => progressCompletions++,
              closeControl: TextButton(
                onPressed: () => cancellations++,
                child: const Text('Cancel'),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

double _bracketScale(WidgetTester tester) => tester
    .widget<Transform>(
      find.byKey(const ValueKey('scan-viewfinder-bracket-scale')),
    )
    .transform
    .entry(0, 0);

double _bracketOpacity(WidgetTester tester) => tester
    .widget<Opacity>(
      find.byKey(const ValueKey('scan-viewfinder-bracket-opacity')),
    )
    .opacity;

double _textOpacity(WidgetTester tester, String text) => tester
    .widget<Opacity>(
      find.ancestor(of: find.text(text), matching: find.byType(Opacity)),
    )
    .opacity;

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });

  testWidgets('request entry shares the source clock without moving camera', (
    tester,
  ) async {
    final rig = _ViewfinderRig();
    await rig.mount(tester);
    final camera = find.byKey(const ValueKey('camera-resource'));
    final square = find.byKey(const ValueKey('scan-viewport-square'));
    final cameraElement = tester.element(camera);
    final cameraBounds = tester.getRect(camera);
    final windowBounds = tester.getRect(square);
    final promptTop = tester.getTopLeft(find.text('Scan a request')).dy;
    final cancelTop = tester.getTopLeft(find.text('Cancel')).dy;
    var previous = 0;
    for (final ms in [0, 80, 260, 320, 450, 576, 640, 720, 801]) {
      await tester.pump(Duration(milliseconds: ms - previous));
      previous = ms;
      final entry = (ms / 800).clamp(0.0, 1.0);
      final brackets = const Interval(
        .1,
        .72,
        curve: VaultMotion.easeOut,
      ).transform(entry);
      expect(_bracketOpacity(tester), closeTo(brackets, .001));
      expect(_bracketScale(tester), closeTo(1.15 - .15 * brackets, .001));
      expect(
        _textOpacity(tester, 'Scan a request'),
        closeTo(
          const Interval(.325, .8, curve: VaultMotion.easeOut).transform(entry),
          .001,
        ),
      );
      expect(
        _textOpacity(tester, 'Cancel'),
        closeTo(
          const Interval(.4, .9, curve: VaultMotion.easeOut).transform(entry),
          .001,
        ),
      );
      expect(tester.element(camera), same(cameraElement));
      expect(tester.getRect(camera), cameraBounds);
      expect(tester.getRect(square), windowBounds);
      expect(rig.progressCompletions, 0);
      expect(rig.cancellations, 0);
    }
    expect(promptTop - tester.getTopLeft(find.text('Scan a request')).dy, 6);
    expect(cancelTop - tester.getTopLeft(find.text('Cancel')).dy, 12);
    await tester.pump(); // Start the first looking tick after entry completes.
    await tester.pump(const Duration(milliseconds: 900));
    expect(_bracketScale(tester), closeTo(1.01, .001));
    await tester.pump(const Duration(milliseconds: 900));
    expect(_bracketScale(tester), closeTo(1.02, .001));
    await tester.pump(const Duration(milliseconds: 900));
    expect(_bracketScale(tester), closeTo(1.01, .001));
    expect(tester.getRect(camera), cameraBounds);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('native progress settles brackets without advancing scan', (
    tester,
  ) async {
    final rig = _ViewfinderRig();
    await rig.mount(tester);
    await tester.pump(const Duration(milliseconds: 801));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    final scale = _bracketScale(tester);
    expect(scale, greaterThan(1));
    final camera = tester.element(
      find.byKey(const ValueKey('camera-resource')),
    );
    rig.progress = .25;
    await rig.mount(tester);
    expect(
      _bracketScale(tester),
      scale,
      reason: 'Reading starts continuously.',
    );
    expect(
      tester
          .widget<SharedScanViewport>(find.byType(SharedScanViewport))
          .displayPercent,
      25,
    );
    await tester.pump(const Duration(milliseconds: 130));
    final breath = Curves.easeInOut.transform(
      .5 * (1 - VaultMotion.easeOut.transform(.5)),
    );
    final lock = VaultMotion.easeOut.transform(.5);
    expect(
      _bracketScale(tester),
      closeTo((1 + .02 * breath) * (1 - .05 * lock), .001),
    );
    await tester.pump(const Duration(milliseconds: 131));
    expect(_bracketScale(tester), closeTo(.95, .001));
    expect(rig.progressCompletions, 0);
    expect(rig.cancellations, 0);
    expect(
      tester.element(find.byKey(const ValueKey('camera-resource'))),
      same(camera),
    );
    rig.verifying = true;
    await rig.mount(tester);
    await tester.pump(const Duration(milliseconds: 300));
    expect(_bracketScale(tester), closeTo(.95, .001));
    expect(
      find.byKey(const ValueKey('shared-scan-verifying-indicator')),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('reduced motion fixes geometry and preserves task semantics', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      final rig = _ViewfinderRig()..reduced = true;
      await rig.mount(tester);
      final promptTop = tester.getTopLeft(find.text('Scan a request')).dy;
      final cancelTop = tester.getTopLeft(find.text('Cancel')).dy;
      expect(find.bySemanticsLabel('Scan a request'), findsOneWidget);
      expect(find.bySemanticsLabel('Cancel'), findsOneWidget);
      expect(find.bySemanticsLabel('Private camera surface'), findsNothing);
      expect(_bracketScale(tester), 1);
      await tester.pumpAndSettle();
      expect(_bracketScale(tester), 1);
      expect(tester.getTopLeft(find.text('Scan a request')).dy, promptTop);
      expect(tester.getTopLeft(find.text('Cancel')).dy, cancelTop);
      rig.progress = .5;
      await rig.mount(tester);
      await tester.pumpAndSettle();
      expect(_bracketScale(tester), 1);
      await tester.tap(find.text('Cancel'));
      expect(rig.cancellations, 1);
      expect(rig.progressCompletions, 0);
      expect(tester.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('lifecycle and ticker concealment stop public looking motion', (
    tester,
  ) async {
    final rig = _ViewfinderRig();
    await rig.mount(tester);
    await tester.pump(const Duration(milliseconds: 801));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    final scale = _bracketScale(tester);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump(const Duration(seconds: 3));
    expect(_bracketScale(tester), scale);
    expect(tester.hasRunningAnimations, isFalse);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(_bracketScale(tester), isNot(scale));
    rig.ticking = false;
    await rig.mount(tester);
    final hiddenScale = _bracketScale(tester);
    await tester.pump(const Duration(seconds: 3));
    expect(_bracketScale(tester), hiddenScale);
    expect(tester.hasRunningAnimations, isFalse);
    rig.progress = .4;
    await rig.mount(tester);
    expect(_bracketScale(tester), hiddenScale);
    rig.ticking = true;
    await rig.mount(tester);
    await tester.pump(const Duration(milliseconds: 261));
    expect(_bracketScale(tester), closeTo(.95, .001));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  for (final address in [false, true]) {
    testWidgets('non-request viewport address=$address stays static', (
      tester,
    ) async {
      final rig = _ViewfinderRig()
        ..fullScreen = address
        ..address = address;
      await rig.mount(tester);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('scan-viewfinder-bracket-scale')),
        findsNothing,
      );
      expect(tester.hasRunningAnimations, isFalse);
      expect(tester.takeException(), isNull);
    });
  }
}
