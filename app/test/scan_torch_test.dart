import 'dart:async';
import 'dart:io';
import 'dart:ui'
    show DisplayFeature, DisplayFeatureState, DisplayFeatureType, Tristate;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_icon.dart';
import 'package:vizor_vault/features/scanning/widgets/qr_camera.dart';
import 'package:vizor_vault/features/scanning/widgets/shared_scan_layout.dart';

import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

const _codec = StandardMethodCodec();
final _flashlight = find.bySemanticsLabel(ScreenCopy.flashlight);
final _window = find.byKey(const ValueKey('scan-viewport-square'));
final _frameTap = find.byKey(const ValueKey('scan-torch-frame-tap'));
final _hintLabel = find.byKey(const ValueKey('scan-torch-hint-label'));
final _glow = find.byKey(const ValueKey('scan-torch-bracket-glow'));

/// The production fullscreen viewfinder with a mocked native camera channel.
final class _Scan {
  _Scan(this.tester);
  final WidgetTester tester;
  final ids = <int>[];
  final calls = <MethodCall>[];
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  Future<void> mount(
    Widget Function(Widget camera) presentation, {
    bool settle = true,
  }) async {
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
      call,
    ) async {
      if (call.method == 'create') {
        final id = (call.arguments as Map)['id'] as int;
        ids.add(id);
        messenger.setMockMethodCallHandler(
          MethodChannel('com.keplr.vizor.vault/qr-camera/$id'),
          (call) async {
            calls.add(call);
            return null;
          },
        );
      }
      return null;
    });
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      for (final id in ids) {
        messenger.setMockMethodCallHandler(
          MethodChannel('com.keplr.vizor.vault/qr-camera/$id'),
          null,
        );
      }
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
    });
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildAppTheme(Brightness.dark),
        home: presentation(QrCameraSurface(handle: 'a' * 64, onResult: (_) {})),
      ),
    );
    // The viewfinder breathes while motion is on, so it never settles.
    settle
        ? await tester.pumpAndSettle()
        : await tester.pump(const Duration(milliseconds: 900));
    expect(ids, hasLength(1));
  }

  Future<void> state({
    required bool available,
    required bool enabled,
    int? viewId,
  }) async {
    await messenger.handlePlatformMessage(
      'com.keplr.vizor.vault/qr-camera/${ids.single}',
      _codec.encodeMethodCall(
        MethodCall('torchState', {
          'version': 1,
          'viewId': viewId ?? ids.single,
          'available': available,
          'enabled': enabled,
        }),
      ),
      (_) {},
    );
    await tester.pump();
  }

  List<bool> get writes => [
    for (final call in calls)
      if (call.method == 'setTorch') call.arguments as bool,
  ];

  Tristate get toggled =>
      tester.getSemantics(_flashlight).flagsCollection.isToggled;
}

void _viewport(WidgetTester tester, Size size, {double textScale = 1}) =>
    configureCaptureViewport(tester, (
      name: 'scan-torch',
      size: size,
      textScale: textScale,
      brightness: Brightness.dark,
    ), safeArea: true);

void main() {
  setUpAll(() async {
    await loadCaptureFonts();
    // Real glyph metrics decide whether the label fits; the SDK Roboto stands
    // in for SF on iOS and is the Android family itself.
    await loadIosCaptureFonts(useSdkTestFont: true);
    final artifacts = File(Platform.resolvedExecutable).parent.parent.parent;
    final roboto = await File(
      '${artifacts.path}/material_fonts/Roboto-Regular.ttf',
    ).readAsBytes();
    await (FontLoader(
      'Roboto',
    )..addFont(Future.value(ByteData.sublistView(roboto)))).load();
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final address in [false, true]) {
      final kind = address ? 'address' : 'request';
      testWidgets(
        '$kind scanner keeps one camera and its controls clear of the hinge',
        (tester) async {
          _viewport(tester, const Size(390, 844));
          addTearDown(tester.view.resetDisplayFeatures);
          final scan = _Scan(tester);
          var cancels = 0;
          await scan.mount(
            (camera) => SharedScanPresentation(
              requestViewfinder: !address,
              addressViewfinder: address,
              camera: camera,
              message: ScreenCopy.pointCameraAtRequest,
              onCancel: () async => cancels++,
            ),
          );
          await scan.state(available: true, enabled: false);
          final camera = find.byType(QrCamera);
          final owner = tester.state(camera);
          final cancel = vaultControl(VaultSemanticIds.requestCancel);
          for (final (hinge, pane) in [
            (
              const Rect.fromLTWH(420, 0, 24, 800),
              const Rect.fromLTWH(0, 0, 420, 800),
            ),
            (
              const Rect.fromLTWH(360, 0, 24, 800),
              const Rect.fromLTWH(384, 0, 480, 800),
            ),
          ]) {
            tester.view
              ..physicalSize = const Size(864, 800)
              ..displayFeatures = [
                DisplayFeature(
                  bounds: hinge,
                  type: DisplayFeatureType.hinge,
                  state: DisplayFeatureState.postureHalfOpened,
                ),
              ];
            await tester.pumpAndSettle();
            expect(tester.state(camera), same(owner));
            expect(scan.ids, hasLength(1));
            expect(tester.getRect(camera), pane);
            for (final target in [
              _window,
              _flashlight,
              find.byKey(const ValueKey('scan-status-scroll')),
              if (address) find.text(ScreenCopy.addressQrOnly),
              cancel,
            ]) {
              final rect = tester.getRect(target);
              expect(rect.intersect(pane), rect);
            }
            expect(_flashlight.hitTestable(), findsOneWidget);
            expect(cancel.hitTestable(), findsOneWidget);
          }
          await tester.tap(_flashlight);
          await tester.pump();
          expect(scan.writes, [true]);
          await tester.tap(cancel);
          expect(cancels, 1);
        },
        variant: TargetPlatformVariant({platform}),
      );

      testWidgets(
        '$kind viewfinder shows a native-confirmed flashlight hint in the frame',
        (tester) async {
          _viewport(tester, const Size(375, 812));
          final semantics = tester.ensureSemantics();
          final scan = _Scan(tester);
          await scan.mount(
            (camera) => SharedScanPresentation(
              requestViewfinder: !address,
              addressViewfinder: address,
              camera: camera,
              message: ScreenCopy.scanARequest,
              onCancel: () async {},
            ),
          );
          // Nothing until native state confirms an available torch.
          expect(_flashlight, findsNothing);
          expect(_frameTap, findsNothing);
          await scan.state(available: true, enabled: false, viewId: 999);
          expect(_flashlight, findsNothing);
          await scan.state(available: false, enabled: false);
          expect(_flashlight, findsNothing);
          expect(find.text(ScreenCopy.scanFlashlightHint), findsNothing);

          await scan.state(available: true, enabled: false);
          await tester.pumpAndSettle();
          expect(_flashlight.hitTestable(), findsOneWidget);
          expect(
            find.text(ScreenCopy.scanFlashlightHint).hitTestable(),
            findsOneWidget,
          );
          expect(scan.toggled, Tristate.isFalse);
          final node = tester.getSemantics(_flashlight);
          expect(node.flagsCollection.isButton, isTrue);
          expect(node.identifier, VaultSemanticIds.scanFlashlight);
          // The frame-wide tap layer adds no second accessible control.
          expect(
            find.semantics.byPredicate(
              (node) => node.label == ScreenCopy.flashlight,
            ),
            findsOneWidget,
          );

          // The row sits centered at the frame's inside bottom, clear of the
          // title and above the bottom brackets.
          final window = tester.getRect(_window);
          final row = tester.getRect(_flashlight);
          final title = tester.getRect(
            find.text(
              address
                  ? ScreenCopy.scanReceiveAddressInVizor
                  : ScreenCopy.scanARequest,
            ),
          );
          expect(row.height, greaterThanOrEqualTo(48));
          expect(row.center.dx, closeTo(window.center.dx, .5));
          expect(row.bottom, closeTo(window.bottom - 12, .5));
          expect(row.top, greaterThan(title.bottom));
          expect(window.contains(row.topLeft), isTrue);
          expect(tester.getRect(_frameTap), window);

          // Tapping the hint asks native; only the native state selects it.
          await tester.tap(_flashlight);
          await tester.pump();
          expect(scan.writes, [true]);
          expect(scan.toggled, Tristate.isFalse);
          expect(
            _glow,
            isNot(paints..path(color: Colors.white.withValues(alpha: .3))),
          );
          await scan.state(available: true, enabled: true);
          await tester.pumpAndSettle();
          expect(scan.toggled, Tristate.isTrue);
          expect(find.text(ScreenCopy.scanFlashlightHint), findsNothing);
          expect(
            find.text(ScreenCopy.scanFlashlightHintOn).hitTestable(),
            findsOneWidget,
          );
          // Lit: a dark glyph on a solid white circle, and glowing brackets.
          final glyph = find.byWidgetPredicate(
            (widget) =>
                widget is VaultIcon &&
                widget.glyph == VaultGlyph.flashlight &&
                widget.color == Colors.black,
          );
          expect(glyph, findsOneWidget);
          expect(
            find.ancestor(of: glyph, matching: find.byType(DecoratedBox)),
            findsWidgets,
          );
          expect(
            _glow,
            paints..path(color: Colors.white.withValues(alpha: .3)),
          );

          // A tap anywhere else in the frame toggles too, including the title.
          await tester.tapAt(window.topLeft + const Offset(24, 24));
          await tester.pump();
          await tester.tapAt(title.center);
          await tester.pump();
          expect(scan.writes, [true, false, false]);
          await scan.state(available: true, enabled: false);
          await tester.pumpAndSettle();
          expect(scan.toggled, Tristate.isFalse);
          expect(
            find.text(ScreenCopy.scanFlashlightHint).hitTestable(),
            findsOneWidget,
          );

          // Native loss of the torch removes both entry points.
          await scan.state(available: false, enabled: false);
          expect(_flashlight, findsNothing);
          expect(_frameTap, findsNothing);
          semantics.dispose();
        },
        variant: TargetPlatformVariant({platform}),
      );
    }
  }

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets('resume never shows a lit flashlight from before inactivity', (
      tester,
    ) async {
      _viewport(tester, const Size(375, 812));
      final semantics = tester.ensureSemantics();
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      final scan = _Scan(tester);
      await scan.mount(
        (camera) => SharedScanPresentation(
          requestViewfinder: true,
          camera: camera,
          message: ScreenCopy.scanARequest,
          onCancel: () async {},
        ),
      );
      Future<void> lifecycle(AppLifecycleState state) async {
        tester.binding.handleAppLifecycleStateChanged(state);
        await tester.pumpAndSettle();
      }

      await scan.state(available: true, enabled: true);
      expect(scan.toggled, Tristate.isTrue);
      // Native turns the torch off without a message while inactive (the
      // notification shade, Control Center), so the old "on" is not reused.
      await lifecycle(AppLifecycleState.inactive);
      expect(_flashlight, findsNothing);
      expect(_frameTap, findsNothing);
      await lifecycle(AppLifecycleState.resumed);
      expect(_flashlight, findsNothing);
      expect(find.text(ScreenCopy.scanFlashlightHintOn), findsNothing);
      // Its republish after return shows the actual state.
      await scan.state(available: true, enabled: false);
      await tester.pumpAndSettle();
      expect(scan.toggled, Tristate.isFalse);
      expect(
        find.text(ScreenCopy.scanFlashlightHint).hitTestable(),
        findsOneWidget,
      );

      // A republish that arrives before Flutter resumes is held, then shown.
      await scan.state(available: true, enabled: true);
      await lifecycle(AppLifecycleState.inactive);
      await scan.state(available: true, enabled: false);
      expect(_flashlight, findsNothing);
      await lifecycle(AppLifecycleState.resumed);
      expect(_flashlight.hitTestable(), findsOneWidget);
      expect(scan.toggled, Tristate.isFalse);

      // Actual background closes the presentation; no state returns.
      await lifecycle(AppLifecycleState.inactive);
      await lifecycle(AppLifecycleState.hidden);
      await lifecycle(AppLifecycleState.inactive);
      await scan.state(available: true, enabled: false);
      await lifecycle(AppLifecycleState.resumed);
      expect(_flashlight, findsNothing);
      expect(scan.writes, isEmpty);
      semantics.dispose();
    }, variant: TargetPlatformVariant({platform}));
  }

  testWidgets(
    'with motion on, the lit state fades in without a second toggle',
    (tester) async {
      _viewport(tester, const Size(375, 812));
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures();
      final semantics = tester.ensureSemantics();
      final scan = _Scan(tester);
      await scan.mount(
        (camera) => SharedScanPresentation(
          requestViewfinder: true,
          camera: camera,
          message: ScreenCopy.scanARequest,
          onCancel: () async {},
        ),
        settle: false,
      );
      await scan.state(available: true, enabled: false);
      await tester.pump(const Duration(milliseconds: 300));
      double glow() =>
          (tester.widget<CustomPaint>(_glow).painter! as dynamic).glow
              as double;
      expect(glow(), 0);
      await scan.state(available: true, enabled: true);
      await tester.pump(const Duration(milliseconds: 60));
      expect(tester.takeException(), isNull);
      expect(glow(), inExclusiveRange(0, 1));
      // Mid-swap the outgoing label is excluded; one accessible toggle remains.
      expect(
        find.semantics.byPredicate(
          (node) => node.label == ScreenCopy.flashlight,
        ),
        findsOneWidget,
      );
      expect(scan.toggled, Tristate.isTrue);
      await tester.pump(const Duration(milliseconds: 300));
      expect(glow(), 1);
      expect(find.text(ScreenCopy.scanFlashlightHint), findsNothing);
      expect(
        find.text(ScreenCopy.scanFlashlightHintOn).hitTestable(),
        findsOneWidget,
      );
      semantics.dispose();
    },
  );

  testWidgets('a busy write or a verifying scan does not toggle again', (
    tester,
  ) async {
    _viewport(tester, const Size(375, 812));
    final semantics = tester.ensureSemantics();
    final scan = _Scan(tester);
    var verifying = false;
    late StateSetter rebuild;
    await scan.mount(
      (camera) => StatefulBuilder(
        builder: (context, setState) {
          rebuild = setState;
          return SharedScanPresentation(
            requestViewfinder: true,
            camera: camera,
            message: ScreenCopy.scanARequest,
            verifying: verifying,
            progress: verifying ? 1 : null,
            onCancel: () async {},
          );
        },
      ),
    );
    await scan.state(available: true, enabled: false);
    final release = Completer<void>();
    scan.messenger.setMockMethodCallHandler(
      MethodChannel('com.keplr.vizor.vault/qr-camera/${scan.ids.single}'),
      (call) async {
        scan.calls.add(call);
        if (call.method == 'setTorch') await release.future;
        return null;
      },
    );
    await tester.tap(_flashlight);
    await tester.pump();
    expect(
      tester.getSemantics(_flashlight).flagsCollection.isEnabled,
      Tristate.isFalse,
    );
    await tester.tap(_frameTap);
    await tester.pump();
    expect(scan.writes, [true]);
    release.complete();
    await tester.pump();
    await tester.pump();
    expect(
      tester.getSemantics(_flashlight).flagsCollection.isEnabled,
      Tristate.isTrue,
    );

    rebuild(() => verifying = true);
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(_flashlight).flagsCollection.isEnabled,
      Tristate.isFalse,
    );
    await tester.tap(_frameTap, warnIfMissed: false);
    await tester.pump();
    expect(scan.writes, [true]);
    semantics.dispose();
  });

  testWidgets('receiving parts keeps only the centered glyph', (tester) async {
    _viewport(tester, const Size(375, 812));
    final semantics = tester.ensureSemantics();
    final scan = _Scan(tester);
    await scan.mount(
      (camera) => SharedScanPresentation(
        requestViewfinder: true,
        camera: camera,
        message: 'Receiving request',
        contextLabel: 'Request 2 of 3',
        progress: 4 / 9,
        fragmentCounts: (received: 4, expected: 9),
        onCancel: () async {},
      ),
    );
    await scan.state(available: true, enabled: true);
    await tester.pumpAndSettle();
    expect(_hintLabel, findsNothing);
    expect(find.text(ScreenCopy.scanFlashlightHintOn), findsNothing);
    expect(_flashlight.hitTestable(), findsOneWidget);
    expect(scan.toggled, Tristate.isTrue);
    final window = tester.getRect(_window);
    expect(
      tester.getRect(_flashlight).center.dx,
      closeTo(window.center.dx, .5),
    );
    expect(tester.getSize(_flashlight), const Size.square(48));
    // The lit torch can still be turned off while parts arrive.
    await tester.tap(_flashlight);
    await tester.pump();
    expect(scan.writes, [false]);
    semantics.dispose();
  });

  testWidgets('large text falls back to the glyph clear of the title', (
    tester,
  ) async {
    _viewport(tester, const Size(320, 568), textScale: 2);
    final semantics = tester.ensureSemantics();
    final scan = _Scan(tester);
    await scan.mount(
      (camera) => SharedScanPresentation(
        requestViewfinder: true,
        camera: camera,
        message: ScreenCopy.scanARequest,
        onCancel: () async {},
      ),
    );
    await scan.state(available: true, enabled: false);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(_hintLabel, findsNothing);
    expect(_flashlight.hitTestable(), findsOneWidget);
    final window = tester.getRect(_window);
    expect(
      window.contains(
        tester.getRect(_flashlight).bottomCenter - const Offset(0, 1),
      ),
      isTrue,
    );
    final title = tester.getRect(find.text(ScreenCopy.scanARequest));
    expect(tester.getRect(_flashlight).top, greaterThanOrEqualTo(title.bottom));
    semantics.dispose();
  });

  testWidgets('only the address scan keeps a caption above Cancel', (
    tester,
  ) async {
    _viewport(tester, const Size(375, 812));
    for (final address in [false, true]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark),
          home: SharedScanPresentation(
            key: ValueKey(address),
            requestViewfinder: !address,
            addressViewfinder: address,
            camera: const ColoredBox(color: Colors.black),
            message: ScreenCopy.scanARequest,
            onCancel: () async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Nothing is signed'), findsNothing);
      expect(
        find.text(ScreenCopy.addressQrOnly).hitTestable(),
        address ? findsOneWidget : findsNothing,
      );
      final cancel = tester.getRect(
        vaultControl(VaultSemanticIds.requestCancel),
      );
      final status = tester.getRect(
        find.byKey(const ValueKey('scan-status-scroll')),
      );
      if (address) {
        final caption = tester.getRect(find.text(ScreenCopy.addressQrOnly));
        expect(caption.bottom, closeTo(cancel.top - 16, .5));
        expect(status.bottom, closeTo(caption.top - 16, .5));
      } else {
        expect(status.bottom, closeTo(cancel.top - 16, .5));
      }
    }
  });

  testWidgets('a 320 multi-round status fits without moving the frame', (
    tester,
  ) async {
    _viewport(tester, const Size(320, 568));
    Rect? idle;
    for (final receiving in [false, true]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark),
          home: SharedScanPresentation(
            key: ValueKey(receiving),
            requestViewfinder: true,
            camera: const ColoredBox(color: Colors.black),
            message: 'Receiving request',
            contextLabel: receiving ? 'Request 2 of 3' : null,
            progress: receiving ? 4 / 9 : null,
            fragmentCounts: receiving ? (received: 4, expected: 9) : null,
            onCancel: () async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      final window = tester.getRect(_window);
      if (!receiving) {
        idle = window;
        continue;
      }
      expect(window, idle);
      final status = tester.getRect(
        find.byKey(const ValueKey('scan-status-scroll')),
      );
      for (final text in ['Request 2 of 3', ScreenCopy.receivingRequest(44)]) {
        final rect = tester.getRect(find.text(text));
        expect(rect.top, greaterThanOrEqualTo(status.top), reason: text);
        expect(rect.bottom, lessThanOrEqualTo(status.bottom), reason: text);
      }
      final scroll = tester.state<ScrollableState>(
        find.descendant(
          of: find.byKey(const ValueKey('scan-status-scroll')),
          matching: find.byType(Scrollable),
        ),
      );
      expect(scroll.position.maxScrollExtent, 0);
    }
  });

  testWidgets('the card layout has no flashlight entry point', (tester) async {
    _viewport(tester, const Size(375, 812));
    final semantics = tester.ensureSemantics();
    final scan = _Scan(tester);
    await scan.mount(
      (camera) => SharedScanPresentation(
        camera: camera,
        message: 'Receiving request',
        onCancel: () async {},
      ),
    );
    await scan.state(available: true, enabled: false);
    await tester.pumpAndSettle();
    expect(_flashlight, findsNothing);
    expect(_frameTap, findsNothing);
    expect(vaultControl(VaultSemanticIds.requestCancel), findsOneWidget);
    semantics.dispose();
  });
}
