import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/storage/vault_problem.dart';
import 'package:vizor_vault/core/copy/controller_messages.dart';
import 'package:vizor_vault/core/copy/model_copy.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/result_badge.dart';
import 'package:vizor_vault/core/design/widgets/result_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/widgets/vault_sheet.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart'
    show VaultSupportDetails;
import 'package:vizor_vault/features/signing/screens/request_refusal_presentation.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/core/native/native_support_diagnostic.dart';

import 'support/design_capture.dart' show iosCaptureFontPath, loadCaptureFonts;

Set<String> _resultTitles({required bool ios}) => {
  // SharedRequestScreen's message-backed result titles.
  ScreenCopy.requestVerificationFailed,
  ScreenCopy.restartVault,
  ScreenCopy.walletAccessUnavailable,
  ScreenCopy.requestMalformed,
  ScreenCopy.requestAccountMismatch,
  ScreenCopy.requestSigningFailed,
  ScreenCopy.quantumStorageNotOwnedTitle,
  ScreenCopy.requestExceedsLimits,
  ScreenCopy.expiryTooEarly,
  ScreenCopy.expiryOutOfRange,
  ScreenCopy.signedResponseUnavailable,
  ScreenCopy.signedResponseExpired,
  ScreenCopy.reviewExpired,
  ScreenCopy.requestNotApproved,
  ScreenCopy.signingNotApproved,
  ScreenCopy.signingStopped,
  ScreenCopy.requestCancelled,
  ScreenCopy.requestClosed,
  ScreenCopy.paymentCannotBeSigned,
  ScreenCopy.requestUnavailable,
  // Every typed RequestRefusalPage title, selected by the production mapper.
  for (final code in ControllerMessageCode.values)
    if (requestRefusalPresentation(ControllerMessage(code), ios: ios)
        case final presentation?)
      presentation.title,
  // StorageScreen's cause-specific titles, including its conditional variants.
  for (final kind in VaultProblemKind.values)
    ModelCopy.vaultProblemTitle(VaultProblem.observation(kind)),
  ModelCopy.vaultProblemTitle(
    const VaultProblem.observation(
      VaultProblemKind.inconsistent,
      inspectionCode: VaultInspectionCode.iosMarkerMissing,
    ),
  ),
  ModelCopy.vaultProblemTitle(
    const VaultProblem.observation(
      VaultProblemKind.unavailable,
      entryInspectionCode: 'vault_screen_capture_active',
    ),
  ),
  ModelCopy.vaultProblemTitle(
    VaultProblem.observation(
      VaultProblemKind.unavailable,
      entryInspectionCode: 'vault_inactive',
      entryInspectionDiagnostic: NativeSupportDiagnostic.fromNative({
        'version': 1,
        'phase': 'inventory',
        'reason': 'inactive',
      }),
    ),
  ),
  // _AddressOutcome, receive reveal failure and protection-unconfirmed.
  ScreenCopy.addressCheckUnavailable,
  ScreenCopy.changeAddress,
  ScreenCopy.checkReceivingAddress,
  ScreenCopy.addressNotConfirmed,
  ScreenCopy.addressPartlyChecked,
  ScreenCopy.addressDoesNotFullyMatch,
  ScreenCopy.addressTypeUnsupported,
  ScreenCopy.differentNetwork,
  ScreenCopy.networkUnsupported,
  ScreenCopy.addressCannotBeShown,
  'Protection could not be confirmed',
};

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final safeBottom in [0.0, 24.0, 48.0]) {
      testWidgets(
        'undocked result clears navigation $platform safe=$safeBottom',
        (t) async {
          t.view.devicePixelRatio = 1;
          t.view.physicalSize = const Size(320, 400);
          t.view.padding = FakeViewPadding(top: 24, bottom: safeBottom);
          t.view.viewPadding = FakeViewPadding(top: 24, bottom: safeBottom);
          addTearDown(t.view.reset);
          await t.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light, platform: platform),
              home: ResultScaffold(
                hero: const ResultBadge(tone: ResultTone.warn),
                title: 'Public result',
                detail: List.filled(30, 'Public explanation.').join(' '),
                assurance: 'Nothing was signed.',
                actions: const [],
              ),
            ),
          );
          await t.pumpAndSettle();
          final scroll = t.state<ScrollableState>(
            find.byType(Scrollable).first,
          );
          expect(scroll.position.maxScrollExtent, greaterThan(0));
          scroll.position.jumpTo(scroll.position.maxScrollExtent);
          await t.pump();
          final row = find
              .ancestor(
                of: find.text('Nothing was signed.'),
                matching: find.byType(Row),
              )
              .first;
          final viewport = t.getRect(find.byType(SingleChildScrollView));
          final expected = platform == TargetPlatform.android
              ? (safeBottom == 48 ? 64.0 : 40.0)
              : 36.0;
          expect(viewport.bottom - t.getRect(row).bottom, expected);
          expect(t.takeException(), isNull);
        },
      );
    }
  }
  setUpAll(() async {
    await loadCaptureFonts();
    if (iosCaptureFontPath.isEmpty) {
      // SF is supplied by the OS, not redistributed in the app. Ordinary host
      // tests use bundled type; the capture-font run verifies actual SF.
      for (final family in ['CupertinoSystemDisplay', 'CupertinoSystemText']) {
        final font = FontLoader(family)
          ..addFont(rootBundle.load('assets/fonts/Geist-Medium.ttf'));
        await font.load();
      }
    }
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      'all result titles keep whole words at 320pt/200% on $platform',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view
          ..physicalSize = const Size(320, 740)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        var widestWord = '';
        var widestTitle = '';
        var widestWidth = 0.0;
        for (final title in _resultTitles(
          ios: platform == TargetPlatform.iOS,
        )) {
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: const TextScaler.linear(2)),
                child: child!,
              ),
              home: ResultScaffold(
                hero: const ResultBadge(tone: ResultTone.warn),
                title: title,
                detail: '',
                actions: [
                  VaultButton.secondary(
                    label: ScreenCopy.close,
                    onPressed: () {},
                  ),
                ],
              ),
            ),
          );
          await tester.pumpAndSettle();
          final paragraph = tester.renderObject<RenderParagraph>(
            find.descendant(
              of: find.text(title),
              matching: find.byType(RichText),
            ),
          );
          expect(paragraph.textScaler.scale(30), 45);
          expect(paragraph.didExceedMaxLines, isFalse);
          final text = paragraph.text.toPlainText();
          for (final word in RegExp(r'\S+').allMatches(text)) {
            final boxes = paragraph.getBoxesForSelection(
              TextSelection(baseOffset: word.start, extentOffset: word.end),
            );
            expect(boxes, hasLength(1), reason: '$title: ${word[0]}');
            expect(boxes.single.left, greaterThanOrEqualTo(-0.01));
            expect(
              boxes.single.right,
              lessThanOrEqualTo(paragraph.size.width + 0.01),
            );
            final painter = TextPainter(
              text: TextSpan(text: word[0], style: paragraph.text.style),
              textDirection: TextDirection.ltr,
              textScaler: paragraph.textScaler,
            )..layout();
            if (painter.width > widestWidth) {
              widestWidth = painter.width;
              widestWord = word[0]!;
              widestTitle = title;
            }
            painter.dispose();
          }
          expect(tester.takeException(), isNull, reason: title);
        }
        expect(
          widestWidth,
          lessThanOrEqualTo(272),
          reason: '$widestTitle: $widestWord',
        );
      },
    );
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      'update refusal body remains readable above the dock at 320pt/200% on $platform',
      (tester) async {
        tester.view
          ..physicalSize = const Size(320, 740)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final presentation = requestRefusalPresentation(
          const ControllerMessage(
            ControllerMessageCode.unsupportedRequestVersion,
          ),
          ios: platform == TargetPlatform.iOS,
        )!;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light, platform: platform),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2)),
              child: child!,
            ),
            home: RequestRefusalPage(
              presentation: presentation,
              detail: presentation.detail,
              close: () {},
              exitIdentifier: VaultSemanticIds.actionCloseRequest,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final layout = tester.widget<StepScaffold>(find.byType(StepScaffold));
        final viewport = tester.getRect(find.byWidget(layout.body!));
        final dock = find.byType(Dock);
        final dockBefore = tester.getRect(dock);
        expect(viewport.bottom, lessThanOrEqualTo(dockBefore.top));
        expect(viewport.overlaps(dockBefore), isFalse);
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(
            of: find.text(presentation.detail!),
            matching: find.byType(RichText),
          ),
        );
        expect(paragraph.didExceedMaxLines, isFalse);
        expect(paragraph.textScaler.scale(20), 40);
        final text = paragraph.text.toPlainText();
        expect(
          text.replaceAll('\u00a0', ' ').replaceAll('\n', ' '),
          presentation.detail,
        );
        final lines = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: text.length),
        );
        expect(lines, isNotEmpty);
        for (final line in lines) {
          expect(line.bottom, lessThanOrEqualTo(paragraph.size.height + .1));
        }
        Rect onScreen(TextBox line) => MatrixUtils.transformRect(
          paragraph.getTransformTo(null),
          line.toRect(),
        );
        for (final line in lines) {
          var rect = onScreen(line);
          if (rect.top < viewport.top || rect.bottom > viewport.bottom) {
            final scroll = find.descendant(
              of: find.byWidget(layout.body!),
              matching: find.byType(Scrollable),
            );
            expect(
              scroll,
              findsOneWidget,
              reason: 'Clipped body line $rect must be reachable in $viewport',
            );
            final position = tester.state<ScrollableState>(scroll).position;
            expect(position.maxScrollExtent, greaterThan(0));
            position.jumpTo(
              (position.pixels + rect.top - viewport.top).clamp(
                position.minScrollExtent,
                position.maxScrollExtent,
              ),
            );
            await tester.pump();
            rect = onScreen(line);
          }
          expect(rect.top, greaterThanOrEqualTo(viewport.top - .1));
          expect(rect.bottom, lessThanOrEqualTo(viewport.bottom + .1));
          expect(rect.left, greaterThanOrEqualTo(viewport.left - .1));
          expect(rect.right, lessThanOrEqualTo(viewport.right + .1));
        }
        expect(tester.getRect(dock), dockBefore);
        expect(find.text(ScreenCopy.howToUpdate).hitTestable(), findsOneWidget);
        expect(find.text(ScreenCopy.backToHome).hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final scale in [1.0, 1.25, 1.5, 2.0]) {
    testWidgets('only result headings have a scale ceiling at $scale', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: ResultScaffold(
            hero: const ResultBadge(tone: ResultTone.danger),
            title: ScreenCopy.walletAccessUnavailable,
            detail: ScreenCopy.prepareNewRequest,
            assurance: ScreenCopy.nothingWasSigned,
            supplement: const Text('Code: synthetic'),
            actions: [
              VaultButton.secondary(label: ScreenCopy.close, onPressed: () {}),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      RenderParagraph paragraph(String value) => tester.renderObject(
        find.descendant(of: find.text(value), matching: find.byType(RichText)),
      );
      final title = paragraph(ScreenCopy.walletAccessUnavailable);
      expect(title.textScaler.scale(30), 30 * (scale > 1.5 ? 1.5 : scale));
      for (final value in [
        ScreenCopy.prepareNewRequest,
        ScreenCopy.nothingWasSigned,
        'Code: synthetic',
        ScreenCopy.close,
      ]) {
        final text = paragraph(value);
        expect(
          text.textScaler.scale(text.text.style!.fontSize!),
          text.text.style!.fontSize! * scale,
          reason: value,
        );
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('terminal Close and system Back retain the same exit owner', (
    tester,
  ) async {
    final navigator = GlobalKey<NavigatorState>();
    final semantics = tester.ensureSemantics();
    var exits = 0;
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        theme: buildAppTheme(Brightness.light),
        home: const Scaffold(body: Text('Previous route')),
      ),
    );
    void close() {
      exits++;
      navigator.currentState!.pop();
    }

    Future<void> open() async {
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => ResultScaffold(
            hero: const ResultBadge(tone: ResultTone.warn),
            title: ScreenCopy.reviewExpired,
            detail: '',
            onClose: close,
            actions: [
              VaultButton.secondary(label: ScreenCopy.close, onPressed: close),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await open();
    expect(
      tester
          .getSemantics(find.text(ScreenCopy.reviewExpired))
          .flagsCollection
          .isLiveRegion,
      isTrue,
    );
    expect(find.byType(CloseButtonRound), findsNothing);
    expect(find.byType(BackChevron), findsNothing);
    await tester.tap(find.text(ScreenCopy.close));
    await tester.pumpAndSettle();
    expect(exits, 1);
    expect(find.text('Previous route'), findsOneWidget);
    await open();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(exits, 2);
    expect(find.text('Previous route'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('an explicit previous step retains Back', (tester) async {
    var backs = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ResultScaffold(
          hero: const ResultBadge(tone: ResultTone.warn),
          title: 'Protection could not be confirmed',
          detail: '',
          showBack: true,
          onBack: () => backs++,
          actions: [
            VaultButton.secondary(
              label: ScreenCopy.close,
              onPressed: () => backs++,
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(CloseButtonRound), findsNothing);
    await tester.tap(find.byType(BackChevron));
    expect(backs, 1);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(backs, 2);
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'support Close retires only its floating sheet in ${brightness.name}',
      (tester) async {
        tester.view
          ..physicalSize = const Size(320, 740)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        var exits = 0;
        ModalRoute<void>? supportRoute;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness),
            home: ResultScaffold(
              hero: const ResultBadge(tone: ResultTone.danger),
              title: ScreenCopy.requestSigningFailed,
              detail: ScreenCopy.prepareNewRequest,
              onClose: () => exits++,
              actions: [
                VaultSupportDetails(
                  details: const Text('Code: synthetic'),
                  onRouteChanged: (route) => supportRoute = route,
                ),
                VaultButton.secondary(
                  label: ScreenCopy.close,
                  onPressed: () => exits++,
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Code: synthetic'), findsNothing);
        await tester.tap(find.text(ScreenCopy.detailsForSupport));
        await tester.pumpAndSettle();
        expect(find.byType(VaultFloatingSheet), findsOneWidget);
        expect(supportRoute?.isCurrent, isTrue);
        expect(
          find.byKey(const ValueKey('vault-sheet-close-circle')),
          findsOneWidget,
        );
        expect(find.text('Code: synthetic'), findsOneWidget);
        final close = find.descendant(
          of: find.byType(VaultFloatingSheet),
          matching: find.byKey(const ValueKey('vault-sheet-close-circle')),
        );
        expect(close, findsOneWidget);
        await tester.ensureVisible(close);
        await tester.tap(close);
        await tester.pumpAndSettle();
        expect(find.byType(VaultFloatingSheet), findsNothing);
        expect(find.byType(ResultScaffold), findsOneWidget);
        expect(exits, 0);
        expect(supportRoute, isNull);
        await tester.tap(find.text(ScreenCopy.close));
        expect(exits, 1);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
