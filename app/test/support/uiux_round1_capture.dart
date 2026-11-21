import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/ui/copy/screen_copy.dart';
import 'package:vault/ui/task_components.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'vault_semantic_finders.dart';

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

Future<void> loadCaptureFonts() async {
  final geist = FontLoader('Geist')
    ..addFont(rootBundle.load('assets/fonts/Geist-Regular.ttf'))
    ..addFont(rootBundle.load('assets/fonts/Geist-Medium.ttf'))
    ..addFont(rootBundle.load('assets/fonts/Geist-SemiBold.ttf'))
    ..addFont(rootBundle.load('assets/fonts/Geist-Bold.ttf'));
  final geistMono = FontLoader('Geist Mono')
    ..addFont(rootBundle.load('assets/fonts/GeistMono-Regular.ttf'));
  final newsreader = FontLoader('Newsreader')
    ..addFont(rootBundle.load('assets/fonts/Newsreader72pt-Regular.ttf'));
  final youngSerif = FontLoader('Young Serif')
    ..addFont(rootBundle.load('assets/fonts/YoungSerif-Regular.ttf'));
  final materialIcons = FontLoader('MaterialIcons')
    ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
  await Future.wait([
    geist.load(),
    geistMono.load(),
    newsreader.load(),
    youngSerif.load(),
    materialIcons.load(),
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

typedef CatalogDetailSnapshot = Future<String> Function(String scenario);

String _catalogSlug(String value) {
  final slug = value
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  return slug.isEmpty ? 'details' : slug;
}

List<ScrollPosition> _verticalCatalogPositions(Finder finder) {
  final positions = finder
      .evaluate()
      .map((element) => (element as StatefulElement).state)
      .whereType<ScrollableState>()
      .map((state) => state.position)
      .where(
        (position) =>
            axisDirectionToAxis(position.axisDirection) == Axis.vertical,
      )
      .toList();
  positions.sort((a, b) => b.maxScrollExtent.compareTo(a.maxScrollExtent));
  return positions;
}

List<double> _catalogOffsets(ScrollPosition? position, double viewportHeight) {
  if (position == null || position.maxScrollExtent <= .5) return const [0];
  final offsets = <double>[0];
  final stride = viewportHeight * .7;
  for (
    var offset = stride;
    offset < position.maxScrollExtent;
    offset += stride
  ) {
    offsets.add(offset);
  }
  offsets.add(position.maxScrollExtent);
  return offsets;
}

void _setCatalogBottomInset(
  WidgetTester tester, {
  required double top,
  required double bottom,
  required double devicePixelRatio,
}) {
  final padding = FakeViewPadding(
    top: top * devicePixelRatio,
    bottom: bottom * devicePixelRatio,
  );
  tester.view
    ..padding = padding
    ..viewPadding = padding;
}

/// Captures every details sheet reachable from the current production screen.
///
/// The returned records are nested variants for an existing catalog entry;
/// callers must not turn them into additional `(flow, screen_id)` entries.
/// Each sheet is captured through its entire scroll range under both the iOS
/// 34dp safe-area inset and the Android 48dp navigation-bar view padding.
Future<List<Map<String, Object?>>> captureCatalogDetailsSheets(
  WidgetTester tester, {
  required String screenId,
  required Size viewportSize,
  required double devicePixelRatio,
  required CatalogDetailSnapshot snapshot,
}) async {
  final records = <Map<String, Object?>>[];

  Future<void> captureOpenSheet(String label, int occurrence) async {
    expect(find.byType(BottomSheet), findsOneWidget);
    final slug = _catalogSlug(label);
    for (final inset in const [
      (name: 'ios-safe-34', bottom: 34.0),
      (name: 'android-view-padding-48', bottom: 48.0),
    ]) {
      _setCatalogBottomInset(
        tester,
        top: 47,
        bottom: inset.bottom,
        devicePixelRatio: devicePixelRatio,
      );
      await tester.pump();
      final positions = _verticalCatalogPositions(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.byType(Scrollable),
        ),
      );
      final position = positions.firstOrNull;
      final offsets = _catalogOffsets(position, viewportSize.height);
      final files = <String>[];
      for (var segment = 0; segment < offsets.length; segment++) {
        position?.jumpTo(offsets[segment]);
        await tester.pump();
        final scenario =
            '$screenId-details-$slug-$occurrence-${inset.name}-s${segment + 1}';
        files.add(await snapshot(scenario));
      }
      records.add({
        'label': label,
        'occurrence': occurrence,
        'inset': inset.name,
        'bottom_view_padding': inset.bottom,
        'full_extent': true,
        'scroll_offsets': offsets,
        'files': files,
      });
    }
    _setCatalogBottomInset(
      tester,
      top: 47,
      bottom: 34,
      devicePixelRatio: devicePixelRatio,
    );
    await tester.pump();
  }

  // Some catalog scenes deliberately arrive with a details sheet open.
  if (find.byType(BottomSheet).evaluate().isNotEmpty) {
    await captureOpenSheet('already open', 1);
    return records;
  }

  final capturedLabels = <String>{};
  if (screenId == 'request-error-camera-permission') {
    final support = vaultControl(VaultSemanticIds.reviewSupportDetails);
    await tester.ensureVisible(support);
    await tester.pump();
    expect(support.hitTestable(), findsOneWidget);
    await tester.tap(support);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await captureOpenSheet(ScreenCopy.detailsForSupport, 1);
    capturedLabels.add(ScreenCopy.detailsForSupport);
    await tester.tap(vaultControl(VaultSemanticIds.actionClose).last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(BottomSheet), findsNothing);
  }
  final positions = _verticalCatalogPositions(find.byType(Scrollable));
  final position = positions.firstOrNull;
  final offsets = _catalogOffsets(position, viewportSize.height);
  for (final offset in offsets) {
    position?.jumpTo(offset);
    await tester.pump();
    final rows = find.byType(VaultDetailsRow).evaluate().toList();
    for (final element in rows) {
      final row = element.widget as VaultDetailsRow;
      if (capturedLabels.contains(row.label)) continue;
      // Insets and lazy-list scrolling rebuild row widgets after a sheet closes.
      // Resolve the current row by its public label rather than a stale instance.
      final rowFinder = find
          .byWidgetPredicate(
            (widget) => widget is VaultDetailsRow && widget.label == row.label,
          )
          .first;
      await tester.ensureVisible(rowFinder);
      await tester.pump();
      if (rowFinder.hitTestable().evaluate().isEmpty) continue;
      capturedLabels.add(row.label);
      await tester.tap(rowFinder);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(BottomSheet), findsOneWidget);
      await captureOpenSheet(row.label, capturedLabels.length);
      await tester.tap(vaultControl(VaultSemanticIds.actionClose).last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(BottomSheet), findsNothing);
    }
  }
  position?.jumpTo(0);
  await tester.pump();
  return records;
}
