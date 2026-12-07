import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_logo.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_entry_public_screen.dart';

import 'support/design_capture.dart';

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
              final status = find.text(
                waiting
                    ? ScreenCopy.finishingOnThisPhone
                    : ScreenCopy.retryCloseCheck,
              );
              expect(status, findsOneWidget);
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
                expect(find.text(ScreenCopy.productName), findsOneWidget);
                expect(
                  tester.getSize(find.byType(VaultLogoMetal)),
                  const Size(56, 56),
                );
                expect(
                  tester.getRect(find.text(ScreenCopy.productName)).top -
                      tester.getRect(find.byType(VaultLogoMetal)).bottom,
                  closeTo(28, .01),
                );
              } else {
                expect(find.byType(VaultLogoMetal), findsNothing);
                expect(find.text(ScreenCopy.productName), findsNothing);
              }
              await tester.ensureVisible(status);
              await tester.pumpAndSettle();
              if (waiting) {
                final scroll = tester
                    .state<ScrollableState>(find.byType(Scrollable))
                    .position;
                if (tester.getSize(status).height >
                    view.size.height -
                        tester.view.padding.top -
                        tester.view.padding.bottom -
                        48) {
                  expect(scroll.maxScrollExtent, greaterThan(0));
                  await tester.drag(
                    find.byType(SingleChildScrollView),
                    const Offset(0, -1600),
                  );
                  await tester.pumpAndSettle();
                  expect(scroll.pixels, closeTo(scroll.maxScrollExtent, .01));
                  expect(
                    tester.getRect(status).bottom,
                    lessThanOrEqualTo(
                      view.size.height - tester.view.padding.bottom - 24,
                    ),
                  );
                } else {
                  expect(status.hitTestable(), findsOneWidget);
                }
                expect(tester.getRect(status).width, lessThanOrEqualTo(520));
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
      expect(find.text(ScreenCopy.finishingOnThisPhone), findsNothing);
      expect(find.text(ScreenCopy.productName), findsNothing);
      expect(find.text(ScreenCopy.retryCloseCheck), findsOneWidget);
      expect(find.byType(VaultLogoMetal), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
