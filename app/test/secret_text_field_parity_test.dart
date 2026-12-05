import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/tokens.dart';
import 'package:vizor_vault/core/design/theme/vault_icons.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';

import 'support/design_capture.dart';

void main() {
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        '$platform $brightness password card matches design geometry',
        (tester) async {
          debugDefaultTargetPlatformOverride = platform;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          tester.view
            ..physicalSize = const Size(393, 852)
            ..devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final input = VaultPasswordController();
          final boundary = GlobalKey();
          final semantics = tester.ensureSemantics();
          addTearDown(input.dispose);
          try {
            await tester.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(brightness, platform: platform),
                home: RepaintBoundary(
                  key: boundary,
                  child: Scaffold(
                    body: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      child: Center(
                        child: VaultSecretTextField(
                          label: 'Password',
                          controller: input,
                          enabled: true,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
            final field = find.byType(VaultSecretTextField);
            final card = find.descendant(
              of: field,
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is Container && widget.decoration is ShapeDecoration,
              ),
            );
            expect(card, findsOneWidget);
            final bounds = tester.getRect(card);
            expect(bounds.width, 345);
            // Design: 21 label + (24 input + 8 inset) + 18 card inset;
            // the constant outline contributes padding in both states.
            expect(bounds.height, closeTo(71 + 2 * VaultStroke.outline, .01));
            expect(
              bounds.contains(tester.getCenter(find.text('Password'))),
              isTrue,
            );
            expect(find.byIcon(VaultIcons.eye), findsOneWidget);
            expect(
              bounds.contains(tester.getCenter(find.byIcon(VaultIcons.eye))),
              isTrue,
            );
            expect(find.text('Show'), findsNothing);
            final shape =
                tester.widget<Container>(card).decoration! as ShapeDecoration;
            expect(
              shape.shadows?.isNotEmpty ?? false,
              brightness == Brightness.light,
            );
            final idleBorder = shape.shape as RoundedSuperellipseBorder;
            expect(idleBorder.side.color, Colors.transparent);
            await tester.tap(find.bySemanticsLabel('Password'));
            await tester.pump();
            if (const String.fromEnvironment('VAULT_CAPTURE_DIRECTORY')
                .isNotEmpty) {
              await captureDesignSurface(
                tester,
                boundaryKey: boundary,
                scenario: '${platform.name}-password-card-focused',
                viewport: (
                  name: '393-${brightness.name}',
                  size: const Size(393, 852),
                  textScale: 1,
                  brightness: brightness,
                ),
                primaryControls: ['Password', 'Show password'],
                focusEvidence:
                    'Empty password purpose activated; no input sent.',
                evidence: const {
                  'surface': 'isolated host widget, not a native screen',
                },
              );
            }
            await tester.tap(find.bySemanticsLabel('Show password'));
            await tester.pump();
            expect(find.byIcon(VaultIcons.eyeOff), findsOneWidget);
            expect(tester.getRect(card), bounds);
            expect(tester.testTextInput.setClientArgs!['obscureText'], isTrue);
            await tester.pumpWidget(const SizedBox.shrink());
          } finally {
            semantics.dispose();
          }
        },
      );
    }
  }

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final retirement in [
      'inactive',
      'disabled',
      'submitted',
      'routeExit',
    ]) {
      testWidgets(
        '${platform.name} reveal survives blur but retires on $retirement',
        (tester) async {
          debugDefaultTargetPlatformOverride = platform;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          final input = VaultPasswordController();
          final focus = FocusNode();
          final semantics = tester.ensureSemantics();
          var enabled = true;
          var visible = true;
          late StateSetter update;
          try {
            await tester.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(Brightness.light, platform: platform),
                home: Scaffold(
                  body: StatefulBuilder(
                    builder: (_, setState) {
                      update = setState;
                      return visible
                          ? VaultSecretTextField(
                              label: 'Password',
                              controller: input,
                              focusNode: focus,
                              enabled: enabled,
                            )
                          : const SizedBox.shrink();
                    },
                  ),
                ),
              ),
            );
            await tester.tap(find.bySemanticsLabel('Password'));
            await tester.pump();
            tester.testTextInput.enterText('PublicFixture1!');
            await tester.pump();
            await tester.tap(find.bySemanticsLabel('Show password'));
            await tester.pump();
            focus.unfocus();
            await tester.pump();
            expect(find.bySemanticsLabel('Hide password'), findsOneWidget);
            expect(find.text('PublicFixture1!'), findsOneWidget);
            expect(tester.testTextInput.hasAnyClients, isFalse);
            expect(input.length, 15);
            expect(
              tester
                  .getSemantics(find.bySemanticsLabel('Password'))
                  .getSemanticsData()
                  .value,
              isEmpty,
            );
            focus.requestFocus();
            await tester.pump();
            expect(find.bySemanticsLabel('Hide password'), findsOneWidget);
            expect(tester.testTextInput.setClientArgs!['obscureText'], isTrue);
            switch (retirement) {
              case 'inactive':
                tester.binding.handleAppLifecycleStateChanged(
                  AppLifecycleState.inactive,
                );
              case 'disabled':
                update(() => enabled = false);
              case 'submitted':
                final bytes = input.takeBytes();
                bytes.fillRange(0, bytes.length, 0);
              case 'routeExit':
                update(() => visible = false);
            }
            await tester.pump();
            expect(input.length, 0);
            expect(find.text('PublicFixture1!'), findsNothing);
            expect(find.bySemanticsLabel('Hide password'), findsNothing);
            expect(tester.testTextInput.hasAnyClients, isFalse);
            await tester.pumpWidget(const SizedBox.shrink());
          } finally {
            semantics.dispose();
            focus.dispose();
            input.dispose();
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.resumed,
            );
          }
        },
      );
    }
  }

  testWidgets('short confirmation copy keeps its value-free public purpose', (
    tester,
  ) async {
    final input = VaultPasswordController();
    final semantics = tester.ensureSemantics();
    try {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: VaultSecretTextField(
              label: 'Enter it again',
              semanticLabel: 'Confirm password',
              controller: input,
              enabled: true,
            ),
          ),
        ),
      );
      expect(find.text('Enter it again'), findsOneWidget);
      expect(find.text('Confirm password'), findsNothing);
      final purpose = find.bySemanticsLabel('Confirm password');
      await tester.tap(purpose);
      await tester.pump();
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(text: 'PublicFixture1!'),
      );
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('Show confirm password'));
      await tester.pump();
      expect(find.bySemanticsLabel('Hide confirm password'), findsOneWidget);
      final data = tester.getSemantics(purpose).getSemanticsData();
      expect(data.label, 'Confirm password');
      expect(data.value, isEmpty);
      expect(data.hint, isEmpty);
      expect(tester.testTextInput.setClientArgs!['obscureText'], isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    } finally {
      semantics.dispose();
      input.dispose();
    }
  });
}
