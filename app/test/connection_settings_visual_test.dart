import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/account_display_name.dart';
import 'package:seal/data/recovery_service.dart';
import 'package:seal/data/setup_metadata_service.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/ui/app_controller.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/product_shell.dart';
import 'package:seal/ui/seal_controller.dart';

import 'support/custody_fakes.dart';

final class _DefaultAccountNameStore implements AccountDisplayNameStore {
  @override
  Future<AccountDisplayName?> load() async => null;

  @override
  Future<void> save(AccountDisplayName name) async {}

  @override
  Future<void> clear() async {}
}

Future<void> _capture(GlobalKey key, String name) async {
  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final image = await boundary.toImage();
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  final output = File('../artifacts/connection-settings/$name.png');
  await output.parent.create(recursive: true);
  await output.writeAsBytes(bytes!.buffer.asUint8List());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    final geist = FontLoader('Geist')
      ..addFont(rootBundle.load('assets/fonts/Geist-Regular.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Geist-Medium.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Geist-SemiBold.ttf'));
    final newsreader = FontLoader('Newsreader')
      ..addFont(rootBundle.load('assets/fonts/Newsreader72pt-Regular.ttf'));
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await Future.wait([geist.load(), newsreader.load(), icons.load()]);
  });

  for (final variant
      in <({String name, Size size, double scale, Brightness brightness})>[
        (
          name: 'light',
          size: const Size(390, 844),
          scale: 1,
          brightness: Brightness.light,
        ),
        (
          name: 'dark',
          size: const Size(390, 844),
          scale: 1,
          brightness: Brightness.dark,
        ),
        (
          name: 'large-text',
          size: const Size(320, 720),
          scale: 2,
          brightness: Brightness.light,
        ),
      ]) {
    testWidgets('captures first connection Home and Settings ${variant.name}', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = variant.size;
      tester.platformDispatcher.textScaleFactorTestValue = variant.scale;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      final signer = SealController(CustodyObservationNative());
      final controller = AppController(
        signer,
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: RecoveryProfile.androidStrongBox.wireId,
        ),
        accountDisplayNameStore: _DefaultAccountNameStore(),
      );
      addTearDown(() {
        controller.dispose();
        signer.dispose();
      });
      await controller.refreshInventory();
      controller
        ..connectionIntroductionPending = true
        ..setupMetadata = const VaultSetupMetadata(
          origin: VaultSetupOrigin.restored,
          month: '2026-10',
        );
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildAppTheme(variant.brightness),
            home: ListenableBuilder(
              listenable: controller,
              builder: (_, _) => ProductShell(controller: controller),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Connect your wallet app'), findsOneWidget);
      if (variant.scale == 1) {
        expect(find.text('Scan request'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
      await tester.runAsync(() => _capture(boundary, 'home-${variant.name}'));

      controller.selectSection(AppSection.settings);
      await tester.pumpAndSettle();
      expect(find.text('This wallet'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.runAsync(
        () => _capture(boundary, 'settings-${variant.name}'),
      );
    });
  }
}
