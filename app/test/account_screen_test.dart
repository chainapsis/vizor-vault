import 'support/credential_terminal_fixture.dart';

import 'package:vizor_vault/core/copy/vault_copy.dart';
import 'package:vizor_vault/core/qr/qr_lifetime.dart';

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/account/screens/account_screen.dart';
import 'package:vizor_vault/app/product_shell.dart' show HomeScreen;
import 'package:vizor_vault/core/qr/widgets/qr_frame_player.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'account_service_test.dart' show fixture;
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/vault_semantic_finders.dart';

Future<void> _captureScreen(
  WidgetTester tester,
  GlobalKey key,
  String name,
) async {
  expect(tester.takeException(), isNull);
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
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final geist = FontLoader('Geist')
      ..addFont(rootBundle.load('assets/fonts/Geist-Regular.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Geist-SemiBold.ttf'));
    final mono = FontLoader('Geist Mono')
      ..addFont(rootBundle.load('assets/fonts/GeistMono-Regular.ttf'));
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await Future.wait([geist.load(), mono.load(), icons.load()]);
  });
  setUp(() {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('com.keplr.vizor.vault/native'),
      (call) async {
        final arguments = Map<String, dynamic>.from(call.arguments as Map);
        return switch (call.method) {
          'beginQrPresentation' => {
            'version': 1,
            'id': arguments['id'],
            'status': 'active',
          },
          'endQrPresentation' => {
            'version': 1,
            'id': arguments['id'],
            'status': 'ended',
          },
          _ => throw MissingPluginException(),
        };
      },
    );
  });
  tearDown(
    () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('com.keplr.vizor.vault/native'),
      null,
    ),
  );
  testWidgets('account reveal failure is exposed as a live status', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final account = RecordingAccountService();
    final signer = VaultController(CustodyObservationNative());
    final controller = AppController(
      signer,
      passphraseService: PassphraseFake(),
      accountService: account,
      initialStage: AppStage.accountReveal,
    )..accountMessage = AppMessage.accountRevealActive;

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: AccountScreen(controller: controller),
      ),
    );
    await tester.scrollUntilVisible(
      find.text(AppCopy.message(AppMessage.accountRevealActive)),
      120,
    );
    await tester.pump();

    final status = find.ancestor(
      of: find.text(AppCopy.message(AppMessage.accountRevealActive)),
      matching: find.byWidgetPredicate(
        (widget) => widget is Semantics && widget.properties.liveRegion == true,
      ),
    );
    expect(status, findsWidgets);
    expect(
      tester.getSemantics(status.first).flagsCollection.isLiveRegion,
      isTrue,
    );
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    signer.dispose();
    await account.privacy.close();
    semantics.dispose();
  });
  testWidgets(
    'authoritative multipart account display exposes playback controls',
    (tester) async {
      final source = fixture();
      final display = AccountDisplay.fromNative(
        source,
        lifetime: const TimedQrLifetime(Duration(seconds: 120)),
      );
      final account = RecordingAccountService()..onReveal = () async => display;
      final signer = VaultController(CustodyObservationNative());
      final controller = AppController(
        signer,
        passphraseService: PassphraseFake(),
        accountService: account,
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: RecoveryProfile.androidStrongBox.wireId,
        ),
      );
      addTearDown(() async {
        controller.dispose();
        signer.dispose();
        await account.privacy.close();
      });
      await controller.refreshInventory();
      controller.openAccountReveal();
      controller.acknowledgeAccount(true);
      await controller.revealAccount();
      expect(display.frameCount, 2);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: AccountScreen(controller: controller),
        ),
      );
      await tester.pumpAndSettle();

      final player = tester.widget<QrFramePlayer>(
        find.byType(QrFramePlayer).last,
      );
      expect(player.showControls, isTrue);
      expect(
        find.byKey(const ValueKey('account-qr-controls-slot')),
        findsOneWidget,
      );
      expect(find.textContaining('of 2'), findsNothing);
      final help = find.text('Scan not working?');
      if (help.hitTestable().evaluate().isEmpty) {
        await tester.ensureVisible(help);
      }
      await tester.tap(help);
      await tester.pumpAndSettle();
      final pause = vaultControl(VaultSemanticIds.qrPause);
      final next = find.byKey(const ValueKey('qr-frame-next'));
      expect(pause, findsOneWidget);
      expect(next, findsOneWidget);
      await tester.ensureVisible(pause);
      await tester.pump();
      await tester.tap(pause);
      await tester.pumpAndSettle();
      expect(next, findsOneWidget);
      final part = find.text('Part 1 of 4');
      final wasFirst = part.evaluate().isNotEmpty;
      await tester.ensureVisible(next);
      await tester.pump();
      await tester.tap(next);
      await tester.pumpAndSettle();
      expect(part, wasFirst ? findsNothing : findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await controller.closeAccountReveal();
      expect(display.isClosed, isTrue);
    },
  );
  for (final width in [308, 342, 272]) {
    testWidgets('actual Flutter QR raster is exported at $width logical pixels', (
      tester,
    ) async {
      final source = fixture();
      final display = AccountDisplay.fromNative(
        source,
        lifetime: const TimedQrLifetime(Duration(seconds: 120)),
      );
      addTearDown(display.close);
      final key = GlobalKey();
      for (var index = 0; index < display.frames.length; index++) {
        await tester.pumpWidget(
          MaterialApp(
            home: Center(
              child: RepaintBoundary(
                key: key,
                child: SizedBox.square(
                  dimension: width.toDouble(),
                  child: CustomPaint(
                    painter: QrMatrixPainter(display.frames[index]),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final path = File(
            '../artifacts/account-qr/flutter-$width/frame-${index.toString().padLeft(3, '0')}.png',
          );
          await path.parent.create(recursive: true);
          await File('${path.parent.path}/metadata.json').writeAsString(
            jsonEncode({
              'network': source['network'],
              'frameCount': display.frames.length,
            }),
          );
          await path.writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }
    });
  }
  for (final size in [
    const Size(390, 844),
    const Size(320, 740),
    const Size(320, 568),
  ]) {
    testWidgets(
      'account warning, animated QR, hide and unmount work at $size',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final narrow = size.width == 320;
          tester.platformDispatcher.platformBrightnessTestValue = narrow
              ? Brightness.light
              : Brightness.dark;
          tester.platformDispatcher.textScaleFactorTestValue = narrow ? 2 : 1;
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          final captureKey = GlobalKey();
          final suffix = narrow
              ? (size.height == 568 ? '320-short-200-light' : '320-200-light')
              : '390-dark';
          final account = RecordingAccountService();
          final display = AccountDisplay.fromNative(
            fixture(),
            lifetime: const TimedQrLifetime(Duration(seconds: 120)),
          );
          account.onReveal = () async => display;
          final signer = VaultController(CustodyObservationNative());
          addTearDown(signer.dispose);
          await tester.pumpWidget(
            RepaintBoundary(
              key: captureKey,
              child: VaultApp(
                credentialClient: appCredentialClient(),
                passphraseService: PassphraseFake(),
                controller: signer,
                accountService: account,
                vaultService: MemoryVaultService(
                  state: VaultState.locked,
                  profile: RecoveryProfile.androidStrongBox.wireId,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await Scrollable.ensureVisible(
            tester.element(vaultControl(VaultSemanticIds.homeConnectWallet)),
            alignment: 0.5,
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.bySemanticsIdentifier(VaultSemanticIds.homeConnectWallet),
          );
          await tester.pumpAndSettle();
          await _captureScreen(tester, captureKey, 'account-warning-$suffix');
          await tester.scrollUntilVisible(
            find.textContaining("Vizor Wallet will see this vault's balance"),
            150,
          );
          await tester.pump();
          expect(
            find.textContaining(
              "Vizor Wallet will see this vault's balance, activity and messages. It can't spend without Vizor Vault.",
            ),
            findsOneWidget,
          );
          expect(find.text('Unified full viewing key'), findsNothing);
          expect(find.byType(CheckboxListTile), findsNothing);
          expect(vaultControl(VaultSemanticIds.actionBack), findsOneWidget);
          final reveal = vaultControl(VaultSemanticIds.accountExportApprove);
          expect(reveal.hitTestable(), findsOneWidget);
          expect(account.reveals, isEmpty);
          final before = tester.getRect(reveal);
          await tester.drag(
            find.byType(Scrollable).first,
            const Offset(0, -240),
          );
          await tester.pumpAndSettle();
          expect(tester.getRect(reveal), before);
          await tester.tap(reveal);
          await tester.pumpAndSettle();
          expect(account.reveals, hasLength(1));
          expect(find.byType(QrFramePlayer), findsOneWidget);
          expect(
            tester
                .widget<QrFramePlayer>(find.byType(QrFramePlayer))
                .quietZoneInPlate,
            isTrue,
          );
          await tester.drag(
            find.byType(Scrollable).first,
            const Offset(0, 1000),
          );
          await tester.pumpAndSettle();
          final qrPlate = find.descendant(
            of: find.byType(QrFramePlayer),
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is CustomPaint && widget.painter is QrMatrixPainter,
            ),
          );
          await tester.ensureVisible(
            find.byKey(const ValueKey('qr-plate-square')),
          );
          await tester.pumpAndSettle();
          final qrRect = tester.getRect(
            find.byKey(const ValueKey('qr-plate-square')),
          );
          final qrViewport = tester.getRect(
            find.ancestor(of: qrPlate, matching: find.byType(Scrollable)).first,
          );
          expect(qrRect.width, qrRect.height);
          expect(qrRect.top, greaterThanOrEqualTo(qrViewport.top));
          expect(qrRect.bottom, lessThanOrEqualTo(qrViewport.bottom));
          final plateRect = tester.getRect(
            find.byKey(const ValueKey('qr-plate-square')),
          );
          expect(plateRect.size, qrRect.size);
          expect(
            find.byKey(const ValueKey('account-qr-controls-slot')),
            findsOneWidget,
          );
          expect(find.textContaining('of 2'), findsNothing);
          expect(
            find.text(
              'Use your wallet app to scan this QR and connect your account.',
              skipOffstage: false,
            ),
            findsNothing,
          );
          await tester.drag(
            find.byType(Scrollable).first,
            const Offset(0, 1000),
          );
          await tester.pumpAndSettle();
          await _captureScreen(tester, captureKey, 'account-display-$suffix');
          expect(find.byKey(const ValueKey('account-birthdate')), findsNothing);
          expect(find.text('Viewing key · shielded account'), findsNothing);
          await tester.scrollUntilVisible(find.text('Done'), 200);
          await tester.tap(
            find.bySemanticsIdentifier(VaultSemanticIds.accountExportHide),
          );
          await tester.pumpAndSettle();
          expect(display.isClosed, isTrue);
          expect(account.cancellations, account.reveals);
          expect(find.byType(HomeScreen), findsOneWidget);
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          await account.privacy.close();
        } finally {
          semantics.dispose();
        }
      },
    );
  }
}
