import 'dart:ui' show Tristate;

import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/account/screens/receive_address_screen.dart';
import 'package:vizor_vault/app/app_controller.dart';

import 'retirement_controller_test.dart' show RetirementRig;

import 'support/receive_address_fixture.dart';

class _Presentation implements QrPresentationClient {
  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async {}
  @override
  Future<void> end(String id) async {}
}

void main() {
  for (final brightness in Brightness.values) {
    testWidgets(
      'Receive Done owns its action and closes once in ${brightness.name}',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        tester.view.physicalSize = const Size(375, 812);
        tester.view.devicePixelRatio = 1;
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final handle = tester.ensureSemantics();
        final rig = RetirementRig();
        final presentation = _Presentation();
        try {
          rig.account.onReceiveAddressReveal = () async =>
              AccountDisplay.fromReceiveAddress({
                'ok': true,
                'kind': 'receiveAddress',
                'quantumSafe': quantumSafeHalfFixture(),
                'network': kSignerNetwork,
                'address':
                    '${kSignerNetwork == 'mainnet' ? 'u1' : 'utest1'}${'q' * 76}',
                'frame': {'size': 21, 'modules': '1' * 441},
              });
          await rig.app.refreshInventory();
          rig.app.openReceiveAddress();
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(brightness, platform: TargetPlatform.iOS),
              home: ListenableBuilder(
                listenable: rig.app,
                builder: (_, _) => ReceiveAddressScreen(
                  controller: rig.app,
                  presentationService: presentation,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(rig.app.accountDisplay, isNotNull);
          final button = find.byWidgetPredicate(
            (widget) => widget is VaultButton && widget.label == 'Done',
          );
          final done = tester.getSemantics(button);
          final data = done.getSemanticsData();
          expect(find.bySemanticsLabel('Done'), findsOneWidget);
          expect(data.label, 'Done');
          expect(data.flagsCollection.isButton, isTrue);
          expect(data.flagsCollection.isEnabled, Tristate.isTrue);
          expect(data.hasAction(SemanticsAction.tap), isTrue);
          expect(done.rect.size, tester.getSize(button));
          final screen = tester.getSemantics(
            find.bySemanticsIdentifier(VaultSemanticIds.screenReceiveAddress),
          );
          expect(done.id, isNot(screen.id));
          expect(screen.getSemanticsData().flagsCollection.isButton, isFalse);
          expect(
            screen.getSemanticsData().hasAction(SemanticsAction.tap),
            isFalse,
          );

          tester.binding.renderViews.single.owner!.semanticsOwner!
              .performAction(done.id, SemanticsAction.tap);
          await tester.pumpAndSettle();
          expect(rig.app.stage, AppStage.shell);
          expect(rig.account.cancellations, hasLength(1));
          expect(rig.app.accountDisplay, isNull);
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await rig.dispose();
          handle.dispose();
          tester.view.reset();
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  }
}
