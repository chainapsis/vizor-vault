import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/native_service.dart';
import 'package:seal/data/recovery_service.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/ui/app_controller.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/product_shell.dart';
import 'package:seal/ui/seal_controller.dart';

import 'support/custody_fakes.dart';
import 'support/address_fakes.dart';

class CaptureNative implements NativeService {
  @override
  Future<Map<String, dynamic>> call(Map<String, dynamic> command) async {
    if (command['op'] != 'open') return {'ok': true};
    final manifest = jsonDecode(
      File('../fixtures/ordinary-send/manifest.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    return {
      'ok': true,
      'handle': List.filled(64, 'a').join(),
      'review': jsonDecode(
        File('../fixtures/ordinary-send/review.json').readAsStringSync(),
      ),
      'reviewHash': manifest['review_hash'],
      'requestDigest': manifest['request_digest'],
      'effectHash': manifest['effect_hash'],
    };
  }

  @override
  Future<Map<String, dynamic>> probe() async => {
    'platform': 'android',
    'status': 'available',
    'physicalValidation': false,
    'details': ['Capability probes do not establish supported custody.'],
    'profiles': [
      {
        'id': 'android-strongbox',
        'status': 'available',
        'securityLevel': 'strongbox',
        'hardwareAuthentication': true,
        'reason': 'The disposable key matched the requested prototype profile.',
      },
    ],
  };
}

Future<void> _capture(
  WidgetTester tester, {
  required String surface,
  required Size size,
  required double textScale,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final signer = SealController(
    CaptureNative(),
    fixtureLoader: () async => {'account': '00', 'request': '00'},
  );
  addTearDown(() async {
    await signer.cancel();
    signer.dispose();
  });
  if ({'home', 'locked', 'security', 'settings'}.contains(surface)) {
    await signer.probe();
  }
  if (surface == 'review') await signer.loadRequest();

  final stage = switch (surface) {
    'welcome' => AppStage.welcome,
    'protection' => AppStage.protection,
    'home' || 'locked' || 'security' || 'settings' => AppStage.shell,
    'review' => AppStage.syntheticReview,
    _ => throw ArgumentError.value(surface),
  };
  final app = AppController(
    signer,
    addressService: RecordingAddressService(),
    initialStage: stage,
    vaultService: MemoryVaultService(
      state: {'locked', 'security', 'settings'}.contains(surface)
          ? VaultState.locked
          : VaultState.empty,
      profile: {'locked', 'security', 'settings'}.contains(surface)
          ? RecoveryProfile.androidStrongBox.wireId
          : null,
    ),
  );
  addTearDown(app.dispose);
  if (surface != 'review') await app.refreshInventory();
  if (surface == 'protection') await app.runCapabilityProbe();
  if (surface == 'security') app.selectSection(AppSection.security);
  if (surface == 'settings') app.selectSection(AppSection.settings);
  final boundary = GlobalKey();

  await tester.pumpWidget(
    RepaintBoundary(
      key: boundary,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildAppTheme(Brightness.dark),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: ProductShell(controller: app),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
  if (surface == 'settings') {
    expect(find.text('Zcash testnet'), findsOneWidget);
    expect(find.text('Account 0'), findsOneWidget);
    expect(find.text('Stored on this phone'), findsOneWidget);
    expect(find.text('StrongBox'), findsOneWidget);
  }

  final rendered =
      boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await rendered.toImage();
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    final suffix = textScale == 1 ? '390' : '320-200';
    final destination = File(
      '../artifacts/flutter-captures/$surface-$suffix.png',
    );
    await destination.parent.create(recursive: true);
    await destination.writeAsBytes(png!.buffer.asUint8List());
    image.dispose();
  });
  if (textScale == 2) {
    final terminal = switch (surface) {
      'welcome' => find.text('Get started'),
      'protection' => find.text('Open limited preview'),
      'home' => find.text('Set up a vault'),
      'locked' => find.text('Check receive address'),
      'security' => find.text('Inspect again'),
      'settings' => find.text('Offline updates are not configured'),
      'review' => find.text('Signing unavailable'),
      _ => throw ArgumentError.value(surface),
    };
    if (surface == 'review') {
      await tester.dragUntilVisible(
        terminal,
        find.byType(ListView),
        const Offset(0, -240),
      );
    } else if (surface == 'security' || surface == 'settings') {
      final heading = find
          .text(surface == 'security' ? 'Security' : 'Settings')
          .first;
      final scrollable = Scrollable.of(tester.element(heading));
      for (
        var attempt = 0;
        attempt < 5 && terminal.evaluate().isEmpty;
        attempt++
      ) {
        scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
        await tester.pumpAndSettle();
      }
    } else {
      await tester.scrollUntilVisible(terminal, 240);
    }
    await tester.pumpAndSettle();
    expect(terminal, findsOneWidget);
    expect(terminal.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  }
  await signer.cancel();
}

void main() {
  setUpAll(() async {
    final geist = FontLoader('Geist')
      ..addFont(rootBundle.load('assets/fonts/Geist-Regular.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Geist-SemiBold.ttf'));
    final geistMono = FontLoader('Geist Mono')
      ..addFont(rootBundle.load('assets/fonts/GeistMono-Regular.ttf'));
    final youngSerif = FontLoader('Young Serif')
      ..addFont(rootBundle.load('assets/fonts/YoungSerif-Regular.ttf'));
    final materialIcons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await Future.wait(<Future<void>>[
      geist.load(),
      geistMono.load(),
      youngSerif.load(),
      materialIcons.load(),
    ]);
  });

  for (final surface in [
    'welcome',
    'protection',
    'home',
    'locked',
    'security',
    'settings',
    'review',
  ]) {
    testWidgets('capture $surface at 390', (tester) async {
      await _capture(
        tester,
        surface: surface,
        size: const Size(390, 844),
        textScale: 1,
      );
    });

    testWidgets('capture $surface at 320 and 200 percent text', (tester) async {
      await _capture(
        tester,
        surface: surface,
        size: const Size(320, 720),
        textScale: 2,
      );
    });
  }
}
