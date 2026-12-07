import 'dart:async';

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/native/word_display_contract.dart';
import 'package:vizor_vault/features/recovery/screens/word_display_screen.dart';
import 'package:vizor_vault/features/recovery/state/word_display_controller.dart';

import 'support/design_capture.dart';
import 'support/word_display_actor.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  for (final size in [
    const Size(375, 812),
    const Size(320, 640),
    const Size(768, 1024),
    const Size(1024, 768),
  ]) {
    for (final scale in [1.0, 2.0]) {
      for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
        testWidgets(
          'public non-mnemonic W fixture reflows at $size x$scale ${platform.name}',
          (tester) async {
            binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
            final semantics = tester.ensureSemantics();
            final native = WordDisplayActor();
            final words = WordDisplayController(
              native,
              WordDisplayRequest.phrase('a' * 64),
              cancelNative: native.cancel,
              isCurrent: () => true,
            );
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);
            await tester.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(Brightness.light)
                    .copyWith(platform: platform),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.linear(scale)),
                  child: child!,
                ),
                home: WordDisplayScreen(
                  controller: words,
                  onClose: () => unawaited(words.close()),
                ),
              ),
            );
            var ended = false;
            final running = words.run();
            unawaited(running.then((_) => ended = true));
            addTearDown(() async {
              words.dispose();
              await native.dispose();
            });
            await tester.pumpAndSettle();
            final owner = words.words!;
            expect(find.byType(EditableText), findsNothing);
            expect(find.byType(SelectableText), findsNothing);
            expect(tester.testTextInput.hasAnyClients, isFalse);
            final labels = <String>[];
            void visit(SemanticsNode node) {
              labels.add(node.getSemanticsData().label);
              node.visitChildren((child) {
                visit(child);
                return true;
              });
            }

            visit(
              tester
                  .binding
                  .renderViews
                  .single
                  .owner!
                  .semanticsOwner!
                  .rootSemanticsNode!,
            );
            expect(labels.any((label) => label.contains('fixture')), isFalse);
            for (var position = 1; position <= 24; position++) {
              expect(find.bySemanticsLabel('Word $position'), findsOneWidget);
            }
            expect(
              find.text(
                'Accessibility reads word positions only, never the words.',
              ),
              findsOneWidget,
            );
            final done = find.widgetWithText(VaultButton, 'Hide');
            expect(tester.getRect(done).bottom, lessThanOrEqualTo(size.height));
            await tester.tap(done);
            expect(owner.disposed, isTrue);
            await tester.pumpAndSettle();
            for (var i = 0; i < 4; i++) {
              await tester.pump();
              await tester.runAsync(() => Future<void>.delayed(Duration.zero));
            }
            expect(ended, isTrue);
            expect(find.text('fixture'), findsNothing);
            expect(find.bySemanticsLabel('Word 1'), findsNothing);
            expect(tester.takeException(), isNull);

            semantics.dispose();
          },
        );
      }
    }
  }
}
