import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_privacy_host.dart';
import 'package:vizor_vault/app/privacy_cover_controller.dart';
import 'package:vizor_vault/core/design/motion/credential_page_motion.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_entry_public_screen.dart';
import 'package:vizor_vault/features/wallet/state/credential_form_state.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_form.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_presenter.dart';

import 'support/credential_operation_actor.dart';

const _operation =
    'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late CredentialOperationActor native;
  late CredentialRouteController credentials;
  late PrivacyCoverController privacy;
  late int removals;

  Future<void> mount(WidgetTester tester, {Future<void>? markReady}) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    native = CredentialOperationActor();
    credentials = CredentialRouteController(
      native,
      contextFor: CredentialContext.new,
    );
    removals = 0;
    privacy = PrivacyCoverController(
      native,
      clearInput: credentials.clearForPrivacy,
      released: () {
        removals++;
        credentials.restoreAfterPrivacy();
      },
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      privacy.dispose();
      credentials.dispose();
      await native.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        builder: (_, child) => AppPrivacyHost(
          privacy: privacy,
          lockFailure: false,
          coverMarkReady: markReady,
          child: CredentialRoutePresenter(
            credentials: credentials,
            child: child!,
          ),
        ),
        home: const Scaffold(body: SizedBox.expand()),
      ),
    );
    await tester.pump();
  }

  void requestPin() => unawaited(
    credentials
        .run(
          _operation,
          CredentialFlow.unlock,
          () async => native.need(_operation),
        )
        .then((_) {}, onError: (_) {}),
  );

  double entrance(WidgetTester tester) => tester
      .widget<CredentialPagePose>(
        find.ancestor(
          of: find.byType(CredentialRouteForm),
          matching: find.byType(CredentialPagePose),
        ),
      )
      .opacity
      .value;

  testWidgets(
    'only a decoded waiting mark reports its canvas at acknowledgement',
    (tester) async {
      await tester.runAsync(WalletEntryPublicScreen.prepareMark);
      await mount(tester);
      native.onReady = (_) async => const PrivacyUnsafe();
      native.covers.add(const PrivacyCover(1, 1, PrivacyState.locked));
      await tester.pumpAndSettle();
      expect(native.waitingMarkCanvases, [0xfff7f7f7]);
      for (final failure in [true, false]) {
        native.covers.add(const PrivacyCover(2, 1, PrivacyState.locked));
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: AppPrivacyHost(
              privacy: privacy,
              lockFailure: failure,
              preparingExplicitLock: !failure,
              child: const SizedBox(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(native.waitingMarkCanvases.last, isNull);
      }
    },
  );

  testWidgets('the cover stays until its mark can be painted', (tester) async {
    final mark = Completer<void>();
    await mount(tester, markReady: mark.future);
    native.covers.add(const PrivacyCover(1, 1, PrivacyState.locked));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(native.readyCalls, isEmpty);
    expect(privacy.covered, isTrue);
    mark.complete();
    await tester.pumpAndSettle();
    expect(native.readyCalls, hasLength(1));
    expect(privacy.covered, isFalse);
  });

  testWidgets(
    'a PIN page hidden by the first cover returns without an entrance',
    (tester) async {
      await mount(tester);
      // The request wins the race against the first cover state.
      requestPin();
      await tester.pump();
      await tester.pump();
      expect(credentials.frame, isNotNull);
      native.covers.add(const PrivacyCover(1, 1, PrivacyState.locked));
      expect(credentials.frame, isNull);
      for (var i = 0; i < 6 && privacy.covered; i++) {
        await tester.pump();
      }
      expect(privacy.covered, isFalse);
      await tester.pump();
      expect(find.byType(CredentialRouteForm), findsOneWidget);
      expect(entrance(tester), 1);
    },
  );

  testWidgets('a new PIN request still enters with its own motion', (
    tester,
  ) async {
    await mount(tester);
    native.covers.add(const PrivacyCover(1, 1, PrivacyState.locked));
    await tester.pumpAndSettle();
    expect(privacy.covered, isFalse);
    requestPin();
    await tester.pump();
    await tester.pump();
    expect(entrance(tester), lessThan(1));
    await tester.pumpAndSettle();
    expect(entrance(tester), 1);
  });

  testWidgets('a launch and a return each remove the cover once', (
    tester,
  ) async {
    await mount(tester);
    // Native installs twice per opening: on activation and on attach.
    native.covers
      ..add(const PrivacyCover(1, 1, PrivacyState.locked))
      ..add(const PrivacyCover(2, 1, PrivacyState.locked));
    requestPin();
    await tester.pumpAndSettle();
    expect(removals, 1);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      credentials.setForeground(state == AppLifecycleState.resumed);
      privacy.setForeground(state == AppLifecycleState.resumed);
    }
    native.covers
      ..add(const PrivacyCover(3, 1, PrivacyState.locked))
      ..add(const PrivacyCover(4, 1, PrivacyState.locked));
    await tester.pumpAndSettle();
    expect(removals, 2);
    expect(privacy.covered, isFalse);
    expect(find.byType(CredentialRouteForm), findsOneWidget);
  });
}
