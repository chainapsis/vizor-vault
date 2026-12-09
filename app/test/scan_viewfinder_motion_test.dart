import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/design_tokens.dart';
import 'package:vizor_vault/features/scanning/widgets/shared_scan_layout.dart';

class _ViewfinderRig {
  double? progress;
  Size size = const Size(390, 844);
  double textScale = 1;
  String title = 'Scan a request';
  bool verifying = false, reduced = false, ticking = true;
  bool fullScreen = true, address = false;
  var cancellations = 0;
  var progressCompletions = 0;
  var configured = false;

  Future<void> mount(WidgetTester tester) async {
    if (!configured) {
      configured = true;
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
    }
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: MediaQuery(
          data: MediaQueryData(
            size: size,
            textScaler: TextScaler.linear(textScale),
            disableAnimations: reduced,
          ),
          child: TickerMode(
            enabled: ticking,
            child: SharedScanViewport(
              fullScreen: fullScreen,
              addressViewfinder: address,
              maxSide: size.width,
              maxHeight: size.height,
              title: title,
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
      findsNothing,
    );
    expect(find.text('${ScreenCopy.checkingRequest}…'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('scan-progress-follower')),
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

  testWidgets('address brackets share the request entry and reading motion', (
    tester,
  ) async {
    final rig = _ViewfinderRig()..address = true;
    await rig.mount(tester);
    final camera = tester.element(
      find.byKey(const ValueKey('camera-resource')),
    );
    final bounds = tester.getRect(
      find.byKey(const ValueKey('camera-resource')),
    );
    var previous = 0;
    for (final ms in [0, 80, 260, 576, 801]) {
      await tester.pump(Duration(milliseconds: ms - previous));
      previous = ms;
      final entry = const Interval(
        .1,
        .72,
        curve: VaultMotion.easeOut,
      ).transform((ms / 800).clamp(0.0, 1.0));
      expect(_bracketOpacity(tester), closeTo(entry, .001));
      expect(_bracketScale(tester), closeTo(1 + .15 * (1 - entry), .001));
      expect(
        tester.element(find.byKey(const ValueKey('camera-resource'))),
        same(camera),
      );
      expect(
        tester.getRect(find.byKey(const ValueKey('camera-resource'))),
        bounds,
      );
    }
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    expect(_bracketScale(tester), greaterThan(1));
    final window = tester.getRect(
      find.byKey(const ValueKey('scan-viewport-square')),
    );
    expect(rig.progressCompletions, 0);
    rig.verifying = true;
    await rig.mount(tester);
    await tester.pump(const Duration(milliseconds: 261));
    expect(_bracketScale(tester), closeTo(.95, .001));
    expect(
      tester.getRect(find.byKey(const ValueKey('scan-viewport-square'))),
      window,
    );
    expect(
      tester.element(find.byKey(const ValueKey('camera-resource'))),
      same(camera),
    );
    expect(
      tester.getRect(find.byKey(const ValueKey('camera-resource'))),
      bounds,
    );
    // The existing progress widget completes only after the real verifying
    // signal; decorative entry and breathing did not call it.
    expect(rig.progressCompletions, 1);
    expect(rig.cancellations, 0);
    rig.reduced = true;
    await rig.mount(tester);
    expect(_bracketScale(tester), 1);
    await tester.pumpAndSettle();
    expect(tester.hasRunningAnimations, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  for (final size in [const Size(320, 740), const Size(320, 568)]) {
    testWidgets('large address status scrolls above pinned actions at $size', (
      tester,
    ) async {
      final rig = _ViewfinderRig()
        ..address = true
        ..size = size
        ..textScale = 2
        ..title = ScreenCopy.scanReceiveAddressInVizor;
      await rig.mount(tester);
      await tester.pump(const Duration(milliseconds: 801));
      final camera = tester.element(
        find.byKey(const ValueKey('camera-resource')),
      );
      final cameraRect = tester.getRect(
        find.byKey(const ValueKey('camera-resource')),
      );
      final frameRect = tester.getRect(
        find.byKey(const ValueKey('scan-viewport-square')),
      );
      rig.verifying = true;
      await rig.mount(tester);
      await tester.pump(const Duration(milliseconds: 261));
      expect(
        tester.getRect(find.byKey(const ValueKey('scan-viewport-square'))),
        frameRect,
      );
      final statusScroll = tester.state<ScrollableState>(
        find.descendant(
          of: find.byKey(const ValueKey('scan-status-scroll')),
          matching: find.byType(Scrollable),
        ),
      );
      expect(statusScroll.position.viewportDimension, greaterThanOrEqualTo(44));
      expect(
        find.text(ScreenCopy.checkingAddress),
        findsOneWidget,
        reason: 'The full native checking copy is retained at200percent.',
      );
      final paragraph = tester.renderObject<RenderParagraph>(
        find
            .descendant(
              of: find.text(ScreenCopy.checkingAddress),
              matching: find.byType(RichText),
            )
            .first,
      );
      expect(
        paragraph.getBoxesForSelection(
          const TextSelection(baseOffset: 0, extentOffset: 8),
        ),
        hasLength(1),
        reason: 'Checking must remain one complete word.',
      );
      expect(
        find.byKey(const ValueKey('address-viewfinder-scroll')),
        findsNothing,
      );
      statusScroll.position.jumpTo(statusScroll.position.maxScrollExtent);
      await tester.pump();
      expect(find.text(ScreenCopy.addressQrOnly).hitTestable(), findsOneWidget);
      expect(
        tester.element(find.byKey(const ValueKey('camera-resource'))),
        same(camera),
      );
      expect(
        tester.getRect(find.byKey(const ValueKey('camera-resource'))),
        cameraRect,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final address in [false, true]) {
    testWidgets('embedded viewport address=$address stays static', (
      tester,
    ) async {
      final rig = _ViewfinderRig()
        ..fullScreen = false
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
