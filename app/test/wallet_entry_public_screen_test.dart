import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_entry_public_screen.dart';

import 'package:vizor_vault/app/app_privacy_host.dart';
import 'package:vizor_vault/app/privacy_cover_controller.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';

import 'support/credential_operation_actor.dart';
import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const native = MethodChannel('com.keplr.vizor.vault/native');
  var nativeCalls = 0;
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });
  setUp(() {
    nativeCalls = 0;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(native, (_) async {
      nativeCalls++;
      throw StateError('Public widgets must not call native operations');
    });
  });
  tearDown(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(native, null);
    expect(nativeCalls, 0);
  });

  Future<void> viewport(WidgetTester tester, CaptureViewport view) async {
    configureCaptureViewport(tester, view, safeArea: true);
    await binding.setSurfaceSize(view.size);
    addTearDown(() => binding.setSurfaceSize(null));
  }

  Widget host(TargetPlatform platform, Brightness brightness, Widget child) =>
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildAppTheme(brightness, platform: platform),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: child,
      );

  testWidgets('lock failure keeps retry in one pane while both stay covered', (
    tester,
  ) async {
    configureCaptureViewport(tester, (
      name: 'duo',
      size: const Size(1114, 720),
      textScale: 1.5,
      brightness: Brightness.dark,
    ));
    tester.view.displayFeatures = const [
      ui.DisplayFeature(
        bounds: Rect.fromLTWH(540, 0, 34, 720),
        type: ui.DisplayFeatureType.hinge,
        state: ui.DisplayFeatureState.postureHalfOpened,
      ),
    ];
    addTearDown(tester.view.resetDisplayFeatures);
    final actor = CredentialOperationActor();
    final privacy = PrivacyCoverController(actor, clearInput: () {});
    addTearDown(() async {
      privacy.dispose();
      await actor.dispose();
    });
    actor.covers.add(const PrivacyCover(1, 1, PrivacyState.open));
    var retries = 0, taps = 0;
    Future<void> show({
      bool failure = true,
      bool retrying = false,
      bool failed = false,
    }) async {
      await tester.pumpWidget(
        host(
          TargetPlatform.android,
          Brightness.dark,
          AppPrivacyHost(
            privacy: privacy,
            lockFailure: failure,
            retrying: retrying,
            retryFailed: failed,
            onRetry: () => retries++,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => taps++,
              child: const Text('Fixture underlay'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(privacy.covered, isFalse);
    }

    Future<void> checkBlocked(String title) async {
      expect(tester.getRect(find.text(title)).right, lessThanOrEqualTo(540));
      expect(find.bySemanticsLabel('Fixture underlay'), findsNothing);
      await tester.tapAt(const Offset(100, 100));
      await tester.tapAt(const Offset(900, 400));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text(title), findsOneWidget);
      expect(taps, 0);
    }

    await show();
    await checkBlocked(ScreenCopy.closeCheckFailed);
    final retry = vaultControl(VaultSemanticIds.walletFailureRetry);
    expect(tester.getRect(retry).right, lessThanOrEqualTo(540));
    await tester.tap(retry);
    expect(retries, 1);
    await show(retrying: true);
    await checkBlocked(ScreenCopy.checkingAgain);
    await tester.tapAt(tester.getCenter(retry));
    expect(retries, 1);
    await show(failed: true);
    await checkBlocked(ScreenCopy.reopenApp);
    expect(retry, findsNothing);
    await show(failure: false);
    await tester.tapAt(const Offset(100, 100));
    await tester.tapAt(const Offset(900, 400));
    expect(taps, 2);
    expect(actor.issued, 0);
  });

  testWidgets('waiting keeps the tile clear and covers both panes', (
    tester,
  ) async {
    const size = Size(864, 800);
    configureCaptureViewport(tester, (
      name: 'fold',
      size: size,
      textScale: 1.0,
      brightness: Brightness.light,
    ));
    addTearDown(tester.view.resetDisplayFeatures);
    addTearDown(tester.view.resetViewInsets);
    var taps = 0;
    await tester.pumpWidget(
      host(
        TargetPlatform.android,
        Brightness.light,
        Stack(
          fit: StackFit.expand,
          children: [
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => taps++,
              child: const Text('Fixture underlay'),
            ),
            const WalletEntryPublicScreen(
              state: WalletEntryPublicState.waiting,
            ),
          ],
        ),
      ),
    );
    final tile = find.byType(Image);
    for (final (hinge, keyboard, center) in [
      (const Rect.fromLTWH(420, 0, 24, 800), 0.0, const Offset(210, 400)),
      (const Rect.fromLTWH(0, 360, 864, 24), 100.0, const Offset(432, 592)),
      (const Rect.fromLTWH(0, 360, 864, 24), 0.0, const Offset(432, 592)),
      (null, 0.0, const Offset(432, 400)),
    ]) {
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
      tester.view.displayFeatures = [
        if (hinge != null)
          ui.DisplayFeature(
            bounds: hinge,
            type: ui.DisplayFeatureType.hinge,
            state: ui.DisplayFeatureState.postureHalfOpened,
          ),
      ];
      await tester.pumpAndSettle();
      expect(tester.getRect(find.byType(Scaffold)), Offset.zero & size);
      expect(
        tester.getRect(tile),
        Rect.fromCenter(center: center, width: 88, height: 88),
      );
      expect(find.bySemanticsLabel('Fixture underlay'), findsNothing);
      await tester.tapAt(const Offset(100, 100));
      await tester.tapAt(const Offset(750, 700));
      expect(taps, 0);
      expect(tester.takeException(), isNull);
    }
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final brightness in Brightness.values) {
      for (final size in [
        (const Size(375, 812), 1.0),
        (const Size(320, 568), 2.0),
        (const Size(1024, 768), 2.0),
        (const Size(320, 280), 3.0),
      ]) {
        for (final state in WalletEntryPublicState.values) {
          testWidgets(
            '${platform.name} ${state.name} ${size.$1} ${size.$2} $brightness',
            (tester) async {
              final view = (
                name:
                    '${platform.name}-${size.$1.width.toInt()}-${size.$2}-${brightness.name}',
                size: size.$1,
                textScale: size.$2,
                brightness: brightness,
              );
              await viewport(tester, view);
              final boundary = GlobalKey();
              await tester.pumpWidget(
                host(
                  platform,
                  brightness,
                  RepaintBoundary(
                    key: boundary,
                    child: WalletEntryPublicScreen(state: state),
                  ),
                ),
              );
              await tester.pumpAndSettle();
              final screen = find.byType(WalletEntryPublicScreen);
              final waiting = state == WalletEntryPublicState.waiting;
              final status = find.text(ScreenCopy.retryCloseCheck);
              expect(status, waiting ? findsNothing : findsOneWidget);
              expect(find.text('Finishing on this phone…'), findsNothing);
              expect(find.byType(TextField), findsNothing);
              expect(find.byType(EditableText), findsNothing);
              expect(
                find.descendant(
                  of: screen,
                  matching: find.byType(ButtonStyleButton),
                ),
                findsNothing,
              );
              expect(find.byType(CircularProgressIndicator), findsNothing);
              expect(
                tester.getRect(find.byType(Scaffold)),
                Offset.zero & view.size,
              );
              expect(
                tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
                tester.element(screen).colors.canvas,
              );
              expect(tester.element(screen).colors.canvas.a, 1);
              final ids = find.byWidgetPredicate(
                (widget) =>
                    widget is Semantics &&
                    widget.properties.identifier ==
                        (waiting
                            ? VaultSemanticIds.screenWalletEntryWaiting
                            : VaultSemanticIds.screenWalletLockFailure),
              );
              expect(ids, findsOneWidget);
              if (waiting) {
                expect(find.byType(Text), findsNothing);
                final mark = find.byType(Image);
                expect(tester.getSize(mark), const Size(88, 88));
                expect(
                  tester.getRect(mark).center.dy,
                  closeTo(view.size.height / 2, .01),
                );
                expect(
                  tester.getRect(mark).center.dx,
                  closeTo(view.size.width / 2, .01),
                );
                expect(
                  (tester.widget<Image>(mark).image as AssetImage).assetName,
                  'assets/marks/vault-lock.webp',
                );
              } else {
                expect(find.byType(Image), findsNothing);
                await tester.ensureVisible(status);
                await tester.pumpAndSettle();
              }
              expect(tester.takeException(), isNull);
              if (size.$2 == 1 ||
                  (platform == TargetPlatform.iOS &&
                      brightness == Brightness.light)) {
                await captureDesignSurface(
                  tester,
                  boundaryKey: boundary,
                  scenario: 'public-entry-${state.name}',
                  viewport: view,
                  primaryControls: const [],
                  evidence: const {
                    'scope': 'Standalone public Flutter widget; no native cutover or secret data',
                  },
                );
              }
            },
          );
        }
      }
    }

    testWidgets('${platform.name} centered cover ignores a retiring keyboard', (
      tester,
    ) async {
      final view = (
        name: 'cover-keyboard',
        size: const Size(375, 812),
        textScale: 1.0,
        brightness: Brightness.light,
      );
      await viewport(tester, view);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light, platform: platform),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(viewInsets: const EdgeInsets.only(bottom: 300)),
            child: child!,
          ),
          home: const WalletEntryPublicScreen(
            state: WalletEntryPublicState.waiting,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final mark = find.byType(Image);
      expect(tester.getRect(mark).center, const Offset(187.5, 406));
      expect(tester.getSize(mark), const Size(88, 88));
      expect(
        tester
            .widget<ClipRRect>(
              find.ancestor(of: mark, matching: find.byType(ClipRRect)).first,
            )
            .borderRadius,
        BorderRadius.circular(20),
      );
      expect(tester.takeException(), isNull);
    });

    for (final state in WalletEntryPublicState.values) {
      testWidgets('${platform.name} ${state.name} blocks underlay and Back', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        try {
          var taps = 0;
          final navigation = GlobalKey<NavigatorState>();
          await tester.pumpWidget(
            MaterialApp(
              navigatorKey: navigation,
              theme: buildAppTheme(Brightness.light, platform: platform),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(disableAnimations: true),
                child: child!,
              ),
              home: const Scaffold(body: Text('Fixture origin')),
            ),
          );
          unawaited(
            navigation.currentState!.push(
              MaterialPageRoute<void>(
                builder: (_) => Stack(
                  fit: StackFit.expand,
                  children: [
                    ColoredBox(
                      color: Colors.red,
                      child: Center(
                        child: TextButton(
                          onPressed: () => taps++,
                          child: const Text('Fixture underlay'),
                        ),
                      ),
                    ),
                    WalletEntryPublicScreen(state: state),
                  ],
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.bySemanticsLabel('Fixture underlay'), findsNothing);
          await tester.tapAt(tester.getCenter(find.text('Fixture underlay')));
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
          expect(taps, 0);
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(find.byType(WalletEntryPublicScreen), findsOneWidget);
          expect(navigation.currentState!.canPop(), isTrue);
          expect(tester.takeException(), isNull);
        } finally {
          semantics.dispose();
        }
      });
    }

    testWidgets('${platform.name} public replacement has no outgoing state', (
      tester,
    ) async {
      final state = ValueNotifier(WalletEntryPublicState.waiting);
      addTearDown(state.dispose);
      await tester.pumpWidget(
        host(
          platform,
          Brightness.light,
          ValueListenableBuilder<WalletEntryPublicState>(
            valueListenable: state,
            builder: (_, value, _) => WalletEntryPublicScreen(state: value),
          ),
        ),
      );
      await tester.pumpAndSettle();
      state.value = WalletEntryPublicState.lockFailure;
      await tester.pump();
      expect(find.text('Finishing on this phone…'), findsNothing);
      expect(find.text(ScreenCopy.productName), findsNothing);
      expect(find.text(ScreenCopy.retryCloseCheck), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
