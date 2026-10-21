import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/native_service.dart';
import 'package:seal/data/native_support_diagnostic.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/ui/app_controller.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/phrase_screen.dart';
import 'package:seal/ui/seal_controller.dart';
import 'package:seal/ui/slide_to_approve.dart';
import 'package:seal/ui/task_components.dart';

import 'support/address_fakes.dart';
import 'support/approval_gesture.dart';
import 'support/custody_fakes.dart';
import 'support/phrase_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/passphrase_fakes.dart';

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
  testWidgets(
    'foreign-network recovery never claims viewing access or the app network',
    (tester) async {
      final signer = SealController(CustodyObservationNative());
      final phrase = RecordingPhraseService();
      final app = AppController(
        signer,
        passphraseService: PassphraseFake(),
        phraseService: phrase,
        vaultService: MemoryVaultService(
          state: VaultState.networkMismatch,
          profile: 'android-strongbox',
          recoveryEligible: true,
        ),
      );
      addTearDown(() {
        app.dispose();
        signer.dispose();
      });
      await app.refreshInventory();
      expect(app.hasViewingContext, isFalse);
      expect(app.canViewRecoveryWords, isTrue);
      app.openPhraseView();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: PhraseScreen(controller: app),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Different network'), findsOneWidget);
      expect(find.text('Recovery backup'), findsOneWidget);
      expect(find.text('Viewing access'), findsNothing);
      expect(find.text('Zcash testnet'), findsNothing);
      expect(phrase.launches, isEmpty);
    },
  );

  for (final width in [390.0, 320.0]) {
    testWidgets(
      'phrase warning holds consent and has no secret widgets at $width',
      (tester) async {
        tester.view.physicalSize = Size(width, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final phrase = RecordingPhraseService();
        final signer = SealController(CustodyObservationNative());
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
                    builder: (_, _) => PhraseScreen(controller: app),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.text('View in private'), findsOneWidget);
          expect(find.byType(HazeShortStatusLayout), findsOneWidget);
          final inset = width < 360 ? 20.0 : 24.0;
          for (final edge in ['View in private', 'Recovery words']) {
            expect(
              tester.getTopLeft(find.text(edge)).dx,
              closeTo(inset, 1),
              reason: '$edge starts on the shared page inset',
            );
          }
          expect(find.text('abandon'), findsNothing);
          expect(find.byType(EditableText), findsNothing);
          final boundary =
              key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          await tester.runAsync(() async {
            final image = await boundary.toImage();
            final png = await image.toByteData(format: ui.ImageByteFormat.png);
            const directory = String.fromEnvironment(
              'SEAL_CAPTURE_DIRECTORY',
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
        expect(find.byTooltip('Close phrase viewing'), findsNothing);
        final slide = find.byType(SlideToApprove);
        expect(slide.hitTestable(), findsOneWidget);
        expect(phrase.launches, isEmpty);
        final gesture = await dragApprovalPastVisualTrack(tester);
        expect(phrase.launches, isEmpty);
        await gesture.up();
        await tester.pumpAndSettle();
        expect(phrase.launches, hasLength(1));
        expect(app.phraseMessage, 'Recovery words hidden.');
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
      final signer = SealController(CustodyObservationNative());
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
            builder: (_, _) => PhraseScreen(controller: app),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Phrase viewing did not complete. Try again while this app is active.',
        ),
        findsOneWidget,
      );
      expect(find.text('Details for support'), findsOneWidget);
      expect(find.textContaining('provider-private-code'), findsNothing);
      expect(find.textContaining('phrase_unavailable'), findsNothing);
      expect(find.textContaining('protected-attributes'), findsNothing);
      expect(find.textContaining('IOS-A03'), findsNothing);

      await tester.scrollUntilVisible(find.text('Details for support'), 200);
      await tester.ensureVisible(find.text('Details for support'));
      await tester.tap(find.text('Details for support'));
      await tester.pumpAndSettle();
      expect(
        find.text('Phrase error code: phrase_unavailable'),
        findsOneWidget,
      );
      expect(
        find.text('Phrase diagnostic: protected-attributes / IOS-A03'),
        findsOneWidget,
      );
      expect(find.textContaining('provider-private-code'), findsNothing);
    },
  );
}
