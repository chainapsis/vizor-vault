import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/controller_messages.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart' as task;
import 'package:vizor_vault/core/design/widgets/vault_button.dart'
    as foundation;
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:vizor_vault/core/design/widgets/vault_result.dart';
import 'package:vizor_vault/core/design/widgets/vault_sheet.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/features/connectivity/widgets/connection_path_notice.dart';
import 'package:vizor_vault/features/connectivity/widgets/connection_signal_panel.dart';
import 'package:vizor_vault/features/connectivity/widgets/home_connection_warning.dart';
import 'package:vizor_vault/features/signing/screens/request_refusal_presentation.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/connection_state_fake.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';

const _online = ConnectionObservation.networkPath(
  NetworkConnectionStatus.detected,
  {ConnectionInterface.wifi},
  ConnectionSetting.off,
);

Widget _notice(VoidCallback? close) => VaultResult(
  variant: VaultResultVariant.notice,
  title: 'Public notice',
  detail: 'A public diagnostic is available for this check.',
  supportDetails: const Text('Public diagnostic TEST-01'),
  primaryAction: VaultResultAction(label: 'Continue', onPressed: close),
  onClose: close,
);

Widget _launcher(VoidCallback Function(BuildContext) open) => Builder(
  builder: (context) => Scaffold(
    body: TextButton(onPressed: open(context), child: const Text('Open')),
  ),
);

void main() {
  setUpAll(loadCaptureFonts);
  setUp(() {
    ConnectionSignalPanel.debugDisableMotion = true;
    addTearDown(() => ConnectionSignalPanel.debugDisableMotion = false);
  });

  testWidgets('both capsule buttons use the design minimum and headline', (
    t,
  ) async {
    await t.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: Column(
            children: [
              task.VaultButton(label: 'Operational', onPressed: () {}),
              foundation.VaultButton(label: 'Foundation', onPressed: () {}),
            ],
          ),
        ),
      ),
    );
    for (final type in [task.VaultButton, foundation.VaultButton]) {
      final control = find.byType(type);
      expect(t.getSize(control).height, 54);
      final text = find.descendant(of: control, matching: find.byType(Text));
      final widget = t.widget<Text>(text);
      final style = DefaultTextStyle.of(t.element(text)).style
          .merge(widget.style);
      expect(style.fontSize, 17);
      expect(style.fontWeight, FontWeight.w600);
    }
  });

  testWidgets('a notice leads with its icon and expands support in its route', (
    t,
  ) async {
    await t.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: _launcher(
          (context) =>
              () => task.showVaultSheet<void>(
                context,
                builder: (_, close) => _notice(close),
              ),
        ),
      ),
    );
    await t.tap(find.text('Open'));
    await t.pumpAndSettle();
    expect(
      t.widget<VaultSheetContents>(find.byType(VaultSheetContents)).showTitle,
      isFalse,
    );
    expect(find.text('Notice'), findsNothing);
    expect(find.text('Public diagnostic TEST-01'), findsNothing);
    await t.tap(find.text(ScreenCopy.detailsForSupport));
    await t.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.text('Public diagnostic TEST-01'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('vault-sheet-close-circle')),
      findsOneWidget,
    );
    expect(find.textContaining('Copy'), findsNothing);
    await t.tap(find.text(ScreenCopy.detailsForSupport));
    await t.pumpAndSettle();
    expect(find.text('Public diagnostic TEST-01'), findsNothing);
    await t.tap(find.text('Continue'));
    await t.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
  });

  testWidgets('the concrete connection path is ordinary body text', (t) async {
    await t.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: const Scaffold(body: ConnectionPathNotice(_online)),
      ),
    );
    expect(find.byType(VaultCautionCard), findsNothing);
    expect(find.textContaining('Wi-Fi'), findsOneWidget);
  });

  testWidgets(
    'expanded sheet details scroll while its only Close stays usable',
    (t) async {
      t.view.physicalSize = const Size(320, 568);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      var routeNotifications = 0;
      await t.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: _launcher(
            (context) =>
                () => task.showVaultSheet<void>(
                  context,
                  builder: (_, close) => VaultResult(
                    variant: VaultResultVariant.notice,
                    title: 'Notice',
                    detail: 'A public diagnostic is available.',
                    supplement: task.VaultSupportDetails(
                      onRouteChanged: (_) => routeNotifications++,
                      details: Column(
                        children: [
                          for (var i = 0; i < 20; i++)
                            Text('Public diagnostic $i'),
                        ],
                      ),
                    ),
                    primaryAction: VaultResultAction(
                      label: 'Continue',
                      onPressed: close,
                    ),
                    onClose: close,
                  ),
                ),
          ),
        ),
      );
      await t.tap(find.text('Open'));
      await t.pumpAndSettle();
      expect(find.text('Notice'), findsOneWidget);
      await t.ensureVisible(find.text(ScreenCopy.detailsForSupport));
      await t.tap(find.text(ScreenCopy.detailsForSupport));
      await t.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(routeNotifications, 0);
      await t.ensureVisible(find.text('Public diagnostic 19'));
      await t.pumpAndSettle();
      expect(find.text('Public diagnostic 19').hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.tap(find.byKey(const ValueKey('vault-sheet-close-circle')));
      await t.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
    },
  );

  for (final viewport in captureViewports.take(2)) {
    testWidgets('refusal assurance matches design ink ${viewport.name}', (
      t,
    ) async {
      await t.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(viewport.brightness),
          home: RequestRefusalPage(
            presentation: requestRefusalPresentation(
              const ControllerMessage(
                ControllerMessageCode.requestAccountMismatch,
              ),
              ios: false,
            )!,
            detail: ScreenCopy.otherWalletRefusalDetail,
            close: () {},
            exitIdentifier: 'public.close',
          ),
        ),
      );
      await t.pumpAndSettle();
      final text = find.text(ScreenCopy.nothingWasSigned);
      expect(t.widget<Text>(text).style!.color, t.element(text).colors.ok);
      expect(
        t.getBottomLeft(text).dy,
        lessThan(t.getTopLeft(find.text('Close')).dy),
      );
    });

    testWidgets('capture shared visual batch ${viewport.name}', (t) async {
      configureCaptureViewport(t, viewport, safeArea: true);
      final boundary = GlobalKey();
      Future<void> show(Widget home) async {
        await t.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(viewport.brightness),
              home: home,
            ),
          ),
        );
        await t.pumpAndSettle();
      }

      Future<void> capture(String scene) => captureDesignSurface(
        t,
        boundaryKey: boundary,
        scenario: 'backlog-$scene',
        viewport: viewport,
        primaryControls: const [],
        evidence: const {'data': 'public synthetic fixture'},
      );
      await show(
        RequestRefusalPage(
          presentation: requestRefusalPresentation(
            const ControllerMessage(
              ControllerMessageCode.requestAccountMismatch,
            ),
            ios: false,
          )!,
          detail: ScreenCopy.otherWalletRefusalDetail,
          close: () {},
          exitIdentifier: 'public.close',
        ),
      );
      await capture('refusal');
      await show(
        Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(24),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  task.VaultButton(
                    label: 'Operational action',
                    onPressed: () {},
                  ),
                  const SizedBox(height: 12),
                  foundation.VaultButton(
                    label: 'Foundation action',
                    onPressed: () {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await capture('buttons');
      await show(
        _launcher(
          (context) =>
              () => task.showVaultSheet<void>(
                context,
                builder: (_, close) => _notice(close),
              ),
        ),
      );
      await t.tap(find.text('Open'));
      await t.pumpAndSettle();
      await capture('notice');
      await t.tap(find.text(ScreenCopy.detailsForSupport));
      await t.pumpAndSettle();
      await capture('support-expanded');
      // Dispose this navigator before presenting the real connection sheet.
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
      final service = ConnectionFake()
        ..support = ConnectionSupport.iosPath
        ..result = _online;
      final connections = ConnectionStateController(service)
        ..onLifecycle(AppLifecycleState.resumed);
      final rig = RetirementRig(
        native: CustodyObservationNative(),
        connections: connections,
      );
      addTearDown(() async {
        await rig.dispose();
        connections.dispose();
      });
      await rig.app.refreshInventory();
      await connections.refresh();
      await show(
        _launcher(
          (context) =>
              () => showHomeConnectionWarning(
                context,
                rig.app,
                presentation: HomeConnectionWarningPresentation(),
              ),
        ),
      );
      await t.tap(find.text('Open'));
      await t.pumpAndSettle();
      await capture('connection');
    });
  }
}
