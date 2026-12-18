import 'package:vizor_vault/core/design/widgets/vault_identity.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/features/connectivity/widgets/home_connection_warning.dart';
import 'package:vizor_vault/features/signing/review/payment_collection_review.dart';
import 'package:vizor_vault/features/signing/review/signing_intent_review.dart';
import 'package:vizor_vault/features/signing/review/special_request_review.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';

import 'support/connection_state_fake.dart';
import 'support/design_capture.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/signing_round_display_fixtures.dart';

void main() {
  setUpAll(loadCaptureFonts);
  for (final kind in ['payment', 'collection', 'vote', 'shielding']) {
    for (final scale in [1.0, 2.0]) {
      testWidgets(
        '$kind review puts connection status below amount at $scale',
        (tester) async {
          configureCaptureViewport(tester, (
            name: 'mini-light',
            size: const Size(375, 812),
            textScale: scale,
            brightness: Brightness.light,
          ), safeArea: true);
          final service = RecordingSharedSpendService(canonicalRound: true);
          addTearDown(service.dispose);
          final source = switch (kind) {
            'collection' => repeatIndependentRoundMembers(
              service.defaultRoundReview('ab' * 32),
              count: 2,
            ),
            'vote' => service.votingRoundReview('ab' * 32),
            'shielding' => shieldingRoundForDisplay(
              service.defaultRoundReview('ab' * 32),
            ),
            _ => service.defaultRoundReview('ab' * 32),
          };
          final round = NativeSigningRoundReview.fromNative(
            source,
            expectedBinding: source['review_binding'] as String,
          );
          final radios = ConnectionFake()
            ..result = const ConnectionObservation(
              support: ConnectionSupport.observed,
              airplaneMode: ConnectionSetting.off,
              wifi: ConnectionSetting.on,
              bluetooth: ConnectionSetting.off,
              locationServices: ConnectionSetting.off,
              usbDebugging: UsbDebuggingSetting.unknown,
            );
          final connections = ConnectionStateController(radios)
            ..onLifecycle(AppLifecycleState.resumed);
          addTearDown(connections.dispose);
          await connections.refresh();
          final warning = HomeConnectionWarningStrip(connections: connections);
          final Widget review = switch (kind) {
            'collection' => PaymentCollectionReview(
              round: round,
              kind: CollectionReviewKind.transactions,
              openPage: (_) {},
              openDetails: () {},
              connectionWarning: warning,
            ),
            'vote' || 'shielding' => SpecialRequestReview(
              kind: SpecialRequestKind.fromRound(round)!,
              round: round,
              walletName: 'Public vault',
              openDetails: () {},
              connectionWarning: warning,
            ),
            _ => VaultIdentityScope(
              name: 'Vault 1',
              shortId: null,
              child: SigningIntentReview(
                amountZat: round.presentation.headlineZat,
                action: ScreenCopy.youSend,
                accountName: AccountDisplayName.defaultAccount0,
                roundReview: round,
                detailsContent: const Text('Public details'),
                onOpenDetails: (_) {},
                connectionWarning: warning,
              ),
            ),
          };
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light),
              home: Scaffold(body: SingleChildScrollView(child: review)),
            ),
          );
          await tester.pumpAndSettle();
          final note = find.text(ScreenCopy.connectedToNetwork);
          final amount = find.byKey(const ValueKey('review-action-amount'));
          if (kind == 'shielding') {
            expect(
              find.textContaining(ScreenCopy.transparentAmounts),
              findsOneWidget,
            );
          }
          expect(note, findsOneWidget);
          expect(amount, findsOneWidget);
          expect(
            tester.getRect(note).top,
            greaterThan(tester.getRect(amount).bottom),
          );
          expect(find.textContaining('before signing'), findsNothing);
          radios.result = quietConnections;
          await connections.refresh();
          await tester.pumpAndSettle();
          expect(note, findsNothing);
          expect(amount, findsOneWidget);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }
}
