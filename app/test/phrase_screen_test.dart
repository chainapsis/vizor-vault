import 'package:vizor_vault/core/copy/vault_copy.dart';

import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/native_support_diagnostic.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/recovery/screens/phrase_screen.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart'
    show VaultPage;
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/address_fakes.dart';
import 'support/approval_gesture.dart';
import 'support/custody_fakes.dart';
import 'support/phrase_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/passphrase_fakes.dart';
import 'retirement_controller_test.dart' show RetirementRig;

import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart'
    show DetailsLink;
import 'package:vizor_vault/core/design/widgets/vault_sheet.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final geist = FontLoader('Geist')
      ..addFont(rootBundle.load('assets/fonts/Geist-Regular.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Geist-Medium.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Geist-Bold.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Geist-SemiBold.ttf'));
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await geist.load();
    await icons.load();
  });
  for (final brightness in Brightness.values) {
    testWidgets(
      'phrase consent scales fully and Details retains its native approval $brightness',
      (tester) async {
        tester.view.physicalSize = const Size(320, 740);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        rig.app.selectSection(AppSection.settings);
        rig.app.openPhraseView();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness),
            home: ProductShell(controller: rig.app),
          ),
        );
        await tester.pumpAndSettle();
        final heading = find.text(ScreenCopy.recoveryWords);
        expect(
          tester.widget<VaultPage>(find.byType(VaultPage)).horizontalInset,
          16,
        );
        expect(tester.widget<AppBar>(find.byType(AppBar)).leadingWidth, 68);
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(of: heading, matching: find.byType(RichText)),
        );
        final size = tester.element(heading).type.title2.fontSize!;
        expect(paragraph.textScaler.scale(size), size * 2);
        expect(find.text(ScreenCopy.recoveryWordsConsent), findsOneWidget);
        final details = find.byType(DetailsLink);
        expect(details, findsOneWidget);
        expect(tester.getSize(details).height, greaterThanOrEqualTo(44));
        final slide = tester.widget<SlideToApprove>(
          find.byType(SlideToApprove),
        );
        final state = tester.state(find.byType(SlideToApprove));
        await tester.ensureVisible(details);
        await tester.tap(details);
        await tester.pumpAndSettle();
        expect(find.byType(VaultFloatingSheet), findsOneWidget);
        expect(find.text(ScreenCopy.phraseViewingDetails), findsOneWidget);
        expect(rig.phrase.launches, isEmpty);
        await tester.tap(vaultControl(VaultSemanticIds.actionClose));
        await tester.pumpAndSettle();
        expect(find.byType(VaultFloatingSheet), findsNothing);
        expect(tester.state(find.byType(SlideToApprove)), same(state));
        expect(
          tester.widget<SlideToApprove>(find.byType(SlideToApprove)).binding,
          slide.binding,
        );
        expect(rig.app.stage, AppStage.phraseView);
        expect(rig.phrase.launches, isEmpty);
        await tester.tap(vaultControl(VaultSemanticIds.phraseClose));
        await tester.pumpAndSettle();
        expect(rig.app.stage, AppStage.shell);
        expect(rig.phrase.launches, isEmpty);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
  for (final width in [390.0, 320.0]) {
    testWidgets(
      'phrase warning holds consent and has no secret widgets at $width',
      (tester) async {
        tester.view.physicalSize = Size(width, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final phrase = RecordingPhraseService();
        final signer = VaultController(CustodyObservationNative());
        final app = AppController(
          signer,
          passphraseService: PassphraseFake(),
          phraseService: phrase,
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: 'android-strongbox',
          ),
          accountService: RecordingAccountService(),
          addressService: RecordingAddressService(),
          sharedSpendService: RecordingSharedSpendService(),
        );
        await app.refreshInventory();
        app.openPhraseView();
        final accountName = AccountDisplayName.fromLocalInput('Hidden vault');
        for (final brightness in Brightness.values) {
          final key = GlobalKey();
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(brightness),
              home: MediaQuery(
                data: MediaQueryData(
                  size: Size(width, 844),
                  textScaler: TextScaler.linear(width == 320 ? 2 : 1),
                ),
                child: RepaintBoundary(
                  key: key,
                  child: ListenableBuilder(
                    listenable: app,
                    builder: (_, _) =>
                        PhraseScreen(controller: app, accountName: accountName),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.text('Secret passphrase'), findsOneWidget);
          expect(find.text('Hidden vault'), findsNothing);
          expect(find.byType(VaultShortStatusLayout), findsOneWidget);
          expect(find.byType(CheckboxListTile), findsNothing);
          expect(find.text('No one can see your screen'), findsNothing);
          expect(find.text('Your paper backup is ready'), findsNothing);
          expect(
            tester.widget<Text>(find.text('Secret passphrase')).textAlign,
            TextAlign.center,
          );
          expect(find.text('abandon'), findsNothing);
          expect(find.byType(EditableText), findsNothing);
          final boundary =
              key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          await tester.runAsync(() async {
            final image = await boundary.toImage();
            final png = await image.toByteData(format: ui.ImageByteFormat.png);
            const directory = String.fromEnvironment(
              'VAULT_CAPTURE_DIRECTORY',
              defaultValue: '../artifacts/phrase-app-ui',
            );
            final output = File(
              '$directory/phrase-warning-${brightness.name}-${width.toInt()}.png',
            );
            await output.parent.create(recursive: true);
            await output.writeAsBytes(png!.buffer.asUint8List());
            image.dispose();
          });
        }
        expect(find.byType(CheckboxListTile), findsNothing);
        expect(vaultControl(VaultSemanticIds.phraseClose), findsOneWidget);
        final slide = find.byType(SlideToApprove);
        expect(slide.hitTestable(), findsOneWidget);
        expect(phrase.launches, isEmpty);
        final gesture = await dragApprovalPastVisualTrack(tester);
        expect(phrase.launches, isEmpty);
        await gesture.up();
        await tester.pumpAndSettle();
        expect(phrase.launches, hasLength(1));
        expect(
          AppCopy.optional(app.phraseMessage),
          'Secret passphrase hidden.',
        );
        expect(app.phraseAcknowledged, isFalse);
        await tester.pumpWidget(const SizedBox());
        app.dispose();
        signer.dispose();
      },
    );
  }

  testWidgets(
    'phrase failure keeps fixed support details collapsed until requested',
    (tester) async {
      final phrase = RecordingPhraseService();
      final signer = VaultController(CustodyObservationNative());
      final app = AppController(
        signer,
        passphraseService: PassphraseFake(),
        phraseService: phrase,
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: 'android-strongbox',
        ),
        accountService: RecordingAccountService(),
        addressService: RecordingAddressService(),
        sharedSpendService: RecordingSharedSpendService(),
      );
      addTearDown(() {
        app.dispose();
        signer.dispose();
      });
      await app.refreshInventory();
      app.openPhraseView();
      phrase.onLaunch = () => Future.error(
        NativeFailure(
          'provider-private-code',
          diagnostic: NativeSupportDiagnostic.fromNative({
            'version': 1,
            'phase': 'protected-attributes',
            'reason': 'IOS-A03',
          }),
        ),
      );
      app.acknowledgePhrase(true);
      await app.launchPhraseView();

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ListenableBuilder(
            listenable: app,
            builder: (_, _) => PhraseScreen(
              controller: app,
              accountName: app.accountDisplayName,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Nothing was signed.'), findsNothing);

      expect(
        find.text(
          'Secret passphrase viewing did not complete. Try again while this app is active.',
        ),
        findsOneWidget,
      );
      expect(find.text('Details'), findsNothing);
      expect(find.text('Details for support'), findsOneWidget);
      expect(find.textContaining('provider-private-code'), findsNothing);

      expect(find.textContaining('phrase_unavailable'), findsNothing);
      expect(find.textContaining('protected-attributes'), findsNothing);
      expect(find.textContaining('IOS-A03'), findsNothing);

      await tester.ensureVisible(
        vaultControl(VaultSemanticIds.reviewSupportDetails),
      );
      await tester.tap(vaultControl(VaultSemanticIds.reviewSupportDetails));
      await tester.pumpAndSettle();
      expect(find.text('Code: phrase_unavailable'), findsOneWidget);
      expect(
        find.text('Phrase diagnostic: protected-attributes / IOS-A03'),
        findsOneWidget,
      );
      expect(find.textContaining('provider-private-code'), findsNothing);
      await tester.tap(vaultControl(VaultSemanticIds.actionClose));
      await tester.pumpAndSettle();
      final approval = find.byType(SlideToApprove);
      final firstBinding = tester.widget<SlideToApprove>(approval).binding;
      expect(
        tester.widget<SlideToApprove>(approval).presentationLabel,
        'Slide to view',
      );
      expect(
        tester.widget<SlideToApprove>(approval).label,
        ScreenCopy.slideToViewWords,
      );
      final firstAttempt = phrase.launches.single;
      final retry = await dragApprovalPastVisualTrack(tester);
      expect(phrase.launches, hasLength(1));
      await retry.up();
      await tester.pumpAndSettle();
      expect(phrase.launches, hasLength(2));
      expect(phrase.launches.last, isNot(firstAttempt));
      expect(
        tester.widget<SlideToApprove>(approval).binding,
        isNot(firstBinding),
      );
      expect(app.phraseAcknowledged, isFalse);
      await tester.tap(vaultControl(VaultSemanticIds.phraseClose));
      await tester.pumpAndSettle();
      expect(app.stage, AppStage.shell);
    },
  );
}
