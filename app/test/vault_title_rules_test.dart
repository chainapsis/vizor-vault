import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/design_tokens.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart'
    show BackChevron;
import 'package:vizor_vault/core/design/widgets/balanced_text.dart';
import 'package:vizor_vault/core/design/widgets/vault_status_title.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/features/wallet/screens/retirement_screen.dart';
import 'package:vizor_vault/core/design/widgets/reveal_consent.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  setUpAll(loadCaptureFonts);

  testWidgets('status balances two lines without changing text or font role', (
    tester,
  ) async {
    const title = 'Remove vault from this phone';
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: const Scaffold(
          body: Center(
            child: SizedBox(width: 320, child: VaultStatusTitle(title)),
          ),
        ),
      ),
    );
    final p = tester.renderObject<RenderParagraph>(
      find.descendant(
        of: find.byType(VaultStatusTitle),
        matching: find.byType(RichText),
      ),
    );
    final first = p.getBoxesForSelection(
      const TextSelection(baseOffset: 0, extentOffset: 'Remove vault'.length),
    );
    final second = p.getBoxesForSelection(
      const TextSelection(
        baseOffset: 'Remove vault '.length,
        extentOffset: title.length,
      ),
    );
    expect(first, hasLength(1));
    expect(second, hasLength(1));
    expect(first.single.top, lessThan(second.single.top));
    expect(p.text.toPlainText(), title);
    expect(p.text.style!.fontSize, 28);
    expect(p.text.style!.height, VaultType.status.height);
    expect(
      p.getBoxesForSelection(
        const TextSelection(baseOffset: 0, extentOffset: title.length),
      ),
      hasLength(2),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'large header wraps with full semantics and keeps close geometry',
    (tester) async {
      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      var closed = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Builder(
            builder: (context) => Scaffold(
              appBar: vaultAppBar(
                context,
                title: const Text(
                  'Review transactions',
                  key: ValueKey('title'),
                  semanticsIdentifier: 'public-title',
                ),
                trailing: VaultCloseButton(
                  onPressed: () => closed++,
                  label: 'Close',
                  identifier: 'public-close',
                ),
              ),
            ),
          ),
        ),
      );
      final p = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: find.byKey(const ValueKey('title')),
          matching: find.byType(RichText),
        ),
      );
      final title = tester.widget<Text>(find.byKey(const ValueKey('title')));
      expect(title.data, 'Review transactions');
      expect(p.didExceedMaxLines, isFalse);
      expect(p.size.height, greaterThan(52));
      expect(p.text.style!.fontFamily, 'Roboto');
      expect(p.text.style!.fontSize, 17);
      expect(p.textScaler.scale(17), 34);
      expect(
        tester.widget<AppBar>(find.byType(AppBar)).toolbarHeight,
        greaterThanOrEqualTo(p.size.height + 12 - .1),
      );
      expect(tester.getSize(vaultControl('public-close')), const Size(48, 48));
      expect(
        tester.getCenter(vaultControl('public-close')).dy,
        tester.getCenter(find.byType(AppBar)).dy,
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('title')))
            .semanticsIdentifier,
        'public-title',
      );
      await tester.tap(vaultControl('public-close'));
      expect(closed, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('header Back receives taps across its full 48-point target', (
    tester,
  ) async {
    var backs = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            appBar: vaultAppBar(
              context,
              title: const Text('Prepare'),
              leading: BackChevron(onPressed: () => backs++),
            ),
          ),
        ),
      ),
    );
    final back = find.byType(BackChevron);
    final rect = tester.getRect(back);
    expect(rect.size.width, VaultSizing.iconTarget);
    await tester.tapAt(Offset(rect.left + 1, rect.center.dy));
    expect(backs, 1);
    await tester.tapAt(Offset(rect.right - 1, rect.center.dy));
    expect(backs, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'recovery consent drops header label and preserves close/action',
    (tester) async {
      var closed = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: RevealConsent(
            title: 'Your recovery words',
            heading: 'View in private',
            presentation: RevealConsentPresentation.recoveryWords,
            warning: 'Keep your words secret.',
            scopeLabels: const [],
            binding: 'public',
            label: 'Slide to view secret passphrase',
            cancelLabel: 'Close',
            enabled: true,
            onApproved: () async {},
            onCancel: () => closed++,
            details: const Text('Public fixture guidance.'),
            approvalSemanticsIdentifier: VaultSemanticIds.phraseApprove,
            cancelSemanticsIdentifier: VaultSemanticIds.phraseClose,
          ),
        ),
      );
      expect(
        find.descendant(of: find.byType(AppBar), matching: find.byType(Text)),
        findsNothing,
      );
      expect(find.text('View in private'), findsOneWidget);
      expect(vaultControl(VaultSemanticIds.phraseApprove), findsOneWidget);
      await tester.tap(vaultControl(VaultSemanticIds.phraseClose));
      expect(closed, 1);
    },
  );

  for (final retirement in [true, false]) {
    testWidgets(
      '${retirement ? 'removal' : 'wallet problem'} has only body title',
      (tester) async {
        final signer = VaultController(CustodyObservationNative());
        final app = AppController(
          signer,
          passphraseService: PassphraseFake(),
          retirementService: RecordingRetirementService(),
          vaultService: MemoryVaultService(
            state: retirement ? VaultState.locked : VaultState.missing,
            profile: retirement ? 'android-strongbox' : null,
          ),
        );
        addTearDown(() {
          app.dispose();
          signer.dispose();
        });
        await app.refreshInventory();
        if (retirement) app.openRetirement();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: retirement
                ? RetirementScreen(
                    controller: app,
                    accountName: AccountDisplayName.defaultAccount0,
                  )
                : StorageScreen(controller: app),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: find.byType(AppBar), matching: find.byType(Text)),
          findsNothing,
        );
        final title = retirement
            ? ScreenCopy.removeThisWallet
            : 'Protected storage is missing';
        expect(
          find.byWidgetPredicate(
            (widget) => retirement
                ? widget is BalancedText && widget.data == title
                : widget is VaultStatusTitle && widget.title == title,
          ),
          findsOneWidget,
        );
        if (retirement) {
          expect(vaultControl(VaultSemanticIds.retirementKeep), findsOneWidget);
          await tester.tap(vaultControl(VaultSemanticIds.retirementKeep));
          expect(app.stage, AppStage.shell);
        } else {
          expect(find.text('Protected storage is missing'), findsOneWidget);
          expect(vaultControl(VaultSemanticIds.settingsEntry), findsNothing);
        }
        expect(tester.takeException(), isNull);
      },
    );
  }
}
