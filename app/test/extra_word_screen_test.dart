import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_privacy_host.dart';
import 'package:vizor_vault/app/privacy_cover_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/design/widgets/retired_secret_field.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/features/wallet/native/extra_word_contract.dart';
import 'package:vizor_vault/features/wallet/screens/extra_word_screen.dart';
import 'package:vizor_vault/features/wallet/state/extra_word_route_controller.dart';

import 'support/credential_operation_actor.dart';

class _Client implements ExtraWordInputClient {
  int begins = 0, submits = 0;
  final terminal = Completer<bool>();
  @override
  Future<ExtraWordInput> begin(String id) async {
    ++begins;
    return ExtraWordInput(
      CredentialToken.parse(Uint8List.fromList(List.filled(32, 1)))!,
      ExtraWordFeedback.none,
    );
  }

  @override
  Future<ExtraWordInput?> submit(
    String id,
    CredentialToken token,
    ExtraWordPayload payload,
  ) async {
    ++submits;
    final bytes = token.take();
    bytes.fillRange(0, bytes.length, 0);
    payload.encodeOnce((first, second) => ByteData(1));
    return null;
  }

  @override
  Future<bool> awaitOpened(String id) => terminal.future;
  @override
  Future<void> cancelInput(String id) async {}
}

void main() {
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        '$platform $brightness waits for global privacy then retains value-free checking',
        (tester) async {
          final semantics = tester.ensureSemantics();
          final native = CredentialOperationActor();
          final route = ExtraWordRouteController();
          final client = _Client();
          final privacy = PrivacyCoverController(
            native,
            clearInput: route.clearForPrivacy,
          );
          const tuple = PrivacyCover(1, 1, PrivacyState.open);
          native.covers.add(tuple);
          final opened = route.run('public-operation', client);
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(brightness).copyWith(platform: platform),
              home: AppPrivacyScope(
                privacy: privacy,
                child: ExtraWordScreen(controller: route),
              ),
            ),
          );
          expect(client.begins, 0);
          expect(find.byType(VaultSecretTextField), findsNothing);
          expect(find.byType(VaultRetiredSecretField), findsNWidgets(2));
          await privacy.acknowledgeFrame(tuple);
          await tester.pump();
          await tester.pump();
          expect(client.begins, 1);
          expect(find.byType(VaultSecretTextField), findsNWidgets(2));
          await tester.tap(find.bySemanticsLabel('Extra word'));
          tester.testTextInput.enterText('Public fixture');
          await tester.pump();
          await tester.tap(find.bySemanticsLabel('Confirm extra word'));
          tester.testTextInput.enterText('Public fixture');
          await tester.pump();
          expect(find.bySemanticsLabel('Public fixture'), findsNothing);
          await tester.tap(
            find.byWidgetPredicate(
              (widget) => widget is VaultButton && widget.label == 'Open',
            ),
          );
          await tester.pump();
          expect(client.submits, 1);
          expect(find.byType(VaultSecretTextField), findsNothing);
          expect(find.byType(VaultRetiredSecretField), findsNWidgets(2));
          expect(tester.testTextInput.hasAnyClients, isFalse);
          client.terminal.complete(true);
          await tester.pump();
          expect(await opened, isTrue);
          expect(find.byType(VaultRetiredSecretField), findsNWidgets(2));
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
          route.release();
          route.dispose();
          privacy.dispose();
          await native.dispose();
          semantics.dispose();
        },
      );
    }
  }
}
