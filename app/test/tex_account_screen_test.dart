import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haze/data/account_service.dart';
import 'package:haze/data/recovery_service.dart';
import 'package:haze/data/vault_service.dart';
import 'package:haze/ui/account_screen.dart';
import 'package:haze/ui/app_controller.dart';
import 'package:haze/ui/app_theme.dart';
import 'package:haze/ui/haze_controller.dart';
import 'package:haze/ui/qr_frame_player.dart';

import 'support/custody_fakes.dart';
import 'tex_account_connection_test.dart' show texDisplay;

Future<void> capture(WidgetTester tester, GlobalKey key, String name) async {
  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await boundary.toImage();
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    final path = File('../artifacts/flutter-captures/$name.png');
    await path.parent.create(recursive: true);
    await path.writeAsBytes(png!.buffer.asUint8List());
    image.dispose();
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final uiFont = FontLoader('Geist')
      ..addFont(rootBundle.load('assets/fonts/Geist-Regular.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Geist-SemiBold.ttf'));
    final mono = FontLoader('Geist Mono')
      ..addFont(rootBundle.load('assets/fonts/GeistMono-Regular.ttf'));
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await Future.wait([uiFont.load(), mono.load(), icons.load()]);
  });
  for (final (width, height, scale, brightness) in [
    (390.0, 844.0, 1.0, Brightness.dark),
    (320.0, 844.0, 2.0, Brightness.light),
    (320.0, 568.0, 2.0, Brightness.light),
  ]) {
    testWidgets(
      'TEX connection requires separate consent and hides its QR at $width/$height/$scale',
      (tester) async {
        tester.view.physicalSize = Size(width, height);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final service = RecordingAccountService();
        final display = texDisplay();
        service.onReveal = () async => display;
        final signer = HazeController(CustodyObservationNative());
        final app = AppController(
          signer,
          accountService: service,
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: RecoveryProfile.androidStrongBox.wireId,
          ),
        );
        addTearDown(() async {
          app.dispose();
          signer.dispose();
          await service.privacy.close();
        });
        await app.refreshInventory();
        app.openAccountReveal();
        app.acknowledgeAccount(true);
        app.selectAccountRevealProfile(AccountRevealProfile.linkedTex);
        final captureKey = GlobalKey();
        final suffix =
            '${width.toInt()}-${height.toInt()}-$scale-${brightness.name}';
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: RepaintBoundary(
              key: captureKey,
              child: AnimatedBuilder(
                animation: app,
                builder: (context, child) => AccountScreen(controller: app),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.textContaining('link their activity'), findsOneWidget);
        expect(find.byType(QrFramePlayer), findsNothing);
        await capture(tester, captureKey, 'tex-account-consent-$suffix');
        final reveal = find.widgetWithText(
          FilledButton,
          'Reveal TEX connection QR',
        );
        expect(tester.widget<FilledButton>(reveal).onPressed, isNull);
        await tester.tap(find.byType(CheckboxListTile));
        await tester.pump();
        await tester.tap(reveal);
        await tester.pumpAndSettle();
        expect(service.revealProfiles, [AccountRevealProfile.linkedTex]);
        expect(find.byType(QrFramePlayer), findsOneWidget);
        expect(
          find.textContaining('cannot determine the wallet birthday'),
          findsNothing,
        );
        expect(find.text('Seed fingerprint'), findsNothing);
        expect(tester.takeException(), isNull);
        await capture(
          tester,
          captureKey,
          'tex-account-presentation-schema-$suffix',
        );
        await tester.tap(
          find.widgetWithText(FilledButton, 'Hide TEX connection QR'),
        );
        await tester.pumpAndSettle();
        expect(display.isClosed, isTrue);
        expect(service.cancellations, service.reveals);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
