import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/account/screens/receive_address_screen.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/receive_address_fixture.dart';
import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

class _Presentation implements QrPresentationClient {
  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async {}
  @override
  Future<void> end(String id) async {}
}

Future<RetirementRig> _open(WidgetTester tester) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final rig = RetirementRig();
  await rig.app.refreshInventory();
  rig.account.onReceiveAddressReveal = () async => receiveDisplayFixture({
    'ok': true,
    'kind': 'receiveAddress',
    'quantumSafe': postQuantumHalfFixture(),
    'network': kSignerNetwork,
    'address': '${kSignerNetwork == 'mainnet' ? 'u1' : 'utest1'}${'q' * 108}',
    'frameSize': 41,
  });
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await rig.app.closeAccountReveal();
    rig.dispose();
  });
  rig.app.openReceiveAddress();
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: ListenableBuilder(
        listenable: rig.app,
        builder: (_, _) => ReceiveAddressScreen(
          controller: rig.app,
          presentationService: _Presentation(),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return rig;
}

void main() {
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
    final sdk = File(Platform.resolvedExecutable).parent.parent.parent;
    final menlo = File('/System/Library/Fonts/Menlo.ttc');
    final font = FontLoader('Menlo')
      ..addFont(
        (menlo.existsSync()
                ? menlo
                : File('${sdk.path}/material_fonts/Roboto-Regular.ttf'))
            .readAsBytes()
            .then(ByteData.sublistView),
      );
    await font.load();
  });
  for (final (size, scale, platform) in [
    (const Size(375, 812), 1.0, TargetPlatform.iOS),
    (const Size(412, 915), 1.0, TargetPlatform.android),
    (const Size(320, 740), 1.0, TargetPlatform.android),
    (const Size(375, 812), 2.0, TargetPlatform.iOS),
  ]) {
    testWidgets('receive QR spends only spare space at $size scale=$scale', (
      tester,
    ) async {
      configureCaptureViewport(tester, (
        name: 'receive',
        size: size,
        textScale: scale,
        brightness: Brightness.light,
      ), safeArea: true);
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await _open(tester);
      final plate = tester.getRect(
        find.byKey(const ValueKey('qr-plate-square')),
      );
      if (size.width >= 375 && scale == 1) {
        expect(plate.width, greaterThan(200));
        expect(plate.width, lessThanOrEqualTo(312));
        // Check an address sits in the top bar, above the plate.
        final check = tester.getRect(
          vaultControl(VaultSemanticIds.homeCheckReceiveAddress),
        );
        expect(check.bottom, lessThan(plate.top));
        expect(
          tester
              .state<ScrollableState>(find.byType(Scrollable))
              .position
              .maxScrollExtent,
          0,
        );
      } else {
        expect(plate.width, 200);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'Receive keeps the same QR and controls in one clear pane on resize',
    (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      final qr = vaultControl(VaultSemanticIds.receiveAddressQr);
      final rotate = vaultControl(VaultSemanticIds.receiveAddressRotate);
      final done = find.text(ScreenCopy.done);
      final rig = await _open(tester);
      final displayId = rig.app.accountDisplayId!;

      for (final (size, hinge, pane) in [
        (
          const Size(864, 800),
          const Rect.fromLTWH(420, 0, 24, 800),
          const Rect.fromLTWH(0, 0, 420, 800),
        ),
        (
          const Size(1114, 720),
          const Rect.fromLTWH(540, 0, 34, 720),
          const Rect.fromLTWH(0, 0, 540, 720),
        ),
        (
          const Size(704, 800),
          const Rect.fromLTWH(320, 0, 24, 800),
          const Rect.fromLTWH(344, 0, 360, 800),
        ),
        (
          const Size(900, 900),
          const Rect.fromLTWH(0, 438, 900, 24),
          const Rect.fromLTWH(0, 0, 900, 438),
        ),
      ]) {
        tester.view
          ..physicalSize = size
          ..displayFeatures = [
            ui.DisplayFeature(
              bounds: hinge,
              type: ui.DisplayFeatureType.hinge,
              state: ui.DisplayFeatureState.postureHalfOpened,
            ),
          ];
        await tester.pumpAndSettle();
        for (final target in [
          qr,
          vaultControl(VaultSemanticIds.receiveAddressShielded),
          vaultControl(VaultSemanticIds.receiveAddressPostQuantum),
          vaultControl(VaultSemanticIds.actionClose),
          vaultControl(VaultSemanticIds.homeCheckReceiveAddress),
          done,
        ]) {
          final rect = tester.getRect(target);
          expect(rect.intersect(pane), rect, reason: target.toString());
        }
        for (final choice in [
          vaultControl(VaultSemanticIds.receiveAddressShielded),
          vaultControl(VaultSemanticIds.receiveAddressPostQuantum),
        ]) {
          expect(tester.getSize(choice).height, greaterThanOrEqualTo(48));
        }
        final plate = tester.getSize(qr);
        expect(plate.width, plate.height);
        expect(
          plate.width,
          pane.width < 375 ? equals(200) : greaterThanOrEqualTo(200),
        );
        // The address and Rotate scroll on a short horizontal pane.
        for (final target in [
          vaultControl(VaultSemanticIds.receiveAddressValue),
          rotate,
        ]) {
          await tester.ensureVisible(target);
          await tester.pumpAndSettle();
          final rect = tester.getRect(target);
          expect(rect.intersect(pane), rect);
        }
        expect(rotate.hitTestable(), findsOneWidget);
        expect(done.hitTestable(), findsOneWidget);
        expect(rig.app.accountDisplayId, displayId);
        expect(rig.account.receiveAddressReveals, [displayId]);
        expect(rig.account.reveals, isEmpty);
        expect(rig.account.cancellations, isEmpty);
        expect(tester.takeException(), isNull);
      }
      await tester.tap(done);
      await tester.pumpAndSettle();
      expect(rig.account.cancellations, [displayId]);
    },
  );
}
