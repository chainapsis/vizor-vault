import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/widgets/liquid_metal.dart';

import 'material_symbols_test_font.dart';

typedef CaptureViewport = ({
  String name,
  Size size,
  double textScale,
  Brightness brightness,
});

const _rulesCapture = bool.fromEnvironment('VAULT_CAPTURE_RULES');

const captureViewports = <CaptureViewport>[
  (
    name: _rulesCapture ? '393-dark' : '390-dark',
    size: _rulesCapture ? Size(393, 852) : Size(390, 844),
    textScale: 1,
    brightness: Brightness.dark,
  ),
  (
    name: _rulesCapture ? '393-light' : '390-light',
    size: _rulesCapture ? Size(393, 852) : Size(390, 844),
    textScale: 1,
    brightness: Brightness.light,
  ),
  (
    name: '320-200-light',
    size: Size(320, 740),
    textScale: 2,
    brightness: Brightness.light,
  ),
  (
    name: '320-200-dark',
    size: Size(320, 740),
    textScale: 2,
    brightness: Brightness.dark,
  ),
];

final remainingScreenViewports = [
  for (final (name, size, scale) in [
    ('393', const Size(393, 852), 1.0),
    ('375-105', const Size(375, 812), 1.05),
    ('320-200', const Size(320, 740), 2.0),
  ])
    for (final brightness in Brightness.values)
      (
        name: '$name-${brightness.name}',
        size: size,
        textScale: scale,
        brightness: brightness,
      ),
];

/// Host captures can use the local SF Pro file for iOS typography.
const iosCaptureFontPath = String.fromEnvironment('VAULT_IOS_CAPTURE_FONT');

Future<void> loadIosCaptureFonts({bool useSdkTestFont = false}) async {
  if (iosCaptureFontPath.isEmpty && !useSdkTestFont) return;
  // iOS geometry tests need real glyph metrics even without a capture override.
  // The SDK font is portable; exact SF captures still use the explicit path.
  final artifacts = File(Platform.resolvedExecutable).parent.parent.parent;
  final fontPath = iosCaptureFontPath.isNotEmpty
      ? iosCaptureFontPath
      : '${artifacts.path}/material_fonts/Roboto-Regular.ttf';
  final bytes = await File(fontPath).readAsBytes();
  for (final family in ['CupertinoSystemText', 'CupertinoSystemDisplay']) {
    final font = FontLoader(family)
      ..addFont(SynchronousFuture(ByteData.sublistView(bytes)));
    await font.load();
    if (_sampleFont(TextStyle(fontFamily: family)) ==
        _sampleFont(const TextStyle(fontFamily: 'Ahem'))) {
      throw StateError('Could not register $family for iOS capture.');
    }
  }
}

Future<void> _loadMenloCaptureFont() async {
  if (!Platform.isMacOS) return;
  final file = File('/System/Library/Fonts/Menlo.ttc');
  if (!file.existsSync()) return;
  final font = FontLoader('Menlo')
    ..addFont(file.readAsBytes().then(ByteData.sublistView));
  await font.load();
}

Future<void> loadCaptureFonts() async {
  final geist = FontLoader('Geist')
    ..addFont(rootBundle.load('assets/fonts/Geist-Regular.ttf'))
    ..addFont(rootBundle.load('assets/fonts/Geist-Medium.ttf'))
    ..addFont(rootBundle.load('assets/fonts/Geist-SemiBold.ttf'))
    ..addFont(rootBundle.load('assets/fonts/Geist-Bold.ttf'));
  final geistMono = FontLoader('Geist Mono')
    ..addFont(rootBundle.load('assets/fonts/GeistMono-Regular.ttf'));
  final youngSerif = FontLoader('Young Serif')
    ..addFont(rootBundle.load('assets/fonts/YoungSerif-Medium.ttf'));
  final materialIcons = FontLoader('MaterialIcons')
    ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
  await Future.wait([
    geist.load(),
    geistMono.load(),
    youngSerif.load(),
    materialIcons.load(),
    loadIosCaptureFonts(),
    if (_rulesCapture ||
        const String.fromEnvironment('VAULT_CAPTURE_DIRECTORY').isNotEmpty)
      _loadMenloCaptureFont(),
  ]);
}

void configureCaptureViewport(
  WidgetTester tester,
  CaptureViewport viewport, {
  bool safeArea = false,
  double devicePixelRatio = 1,
}) {
  tester.view
    ..physicalSize = Size(
      viewport.size.width * devicePixelRatio,
      viewport.size.height * devicePixelRatio,
    )
    ..devicePixelRatio = devicePixelRatio;
  if (safeArea) {
    tester.view.padding = FakeViewPadding(
      top: 47 * devicePixelRatio,
      bottom: 34 * devicePixelRatio,
    );
    tester.view.viewPadding = FakeViewPadding(
      top: 47 * devicePixelRatio,
      bottom: 34 * devicePixelRatio,
    );
  }
  tester.platformDispatcher
    ..platformBrightnessTestValue = viewport.brightness
    ..textScaleFactorTestValue = viewport.textScale
    ..accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      disableAnimations: true,
    );
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPadding);
  addTearDown(tester.view.resetViewPadding);
  addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
}

/// Require painted label styles to resolve to a real font in flutter_tester.
void requireCaptureTextFonts(WidgetTester tester, GlobalKey boundaryKey) {
  final checked = <TextStyle>{};
  final fallback = _sampleFont(const TextStyle(fontFamily: 'Ahem'));
  void checkSpan(InlineSpan span, TextStyle inherited) {
    final style = inherited.merge(span.style);
    if (span is! TextSpan) return;
    final text = span.text;
    if (text != null &&
        RegExp(r'[A-Za-z0-9]').hasMatch(text) &&
        checked.add(style)) {
      final sample = _sampleFont(style);
      if (sample == fallback) {
        throw StateError(
          'Capture uses the widget test font for '
          '${style.fontFamily ?? "an inherited text style"}.',
        );
      }
    }
    for (final child in span.children ?? const <InlineSpan>[]) {
      checkSpan(child, style);
    }
  }

  final paragraphs = tester.renderObjectList<RenderParagraph>(
    find.descendant(
      of: find.byKey(boundaryKey),
      matching: find.byType(RichText),
    ),
  );
  for (final paragraph in paragraphs) {
    checkSpan(paragraph.text, const TextStyle());
  }
}

(double, double) _sampleFont(TextStyle style) {
  double width(String sample) {
    final painter = TextPainter(
      textDirection: TextDirection.ltr,
      text: TextSpan(
        text: sample,
        style: TextStyle(
          fontFamily: style.fontFamily,
          fontFamilyFallback: style.fontFamilyFallback,
          fontSize: 24,
          fontWeight: style.fontWeight,
        ),
      ),
    )..layout();
    final result = painter.width;
    painter.dispose();
    return result;
  }

  // The block font gives every glyph exactly one em, including the space.
  return (width('WWWiiii 012'), width('gypTfl'));
}

Future<void> captureDesignSurface(
  WidgetTester tester, {
  required GlobalKey boundaryKey,
  required String scenario,
  required CaptureViewport viewport,
  required List<String> primaryControls,
  String? focusEvidence,
  Map<String, Object?> evidence = const {},
  double devicePixelRatio = 1,
}) async {
  expect(
    find.byKey(const ValueKey('qr-time-left')),
    findsNothing,
    reason: 'Production surface captures use untimed QR lifetimes.',
  );
  requireMaterialSymbolsForCapture(boundaryKey);
  if (const String.fromEnvironment('VAULT_CAPTURE_DIRECTORY').isNotEmpty) {
    requireCaptureTextFonts(tester, boundaryKey);
    final metal = find.byType(LiquidMetal).evaluate();
    if (metal.isNotEmpty) {
      await tester.runAsync(() async {
        await ui.FragmentProgram.fromAsset(LiquidMetal.shaderAsset);
        for (final element in metal) {
          final shape = element.widget as LiquidMetal;
          await precacheImage(shape.image, element);
        }
      });
      await tester.pumpAndSettle();
    }
  }
  expect(tester.takeException(), isNull);
  await precacheVisibleImages(tester);
  final media = MediaQuery.of(tester.element(find.byType(Scaffold).first));
  expect(media.size, viewport.size);
  expect(media.devicePixelRatio, devicePixelRatio);
  expect(
    media.padding,
    EdgeInsets.fromViewPadding(tester.view.padding, media.devicePixelRatio),
  );
  expect(
    media.viewPadding,
    EdgeInsets.fromViewPadding(tester.view.viewPadding, media.devicePixelRatio),
  );
  final boundary =
      boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: devicePixelRatio);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    final bytes = png!.buffer.asUint8List();
    image.dispose();
    const captureDirectory = String.fromEnvironment('VAULT_CAPTURE_DIRECTORY');
    if (captureDirectory.isEmpty) return;
    final directory = Directory(captureDirectory);
    directory.createSync(recursive: true);
    final stem = '$scenario-${viewport.name}';
    File('${directory.path}/$stem.png').writeAsBytesSync(bytes);
    final metadata = const JsonEncoder.withIndent('  ').convert({
      'schema': 'vault.basic-design-capture.v1',
      'syntheticOnly': true,
      'scenario': scenario,
      'sourceRevision': const String.fromEnvironment(
        'VAULT_CAPTURE_SOURCE_REVISION',
        defaultValue: 'working-tree',
      ),
      'viewport': {
        'logicalWidth': viewport.size.width,
        'logicalHeight': viewport.size.height,
        'devicePixelRatio': devicePixelRatio,
        'textScale': viewport.textScale,
        'brightness': viewport.brightness.name,
        'safeArea': {
          'top': media.padding.top,
          'bottom': media.padding.bottom,
          'left': media.padding.left,
          'right': media.padding.right,
        },
        'viewPadding': {
          'top': media.viewPadding.top,
          'bottom': media.viewPadding.bottom,
          'left': media.viewPadding.left,
          'right': media.viewPadding.right,
        },
        'safeAreaObservation':
            'rendered Scaffold MediaQuery; asserted before capture',
      },
      'imageBytes': bytes.length,
      'layoutExceptions': 0,
      'primaryControls': primaryControls,
      'focusEvidence': ?focusEvidence,
      ...evidence,
    });
    File('${directory.path}/$stem.json').writeAsStringSync('$metadata\n');
  });
}

/// Decodes every on-screen asset image so captures show artwork, not gaps.
Future<void> precacheVisibleImages(WidgetTester tester) async {
  final images = find.byType(Image).evaluate().toList();
  if (images.isEmpty) return;
  for (final element in images) {
    final image = element.widget as Image;
    await tester.runAsync(() => precacheImage(image.image, element));
  }
  await tester.pump();
}

bool isInScrollableFlow(WidgetTester tester, Finder finder) {
  if (finder.evaluate().isEmpty) return false;
  return find
      .ancestor(of: finder, matching: find.byType(Scrollable))
      .evaluate()
      .isNotEmpty;
}
