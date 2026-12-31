import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/biometric_backdrop.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_form.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_presenter.dart';
import 'package:vizor_vault/features/wallet/widgets/pin_entry_widgets.dart';

import 'support/credential_operation_actor.dart';
import 'support/design_capture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  final id = '1'.padLeft(64, '0');
  for (final (name, flow, method, reason) in [
    (
      'Face ID',
      CredentialFlow.unlock,
      CredentialMethod.pin,
      CredentialFeedback.biometricCancelled,
    ),
    (
      'Touch ID',
      CredentialFlow.signing,
      CredentialMethod.password,
      CredentialFeedback.biometricCancelled,
    ),
    (
      'Optic ID',
      CredentialFlow.signingPolicy,
      CredentialMethod.pin,
      CredentialFeedback.biometricsLockedOut,
    ),
    (
      'Biometrics',
      CredentialFlow.networkSwitch,
      CredentialMethod.password,
      CredentialFeedback.biometricCancelled,
    ),
    (
      'Fingerprint',
      CredentialFlow.account,
      CredentialMethod.pin,
      CredentialFeedback.biometricsUnavailable,
    ),
  ]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        '$name $brightness retains only biometric retry and retires on Cancel',
        (tester) async {
          final actor = CredentialOperationActor();
          final controller = CredentialRouteController(actor);
          final key = GlobalKey();
          final viewport = captureViewports.firstWhere(
            (v) => v.brightness == brightness && v.textScale == 1,
          );
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = viewport.size;
          addTearDown(() async {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
            await tester.pumpWidget(const SizedBox.shrink());
            controller.dispose();
            await actor.dispose();
          });
          final purpose = flow == CredentialFlow.unlock
              ? CredentialPurpose.unlock
              : CredentialPurpose.authorize;
          final terminal = controller.run(
            id,
            flow,
            () async => actor.need(id, purpose: purpose, method: method),
          );
          final first = Completer<CredentialStep>();
          actor.onSubmit = (_, _) => first.future;
          await tester.pump();
          final input = method == CredentialMethod.pin
              ? SecretPayload.pin(Uint8List.fromList('012345'.codeUnits))
              : SecretPayload.password(
                  Uint8List.fromList('Public9!'.codeUnits),
                );
          final submitting = controller.submit(input);
          actor.biometrics.add(BiometricStarted(id, name));
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(brightness),
              home: RepaintBoundary(
                key: key,
                child: CredentialRoutePresenter(
                  credentials: controller,
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          void onlyPublic() {
            expect(input.isDisposed, isTrue);
            expect(controller.inputEnabled, isFalse);
            expect(
              controller.canPerform(CredentialAction.switchToPin),
              isFalse,
            );
            expect(find.byType(BiometricBackdrop), findsOneWidget);
            expect(find.text('Vizor Vault'), findsNothing);
            expect(find.byType(CredentialRouteForm), findsNothing);
            expect(find.byType(VaultPinDots), findsNothing);
            expect(find.text('Use PIN instead'), findsNothing);
          }

          onlyPublic();
          expect(find.byType(Text), findsNothing);
          final brandCenter = tester.getCenter(find.byType(ClipRRect));
          if (name == 'Face ID') {
            await captureDesignSurface(
              tester,
              boundaryKey: key,
              scenario: 'active',
              viewport: viewport,
              primaryControls: [],
            );
          }
          first.complete(
            actor.need(id, purpose: purpose, method: method, feedback: reason),
          );
          await submitting;
          await tester.pumpAndSettle();
          onlyPublic();
          expect(tester.getCenter(find.byType(ClipRRect)), brandCenter);
          final status = switch (reason) {
            CredentialFeedback.biometricsLockedOut =>
              'Unlock your device with its passcode, then try again.',
            CredentialFeedback.biometricsUnavailable => 'Biometrics are unavailable. Check access for Vizor Vault in Settings, then try again.',
            _ => null,
          };
          if (status != null) {
            expect(find.text(status), findsOneWidget);
          } else {
            expect(find.text('$name wasn’t completed.'), findsNothing);
          }
          expect(find.text('Cancel'), findsNothing);
          if (flow == CredentialFlow.unlock) {
            expect(find.bySemanticsLabel('Cancel'), findsNothing);
          } else {
            expect(find.bySemanticsLabel('Cancel'), findsOneWidget);
          }
          final retry = 'Try $name again';
          expect(find.text(retry), findsOneWidget);
          if (name == 'Face ID' || name == 'Fingerprint') {
            await captureDesignSurface(
              tester,
              boundaryKey: key,
              scenario: name.replaceAll(' ', ''),
              viewport: viewport,
              primaryControls: [retry],
            );
          }
          controller.clearForPrivacy();
          await controller.retryBiometric();
          expect(actor.biometricRetries, 0);
          controller.restoreAfterPrivacy();
          controller.setForeground(false);
          await tester.pump();
          expect(find.text(retry), findsNothing);
          controller.setForeground(true);
          await tester.pumpAndSettle();
          final second = Completer<CredentialStep>();
          actor.onBiometricRetry = (_) => second.future;
          await tester.tap(find.text(retry));
          await controller.retryBiometric();
          await tester.pump();
          onlyPublic();
          expect(find.text(retry), findsNothing);
          expect(actor.biometricRetries, 1);
          expect(actor.comparisons, 1);
          if (flow == CredentialFlow.unlock) {
            second.complete(
              CredentialDone(
                id,
                const CredentialResult(
                  CredentialOutcome.completed,
                  'session-1',
                  false,
                  null,
                ),
              ),
            );
            await tester.pumpAndSettle();
            expect((await terminal).outcome, CredentialOutcome.completed);
          } else {
            second.complete(
              actor.need(
                id,
                purpose: purpose,
                method: method,
                feedback: reason,
              ),
            );
            await tester.pumpAndSettle();
            await tester.tap(find.bySemanticsLabel('Cancel'));
            await tester.pumpAndSettle();
            expect((await terminal).outcome, CredentialOutcome.cancelled);
            expect(actor.revokes, 1);
          }
          expect(controller.hasOpaquePresentation, isFalse);
          expect(find.byType(BiometricBackdrop), findsNothing);
        },
      );
    }
  }
}
