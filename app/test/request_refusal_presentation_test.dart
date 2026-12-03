import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/widgets/result_scaffold.dart';
import 'package:vizor_vault/core/copy/controller_messages.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/signing/screens/request_refusal_presentation.dart';

void main() {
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
    for (final designed in [false, true]) {
      for (final supportRoute in [false, true]) {
        testWidgets(
          '${code.name} support with designed=$designed and route=$supportRoute',
          (tester) async {
            final presentation = requestRefusalPresentation(
              ControllerMessage(code),
              ios: false,
            )!;
            await tester.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(Brightness.light),
                home: RequestRefusalPage(
                  presentation: presentation,
                  designedLayout: designed,
                  detail: presentation.detail,
                  close: () {},
                  closeIdentifier: 'test.close',
                  homeIdentifier: 'test.home',
                  onOpenSupport: supportRoute ? () {} : null,
                  support: supportRoute ? null : const Text('Code: synthetic'),
                ),
              ),
            );
            await tester.pumpAndSettle();
            expect(
              find.text(ScreenCopy.detailsForSupport),
              explained.contains(code) ? findsNothing : findsOneWidget,
            );
            expect(find.text(presentation.title), findsOneWidget);
            expect(find.text(ScreenCopy.nothingWasSigned), findsOneWidget);
            expect(tester.takeException(), isNull);
          },
        );
      }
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
        expect(hasDesignedRequestRefusal(message), isTrue);
        expect(presentation.showSupport, isFalse);
        var homes = 0;
        var supportOpens = 0;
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
              designedLayout: hasDesignedRequestRefusal(message),
              detail: presentation.detail,
              close: () => homes++,
              closeIdentifier: 'test.close',
              homeIdentifier: 'test.home',
              onOpenSupport: () => supportOpens++,
              support: const Text('Code: synthetic'),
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
        expect(find.text(ScreenCopy.detailsForSupport), findsNothing);
        expect(find.text('Code: synthetic'), findsNothing);
        await tester.ensureVisible(find.text(ScreenCopy.backToHome));
        await tester.pumpAndSettle();
        await tester.tap(find.text(ScreenCopy.backToHome).hitTestable());
        expect(homes, 1);
        expect(supportOpens, 0);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final ios in [false, true]) {
    test('update-needed draft copy is shared on ios=$ios', () {
      final presentation = requestRefusalPresentation(
        const ControllerMessage(
          ControllerMessageCode.unsupportedRequestVersion,
        ),
        ios: ios,
      )!;
      expect(presentation.title, "Vizor Vault can't read this request");
      expect(
        presentation.detail,
        "This version of Vizor Vault doesn't support this request type. If Vizor Wallet was updated recently, check whether a newer Vizor Vault is available, then create a new request.",
      );
      expect(presentation.action, RefusalAction.update);
      expect(presentation.showSupport, isFalse);
    });
  }
}
