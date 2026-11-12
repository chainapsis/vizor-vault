import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/presentation_preferences_service.dart';
import 'package:vault/data/wallet_selection_session.dart';
import 'package:vault/ui/account_name_editor.dart';

void main() {
  testWidgets(
    'failed first name read cannot open an editor with no selected session',
    (tester) async {
      expect(WalletSelectionSession.latest, isNull);
      const channel = MethodChannel('com.chainapsis.seal/native');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => throw PlatformException(code: 'vault_inactive'),
      );
      final names = AccountDisplayNameController(
        PlatformAccountDisplayNameStore(),
      );
      addTearDown(names.dispose);
      await expectLater(names.load(), throwsA(anything));
      expect(names.canBeginEdit, isFalse);
      bool? opened;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                opened = await showAccountNameEditorSheet(
                  context,
                  controller: names,
                );
              },
              child: const Text('Edit name'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Edit name'));
      await tester.pumpAndSettle();
      expect(opened, isFalse);
      expect(find.byType(AccountNameEditor), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
