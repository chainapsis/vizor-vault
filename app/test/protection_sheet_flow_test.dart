import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/core/design/widgets/vault_sheet.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'support/account_name_fakes.dart' show EditorStore;
import 'support/connection_state_fake.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/visual_capture_helpers.dart' show loadCaptureFonts;
import 'support/vault_semantic_finders.dart';

const _observed = <String, dynamic>{
  'platform': 'android',
  'status': 'available',
  'physicalValidation': false,
  'details': ['Public runtime observation.'],
  'profiles': [
    {
      'id': 'android-strongbox',
      'status': 'available',
      'securityLevel': 'strongbox',
      'reason': 'Public measured StrongBox reason.',
    },
  ],
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  late CustodyObservationNative native;
  late VaultController signer;
  late AppController app;
  late ConnectionStateController connection;
  setUp(() async {
    native = CustodyObservationNative()..onProbe = () async => _observed;
    signer = VaultController(native);
    app = AppController(
      signer,
      vaultService: MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      ),
      networkService: RemovalNetworkService(),
      passphraseService: PassphraseFake(),
      accountDisplayNameStore: EditorStore(),
    );
    connection = ConnectionStateController(ConnectionFake())
      ..onLifecycle(AppLifecycleState.resumed);
    await app.refreshInventory();
    app.selectSection(AppSection.settings);
  });
  tearDown(() {
    app.dispose();
    signer.dispose();
    connection.dispose();
  });

  Future<void> open(
    WidgetTester tester, {
    double scale = 1,
    Size? size,
    bool reduced = false,
    Brightness brightness = Brightness.light,
  }) async {
    tester.view.physicalSize =
        size ?? (scale == 1 ? const Size(390, 844) : const Size(320, 568));
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(brightness),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
          child: child!,
        ),
        home: ProductShell(controller: app, connectionState: connection),
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final brightness in Brightness.values) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('OS-auth protection row is held $brightness $scale', (
        tester,
      ) async {
        await open(tester, brightness: brightness, scale: scale);
        final status = vaultControl(VaultSemanticIds.settingsProtection);
        expect(status, findsOneWidget);
        expect(
          find.descendant(of: status, matching: find.text('Offline check')),
          findsOneWidget,
        );
        await tester.ensureVisible(status);
        await tester.tap(status);
        await tester.pumpAndSettle();
        expect(find.text('Vizor Vault checks'), findsOneWidget);
        expect(find.text('Protected by'), findsNothing);
        expect(find.text('Passcode and device passcode'), findsNothing);
        expect(
          find.textContaining('Every protected action uses'),
          findsNothing,
        );
        expect(find.byType(VaultFloatingSheet), findsNothing);
        expect(native.probeCalls, 0);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
