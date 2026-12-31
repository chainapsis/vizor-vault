import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/theme/vault_icons.dart';
import 'package:vizor_vault/core/design/widgets/edge_fade.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/features/connectivity/widgets/connection_signal_panel.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_entry_public_screen.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/connection_state_fake.dart';
import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });
  setUp(() {
    ConnectionSignalPanel.debugDisableMotion = true;
    addTearDown(() => ConnectionSignalPanel.debugDisableMotion = false);
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final (name, size, scale) in [
      ('375', const Size(375, 812), 1.0),
      ('430', const Size(430, 932), 1.0),
      ('375-200', const Size(375, 812), 2.0),
    ]) {
      final viewport = (
        name: '${platform.name}-$name-light',
        size: size,
        textScale: scale,
        brightness: Brightness.light,
      );

      Future<GlobalKey> mount(WidgetTester tester, Widget child) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(viewport.brightness, platform: platform),
              home: child,
            ),
          ),
        );
        await tester.pumpAndSettle();
        return boundary;
      }

      Future<void> capture(
        WidgetTester tester,
        GlobalKey boundary,
        String screen,
        List<String> controls,
      ) => captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'polish-$screen',
        viewport: viewport,
        primaryControls: controls,
        evidence: const {'publicFixturesOnly': true},
      );

      testWidgets('signing guidance centered ${viewport.name}', (tester) async {
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        rig.app.selectSection(AppSection.settings);
        final boundary = await mount(tester, ProductShell(controller: rig.app));
        final row = vaultControl(VaultSemanticIds.settingsSigning);
        await tester.ensureVisible(row);
        await tester.tap(row);
        await tester.pumpAndSettle();
        final short = find.text('The same check protects your account QR.');
        await tester.ensureVisible(short);
        await tester.pumpAndSettle();
        await capture(tester, boundary, 'signing', ['Save']);
        for (final text in [
          find.text(
            'Wrong PIN adds wait time only. Vizor Vault never erases itself.',
          ),
          short,
        ]) {
          expect(tester.getCenter(text).dx, closeTo(size.width / 2, .1));
        }
        expect(tester.takeException(), isNull);
      });

      testWidgets('warning title clears top fade ${viewport.name}', (
        tester,
      ) async {
        final ios = platform == TargetPlatform.iOS;
        final service = ConnectionFake()
          ..support = ios
              ? ConnectionSupport.iosPath
              : ConnectionSupport.observed
          ..result = ios
              ? const ConnectionObservation.networkPath(
                  NetworkConnectionStatus.detected,
                  {ConnectionInterface.wifi},
                  ConnectionSetting.on,
                )
              : const ConnectionObservation(
                  support: ConnectionSupport.observed,
                  airplaneMode: ConnectionSetting.off,
                  wifi: ConnectionSetting.on,
                  bluetooth: ConnectionSetting.on,
                  locationServices: ConnectionSetting.on,
                  usbDebugging: UsbDebuggingSetting.unknown,
                );
        final connections = ConnectionStateController(service)
          ..onLifecycle(AppLifecycleState.resumed);
        final rig = RetirementRig(connections: connections);
        addTearDown(() async {
          await rig.dispose();
          connections.dispose();
        });
        await rig.app.refreshInventory();
        final boundary = await mount(
          tester,
          ProductShell(controller: rig.app, connectionState: connections),
        );
        if (find.byType(BottomSheet).evaluate().isEmpty) {
          await tester.tap(
            vaultControl(VaultSemanticIds.homeConnectionWarning),
          );
          await tester.pumpAndSettle();
        }
        final title = find.text('This phone is connected to a network');
        await capture(tester, boundary, 'connection', [
          'Check again',
          'Ignore',
        ]);
        final signal = find.byType(ConnectionSignalPanel);
        expect(
          tester.getBottomLeft(signal).dy - tester.getTopLeft(signal).dy,
          closeTo(scale > 1.5 ? 64 : 144, .01),
        );
        final warnings = find.descendant(
          of: find.byType(BottomSheet),
          matching: find.byIcon(VaultIcons.warnFill),
        );
        final labels = ios
            ? ['Network', 'Location Services']
            : [
                'Turn on Airplane Mode',
                'Turn off Wi-Fi',
                'Turn off Bluetooth',
                'Turn off Location Services',
              ];
        expect(warnings, findsNWidgets(labels.length));
        for (final (i, label) in labels.indexed) {
          final icon = warnings.at(i);
          final rect = tester.getRect(icon);
          expect(rect.size, const Size.square(18));
          expect(
            tester.widget<Icon>(icon).color,
            tester.element(icon).colors.warnInk,
          );
          expect(tester.getTopLeft(find.text(label)).dx - rect.right, 12);
        }
        if (ios) {
          final airplane = tester.getRect(find.byIcon(VaultIcons.airplane));
          final labelLeft = tester.getTopLeft(find.text('Airplane Mode')).dx;
          expect(labelLeft - airplane.right, 12);
          expect(labelLeft, tester.getTopLeft(find.text('Network')).dx);
          expect(tester.getTopLeft(find.text('Bluetooth')).dx, labelLeft);
        }
        final scroll = find.ancestor(
          of: title,
          matching: find.byType(SingleChildScrollView),
        );
        expect(scroll, findsOneWidget);
        expect(
          tester.getTopLeft(title).dy - tester.getTopLeft(scroll).dy,
          greaterThanOrEqualTo(EdgeFade.topHeight),
          reason: 'The resting title must be below the scroll mask.',
        );
        final fade = tester.widget<EdgeFade>(
          find.ancestor(of: scroll, matching: find.byType(EdgeFade)).first,
        );
        expect(fade.bottom, isTrue);
        expect(fade.bottomExtent, EdgeFade.bottomHeight);
        final actions = vaultControl(
          VaultSemanticIds.homeIgnoreConnectionWarning,
        );
        expect(actions.hitTestable(), findsOneWidget);
        await tester.tap(actions);
        await tester.pumpAndSettle();
        expect(rig.app.ignoredOfflineRisk, isTrue);
        expect(tester.takeException(), isNull);
      });

      testWidgets('lock failure copy fits ${viewport.name}', (tester) async {
        final boundary = await mount(
          tester,
          WalletEntryPublicScreen(
            state: WalletEntryPublicState.lockFailure,
            onRetry: () {},
          ),
        );
        await capture(tester, boundary, 'lock', ['Try again']);
        final detail = find.descendant(
          of: find.text(ScreenCopy.retryCloseCheck),
          matching: find.byType(RichText),
        );
        final paragraph = tester.renderObject<RenderParagraph>(detail);
        final painter = TextPainter(
          text: paragraph.text,
          textDirection: paragraph.textDirection,
          textScaler: paragraph.textScaler,
        )..layout(maxWidth: paragraph.size.width);
        if (scale == 1) expect(painter.computeLineMetrics(), hasLength(2));
        painter.dispose();
        expect(find.text('Try again').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
