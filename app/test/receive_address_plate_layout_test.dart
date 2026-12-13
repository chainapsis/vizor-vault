import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/qr/qr_lifetime.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/account/screens/receive_address_screen.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

class _Presentation implements QrPresentationClient {
  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async {}
  @override
  Future<void> end(String id) async {}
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
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final rig = RetirementRig();
      await rig.app.refreshInventory();
      rig.account.onReceiveAddressReveal = () async =>
          AccountDisplay.fromReceiveAddress({
            'ok': true,
            'kind': 'receiveAddress',
            'network': kSignerNetwork,
            'address':
                '${kSignerNetwork == 'mainnet' ? 'u1' : 'utest1'}${'q' * 108}',
            'frame': {'size': 41, 'modules': '0' * (41 * 41)},
          }, lifetime: const UntimedQrLifetime());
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
      final plate = tester.getRect(
        find.byKey(const ValueKey('qr-plate-square')),
      );
      if (size.width >= 375 && scale == 1) {
        expect(plate.width, greaterThan(200));
        expect(plate.width, lessThanOrEqualTo(240));
        final rotate = tester.getRect(
          vaultControl(VaultSemanticIds.receiveAddressRotate),
        );
        final check = tester.getRect(
          vaultControl(VaultSemanticIds.homeCheckReceiveAddress),
        );
        expect(check.top - rotate.bottom, greaterThanOrEqualTo(24));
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
}
