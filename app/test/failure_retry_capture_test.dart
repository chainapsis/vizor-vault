import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_entry_public_screen.dart';

import 'support/design_capture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });
  for (final state in ['ready', 'checking', 'persistent']) {
    for (final view in <CaptureViewport>[
      (
        name: '375-light',
        size: const Size(375, 812),
        textScale: 1,
        brightness: Brightness.light,
      ),
      (
        name: '375-dark',
        size: const Size(375, 812),
        textScale: 1,
        brightness: Brightness.dark,
      ),
      (
        name: '320-large-light',
        size: const Size(320, 693),
        textScale: 2,
        brightness: Brightness.light,
      ),
    ]) {
      testWidgets('public retry $state ${view.name}', (tester) async {
        configureCaptureViewport(tester, view, safeArea: true);
        await tester.binding.setSurfaceSize(view.size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final boundary = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildAppTheme(view.brightness, platform: TargetPlatform.iOS),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            ),
            home: RepaintBoundary(
              key: boundary,
              child: WalletEntryPublicScreen(
                state: WalletEntryPublicState.lockFailure,
                retrying: state == 'checking',
                retryFailed: state == 'persistent',
                onRetry: () {},
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 500));
        final action = find.byType(VaultButton);
        if (state == 'persistent') {
          expect(action, findsNothing);
          expect(find.text(ScreenCopy.reopenApp), findsOneWidget);
        } else {
          expect(action, findsOneWidget);
          expect(
            tester.widget<VaultButton>(action).onPressed == null,
            state == 'checking',
          );
          expect(
            tester.getRect(action).bottom,
            lessThanOrEqualTo(view.size.height - tester.view.padding.bottom),
          );
          expect(action.hitTestable(), findsOneWidget);
        }
        expect(find.byType(EditableText), findsNothing);
        expect(tester.takeException(), isNull);
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'failure-retry-$state',
          viewport: view,
          primaryControls: state == 'persistent'
              ? const []
              : [
                  state == 'checking'
                      ? ScreenCopy.checkingAgainAction
                      : ScreenCopy.tryAgain,
                ],
          evidence: {
            'scope':
                'Public Flutter widget only; no native custody or secret input',
            'state': state,
          },
        );
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }
}
