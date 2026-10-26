import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/main.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/product_shell.dart';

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
      final signer = VaultController(CustodyObservationNative());
      addTearDown(signer.dispose);
      await tester.pumpWidget(
        VaultApp(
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
      await tester.scrollUntilVisible(find.text('Ready to sign'), 100);
      expect(find.text('Ready to sign'), findsOneWidget);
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
      expect(find.text('Account'), findsOneWidget);
      expect(find.text('Security'), findsNothing);
      await tester.scrollUntilVisible(find.text('View recovery words'), 140);
      expect(find.text('Recovery backup'), findsNothing);
      await tester.scrollUntilVisible(
        find.text('Protected by').hitTestable(),
        -140,
      );
      await tester.tap(find.text('Protected by').hitTestable());
      await tester.pumpAndSettle();
      expect(find.text('Protection details'), findsOneWidget);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('Version'), 140);
      expect(find.text('About'), findsNothing);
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
