import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_privacy_host.dart';
import 'package:vizor_vault/app/privacy_cover_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_window_layout.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/recovery/screens/word_display_screen.dart';

import 'support/credential_operation_actor.dart';
import 'support/design_capture.dart' show loadCaptureFonts;
import 'support/vault_semantic_finders.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  const hinge = Rect.fromLTWH(420, 0, 24, 800);
  late CredentialOperationActor native;
  late PrivacyCoverController privacy;

  Future<void> pumpFold(WidgetTester tester, Widget child) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(864, 800)
      ..displayFeatures = const [
        ui.DisplayFeature(
          bounds: hinge,
          type: ui.DisplayFeatureType.hinge,
          state: ui.DisplayFeatureState.postureHalfOpened,
        ),
      ];
    addTearDown(tester.view.reset);
    native = CredentialOperationActor();
    privacy = PrivacyCoverController(native, clearInput: () {});
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      privacy.dispose();
      await native.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: AppPrivacyHost(
          privacy: privacy,
          lockFailure: false,
          child: child,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> uncover(WidgetTester tester) async {
    native.covers.add(const PrivacyCover(1, 1, PrivacyState.open));
    await tester.pumpAndSettle();
  }

  void expectInPane(WidgetTester tester, Finder target) {
    expect(tester.getRect(target).right, lessThanOrEqualTo(hinge.left));
    expect(
      find.ancestor(of: target, matching: find.byType(VaultTaskFrame)),
      findsOneWidget,
    );
  }

  for (final quiz in [false, true]) {
    testWidgets(
      '${quiz ? 'quiz wait' : 'masked setup display'} stays in one pane across privacy cover',
      (tester) async {
        var closed = 0;
        var continued = 0;
        final surfaceKey = GlobalKey();
        // Exercise the public card used after concealment and while the quiz loads.
        await pumpFold(
          tester,
          WordDisplayScreen.concealed(
            surfaceKey: surfaceKey,
            onClose: () => closed++,
            onContinue: quiz ? () => continued++ : null,
          ),
        );
        await uncover(tester);
        final surface = surfaceKey.currentContext!;
        final card = find.byKey(const ValueKey('setup-backup-card'));
        final action = vaultControl('vault.wordDisplay.continue');
        final close = vaultControl(VaultSemanticIds.actionBack);
        void checkDisplay() {
          expect(surfaceKey.currentContext, same(surface));
          for (final target in [card, action, close]) {
            expectInPane(tester, target);
          }
          expect(find.text('******'), findsNWidgets(24));
          expect(
            find.bySemanticsIdentifier('vault.wordDisplay.position.1'),
            findsNothing,
          );
          expect(
            tester
                .getSemantics(action)
                .getSemanticsData()
                .hasAction(ui.SemanticsAction.tap),
            false,
          );
        }

        checkDisplay();
        expect(
          find.semantics.byLabel(RegExp('Your recovery words')),
          findsOneWidget,
        );
        privacy.setForeground(false);
        await tester.pumpAndSettle();
        expect(action.hitTestable(), findsNothing);
        expect(close.hitTestable(), findsNothing);
        expect(
          find.semantics.byLabel(RegExp('Your recovery words')),
          findsNothing,
        );
        privacy.setForeground(true);
        await tester.pumpAndSettle();
        checkDisplay();
        expect(closed, 0);
        await tester.tapAt(tester.getCenter(action));
        await tester.pumpAndSettle();
        expect(continued, 0);
        expect(closed, 0);
        await tester.tap(close);
        expect(closed, 1);
        expect(native.submissions, isEmpty);
      },
    );
  }
}
