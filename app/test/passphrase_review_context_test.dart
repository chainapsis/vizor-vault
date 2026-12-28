import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';

import 'support/design_capture.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/product_review_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  for (final view in captureViewports) {
    for (final voting in [false, true]) {
      testWidgets(
        'local context on ${voting ? 'voting' : 'payment'} ${view.name}',
        (tester) async {
          configureCaptureViewport(tester, view, safeArea: true);
          final service = RecordingSharedSpendService(canonicalRound: true);
          addTearDown(service.dispose);
          final source = voting
              ? service.votingRoundReview('ab' * 32)
              : productSpendRound('migration-orchard');
          for (final hidden in [false, true]) {
            final alias = AccountDisplayName.fromLocalInput(
              hidden ? 'Daily spending' : 'Hidden vault',
            );
            final name = hidden ? 'Calm Owl' : alias.customLabel!;
            await pumpProductReview(
              tester,
              source,
              brightness: view.brightness,
              vaultName: name,
              walletName: 'Wrong fallback',
              accountName: alias,
              isPassphraseWallet: hidden,
            );
            expect(find.text(name), findsOneWidget);
            expect(find.text('Wrong fallback'), findsNothing);
            if (hidden) {
              expect(
                find.textContaining('Daily spending', findRichText: true),
                findsNothing,
              );
            }
            expect(tester.takeException(), isNull);
          }
        },
      );
    }
  }
}
