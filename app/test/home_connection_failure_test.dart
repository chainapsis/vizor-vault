import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/connection_state_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/connection_state_controller.dart';
import 'package:vault/ui/home_presentation.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/vault_controller.dart';

import 'support/connection_state_fake.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/uiux_round1_capture.dart' show loadCaptureFonts;

void main() {
  setUpAll(loadCaptureFonts);
  for (final size in const [
    Size(375, 812),
    Size(390, 844),
    Size(430, 932),
    Size(390, 820),
  ]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        'settings-open failure keeps its action visible $size $brightness',
        (t) async {
          t.view.physicalSize = size;
          t.view.devicePixelRatio = 1;
          addTearDown(t.view.resetPhysicalSize);
          addTearDown(t.view.resetDevicePixelRatio);
          final signer = VaultController(CustodyObservationNative());
          addTearDown(signer.dispose);
          final app = AppController(
            signer,
            vaultService: MemoryVaultService(
              state: VaultState.locked,
              profile: 'android-strongbox',
            ),
            networkService: RemovalNetworkService(),
            passphraseService: PassphraseFake(),
          );
          addTearDown(app.dispose);
          await app.refreshInventory();
          final service = ConnectionFake()
            ..result = const ConnectionObservation(
              support: ConnectionSupport.observed,
              airplaneMode: ConnectionSetting.off,
              wifi: ConnectionSetting.on,
              bluetooth: ConnectionSetting.off,
              usbDebugging: UsbDebuggingSetting.unknown,
            )
            ..onOpen = () async => throw StateError('public fixture');
          final connections = ConnectionStateController(service);
          addTearDown(connections.dispose);
          connections.onLifecycle(AppLifecycleState.resumed);
          await t.pump();
          await connections.openSettings();
          await t.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(brightness),
              home: MediaQuery(
                data: MediaQueryData(
                  size: size,
                  padding: EdgeInsets.only(top: 24),
                  textScaler: TextScaler.noScaling,
                ),
                child: ProductShell(
                  controller: app,
                  connectionState: connections,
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
          expect(
            card.message,
            contains('Connection settings could not be opened.'),
          );
          final action = find.text('Open connection settings');
          expect(action.hitTestable(), findsOneWidget);
          expect(
            t.getBottomRight(action).dy,
            lessThanOrEqualTo(
              t.getBottomRight(find.byType(HomeGuidanceCard)).dy,
            ),
          );
          final message = find.text(card.message);
          final scrollable = find.ancestor(
            of: message,
            matching: find.byType(SingleChildScrollView),
          );
          expect(scrollable, findsOneWidget);
          final state = t.state<ScrollableState>(
            find.descendant(of: scrollable, matching: find.byType(Scrollable)),
          );
          if (state.position.maxScrollExtent > 0) {
            await t.drag(scrollable, const Offset(0, -400));
            await t.pumpAndSettle();
            expect(state.position.extentAfter, closeTo(0, 0.01));
          }
          final paragraph = t.renderObject<RenderParagraph>(message);
          const failure = 'Connection settings could not be opened.';
          final boxes = paragraph.getBoxesForSelection(
            TextSelection(
              baseOffset: card.message.indexOf(failure),
              extentOffset: card.message.length,
            ),
          );
          expect(boxes, isNotEmpty);
          final end = paragraph.localToGlobal(boxes.last.toRect().center);
          expect(
            t.getRect(scrollable).contains(end),
            isTrue,
            reason: 'The failure sentence must be reachable inside the clipped message viewport.',
          );
          expect(action.hitTestable(), findsOneWidget);
        },
      );
    }
  }
}
