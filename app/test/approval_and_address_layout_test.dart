import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/design_tokens.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/design_capture.dart' show loadCaptureFonts;
import 'support/vault_semantic_finders.dart';

const _captureDirectory = String.fromEnvironment('VAULT_CAPTURE_DIRECTORY');
const _source = String.fromEnvironment(
  'VAULT_CAPTURE_SOURCE_REVISION',
  defaultValue: 'working-tree',
);

void _viewport(
  WidgetTester tester,
  bool dense,
  Brightness brightness, {
  double navigation = 0,
  double keyboard = 0,
}) {
  final size = dense ? const Size(320, 568) : const Size(375, 812);
  tester.view
    ..devicePixelRatio = 3
    ..physicalSize = size * 3
    ..viewPadding = FakeViewPadding(top: 72, bottom: navigation * 3)
    ..padding = FakeViewPadding(
      top: 72,
      bottom: math.max(0, navigation - keyboard) * 3,
    )
    ..viewInsets = FakeViewPadding(bottom: keyboard * 3);
  tester.platformDispatcher
    ..textScaleFactorTestValue = dense ? 2 : 1
    ..platformBrightnessTestValue = brightness;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
}

Future<void> _capture(
  WidgetTester tester,
  GlobalKey key,
  String name,
  Map<String, Object?> evidence,
) async {
  if (_captureDirectory.isEmpty) return;
  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 3);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    final dir = Directory(_captureDirectory)..createSync(recursive: true);
    File('${dir.path}/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    File('${dir.path}/$name.json').writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert({'schema': 'vault.polish2-component-capture.v1', 'syntheticOnly': true, 'sourceRevision': _source, 'devicePixelRatio': 3, ...evidence})}\n',
    );
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);

  for (final dense in [false, true]) {
    for (final brightness in Brightness.values) {
      for (final tone in ApprovalTone.values) {
        testWidgets('approval pill ${tone.name} $dense ${brightness.name}', (
          tester,
        ) async {
          _viewport(tester, dense, brightness);
          var completed = 0;
          final boundary = GlobalKey();
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildAppTheme(brightness),
                home: Scaffold(
                  body: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: SlideToApprove(
                        binding: 'synthetic-pill',
                        label: 'Slide to sign',
                        tone: tone,
                        onCompleted: () => completed++,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          final control = find.byKey(
            const ValueKey('slide-to-approve-control'),
          );
          final knob = find.byKey(const ValueKey('slide-to-approve-knob'));
          final track = tester.getRect(control);
          final semantics = tester.ensureSemantics();
          final label = find.byKey(const ValueKey('slide-to-approve-label'));
          double labelOpacity() => tester
              .widget<Opacity>(
                find.ancestor(of: label, matching: find.byType(Opacity)).first,
              )
              .opacity;
          void expectSemanticLabel() => expect(
            tester.getSemantics(find.byType(SlideToApprove)).label,
            'Slide to sign',
          );
          expect(labelOpacity(), 1);
          expectSemanticLabel();
          final prefix =
              'pill-${tone.name}-${dense ? 'dense' : 'normal'}-${brightness.name}';
          await _capture(tester, boundary, '$prefix-idle', {
            'state': 'idle; full visual and semantic label',
            'labelOpacity': labelOpacity(),
          });
          final gesture = await tester.startGesture(tester.getCenter(knob));
          await gesture.moveBy(Offset(tester.getSize(knob).width / 2, 0));
          await tester.pump();
          expect(labelOpacity(), greaterThan(0));
          expect(labelOpacity(), lessThan(1));
          expectSemanticLabel();
          await _capture(tester, boundary, '$prefix-early', {
            'state':
                'early drag; visual label fading, semantic label unchanged',
            'labelOpacity': labelOpacity(),
          });
          await gesture.moveTo(Offset(track.center.dx, track.center.dy));
          await tester.pump();
          expect(labelOpacity(), closeTo(1 - .5 / .6, .001));
          expectSemanticLabel();
          final movingKnob = tester.getRect(knob);
          final progress = find.byKey(
            const ValueKey('slide-to-approve-progress'),
          );
          final fillRect = tester.getRect(progress);
          await _capture(tester, boundary, '$prefix-mid', {
            'state': 'mid-drag; approval has not completed',
            'trackHeight': track.height,
            'knobRight': movingKnob.right,
            'fillRight': fillRect.right,
            'labelOpacity': labelOpacity(),
          });
          expect(
            fillRect.right,
            closeTo(math.min(track.right, movingKnob.right), 0.01),
          );
          final paint = tester.widget<DecoratedBox>(
            find.descendant(of: progress, matching: find.byType(DecoratedBox)),
          );
          final decoration = paint.decoration as BoxDecoration;
          expect(
            decoration.borderRadius,
            BorderRadius.circular(VaultRadii.approval),
          );
          final trackClip = tester
              .widgetList<ClipRRect>(
                find.descendant(of: control, matching: find.byType(ClipRRect)),
              )
              .single;
          expect(trackClip.clipper, isNull);
          expect(
            trackClip.borderRadius,
            BorderRadius.circular(VaultRadii.approval),
          );
          final clip = trackClip.borderRadius
              .resolve(Directionality.of(tester.element(control)))
              .toRRect(Offset.zero & track.size);
          expect(clip.trRadiusX, VaultRadii.approval);
          final paragraph = tester.renderObject<RenderParagraph>(
            find.descendant(of: label, matching: find.byType(RichText)),
          );
          final boxes = paragraph.getBoxesForSelection(
            TextSelection(
              baseOffset: 0,
              extentOffset: paragraph.text.toPlainText().length,
            ),
          );
          expect(boxes, isNotEmpty);
          for (final box in boxes) {
            final rect = box.toRect();
            for (final point in [
              rect.topLeft,
              rect.topRight,
              rect.bottomLeft,
              rect.bottomRight,
            ]) {
              expect(
                clip.contains(paragraph.localToGlobal(point) - track.topLeft),
                isTrue,
              );
            }
          }
          expect(completed, 0);
          await gesture.cancel();
          await tester.pumpAndSettle();
          expect(labelOpacity(), 1);
          expectSemanticLabel();
          await _capture(tester, boundary, '$prefix-cancelled', {
            'state': 'cancelled; label restored without approval',
            'labelOpacity': labelOpacity(),
          });
          expect(completed, 0);
          expect(tester.takeException(), isNull);
          semantics.dispose();
        });
      }

      for (final navigation in [48.0, 34.0]) {
        for (final keyboard in [0.0, 280.0]) {
          testWidgets(
            'sheet inset $navigation IME $keyboard $dense ${brightness.name}',
            (tester) async {
              _viewport(
                tester,
                dense,
                brightness,
                navigation: navigation,
                keyboard: keyboard,
              );
              final size = dense ? const Size(320, 568) : const Size(375, 812);
              final boundary = GlobalKey();
              bool? result;
              await tester.pumpWidget(
                RepaintBoundary(
                  key: boundary,
                  child: MaterialApp(
                    debugShowCheckedModeBanner: false,
                    theme: buildAppTheme(brightness).copyWith(
                      platform: navigation == 48
                          ? TargetPlatform.android
                          : TargetPlatform.iOS,
                    ),
                    home: Scaffold(
                      body: Builder(
                        builder: (context) => SafeArea(
                          child: Align(
                            alignment: Alignment.topCenter,
                            child: TextButton(
                              key: const ValueKey('open-details-test-control'),
                              child: const Text('Open details'),
                              onPressed: () async {
                                result = await showVaultDetailsSheet<bool>(
                                  context,
                                  title: 'What this check confirms',
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      for (var index = 0; index < 8; index++)
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            bottom: 16,
                                          ),
                                          child: Text(
                                            index == 7
                                                ? 'Final explanation remains reachable.'
                                                : 'This phone checks the selected account. Details stay available at larger text sizes.',
                                          ),
                                        ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
              await tester.tap(
                find.byKey(const ValueKey('open-details-test-control')),
              );
              await tester.pumpAndSettle();
              final scroll = find.descendant(
                of: find.byType(BottomSheet),
                matching: find.byType(SingleChildScrollView),
              );
              final scrollState = tester.state<ScrollableState>(
                find.descendant(of: scroll, matching: find.byType(Scrollable)),
              );
              // The floating frame reserves navigation or keyboard clearance
              // once, outside the card, with a 16-point visual gap.
              final expectedViewportBottom =
                  size.height -
                  (keyboard > 0
                      ? keyboard + 16
                      : navigation == 48
                      ? navigation + 16
                      : 16);
              final expectedBottom =
                  expectedViewportBottom - VaultSheetTokens.bottom;
              var segment = 0;
              while (true) {
                final rect = tester.getRect(scroll);
                final prefix =
                    'sheet-nav${navigation.toInt()}-ime${keyboard.toInt()}-${dense ? 'dense' : 'normal'}-${brightness.name}';
                await _capture(tester, boundary, '$prefix-s${++segment}', {
                  'state': 'actual modal route; ordered full-scroll segments',
                  'viewPaddingBottom': navigation,
                  'viewInsetsBottom': keyboard,
                  'textScale': dense ? 2 : 1,
                  'scrollOffset': scrollState.position.pixels,
                  'scrollMaxExtent': scrollState.position.maxScrollExtent,
                  'contentViewportBottom': rect.bottom,
                  'expectedContentViewportBottom': expectedViewportBottom,
                  'expectedContentBottom': expectedBottom,
                });
                expect(rect.bottom, closeTo(expectedViewportBottom, 0.01));
                expect(
                  rect.bottom,
                  lessThanOrEqualTo(
                    size.height - keyboard - VaultSheetTokens.margin,
                  ),
                );
                expect(tester.takeException(), isNull);
                if (scrollState.position.pixels >=
                    scrollState.position.maxScrollExtent) {
                  break;
                }
                scrollState.position.jumpTo(
                  math.min(
                    scrollState.position.maxScrollExtent,
                    scrollState.position.pixels +
                        scrollState.position.viewportDimension * .85,
                  ),
                );
                await tester.pump();
                expect(segment, lessThan(128));
              }
              expect(
                tester
                    .getRect(find.text('Final explanation remains reachable.'))
                    .bottom,
                lessThanOrEqualTo(expectedBottom),
              );
              final close = vaultControl(VaultSemanticIds.actionClose);
              expect(close.hitTestable(), findsOneWidget);
              expect(tester.getSize(close).width, greaterThanOrEqualTo(32));
              expect(tester.getSize(close).height, greaterThanOrEqualTo(32));
              expect(
                tester.getRect(close).bottom,
                lessThanOrEqualTo(
                  size.height - keyboard - VaultSheetTokens.margin,
                ),
              );
              await tester.tap(close);
              await tester.pumpAndSettle();
              expect(find.byType(BottomSheet), findsNothing);
              expect(result, isNull);
            },
          );
        }
      }
    }
  }
}
