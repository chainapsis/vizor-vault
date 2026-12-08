import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_toolbar.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_form.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_presenter.dart';

import 'addition_retry_test.dart' show cancelledAddition, choose;
import 'support/credential_operation_actor.dart';
import 'support/design_capture.dart';
import 'support/material_symbols_test_font.dart';

const _capture = String.fromEnvironment('VAULT_CAPTURE_DIRECTORY');

Future<void> _paint(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
    await loadMaterialSymbolsTestFont();
  });
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final method in CredentialMethod.values) {
      for (final layout in [
        (name: '375', size: const Size(375, 812), scale: 1.0),
        (name: '320-200', size: const Size(320, 740), scale: 2.0),
      ]) {
        testWidgets(
          '${platform.name} addition retry explains the $method unlock at ${layout.name}',
          (tester) async {
            final viewport = (
              name: '${platform.name}-${layout.name}-light',
              size: layout.size,
              textScale: layout.scale,
              brightness: Brightness.light,
            );
            configureCaptureViewport(tester, viewport, safeArea: true);
            debugDefaultTargetPlatformOverride = platform;
            addTearDown(() => debugDefaultTargetPlatformOverride = null);
            binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
            final rig = await cancelledAddition();
            final native = CredentialOperationActor();
            final credentials = CredentialRouteController(
              native,
              contextFor: rig.app.credentialContext,
            );
            final operation = '1'.padLeft(64, '0');
            rig.vault.onEntry = () async {
              await credentials.run(
                operation,
                CredentialFlow.unlock,
                () async => native.need(operation, method: method),
              );
              return VaultEntryOpened(await rig.vault.inventory());
            };
            addTearDown(() async {
              await tester.pumpWidget(const SizedBox.shrink());
              credentials.dispose();
              await _paint(tester);
              await rig.dispose();
              await native.dispose();
            });
            final boundary = GlobalKey();
            await tester.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(Brightness.light, platform: platform),
                builder: (_, child) => RepaintBoundary(
                  key: boundary,
                  child: VaultKeyboardToolbar(
                    child: CredentialRoutePresenter(
                      credentials: credentials,
                      child: child!,
                    ),
                  ),
                ),
                home: ProductShell(controller: rig.app),
              ),
            );
            unawaited(choose(rig, RecoveryMode.create));
            await _paint(tester);
            expect(credentials.inputEnabled, isTrue);
            if (_capture.isNotEmpty) {
              await captureDesignSurface(
                tester,
                boundaryKey: boundary,
                scenario: 'addition-unlock-${method.name}',
                viewport: viewport,
                primaryControls: const [],
                evidence: const {
                  'scope': 'Host rendering of the actual cancelled-addition retry and global credential form; no device custody claim',
                  'inputPresentation': 'empty input; no credential entered',
                },
              );
            }
            final detail = method == CredentialMethod.password
                ? "Enter a vault's password"
                : "Enter a vault's PIN";
            expect(find.text('$detail to add another'), findsOneWidget);
            final bounds = tester.getRect(find.text('$detail to add another'));
            expect(bounds.left, greaterThanOrEqualTo(0));
            expect(bounds.top, greaterThanOrEqualTo(0));
            expect(bounds.right, lessThanOrEqualTo(viewport.size.width));
            expect(bounds.bottom, lessThanOrEqualTo(viewport.size.height));
            if (layout.scale > 1) {
              final methodSwitch = find.descendant(
                of: find.byType(CredentialRouteForm),
                matching: find.text(
                  method == CredentialMethod.password
                      ? 'Use a 6-digit PIN'
                      : 'Use a password',
                ),
              );
              await tester.ensureVisible(methodSwitch);
              await tester.pumpAndSettle();
              expect(methodSwitch.hitTestable(), findsOneWidget);
              if (method == CredentialMethod.pin) {
                expect(
                  find
                      .descendant(
                        of: find.byType(CredentialRouteForm),
                        matching: find.text('0'),
                      )
                      .hitTestable(),
                  findsOneWidget,
                );
              }
            }
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }
}
