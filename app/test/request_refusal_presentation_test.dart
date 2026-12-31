import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/widgets/result_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/vault_text_action.dart';
import 'package:vizor_vault/core/design/widgets/vault_logo.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart'
    show VaultInlineDetails;
import 'package:vizor_vault/core/copy/controller_copy.dart';
import 'package:vizor_vault/core/copy/controller_messages.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/distribution/android_distribution.dart';
import 'package:vizor_vault/features/settings/screens/offline_update_screen.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/signing/screens/request_refusal_presentation.dart';

import 'support/vault_semantic_finders.dart';
import 'support/design_capture.dart';

void main() {
  test(
    'network refusal names both known networks or gives general guidance',
    () {
      String? detail(ControllerNetworkLabel? network, String? wallet) =>
          requestRefusalPresentation(
            ControllerMessage.requestNetworkMismatch(network),
            walletName: 'Vault 1',
            walletNetwork: wallet,
            ios: true,
          )!.detail;
      expect(detail(null, 'testnet'), ScreenCopy.wrongNetworkCause);
      expect(
        detail(ControllerNetworkLabel.unknown, 'testnet'),
        ScreenCopy.wrongNetworkCause,
      );
      expect(
        detail(ControllerNetworkLabel.testnet, null),
        ScreenCopy.wrongNetworkCause,
      );
      expect(
        detail(ControllerNetworkLabel.testnet, 'mainnet'),
        'This request is for Zcash testnet. Vault 1 is on Zcash mainnet.',
      );
      expect(
        detail(ControllerNetworkLabel.mainnet, 'testnet'),
        'This request is for Zcash mainnet. Vault 1 is on Zcash testnet.',
      );
    },
  );

  test(
    'mixed Sapling sources and new Sapling funds have distinct refusals',
    () {
      const mixed = ControllerMessage(ControllerMessageCode.saplingUnsupported);
      const inflow = ControllerMessage(ControllerMessageCode.saplingNewFunds);
      final refusal = requestRefusalPresentation(mixed, ios: false)!;
      expect(refusal.title, 'This request mixes funding sources');
      expect(
        refusal.detail,
        contains(
          'Transactions with Sapling outputs can only spend Sapling funds.',
        ),
      );
      expect(controllerMessageText(mixed), refusal.detail);
      final newFunds = requestRefusalPresentation(inflow, ios: false)!;
      expect(newFunds.title, ScreenCopy.saplingNewFundsRefusal);
      expect(newFunds.detail, ScreenCopy.saplingNewFundsRefusalDetail);
      expect(controllerMessageText(inflow), newFunds.detail);
    },
  );

  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });
  for (final viewport in captureViewports.where((v) => v.name == '390-light')) {
    for (final ios in [false, true]) {
      for (final inline in [false, true]) {
        testWidgets(
          'update refusal keeps actions ios=$ios inline=$inline ${viewport.name}',
          (tester) async {
            configureCaptureViewport(tester, viewport, safeArea: true);
            final boundary = GlobalKey();
            var exits = 0;
            var updates = 0;
            final presentation = requestRefusalPresentation(
              const ControllerMessage(
                ControllerMessageCode.unsupportedRequestVersion,
              ),
              ios: ios,
            )!;
            final page = RequestRefusalPage(
              presentation: presentation,
              detail: presentation.detail,
              close: () => exits++,
              exitIdentifier: 'test.home',
              onUpdate: () => updates++,
            );
            await tester.pumpWidget(
              RepaintBoundary(
                key: boundary,
                child: MaterialApp(
                  debugShowCheckedModeBanner: false,
                  theme: buildAppTheme(
                    viewport.brightness,
                    platform: ios ? TargetPlatform.iOS : TargetPlatform.android,
                  ),
                  home: inline ? VaultInlineDetails(child: page) : page,
                ),
              ),
            );
            await tester.pumpAndSettle();
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario:
                  'update-refusal-${ios ? "ios" : "android"}-${inline ? "inline" : "page"}',
              viewport: viewport,
              primaryControls: const [
                ScreenCopy.howToUpdate,
                ScreenCopy.backToHome,
              ],
            );
            await tester.tap(find.text(ScreenCopy.howToUpdate));
            expect(updates, 1);
            expect(exits, 0);
            expect(find.byType(CloseButtonRound), findsOneWidget);
            expect(find.byType(VaultLogoMetal), findsOneWidget);
            expect(
              tester
                  .widget<VaultButton>(
                    find.widgetWithText(VaultButton, ScreenCopy.howToUpdate),
                  )
                  .kind,
              VaultButtonKind.primary,
            );
            expect(
              tester.getTopLeft(find.text(ScreenCopy.howToUpdate)).dy,
              lessThan(tester.getTopLeft(find.text(ScreenCopy.backToHome)).dy),
            );
            await tester.tap(vaultControl('test.home'));
            expect(exits, 1);
          },
        );
      }
    }
  }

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
          exitIdentifier: 'test.home',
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
        expect(find.text('Check the account in Vizor Wallet.'), findsOneWidget);
        expect(
          find.textContaining(RegExp('another vault|PIN|password')),
          findsNothing,
        );
        expect(find.text(ScreenCopy.lockVault), findsNothing);
        expect(find.byType(VaultTextAction), findsNothing);
        await tester.tap(vaultControl('test.home'));
        expect(exits, 1);
        expect(find.byType(CloseButtonRound), findsNothing);
        expect(corrections, 0);
      });
    }
  }
  for (final code in [
    ControllerMessageCode.unifiedScanNetworkMismatch,
    ControllerMessageCode.unsupportedRequestVersion,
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
            exitIdentifier: 'test.home',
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
      expect(filled, findsOneWidget);
      final correction = code == ControllerMessageCode.unsupportedRequestVersion
          ? find.text(ScreenCopy.howToUpdate)
          : find.byType(VaultTextAction);
      expect(correction, findsOneWidget);
      await tester.tap(correction);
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
    ControllerMessageCode.unreviewableMemo,
    ControllerMessageCode.expiryOutOfRange,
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
          exitIdentifier: 'test.home',
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: inline ? VaultInlineDetails(child: page) : page,
          ),
        );
        await tester.pumpAndSettle();
        final update = code == ControllerMessageCode.unsupportedRequestVersion;
        expect(
          find.byType(ResultScaffold),
          update && inline ? findsNothing : findsOneWidget,
        );
        expect(
          find.byType(CloseButtonRound),
          update ? findsOneWidget : findsNothing,
        );
        expect(
          find.text(ScreenCopy.close),
          update ? findsNothing : findsOneWidget,
        );
        expect(
          find.text(ScreenCopy.backToHome),
          update ? findsOneWidget : findsNothing,
        );
        expect(
          find.byType(VaultLogoMetal),
          update ? findsOneWidget : findsNothing,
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
              exitIdentifier: 'test.home',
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

  for (final (ios, android, source, refusal) in [
    (true, AndroidDistribution.googlePlay, 'App Store', 'Check the App Store'),
    (true, AndroidDistribution.apk, 'App Store', 'Check the App Store'),
    (false, AndroidDistribution.googlePlay, 'Google Play', 'Check Google Play'),
    (false, AndroidDistribution.apk, 'APK', 'Install the new APK'),
  ]) {
    testWidgets(
      'refusal and guide name one source on ios=$ios ${android.name}',
      (tester) async {
        final presentation = requestRefusalPresentation(
          const ControllerMessage(
            ControllerMessageCode.unsupportedRequestVersion,
          ),
          ios: ios,
          android: android,
        )!;
        expect(presentation.title, 'Check for a Vizor Vault update');
        expect(presentation.detail, contains(refusal));
        expect(presentation.action, RefusalAction.update);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(
              Brightness.light,
              platform: ios ? TargetPlatform.iOS : TargetPlatform.android,
            ),
            home: OfflineUpdateScreen(onDone: () {}, android: android),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining(source), findsWidgets);
        for (final other in ['App Store', 'Google Play', 'APK']) {
          if (other == source) continue;
          expect(presentation.detail, isNot(contains(other)));
          expect(find.textContaining(other), findsNothing);
        }
        expect(
          find.text('This phone stays offline the whole time.'),
          source == 'APK' ? findsOneWidget : findsNothing,
        );
      },
    );
  }
}
