import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_privacy_host.dart';
import 'package:vizor_vault/app/privacy_cover_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/motion/credential_page_motion.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/wallet/screens/pending_unlock_screen.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_entry_public_screen.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_form.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_presenter.dart';
import 'package:vizor_vault/features/wallet/widgets/pin_entry_widgets.dart';

import 'support/credential_operation_actor.dart';

void main() {
  testWidgets(
    'foreground PIN preparation hides underlying controls before native protection',
    (tester) async {
      final native = CredentialOperationActor();
      final privacy = PrivacyCoverController(native, clearInput: () {});
      const tuple = PrivacyCover(3, 2, PrivacyState.open);
      native.covers.add(tuple);
      await privacy.acknowledgeFrame(tuple);
      expect(privacy.covered, isFalse);
      final semantics = tester.ensureSemantics();
      var taps = 0, painted = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: AppPrivacyHost(
            privacy: privacy,
            lockFailure: false,
            preparingExplicitLock: true,
            onExplicitLockPresented: () => painted++,
            child: TextButton(
              onPressed: () => taps++,
              child: const Text('Private action'),
            ),
          ),
        ),
      );
      expect(find.bySemanticsLabel('Private action'), findsNothing);
      expect(painted, 0);
      await tester.pump();
      expect(painted, 1);
      await tester.tapAt(tester.getCenter(find.text('Private action')));
      expect(taps, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      semantics.dispose();
      privacy.dispose();
      await native.dispose();
    },
  );
  testWidgets(
    'hinged Lock keeps one inert pane through the presenter handoff',
    (tester) async {
      const size = Size(864, 800);
      const hinge = Rect.fromLTWH(420, 0, 24, 800);
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1
        ..displayFeatures = const [
          ui.DisplayFeature(
            bounds: hinge,
            type: ui.DisplayFeatureType.hinge,
            state: ui.DisplayFeatureState.postureHalfOpened,
          ),
        ];
      addTearDown(tester.view.resetDisplayFeatures);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final native = CredentialOperationActor();
      final credentials = CredentialRouteController(native);
      final privacy = PrivacyCoverController(
        native,
        clearInput: credentials.clearForPrivacy,
      );
      const tuple = PrivacyCover(1, 1, PrivacyState.open);
      native.covers.add(tuple);
      await privacy.acknowledgeFrame(tuple);
      final admission = Completer<CredentialStep>();
      final operation = '1'.padLeft(64, '0');
      final pending = credentials.run(
        operation,
        CredentialFlow.unlock,
        () => admission.future,
      );
      var painted = 0, taps = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ListenableBuilder(
            listenable: credentials,
            builder: (_, _) => AppPrivacyHost(
              privacy: privacy,
              lockFailure: false,
              preparingExplicitLock: !credentials.hasOpaquePresentation,
              onExplicitLockPresented: () => painted++,
              child: CredentialRoutePresenter(
                credentials: credentials,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => taps++,
                  child: const Text('Fixture action'),
                ),
              ),
            ),
          ),
        ),
      );
      final page = find.byType(PendingUnlockScreen);
      final pose = find.descendant(
        of: page,
        matching: find.byType(CredentialPagePose),
      );
      Future<void> checkCover() async {
        expect(tester.getRect(page), Offset.zero & size);
        final canvas = find
            .ancestor(of: pose, matching: find.byType(ColoredBox))
            .first;
        expect(tester.getRect(canvas), Offset.zero & size);
        expect(tester.widget<ColoredBox>(canvas).color.a, 1);
        expect(find.bySemanticsLabel('Fixture action'), findsNothing);
        expect(find.bySemanticsLabel('1'), findsNothing);
        expect(find.byType(EditableText), findsNothing);
        expect(find.byType(CredentialRouteForm), findsNothing);
        final dots = find.byType(VaultPinDots);
        final keys = find.byType(VaultPinKeypad);
        expect(tester.widget<VaultPinDots>(dots).length, 0);
        expect(tester.widget<VaultPinKeypad>(keys).enabled, isFalse);
        for (final part in [
          find.text('Vizor Vault'),
          dots,
          keys,
          find.text('Use a password'),
        ]) {
          expect(tester.getRect(part).right, lessThanOrEqualTo(hinge.left));
        }
        await tester.tapAt(tester.getCenter(keys));
        await tester.tapAt(const Offset(654, 400));
        expect(taps, 0);
        expect(native.issued, 0);
        expect(native.submissions, isEmpty);
        expect(painted, 1);
      }

      expect(painted, 0);
      await tester.pump(const Duration(milliseconds: 64));
      final clock = tester.widget<CredentialPagePose>(pose).opacity;
      expect(clock.value, inExclusiveRange(.2, 1.0));
      await checkCover();
      credentials.setForeground(false);
      await tester.pump();
      expect(
        find.ancestor(
          of: page,
          matching: find.byType(CredentialRoutePresenter),
        ),
        findsOneWidget,
      );
      expect(tester.widget<CredentialPagePose>(pose).opacity, same(clock));
      await tester.pump(CredentialPageMotion.duration);
      expect(clock.value, 1);
      await checkCover();
      await tester.pumpWidget(const SizedBox.shrink());
      admission.complete(CredentialDone(operation, native.terminal));
      await pending;
      credentials.dispose();
      privacy.dispose();
      await native.dispose();
    },
  );

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        'inert preparation matches admitted PIN at $platform $brightness',
        (tester) async {
          tester.view.physicalSize = const Size(390, 844);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final native = CredentialOperationActor();
          final credentials = CredentialRouteController(native);
          final privacy = PrivacyCoverController(
            native,
            clearInput: credentials.clearForPrivacy,
          );
          const tuple = PrivacyCover(1, 1, PrivacyState.open);
          native.covers.add(tuple);
          await privacy.acknowledgeFrame(tuple);
          final admission = Completer<CredentialStep>();
          final operation = '1'.padLeft(64, '0');
          final pending = credentials.run(
            operation,
            CredentialFlow.unlock,
            () => admission.future,
          );
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(brightness).copyWith(platform: platform),
              home: ListenableBuilder(
                listenable: credentials,
                builder: (_, _) => AppPrivacyHost(
                  privacy: privacy,
                  lockFailure: false,
                  preparingExplicitLock: !credentials.hasOpaquePresentation,
                  child: CredentialRoutePresenter(
                    credentials: credentials,
                    child: const Scaffold(),
                  ),
                ),
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 64));
          final enteringOpacity = tester
              .widget<CredentialPagePose>(find.byType(CredentialPagePose).first)
              .opacity
              .value;
          expect(enteringOpacity, inExclusiveRange(.2, 1.0));
          final dots = tester.getRect(find.byType(VaultPinDots));
          final keypad = tester.getRect(find.byType(VaultPinKeypad));
          expect(find.byType(CredentialRouteForm), findsNothing);
          expect(find.byType(EditableText), findsNothing);
          expect(
            tester.widget<VaultPinKeypad>(find.byType(VaultPinKeypad)).enabled,
            isFalse,
          );
          expect(native.issued, 0);
          admission.complete(native.need(operation));
          await tester.pump();
          expect(find.byType(CredentialRouteForm), findsOneWidget);
          expect(
            tester
                .widget<CredentialPagePose>(
                  find.byType(CredentialPagePose).first,
                )
                .opacity
                .value,
            enteringOpacity,
            reason: 'Native admission continues the public Lock clock instead of restarting it.',
          );
          expect(tester.getRect(find.byType(VaultPinDots).last), dots);
          expect(tester.getRect(find.byType(VaultPinKeypad).last), keypad);
          expect(
            tester
                .widget<VaultPinKeypad>(find.byType(VaultPinKeypad).last)
                .enabled,
            isTrue,
          );
          await credentials.revoke(operation);
          await pending;
          await tester.pumpWidget(const SizedBox.shrink());
          credentials.dispose();
          privacy.dispose();
          await native.dispose();
        },
      );
    }
  }

  testWidgets('inert opaque cover keeps ACK and gives failure priority', (
    tester,
  ) async {
    final native = CredentialOperationActor()
      ..onReady = (_) async => const PrivacyUnsafe();
    final privacy = PrivacyCoverController(native, clearInput: () {});
    final semantics = tester.ensureSemantics();
    const cover = PrivacyCover(1, 1, PrivacyState.lockUnconfirmed);
    native.covers.add(cover);
    Future<void> paint({bool failure = false, bool preparing = true}) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: AppPrivacyHost(
            privacy: privacy,
            lockFailure: failure,
            preparingExplicitLock: preparing,
            child: const Scaffold(body: Text('Private wallet')),
          ),
        ),
      );
      for (var i = 0; i < 4; i++) {
        await tester.pump();
      }
    }

    await paint();
    expect(privacy.covered, isTrue);
    expect(native.readyCalls, [cover]);
    expect(find.byType(PendingUnlockScreen), findsOneWidget);
    expect(find.bySemanticsLabel('Private wallet'), findsNothing);
    expect(find.bySemanticsLabel('1'), findsNothing);
    await paint(failure: true);
    expect(find.byType(PendingUnlockScreen), findsNothing);
    expect(
      tester
          .widget<WalletEntryPublicScreen>(find.byType(WalletEntryPublicScreen))
          .state,
      WalletEntryPublicState.lockFailure,
    );
    await paint(preparing: false);
    expect(
      tester
          .widget<WalletEntryPublicScreen>(find.byType(WalletEntryPublicScreen))
          .state,
      WalletEntryPublicState.waiting,
    );
    expect(native.readyCalls, [cover]);
    await tester.pumpWidget(const SizedBox.shrink());
    semantics.dispose();
    privacy.dispose();
    await native.dispose();
  });
}
