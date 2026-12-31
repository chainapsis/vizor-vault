import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/setup/model/recovery_dictionary.dart';
import 'package:vizor_vault/features/setup/screens/recovery_input_screen.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'recovery_input_screen_test.dart' show enterPublicFixture;
import 'retirement_controller_test.dart' show RetirementRig;
import 'setup_flow_controller_test.dart' show ControlledSetupClient;
import 'support/design_capture.dart' show loadCaptureFonts;
import 'support/vault_semantic_finders.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  const codec = StandardMethodCodec();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMessageHandler(credentialChannelName, null));

  for (final outcome in ['invalidWords', 'failed', 'accepted', 'background']) {
    testWidgets(
      'system Back cannot retire a pending restore before $outcome settles',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        tester.view.physicalSize = const Size(375, 812);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final native = ControlledSetupClient();
        final rig = RetirementRig(recoveryClient: native)..empty();
        final reply = Completer<ByteData?>();
        Map<Object?, Object?>? submitted;
        var begins = 0;
        messenger.setMockMessageHandler(credentialChannelName, (packet) async {
          final call = codec.decodeMethodCall(packet!);
          final fields = Map<Object?, Object?>.from(call.arguments as Map);
          switch (call.method) {
            case 'recoveryInput.begin':
              begins++;
              return codec.encodeSuccessEnvelope({
                ...fields,
                'status': 'input',
                'token': Uint8List(32)..fillRange(0, 32, 7),
              });
            case 'recoveryInput.submit':
              // Retain only public correlation fields, never the submitted words.
              (fields.remove('indices') as Uint8List).fillRange(0, 48, 0);
              (fields.remove('token') as Uint8List).fillRange(0, 32, 0);
              submitted = fields;
              return reply.future;
            case 'recoveryInput.cancel':
              return codec.encodeSuccessEnvelope({
                ...fields,
                'status': 'closed',
              });
            default:
              fail('Unexpected secret method ${call.method}');
          }
        });
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          if (!reply.isCompleted && submitted != null) {
            reply.complete(
              codec.encodeSuccessEnvelope({
                ...submitted!,
                'status': 'accepted',
              }),
            );
          }
          await rig.dispose();
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
        });

        await rig.app.refreshInventory();
        await rig.app.beginRestore();
        rig.app.continueSetupIntroduction();
        await rig.app.inspectProtection();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(
              Brightness.light,
              platform: TargetPlatform.android,
            ),
            home: ProductShell(controller: rig.app),
          ),
        );
        final launched = rig.app.launchRecovery(RecoveryMode.restore);
        await tester.pumpAndSettle();
        native.continueReply = Completer<SetupFlowSnapshot>()
          ..complete(native.receipt(SetupFlowPhase.restoreInput));
        await rig.app.setupFlow.continueFlow();
        await tester.pumpAndSettle();
        expect(find.byType(RecoveryInputScreen), findsOneWidget);
        expect(begins, 1);
        await enterPublicFixture(tester);
        await tester.tap(
          find.byKey(const ValueKey('vault.recovery.input.continue')),
        );
        await tester.pump();
        expect(submitted, isNotNull);
        expect(rig.app.setupFlow.saving, isTrue);
        expect(find.byType(VaultSecretTextField), findsNothing);

        for (var attempt = 0; attempt < 2; attempt++) {
          await tester.binding.handlePopRoute();
          await tester.pump();
        }
        expect(native.cancellations, 0);
        expect(rig.app.setupFlow.saving, isTrue);

        if (outcome == 'background') {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          await tester.pump(const Duration(milliseconds: 100));
          expect(native.cancellations, 0);
          expect(rig.app.setupFlow.saving, isTrue);
          expect(find.byType(VaultSecretTextField), findsNothing);
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.paused,
          );
          await tester.pump(const Duration(milliseconds: 100));
          expect(native.cancellations, 1);
          reply.complete(
            codec.encodeSuccessEnvelope({
              ...submitted!,
              'status': 'invalidWords',
            }),
          );
          await tester.pump(const Duration(milliseconds: 100));
          await launched;
          expect(rig.app.setupFlow.active, isFalse);
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pumpAndSettle();
          expect(find.byType(RecoveryInputScreen), findsNothing);
          expect(find.byType(VaultSecretTextField), findsNothing);
          return;
        }

        reply.complete(
          codec.encodeSuccessEnvelope({
            ...submitted!,
            'status': outcome,
            if (outcome == 'failed') 'code': 'vault_denied',
          }),
        );
        await tester.pump(const Duration(milliseconds: 100));
        if (outcome == 'invalidWords') {
          expect(rig.app.setupFlow.saving, isFalse);
          expect(find.text('Start over'), findsOneWidget);
          await tester.tap(find.text('Start over'));
          await tester.pumpAndSettle();
          expect(begins, 2);
          final field = tester.widget<VaultSecretTextField>(
            find.byType(VaultSecretTextField),
          );
          expect(field.controller.isEmpty, isTrue);
          expect(field.label, 'Word 1');
          // A later allowed Back still retires and cancels the exact setup.
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          await launched;
          expect(native.cancellations, 1);
          expect(find.byType(RecoveryInputScreen), findsNothing);
        } else if (outcome == 'failed') {
          await launched;
          expect(rig.app.setupFlow.active, isFalse);
          expect(rig.app.setupFlow.saving, isFalse);
          expect(native.cancellations, 1);
          expect(find.byType(RecoveryInputScreen), findsNothing);
        } else {
          // Accepted input continues to the actual parent termination, even
          // after repeated Back; no native publication is fabricated by UI.
          rig.vault
            ..state = VaultState.locked
            ..profile = rig.app.selectedProfile!.wireId;
          native.terminations[native.owner!.generation]!.complete(
            native.receipt(SetupFlowPhase.completed),
          );
          await tester.pumpAndSettle();
          await launched;
          expect(rig.app.setupFlow.active, isFalse);
          expect(native.cancellations, 0);
          expect(find.byType(RecoveryInputScreen), findsNothing);
        }
        expect(tester.takeException(), isNull);
      },
      timeout: const Timeout(Duration(seconds: 20)),
    );
  }

  for (final hasWord in [false, true]) {
    testWidgets(
      'restore Back asks to discard only after an entered word: $hasWord',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final native = ControlledSetupClient();
        final rig = RetirementRig(recoveryClient: native)..empty();
        messenger.setMockMessageHandler(credentialChannelName, (packet) async {
          final call = codec.decodeMethodCall(packet!);
          final fields = Map<Object?, Object?>.from(call.arguments as Map);
          if (call.method == 'recoveryInput.begin') {
            return codec.encodeSuccessEnvelope({
              ...fields,
              'status': 'input',
              'token': Uint8List(32)..fillRange(0, 32, 7),
            });
          }
          if (call.method == 'recoveryInput.cancel') {
            return codec.encodeSuccessEnvelope({...fields, 'status': 'closed'});
          }
          fail(
            'Only bounded public input admission and cancellation are expected',
          );
        });
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await rig.dispose();
        });
        await rig.app.refreshInventory();
        await rig.app.beginRestore();
        rig.app.continueSetupIntroduction();
        await rig.app.inspectProtection();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: ProductShell(controller: rig.app),
          ),
        );
        final launched = rig.app.launchRecovery(RecoveryMode.restore);
        await tester.pumpAndSettle();
        native.continueReply = Completer<SetupFlowSnapshot>()
          ..complete(native.receipt(SetupFlowPhase.restoreInput));
        await rig.app.setupFlow.continueFlow();
        await tester.pumpAndSettle();
        final inputState = tester.state(find.byType(RecoveryInputScreen));
        if (hasWord) {
          final field = tester.widget<VaultSecretTextField>(
            find.byType(VaultSecretTextField),
          );
          field.controller.replaceRecoveryPrefix(recoveryDictionary.first);
          field.onSubmitted!();
          await tester.pumpAndSettle();
        }
        if (Theme.of(tester.element(find.byType(RecoveryInputScreen)))
                .platform ==
            TargetPlatform.iOS) {
          FocusManager.instance.primaryFocus?.unfocus();
          await tester.pumpAndSettle();
          await tester.dragFrom(const Offset(2, 320), const Offset(160, 0));
          await tester.pumpAndSettle();
          expect(
            tester.state(find.byType(RecoveryInputScreen)),
            same(inputState),
          );
          expect(vaultControl('vault.setup.discard.keep'), findsNothing);
          expect(native.cancellations, 0);
        }
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        if (hasWord) {
          expect(vaultControl('vault.setup.discard.keep'), findsOneWidget);
          expect(find.text('Discard what you entered?'), findsOneWidget);
          expect(
            find.text(
              "You'll need to enter your words again. Your written backup is still good.",
            ),
            findsOneWidget,
          );
          expect(find.text('Discard'), findsOneWidget);
          expect(native.cancellations, 0);
          await tester.tap(vaultControl('vault.setup.discard.keep'));
          await tester.pumpAndSettle();
          expect(
            tester.state(find.byType(RecoveryInputScreen)),
            same(inputState),
          );
          expect(native.cancellations, 0);
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          await tester.tap(vaultControl('vault.setup.discard.confirm'));
          await tester.pumpAndSettle();
          expect(rig.app.stage, AppStage.welcome);
        } else {
          expect(vaultControl('vault.setup.discard.keep'), findsNothing);
        }
        await launched;
        expect(native.cancellations, 1);
        expect(find.byType(RecoveryInputScreen), findsNothing);
        expect(tester.takeException(), isNull);
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
      }),
    );
  }
}
