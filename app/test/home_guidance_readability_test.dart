import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/connection_state_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/connection_state_controller.dart';
import 'package:vault/ui/copy/app_messages.dart';
import 'package:vault/ui/home_presentation.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/vault_controller.dart';

import 'support/account_avatar_fakes.dart';
import 'support/connection_state_fake.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';

class _Names implements AccountDisplayNameStore {
  @override
  Future<AccountDisplayName?> load() async =>
      AccountDisplayName.defaultAccount0;
  @override
  Future<void> save(AccountDisplayName name) async {}
  @override
  Future<void> clear() async {}
}

double _luminance(int r, int g, int b) {
  double channel(int v) {
    final c = v / 255;
    return c <= .04045
        ? c / 12.92
        : math.pow((c + .055) / 1.055, 2.4).toDouble();
  }

  return .2126 * channel(r) + .7152 * channel(g) + .0722 * channel(b);
}

/// Measure only full-coverage glyph cores against the opaque card surface.
/// Antialiased edge pixels naturally have lower contrast and are excluded by
/// the unfaded paragraph's alpha mask, painted on the same pixel grid.
Future<Map<String, Object>> _secondLineContrast(
  WidgetTester tester,
  GlobalKey boundaryKey,
  String message,
  Size size,
  String name,
) async {
  final paragraph = tester.renderObject<RenderParagraph>(find.text(message));
  final painter = TextPainter(
    text: paragraph.text,
    textAlign: paragraph.textAlign,
    textDirection: paragraph.textDirection,
    textScaler: paragraph.textScaler,
    textHeightBehavior: paragraph.textHeightBehavior,
  )..layout(minWidth: paragraph.size.width, maxWidth: paragraph.size.width);
  final lines = painter.computeLineMetrics();
  expect(
    lines.length,
    greaterThan(2),
    reason: 'The fixture must overflow two lines.',
  );
  final pos = paragraph.localToGlobal(Offset.zero);
  final second = lines[1];
  final recorder = ui.PictureRecorder();
  painter.paint(Canvas(recorder), pos);
  final picture = recorder.endRecording();
  final boundary =
      boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final result = await tester.runAsync(() async {
    final actual = await boundary.toImage(pixelRatio: 1);
    final reference = await picture.toImage(
      size.width.toInt(),
      size.height.toInt(),
    );
    final pixels = (await actual.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    ))!.buffer.asUint8List();
    final mask = (await reference.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    ))!.buffer.asUint8List();
    final width = actual.width;
    final cardContext = tester.element(find.byType(HomeGuidanceCard));
    final bg = Theme.of(cardContext).brightness == Brightness.dark
        ? AppColors.darkBase
        : Colors.white;
    final background = _luminance(
      (bg.r * 255).round(),
      (bg.g * 255).round(),
      (bg.b * 255).round(),
    );
    var minimum = double.infinity;
    var samples = 0;
    for (
      var y = (pos.dy + second.baseline - second.ascent).floor();
      y < (pos.dy + second.baseline + second.descent).ceil();
      y++
    ) {
      for (
        var x = pos.dx.floor();
        x < (pos.dx + paragraph.size.width).ceil();
        x++
      ) {
        final i = (y * width + x) * 4;
        if (i < 0 || i + 3 >= mask.length || mask[i + 3] < 230) continue;
        final l = _luminance(pixels[i], pixels[i + 1], pixels[i + 2]);
        minimum = math.min(
          minimum,
          (math.max(l, background) + .05) / (math.min(l, background) + .05),
        );
        samples++;
      }
    }
    const output = String.fromEnvironment('VAULT_DECISIONS_CAPTURE_DIR');
    final data = <String, Object>{
      'secondLineMinimumCoreContrast': minimum,
      'corePixels': samples,
      'messageLines': lines.length,
      'paragraphTop': pos.dy,
      'secondLineBaseline': pos.dy + second.baseline,
      'nativeSize': [actual.width, actual.height],
    };
    if (output.isNotEmpty) {
      final dir = Directory(output)..createSync(recursive: true);
      File('${dir.path}/$name.png').writeAsBytesSync(
        (await actual.toByteData(format: ui.ImageByteFormat.png))!.buffer
            .asUint8List(),
      );
      File('${dir.path}/$name.json')
          .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(data));
    }
    actual.dispose();
    reference.dispose();
    return data;
  });
  painter.dispose();
  picture.dispose();
  return result!;
}

void main() {
  setUpAll(loadCaptureFonts);
  for (final size in const [Size(375, 812), Size(390, 844), Size(430, 932)]) {
    for (final brightness in Brightness.values) {
      for (final scenario in ['screenshot', 'connection-failure']) {
        testWidgets('two readable guidance lines $scenario $size $brightness', (
          t,
        ) async {
          t.view.physicalSize = size;
          t.view.devicePixelRatio = 1;
          addTearDown(t.view.resetPhysicalSize);
          addTearDown(t.view.resetDevicePixelRatio);
          final signer = VaultController(CustodyObservationNative());
          final app = AppController(
            signer,
            vaultService: MemoryVaultService(
              state: VaultState.locked,
              profile: 'android-strongbox',
            ),
            passphraseService: PassphraseFake(),
            networkService: RemovalNetworkService(),
            accountDisplayNameStore: _Names(),
            accountAvatarStore: MemoryAvatarStore(),
          );
          final service = ConnectionFake()
            ..result = const ConnectionObservation(
              support: ConnectionSupport.observed,
              airplaneMode: ConnectionSetting.off,
              wifi: ConnectionSetting.on,
              bluetooth: ConnectionSetting.off,
              usbDebugging: UsbDebuggingSetting.unknown,
            )
            ..onOpen = () async => throw StateError('public fixture');
          final connection = ConnectionStateController(service);
          addTearDown(() {
            app.dispose();
            signer.dispose();
            connection.dispose();
          });
          await app.refreshInventory();
          if (scenario == 'screenshot') {
            app.recoveryMessage = AppMessage.phraseScreenshotExposure;
          } else {
            connection.onLifecycle(AppLifecycleState.resumed);
            await t.pump();
            await connection.openSettings();
          }
          final boundary = GlobalKey();
          await t.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildAppTheme(brightness),
                home: MediaQuery(
                  data: MediaQueryData(
                    size: size,
                    padding: const EdgeInsets.only(top: 47, bottom: 34),
                    textScaler: TextScaler.noScaling,
                  ),
                  child: ProductShell(
                    controller: app,
                    connectionState: scenario == 'connection-failure'
                        ? connection
                        : null,
                  ),
                ),
              ),
            ),
          );
          await t.pumpAndSettle();
          expect(t.takeException(), isNull);
          final card = t.widget<HomeGuidanceCard>(
            find.byType(HomeGuidanceCard),
          );
          expect(card.actions, hasLength(1));
          final action = find.text(
            scenario == 'screenshot'
                ? 'Recovery words may be exposed'
                : 'Open connection settings',
          );
          expect(action.hitTestable(), findsOneWidget);
          final result = await _secondLineContrast(
            t,
            boundary,
            card.message,
            size,
            '$scenario-${size.width.toInt()}x${size.height.toInt()}-${brightness.name}',
          );
          expect(result['corePixels'] as int, greaterThan(30));
          expect(
            result['secondLineMinimumCoreContrast'] as double,
            greaterThanOrEqualTo(4.5),
            reason: 'Two lines must be readable before the overflow fade.',
          );
          await t.pumpWidget(const SizedBox.shrink());
        });
      }
    }
  }
}
