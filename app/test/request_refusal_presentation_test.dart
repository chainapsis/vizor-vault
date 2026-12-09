import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/widgets/result_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart'
    show VaultInlineDetails;
import 'package:vizor_vault/core/copy/controller_messages.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/signing/screens/request_refusal_presentation.dart';

import 'support/vault_semantic_finders.dart';

void main() {
  testWidgets('refusal header and Home retain the same terminal exit', (
    tester,
  ) async {
    var exits = 0;
    var updates = 0;
    final presentation = requestRefusalPresentation(
      const ControllerMessage(ControllerMessageCode.unsupportedRequestVersion),
      ios: true,
    )!;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: RequestRefusalPage(
          presentation: presentation,
          detail: presentation.detail,
          close: () => exits++,
          closeIdentifier: 'test.close',
          homeIdentifier: 'test.home',
          onUpdate: () => updates++,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(ScreenCopy.howToUpdate));
    expect(updates, 1);
    expect(exits, 0);
    await tester.tap(vaultControl('test.close'));
    expect(exits, 1);
    await tester.tap(vaultControl('test.home'));
    expect(exits, 2);
  });
  for (final inline in [false, true]) {
    for (final ios in [false, true]) {
      testWidgets('account mismatch stays neutral inline=$inline ios=$ios', (
        tester,
      ) async {
        var exits = 0;
        var corrections = 0;
        final presentation = requestRefusalPresentation(
          const ControllerMessage(ControllerMessageCode.requestAccountMismatch),
          ios: ios,
        )!;
        final page = RequestRefusalPage(
          presentation: presentation,
          detail: presentation.detail,
          close: () => exits++,
          closeIdentifier: 'test.close',
          homeIdentifier: 'test.home',
          onPrimary: () => corrections++,
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: inline ? VaultInlineDetails(child: page) : page,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.text("This vault can't sign this request."),
          findsOneWidget,
        );
        expect(find.text('Nothing was signed.'), findsOneWidget);
        expect(
          find.text('Check the account in your wallet app.'),
          findsOneWidget,
        );
        expect(
          find.textContaining(RegExp('another vault|PIN|password')),
          findsNothing,
        );
        expect(find.text(ScreenCopy.lockVault), findsNothing);
        expect(find.byType(ResultAction), findsNothing);
        await tester.tap(vaultControl('test.home'));
        expect(exits, 1);
        await tester.tap(vaultControl('test.close'));
        expect(exits, 2);
        expect(corrections, 0);
      });
    }
  }
  for (final code in [
    ControllerMessageCode.unifiedScanNetworkMismatch,
    ControllerMessageCode.unsupportedRequestVersion,
    ControllerMessageCode.oneTimeAddressVerificationDisabled,
    ControllerMessageCode.requestMalformed,
  ]) {
    testWidgets('$code keeps its corrective action style and callback', (
      tester,
    ) async {
      var corrections = 0;
      var exits = 0;
      final presentation = requestRefusalPresentation(
        ControllerMessage(code),
        ios: false,
      )!;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: RequestRefusalPage(
            presentation: presentation,
            detail: presentation.detail,
            close: () => exits++,
            closeIdentifier: 'test.close',
            homeIdentifier: 'test.home',
            onPrimary: () => corrections++,
            onUpdate: () => corrections++,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final filled = find.byWidgetPredicate(
        (widget) =>
            widget is VaultButton && widget.kind == VaultButtonKind.primary,
      );
      expect(filled, presentation.homeActions ? findsOneWidget : findsNothing);
      final quiet = find.byType(ResultAction);
      expect(quiet, presentation.homeActions ? findsNothing : findsOneWidget);
      await tester.tap(presentation.homeActions ? filled : quiet);
      await tester.pumpAndSettle();
      expect(corrections, 1);
      expect(exits, 0);
      await tester.tap(vaultControl('test.home'));
      expect(exits, 1);
    });
  }
  const explained = {
    ControllerMessageCode.requestAccountMismatch,
    ControllerMessageCode.unifiedScanNetworkMismatch,
    ControllerMessageCode.unsupportedRequestVersion,
    ControllerMessageCode.oneTimeAddressVerificationDisabled,
    ControllerMessageCode.externalSaplingRecipient,
  };
  const otherRefusals = {
    ControllerMessageCode.signingNetworkUnverified,
    ControllerMessageCode.requestMalformed,
    ControllerMessageCode.requestResourceLimit,
    ControllerMessageCode.orchardInflow,
    ControllerMessageCode.saplingNewFunds,
    ControllerMessageCode.saplingUnsupported,
    ControllerMessageCode.consensusBranchExpiry,
  };

  for (final code in {...explained, ...otherRefusals}) {
    for (final inline in [false, true]) {
      testWidgets('${code.name} result inline=$inline', (tester) async {
        final presentation = requestRefusalPresentation(
          ControllerMessage(code),
          ios: false,
        )!;
        final page = RequestRefusalPage(
          presentation: presentation,
          detail: presentation.detail,
          close: () {},
          closeIdentifier: 'test.close',
          homeIdentifier: 'test.home',
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: inline ? VaultInlineDetails(child: page) : page,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byType(inline ? StepScaffold : ResultScaffold),
          findsOneWidget,
        );
        expect(
          find.byType(CloseButtonRound),
          inline || presentation.homeActions ? findsOneWidget : findsNothing,
        );
        expect(
          find.text(ScreenCopy.close),
          inline || presentation.homeActions ? findsNothing : findsOneWidget,
        );
        expect(
          find.text(ScreenCopy.backToHome),
          inline || presentation.homeActions ? findsOneWidget : findsNothing,
        );
        expect(find.text(presentation.title), findsOneWidget);
        if (code == ControllerMessageCode.signingNetworkUnverified) {
          expect(
            find.text(ScreenCopy.requestVerificationFailed),
            findsOneWidget,
          );
          expect(find.text(ScreenCopy.wrongNetwork), findsNothing);
        }
        expect(find.text(ScreenCopy.nothingWasSigned), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'external Sapling refusal keeps full copy and Home action at scale=$scale',
      (tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        const message = ControllerMessage(
          ControllerMessageCode.externalSaplingRecipient,
        );
        final presentation = requestRefusalPresentation(message, ios: false)!;
        var homes = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: RequestRefusalPage(
              presentation: presentation,
              detail: presentation.detail,
              close: () => homes++,
              closeIdentifier: 'test.close',
              homeIdentifier: 'test.home',
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(ResultScaffold), findsOneWidget);
        expect(
          find.text(ScreenCopy.externalSaplingRecipientRefusal),
          findsOneWidget,
        );
        final detail = find.text(
          ScreenCopy.externalSaplingRecipientRefusalDetail,
        );
        expect(detail, findsOneWidget);
        expect(tester.widget<Text>(detail).maxLines, isNull);
        expect(find.text(ScreenCopy.nothingWasSigned), findsOneWidget);
        await tester.ensureVisible(find.text(ScreenCopy.close));
        await tester.pumpAndSettle();
        await tester.tap(find.text(ScreenCopy.close).hitTestable());
        expect(homes, 1);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final ios in [false, true]) {
    test('update-needed copy follows the platform guide on ios=$ios', () {
      final presentation = requestRefusalPresentation(
        const ControllerMessage(
          ControllerMessageCode.unsupportedRequestVersion,
        ),
        ios: ios,
      )!;
      expect(presentation.title, 'Update Vizor Vault to read this request');
      expect(
        presentation.detail,
        ios
            ? "This request uses a format this version can't check. Update through the App Store."
            : "This request uses a format this version can't check. Install the new APK from a USB drive or SD card.",
      );
      expect(presentation.action, RefusalAction.update);
    });
  }
}
