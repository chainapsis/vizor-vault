import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/recovery_service.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/main.dart';
import 'package:seal/ui/seal_controller.dart';
import 'package:seal/ui/product_shell.dart';

import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );
  testWidgets(
    'Home has no bottom tabs and Settings contains wallet protection',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final signer = SealController(CustodyObservationNative());
      addTearDown(signer.dispose);
      await tester.pumpWidget(
        SealApp(
          passphraseService: PassphraseFake(),
          controller: signer,
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: RecoveryProfile.androidStrongBox.wireId,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.byType(BottomNavigationBar), findsNothing);
      expect(find.text('Sign a payment'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Connect a wallet app').hitTestable(),
        200,
      );
      await tester.scrollUntilVisible(find.text('Scan request'), 100);
      expect(find.text('Scan request'), findsOneWidget);
      final homeOffset = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position
          .pixels;
      expect(find.byTooltip('Settings').hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      expect(find.byType(SettingsScreen), findsOneWidget);
      expect(find.text('This wallet'), findsOneWidget);
      await Scrollable.ensureVisible(
        tester.element(find.text('Security')),
        alignment: .5,
      );
      await tester.pumpAndSettle();
      expect(find.text('Security').hitTestable(), findsOneWidget);
      await tester.tap(find.text('Security').hitTestable());
      await tester.pumpAndSettle();
      expect(find.byType(SecurityScreen), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Keep this phone offline'),
        140,
      );
      expect(find.text('Keep this phone offline'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Recovery backup'), 140);
      expect(find.text('Recovery backup'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(SettingsScreen), findsOneWidget);
      await tester.scrollUntilVisible(find.text('App information'), 140);
      expect(find.text('App information'), findsOneWidget);
      expect(find.text('Recovery backup'), findsNothing);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.byTooltip('Settings').hitTestable(), findsOneWidget);
      expect(
        tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position
            .pixels,
        closeTo(homeOffset, 1),
      );
      expect(find.byType(NavigationBar), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
