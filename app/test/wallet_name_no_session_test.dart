import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';
import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';
import 'package:vizor_vault/features/wallet/screens/account_name_editor.dart';
import 'package:vizor_vault/features/wallet/state/account_avatar_controller.dart';
import 'package:vizor_vault/features/wallet/screens/account_avatar_picker.dart';

void main() {
  testWidgets(
    'failed first name read cannot open an editor with no selected session',
    (tester) async {
      expect(WalletSelectionController.latest, isNull);
      const channel = MethodChannel('com.keplr.vizor.vault/native');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => throw PlatformException(code: 'vault_inactive'),
      );
      final names = AccountDisplayNameController(
        PlatformAccountDisplayNameClient(),
      );
      final avatars = AccountAvatarController(
        PlatformAccountAvatarClient(),
        canUse: () => true,
      );
      addTearDown(avatars.dispose);
      addTearDown(names.dispose);
      await expectLater(names.load(), throwsA(anything));
      expect(names.canBeginEdit, isFalse);
      await avatars.load();
      expect(avatars.canBeginEdit, isFalse);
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
                expect(
                  await showAccountAvatarSheet(context, controller: avatars),
                  isFalse,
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
