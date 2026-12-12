import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/controller_messages.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/widgets/grouped.dart';
import 'package:vizor_vault/core/design/widgets/result_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/result_badge.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/widgets/vault_logo.dart';
import 'package:vizor_vault/core/design/widgets/vault_sheet.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart'
    show VaultStatusPanel, VaultSupportDetails;
import 'package:vizor_vault/core/design/widgets/vault_components.dart'
    show VaultStatusBlock;
import 'package:vizor_vault/core/design/widgets/vault_status_title.dart';
import 'package:vizor_vault/core/design/widgets/vault_icon.dart';
import 'package:vizor_vault/core/design/theme/vault_icons.dart';
import 'package:vizor_vault/features/settings/native/security_log_client.dart';
import 'package:vizor_vault/features/settings/screens/offline_update_screen.dart';
import 'package:vizor_vault/features/settings/screens/security_log_screen.dart';
import 'package:vizor_vault/features/signing/screens/request_refusal_presentation.dart';

import 'support/design_capture.dart' show loadCaptureFonts;

void main() {
  setUpAll(loadCaptureFonts);
  for (final brightness in Brightness.values) {
    testWidgets(
      'raised cards and warning ink preserve appearance roles $brightness',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness),
            home: const Scaffold(
              body: GroupCard(children: [Text('Public fact')]),
            ),
          ),
        );
        final context = tester.element(find.text('Public fact'));
        final card = tester.widget<DecoratedBox>(
          find
              .descendant(
                of: find.byType(GroupCard),
                matching: find.byType(DecoratedBox),
              )
              .first,
        );
        final decoration = card.decoration as ShapeDecoration;
        expect(
          Theme.of(context).scaffoldBackgroundColor,
          brightness == Brightness.light
              ? const Color(0xfff7f7f7)
              : const Color(0xff1b1f1f),
        );
        expect(
          decoration.color,
          brightness == Brightness.light
              ? const Color(0xffffffff)
              : const Color(0xff232828),
        );
        expect(
          decoration.shadows?.length ?? 0,
          brightness == Brightness.light ? 4 : 0,
        );
        if (brightness == Brightness.light) {
          expect(decoration.shadows!.map((s) => s.offset.dy), [0, 2, 1, 0]);
          expect(decoration.shadows!.map((s) => s.blurRadius), [1, 4, 2, 1]);
        }
        expect(context.colors.onWarn, const Color(0xff141818));
        expect(context.colors.warn, isNot(context.colors.warnInk));
        expect(context.colors.warnSoft, isNot(context.colors.warn));
      },
    );

    testWidgets(
      'status panel keeps measured body and support link gap $brightness',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness),
            home: const Scaffold(
              body: VaultStatusPanel(
                icon: VaultGlyph.warning,
                title: 'Public status',
                message: 'Public explanation',
                primary: Text('Public action'),
                supportDetails: Text('Sanitized public detail'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final title = find.byType(VaultStatusTitle);
        final body = find.text('Public explanation');
        expect(tester.getTopLeft(body).dy - tester.getBottomLeft(title).dy, 10);
        final text = tester.widget<Text>(body);
        expect(text.style!.fontSize, 16);
        expect(text.style!.height, 24 / 16);
        expect(text.style!.color, tester.element(body).colors.inkSecondary);
        final status = find.byType(VaultStatusBlock);
        final bounds = tester.widget<ConstrainedBox>(
          find
              .ancestor(of: status, matching: find.byType(ConstrainedBox))
              .first,
        );
        expect(bounds.constraints.maxWidth, 310);
        expect(tester.getSize(status).width, lessThanOrEqualTo(310));
        final support = find.byType(VaultSupportDetails);
        final link = find.descendant(
          of: support,
          matching: find.byType(TextButton),
        );
        expect(
          tester.getTopLeft(find.text('Public action')).dy -
              tester.getBottomLeft(link).dy,
          16,
        );
        expect(tester.getCenter(link).dx, tester.getCenter(status).dx);
      },
    );

    for (final kind in [SecurityEventKind.network, SecurityEventKind.signed]) {
      for (final last in [false, true]) {
        testWidgets(
          'security timeline geometry and terminal rail $brightness/$kind last=$last',
          (tester) async {
            // Count two so the date line carries its ' · ' count suffix.
            final event = SecurityLogEvent(kind, 20000, 2);
            await tester.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(brightness),
                home: Scaffold(
                  body: SizedBox(
                    width: 320,
                    child: SecurityLogEntry(event: event, last: last),
                  ),
                ),
              ),
            );
            final entry = find.byType(SecurityLogEntry);
            final icon = find.descendant(
              of: entry,
              matching: find.byType(Icon),
            );
            final circle = find
                .ancestor(
                  of: icon,
                  matching: find.byWidgetPredicate(
                    (w) => w is Container && w.decoration is BoxDecoration,
                  ),
                )
                .first;
            final widget = tester.widget<Container>(circle);
            final colors = tester.element(entry).colors;
            expect(tester.getSize(circle), const Size.square(32));
            expect(tester.widget<Icon>(icon).size, 18);
            expect(
              tester.widget<Icon>(icon).color,
              kind.warning ? colors.onWarn : colors.onPrimary,
            );
            expect(
              (widget.decoration! as BoxDecoration).color,
              kind.warning ? colors.warn : colors.primary,
            );
            final title = find.text(event.kind.label);
            expect(
              tester.getTopLeft(title).dx - tester.getTopRight(circle).dx,
              14,
            );
            final time = find.byWidgetPredicate(
              (w) => w is Text && (w.data?.contains(' · ') ?? false),
            );
            expect(
              tester.getTopLeft(time).dy - tester.getBottomLeft(title).dy,
              2,
            );
            final padding = tester.widget<Padding>(
              find.descendant(of: entry, matching: find.byType(Padding)).first,
            );
            expect(padding.padding, EdgeInsets.only(bottom: last ? 0 : 22));
            final paint = tester.renderObject(
              find
                  .descendant(of: entry, matching: find.byType(CustomPaint))
                  .first,
            );
            expect(
              paint,
              last
                  ? paintsExactlyCountTimes(#drawLine, 0)
                  : (paints..line(strokeWidth: 2, color: colors.hairline)),
            );
          },
        );
      }
    }
  }

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets(
      'brand figures and system task roles stay distinct on $platform',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light, platform: platform),
            home: Builder(
              builder: (context) => Column(
                children: [
                  Text('100.00', style: context.type.display),
                  Text('Task', style: context.type.title),
                  Text('Fact', style: context.type.body),
                ],
              ),
            ),
          ),
        );
        final amount = tester.widget<Text>(find.text('100.00')).style!;
        expect(amount.fontFamily, 'Young Serif');
        expect(amount.fontWeight, FontWeight.w500);
        expect(
          amount.fontFeatures,
          contains(const FontFeature.liningFigures()),
        );
        final task = tester.widget<Text>(find.text('Task')).style!;
        final body = tester.widget<Text>(find.text('Fact')).style!;
        expect(
          task.fontFamily,
          platform == TargetPlatform.iOS ? 'CupertinoSystemDisplay' : 'Roboto',
        );
        expect(
          body.fontFamily,
          platform == TargetPlatform.iOS ? 'CupertinoSystemText' : 'Roboto',
        );
      },
    );
    for (final scale in [1.0, 2.0]) {
      testWidgets(
        'offline guide keeps source spacing and growing numbered steps $platform/$scale',
        (tester) async {
          tester.view.physicalSize = const Size(375, 812);
          tester.view.devicePixelRatio = 1;
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.view.reset);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light, platform: platform),
              home: OfflineUpdateScreen(onDone: () {}),
            ),
          );
          await tester.pumpAndSettle();
          final ios = platform == TargetPlatform.iOS;
          final source = find.text(
            ios
                ? ScreenCopy.iosOfflineUpdateSource
                : ScreenCopy.androidOfflineUpdateSource,
          );
          final title = find.text(ScreenCopy.offlineUpdate);
          final summary = find.text(
            ios
                ? ScreenCopy.iosOfflineUpdateSummary
                : ScreenCopy.androidOfflineUpdateSummary,
          );
          expect(
            tester.getRect(source).top -
                tester.getRect(find.byType(VaultAppIcon)).bottom,
            16,
          );
          expect(tester.getRect(title).top - tester.getRect(source).bottom, 4);
          expect(tester.getRect(summary).top - tester.getRect(title).bottom, 6);
          expect(
            tester.getRect(find.byType(GroupCard)).top -
                tester.getRect(summary).bottom,
            22,
          );
          final one = find.text('1');
          final circle = find
              .ancestor(of: one, matching: find.byType(Container))
              .first;
          expect(tester.getSize(circle).width, greaterThanOrEqualTo(30));
          expect(tester.getSize(circle).height, greaterThanOrEqualTo(30));
          expect(tester.widget<Text>(one).style!.fontSize, 16);
          final done = find.widgetWithText(VaultButton, ScreenCopy.done);
          final dock = tester.getRect(done);
          await tester.ensureVisible(
            find.text(
              (ios
                      ? ScreenCopy.iosOfflineUpdateSteps
                      : ScreenCopy.androidOfflineUpdateSteps)
                  .last
                  .detail,
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.getRect(done), dock);
          expect(done.hitTestable(), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets(
    'blocking result keeps hero title detail and assurance typography',
    (tester) async {
      const hero = ValueKey('public-result-hero');
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ResultScaffold(
            hero: const SizedBox(key: hero, width: 72, height: 72),
            navigationTitle: 'Public task',
            title: 'Stopped',
            detail: 'Check the public request.',
            assurance: 'Nothing was signed.',
            actions: [VaultButton(label: 'Close', onPressed: () {})],
          ),
        ),
      );
      await tester.pumpAndSettle();
      final title = find.text('Stopped'),
          detail = find.text('Check the public request.'),
          assurance = find.text('Nothing was signed.');
      final navigation = find.text('Public task');
      expect(navigation, findsOneWidget);
      expect(
        find.ancestor(of: navigation, matching: find.byType(Scrollable)),
        findsNothing,
      );
      expect(
        tester.getBottomLeft(navigation).dy,
        lessThan(tester.getTopLeft(find.byKey(hero)).dy),
      );
      expect(
        tester.getRect(title).top - tester.getRect(find.byKey(hero)).bottom,
        closeTo(28, .01),
      );
      expect(
        tester.getRect(detail).top - tester.getRect(title).bottom,
        closeTo(20, .01),
      );
      final titleStyle = tester.widget<Text>(title).style!;
      final detailStyle = tester.widget<Text>(detail).style!;
      final assuranceStyle = tester.widget<Text>(assurance).style!;
      expect(titleStyle.fontSize, 30);
      expect(titleStyle.height, 36 / 30);
      expect(detailStyle.fontSize, 20);
      expect(detailStyle.height, 26 / 20);
      expect(detailStyle.fontWeight, FontWeight.w500);
      expect(assuranceStyle.fontSize, 18);
      expect(assuranceStyle.height, 24 / 18);
      expect(assuranceStyle.fontWeight, FontWeight.w600);
      expect(assuranceStyle.color, tester.element(assurance).colors.ok);
      final shield = find.byIcon(VaultIcons.shield);
      expect(tester.widget<Icon>(shield).size, 26);
      final assuranceRow = find
          .ancestor(of: shield, matching: find.byType(Row))
          .first;
      final button = find.byType(VaultButton);
      expect(
        tester.getTopLeft(button).dy - tester.getBottomLeft(assuranceRow).dy,
        closeTo(40, .01),
      );
      final upperRoom = tester.getRect(
        find
            .ancestor(of: find.byKey(hero), matching: find.byType(Expanded))
            .first,
      );
      final heroRect = tester.getRect(find.byKey(hero));
      expect(heroRect.top - upperRoom.top, greaterThanOrEqualTo(24));
      expect(
        (heroRect.top + tester.getBottomLeft(detail).dy) / 2,
        closeTo((upperRoom.top + 24 + upperRoom.bottom) / 2, .01),
      );
    },
  );

  testWidgets(
    'floating sheets paint continuous 32pt corners and the 36 by 5 grip',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: const Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: VaultFloatingSheet(
                maxHeight: 400,
                child: SizedBox(height: 300),
              ),
            ),
          ),
        ),
      );
      final surface = tester.widget<Material>(
        find
            .descendant(
              of: find.byType(VaultFloatingSheet),
              matching: find.byWidgetPredicate(
                (w) => w is Material && w.shape is RoundedSuperellipseBorder,
              ),
            )
            .first,
      );
      expect(
        (surface.shape! as RoundedSuperellipseBorder).borderRadius,
        BorderRadius.circular(32),
      );
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is Container &&
              w.constraints?.maxWidth == 36 &&
              w.constraints?.maxHeight == 5,
        ),
        findsOneWidget,
      );
      expect(surface.color, const Color(0xfff7f7f7));
    },
  );

  testWidgets(
    'update refusal retains the base lock mark and update-first actions',
    (tester) async {
      final presentation = requestRefusalPresentation(
        const ControllerMessage(
          ControllerMessageCode.unsupportedRequestVersion,
        ),
        ios: false,
      )!;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: RequestRefusalPage(
            presentation: presentation,
            detail: presentation.detail,
            close: () {},
            exitIdentifier: 'home',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<VaultLogoMetal>(find.byType(VaultLogoMetal)).size,
        176,
      );
      expect(find.byType(ResultBadge), findsNothing);
      expect(find.text(ScreenCopy.howToUpdate), findsOneWidget);
      expect(find.text(ScreenCopy.backToHome), findsOneWidget);
      expect(find.byType(ResultScaffold), findsOneWidget);
    },
  );
}
