import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_toolbar.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/wallet/state/credential_form_state.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_heading_layout.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_presenter.dart';
import 'package:vizor_vault/features/wallet/widgets/pin_entry_widgets.dart';

import 'support/credential_operation_actor.dart';
import 'support/design_capture.dart';

const operation =
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const channel = MethodChannel('com.keplr.vizor.vault/keyboard_toolbar');
Future<void> paint(WidgetTester tester) async {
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
  });

  Future<(CredentialOperationActor, CredentialRouteController, int Function())>
  mount(
    WidgetTester tester,
    TargetPlatform platform,
    CredentialMethod method, {
    bool signing = false,
    int lateMountMs = 0,
  }) async {
    debugDefaultTargetPlatformOverride = platform;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(375, 812)
      ..padding = const FakeViewPadding(top: 50, bottom: 34)
      ..viewPadding = const FakeViewPadding(top: 50, bottom: 34);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (_) async => null,
    );
    final epoch = binding.clock.now();
    var reads = 0;
    final flow = signing ? CredentialFlow.signing : CredentialFlow.unlock;
    final actor = CredentialOperationActor();
    final controller = CredentialRouteController(
      actor,
      now: () {
        reads++;
        return binding.clock.now().difference(epoch);
      },
      contextFor: (_) => CredentialContext(
        flow,
        signing: signing ? const CredentialSigningHeader.request() : null,
      ),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      await actor.dispose();
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
      tester.view.reset();
      debugDefaultTargetPlatformOverride = null;
    });
    unawaited(
      controller.run(
        operation,
        flow,
        () async => actor.need(
          operation,
          purpose: signing
              ? CredentialPurpose.authorize
              : CredentialPurpose.unlock,
          method: method,
          delay: 1500,
          feedback: CredentialFeedback.delayed,
        ),
      ),
    );
    await paint(tester);
    if (lateMountMs > 0) await tester.pump(Duration(milliseconds: lateMountMs));
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light, platform: platform),
        builder: (_, child) => VaultKeyboardToolbar(
          child: CredentialRoutePresenter(
            credentials: controller,
            child: child!,
          ),
        ),
        home: const Scaffold(),
      ),
    );
    await paint(tester);
    return (actor, controller, () => reads);
  }

  void ready(
    WidgetTester tester,
    CredentialMethod method, {
    bool signing = false,
  }) {
    expect(find.textContaining('Try again in'), findsNothing);
    expect(find.textContaining('0:00'), findsNothing);
    if (method == CredentialMethod.pin) {
      expect(
        tester.widget<VaultPinDots>(find.byType(VaultPinDots)).error,
        false,
      );
      expect(
        tester.widget<VaultPinKeypad>(find.byType(VaultPinKeypad)).enabled,
        true,
      );
    } else {
      final field = tester.widget<VaultSecretTextField>(
        find.byType(VaultSecretTextField),
      );
      expect(field.enabled, true);
      expect(field.error, false);
      expect(field.focusNode!.hasFocus, true);
      expect(tester.testTextInput.hasAnyClients, true);
    }
    if (signing) {
      expect(
        tester
            .widget<CredentialSigningHeading>(
              find.byType(CredentialSigningHeading),
            )
            .error,
        false,
      );
    }
    expect(tester.takeException(), isNull);
  }

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final method in CredentialMethod.values) {
      for (final signing in [false, true]) {
        testWidgets(
          '${platform.name} $method signing=$signing delay clears exactly with input gate',
          (tester) async {
            final (actor, controller, _) = await mount(
              tester,
              platform,
              method,
              signing: signing,
            );
            expect(controller.inputEnabled, false);
            expect(find.textContaining('Try again in'), findsOneWidget);
            await tester.pump(const Duration(milliseconds: 1499));
            await paint(tester);
            expect(controller.inputEnabled, false);
            expect(find.textContaining('Try again in'), findsOneWidget);
            expect(find.textContaining('0:00'), findsNothing);
            await tester.pump(const Duration(milliseconds: 1));
            await paint(tester);
            expect(controller.inputEnabled, true);
            ready(tester, method, signing: signing);
            expect(actor.comparisons, 0);
            expect(actor.issued, 1);
          },
        );

        testWidgets(
          '${platform.name} $method signing=$signing late form uses original controller deadline',
          (tester) async {
            final (actor, controller, _) = await mount(
              tester,
              platform,
              method,
              signing: signing,
              lateMountMs: 600,
            );
            expect(find.text('Try again in 0:01'), findsOneWidget);
            await tester.pump(const Duration(milliseconds: 899));
            await paint(tester);
            expect(controller.inputEnabled, false);
            expect(find.textContaining('Try again in'), findsOneWidget);
            await tester.pump(const Duration(milliseconds: 1));
            await paint(tester);
            expect(controller.inputEnabled, true);
            ready(tester, method, signing: signing);
            expect(actor.issued, 1);
            expect(actor.comparisons, 0);
          },
        );

        testWidgets(
          '${platform.name} $method signing=$signing expiry in foreground gap never restores zero counter',
          (tester) async {
            final (actor, controller, _) = await mount(
              tester,
              platform,
              method,
              signing: signing,
            );
            await tester.pump(const Duration(milliseconds: 700));
            controller.setForeground(false);
            await paint(tester);
            await tester.pump(const Duration(milliseconds: 1000));
            controller.setForeground(true);
            await paint(tester);
            expect(controller.inputEnabled, true);
            ready(tester, method, signing: signing);
            expect(actor.issued, 1);
            expect(actor.comparisons, 0);
          },
        );
      }

      testWidgets(
        '${platform.name} $method method switching cannot bypass or revive expired delay',
        (tester) async {
          final (actor, controller, _) = await mount(tester, platform, method);
          CredentialAction other() =>
              controller.frame!.method == CredentialMethod.pin
              ? CredentialAction.switchToPassword
              : CredentialAction.switchToPin;
          await tester.pump(const Duration(milliseconds: 1499));
          await controller.perform(other());
          expect(controller.frame!.method, method);
          expect(controller.inputEnabled, false);
          await tester.pump(const Duration(milliseconds: 1));
          for (var i = 0; i < 2; i++) {
            await controller.perform(other());
            await paint(tester);
            expect(controller.inputEnabled, true);
            expect(find.textContaining('Try again in'), findsNothing);
            expect(find.textContaining('0:00'), findsNothing);
          }
          expect(actor.issued, 1);
          expect(actor.comparisons, 0);
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets(
      '${platform.name} expired delay stops polling the controller clock',
      (tester) async {
        final (_, controller, reads) = await mount(
          tester,
          platform,
          CredentialMethod.pin,
        );
        await tester.pump(const Duration(milliseconds: 1500));
        await paint(tester);
        expect(controller.inputEnabled, true);
        ready(tester, CredentialMethod.pin);
        final settled = reads();
        await tester.pump(const Duration(seconds: 3));
        expect(reads(), settled);
      },
    );
  }
}
