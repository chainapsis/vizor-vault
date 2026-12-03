import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/biometric_confirmation.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_sheet.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/features/settings/screens/biometric_confirmation_sheet.dart';

import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

const _id = '1111111111111111111111111111111111111111111111111111111111111111';

BiometricConfirmation _confirmation({
  bool enable = true,
  String name = 'Face ID',
}) => BiometricConfirmation(id: _id, enable: enable, biometricName: name);

Future<void> _host(
  WidgetTester tester,
  VoidCallback Function(BuildContext) open, {
  double scale = 1,
  Brightness brightness = Brightness.light,
}) async {
  configureCaptureViewport(tester, (
    name: '320-test',
    size: const Size(320, 740),
    textScale: scale,
    brightness: brightness,
  ), safeArea: true);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(brightness),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: open(context),
            child: const Text('Unlock method'),
          ),
        ),
      ),
    ),
  );
}

void main() {
  setUpAll(loadCaptureFonts);
  test('native confirmation accepts only the closed public payload', () {
    final valid = <String, Object?>{
      'version': 1,
      'id': _id,
      'enable': true,
      'biometricName': 'Touch ID',
    };
    final parsed = BiometricConfirmation.parse(valid)!;
    expect(parsed.enable, isTrue);
    expect(parsed.biometricName, 'Touch ID');
    parsed.dispose();
    for (final invalid in <Object?>[
      null,
      {},
      {...valid, 'version': true},
      {...valid, 'version': 1.0},
      {...valid, 'version': 2},
      {...valid, 'id': 'other'},
      {...valid, 'enable': 1},
      {...valid, 'enable': 'true'},
      {...valid, 'biometricName': 'untrusted text'},
      {...valid, 'authorization': _id},
    ]) {
      expect(BiometricConfirmation.parse(invalid), isNull);
    }
  });
  for (final brightness in Brightness.values) {
    for (final enable in [true, false]) {
      for (final scale in [1.0, 2.0]) {
        testWidgets(
          '$brightness enable=$enable scale=$scale keeps native choice and reachable actions',
          (tester) async {
            final request = _confirmation(
              enable: enable,
              name: enable ? 'Touch ID' : 'Face ID',
            );
            Future<bool>? result;
            await _host(
              tester,
              (context) => () {
                result = showBiometricConfirmation(context, request);
              },
              scale: scale,
              brightness: brightness,
            );
            await tester.tap(find.text('Unlock method'));
            await tester.pumpAndSettle();
            expect(find.text(request.title), findsOneWidget);
            expect(find.text(request.detail), findsOneWidget);
            final action = find.text(request.action);
            await tester.ensureVisible(action);
            await tester.pumpAndSettle();
            expect(action.hitTestable(), findsOneWidget);
            await tester.tap(action);
            await tester.pumpAndSettle();
            expect(await result, isTrue);
            expect(find.text('Unlock method'), findsOneWidget);
            request.invalidate();
            request.dispose();
          },
        );
      }
    }
  }
  for (final dismissal in ['cancel', 'close', 'back', 'barrier', 'drag']) {
    testWidgets('$dismissal answers only cancellation', (tester) async {
      final request = _confirmation();
      Future<bool>? result;
      await _host(
        tester,
        (context) => () {
          result = showBiometricConfirmation(context, request);
        },
      );
      await tester.tap(find.text('Unlock method'));
      await tester.pumpAndSettle();
      switch (dismissal) {
        case 'cancel':
          await tester.tap(find.text('Cancel'));
        case 'close':
          final close = vaultControl(VaultSemanticIds.actionClose);
          final icon = find.descendant(
            of: close,
            matching: find.byType(IconButton),
          );
          expect(tester.widget<IconButton>(icon).tooltip, 'Cancel');
          await tester.tap(close);
        case 'back':
          await tester.binding.handlePopRoute();
        case 'barrier':
          await tester.tapAt(const Offset(8, 60));
        case 'drag':
          final top = tester.getTopLeft(find.byType(VaultFloatingSheet));
          await tester.dragFrom(
            top + const Offset(140, 12),
            const Offset(0, 500),
          );
      }
      await tester.pumpAndSettle();
      expect(await result, isFalse);
      expect(find.text(request.title), findsNothing);
      request.invalidate();
      request.dispose();
    });
  }
  testWidgets(
    'obsolete confirmation removes its own route and preserves a newer sheet',
    (tester) async {
      final old = _confirmation();
      final current = _confirmation(enable: false, name: 'Touch ID');
      late BuildContext host;
      Future<bool>? first;
      await _host(tester, (context) {
        host = context;
        return () {
          first = showBiometricConfirmation(context, old);
        };
      });
      await tester.tap(find.text('Unlock method'));
      await tester.pumpAndSettle();
      final second = showBiometricConfirmation(host, current);
      await tester.pumpAndSettle();
      old.invalidate();
      await tester.pumpAndSettle();
      expect(await first, isFalse);
      expect(find.text(current.title), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(await second, isFalse);
      old.dispose();
      current.invalidate();
      current.dispose();
    },
  );
  testWidgets('an already retired confirmation opens no sheet', (tester) async {
    final request = _confirmation()..invalidate();
    Future<bool>? result;
    await _host(
      tester,
      (context) => () {
        result = showBiometricConfirmation(context, request);
      },
    );
    await tester.tap(find.text('Unlock method'));
    await tester.pumpAndSettle();
    expect(await result, isFalse);
    expect(find.byType(VaultSheetContents), findsNothing);
    request.dispose();
  });
}
