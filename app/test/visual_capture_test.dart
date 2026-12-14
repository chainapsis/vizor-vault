import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/widgets/action_dock.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart'
    as foundation;
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';

import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/request_fakes.dart';
import 'account_service_test.dart' show fixture;
import 'support/passphrase_fakes.dart';
import 'support/vault_semantic_finders.dart';
import 'support/account_display_native_fake.dart';

typedef _ProductRig = ({
  AppController app,
  VaultController signer,
  CustodyObservationNative native,
  RecordingAccountService accounts,
  RecordingAddressService addresses,
});

Future<_ProductRig> _productRig(String scenario) async {
  final native = CustodyObservationNative();
  final signer = VaultController(native);
  final accounts = RecordingAccountService();
  final addresses = RecordingAddressService();
  accounts.onReveal = () async => AccountDisplay.fromNative(fixture());
  final empty = const {'protection', 'create', 'restore'}.contains(scenario);
  final vault = MemoryVaultService(
    state: scenario == 'storage-fault'
        ? VaultState.inconsistent
        : empty
        ? VaultState.empty
        : VaultState.locked,
    profile: empty || scenario == 'storage-fault'
        ? null
        : RecoveryProfile.androidStrongBox.wireId,
  );
  final app = AppController(
    signer,
    passphraseService: PassphraseFake(sessions: vault.sessions),
    vaultService: vault,

    accountService: accounts,
    addressService: addresses,
    requestCameraService: RequestCamera(),
    addressCameraService: RequestCamera(),
    initialStage: scenario == 'storage-fault'
        ? AppStage.loading
        : scenario == 'protection'
        ? AppStage.protection
        : empty
        ? AppStage.welcome
        : AppStage.shell,
  );
  await app.refreshInventory();
  if (!empty && scenario != 'storage-fault') {
    await app.runCapabilityProbe();
  }
  if (empty) {
    if (scenario == 'restore') {
      await app.beginRestore();
    } else {
      await app.begin();
    }
    app.continueSetupIntroduction();
  }
  switch (scenario) {
    case 'account-consent':
      app.openAccountReveal();
    case 'account-reveal':
      app.openAccountReveal();
      app.acknowledgeAccount(true);
      await app.revealAccount();
    case 'receive-verified':
      app.openAddressCheck();
      await app.addresses.start();
      app.addresses.acceptCameraResult(
        app.addresses.operationId!,
        app.addresses.scanHandle!,
        {
          'ok': true,
          'handle': app.addresses.scanHandle!,
          'status': 'addressAccepted',
        },
      );
    case 'security':
      app.selectSection(AppSection.settings);
    case 'settings':
      app.selectSection(AppSection.settings);
    case 'removal':
      app.openRetirement();
  }
  return (
    app: app,
    signer: signer,
    native: native,
    accounts: accounts,
    addresses: addresses,
  );
}

void _disposeProductRig(_ProductRig rig) {
  rig.app.dispose();
  rig.signer.dispose();
}

Widget _captureShell(
  GlobalKey boundary,
  CaptureViewport viewport,
  Widget child,
) => RepaintBoundary(
  key: boundary,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: buildAppTheme(viewport.brightness),
    builder: (context, content) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(textScaler: TextScaler.linear(viewport.textScale)),
      child: content!,
    ),
    home: child,
  ),
);

Finder _text(String value) => find.text(value);

const _accountPublicAddressDisclosure =
    'Your wallet app can see payments, amounts and messages, and create and track public receiving addresses and refunds for this account. Signing keys stay on this phone.';

Future<void> _renderStableFrame(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _makeVisible(WidgetTester tester, String label) async {
  final finder = _text(label);
  if (find.text(label).hitTestable().evaluate().isNotEmpty) {
    return;
  }
  for (var page = 0; page < 12 && finder.evaluate().isEmpty; page++) {
    final scrollable = find.byType(Scrollable);
    if (scrollable.evaluate().isEmpty) break;
    await tester.drag(scrollable.first, Offset(0, -300));
    await _renderStableFrame(tester);
  }
  if (finder.evaluate().isEmpty) return;
  final dock = find.ancestor(
    of: finder.first,
    matching: find.byType(foundation.Dock),
  );
  if (dock.evaluate().isNotEmpty) {
    expect(finder.first.hitTestable(), findsOneWidget, reason: label);
    return;
  }
  final scrollable = find.ancestor(
    of: finder.first,
    matching: find.byType(Scrollable),
  );
  expect(
    scrollable,
    findsWidgets,
    reason: 'A hidden control must remain in flow',
  );
  await tester.ensureVisible(finder.first);
  await _renderStableFrame(tester);
}

void _expectActionPlacement(WidgetTester tester, List<String> labels) {
  for (final label in labels) {
    final finder = _text(label);
    expect(finder, findsWidgets, reason: label);
    final dock = find.ancestor(
      of: finder.first,
      matching: find.byWidgetPredicate(
        (widget) => widget is VaultActionDock || widget is foundation.Dock,
      ),
    );
    // A compact choice list can scroll inside its fixed dock. The page's
    // own scroll must never move the dock or the primary control.
    if (label == 'Show QR with Quantum storage') {
      expect(dock, findsOneWidget);
      expect(isInScrollableFlow(tester, dock), isFalse);
      final choices = find.descendant(
        of: dock,
        matching: find.byType(Scrollable),
      );
      expect(choices, findsOneWidget);
      expect(find.descendant(of: choices, matching: finder), findsOneWidget);
      expect(
        tester.getRect(choices).contains(tester.getCenter(finder)),
        isTrue,
      );
    } else {
      expect(
        isInScrollableFlow(tester, finder.first),
        dock.evaluate().isEmpty,
        reason: label,
      );
    }
    if (dock.evaluate().isNotEmpty) {
      expect(finder.first.hitTestable(), findsOneWidget, reason: label);
      expect(
        tester.getRect(finder.first).center.dy,
        greaterThan(tester.view.physicalSize.height * .7),
        reason: label,
      );
    }
  }
}

String _placement(WidgetTester tester, String label) {
  final target = _text(label).first;
  if (target.evaluate().isEmpty) return 'missing';
  if (!isInScrollableFlow(tester, target)) return 'dock';
  final dock = find.ancestor(
    of: target,
    matching: find.byType(foundation.Dock),
  );
  return dock.evaluate().isEmpty ? 'flow' : 'scrollable dock';
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  setUp(() {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('com.keplr.vizor.vault/native'),
      (call) async {
        final display = accountDisplayNativeReply(call);
        if (display != null) return display;
        if (call.method == 'beginQrPresentation' ||
            call.method == 'endQrPresentation') {
          final fields = call.arguments as Map;
          expect(fields['version'], 1);
          expect(
            fields['id'],
            isA<String>().having((id) => id.isNotEmpty, 'nonempty id', isTrue),
          );
          return {
            'version': 1,
            'id': fields['id'],
            'status': call.method == 'beginQrPresentation' ? 'active' : 'ended',
          };
        }
        throw MissingPluginException(call.method);
      },
    );
  });

  const productScenarios = {
    'protection': ['Check again'],
    'create': ['Continue'],
    'restore': ['Continue'],
    'locked-home': ['Scan request'],
    'account-consent': ['Show QR with Quantum storage'],
    'account-reveal': ['Done'],
    'receive-verified': ['Done'],
    'security': ['Auto-lock'],
    'settings': ['ABCD EF01'],
    'storage-fault': ['Review recovery steps'],
    'removal': ['Slide to remove'],
  };
  for (final viewport in captureViewports) {
    for (final entry in productScenarios.entries) {
      testWidgets('capture actual ${entry.key} at ${viewport.name}', (
        tester,
      ) async {
        final primaryControls = switch ((entry.key, viewport.textScale)) {
          ('removal', 2) => const ['Slide to remove'],
          _ => entry.value,
        };
        configureCaptureViewport(tester, viewport, safeArea: true);
        final rig = await _productRig(entry.key);
        var rigDisposed = false;
        addTearDown(() {
          if (!rigDisposed) _disposeProductRig(rig);
        });
        final boundary = GlobalKey();
        await tester.pumpWidget(
          _captureShell(boundary, viewport, ProductShell(controller: rig.app)),
        );
        await _renderStableFrame(tester);
        // ProductShell starts a bounded 900 ms padlock preload on entry.
        await tester.pump(const Duration(milliseconds: 900));
        await _renderStableFrame(tester);
        if (const {'create', 'restore'}.contains(entry.key)) {
          expect(
            rig.app.setupMode,
            entry.key == 'create' ? RecoveryMode.create : RecoveryMode.restore,
          );
          expect(rig.app.stage, AppStage.checklist);
          await confirmPreparationChecks(tester);
          final check = vaultControl(VaultSemanticIds.setupCheckProtection);
          await tester.ensureVisible(check);
          await tester.pumpAndSettle();
          expect(check.hitTestable(), findsOneWidget);
          expect(rig.native.probeCalls, 0);
          await tester.tap(check);
          await tester.pump();
          expect(rig.native.probeCalls, 1);
          expect(rig.app.stage, AppStage.protection);
        }
        if (const {'protection', 'create', 'restore'}.contains(entry.key)) {
          // Three check categories resolve sequentially at 420 ms each.
          for (var row = 0; row < 3; row++) {
            await tester.pump(const Duration(milliseconds: 420));
          }
          await _renderStableFrame(tester);
        }
        if (const {'create', 'restore'}.contains(entry.key)) {
          expect(rig.app.stage, AppStage.protection);
          expect(
            vaultControl(
              entry.key == 'create'
                  ? VaultSemanticIds.setupCreate
                  : VaultSemanticIds.setupRestore,
            ),
            findsOneWidget,
          );
          expect(find.text('Continue'), findsOneWidget);
        }
        if (primaryControls.isNotEmpty) {
          await _makeVisible(tester, primaryControls.first);
        } else if (entry.key == 'settings' && viewport.textScale == 2) {
          await _makeVisible(tester, 'Offline check');
        }
        if (entry.key == 'account-consent') {
          expect(
            find.text(
              "Vizor Wallet will see this vault's balance, activity and messages. It can't spend without Vizor Vault.",
            ),
            findsOneWidget,
          );
          expect(rig.accounts.reveals, isEmpty);
        }
        if (viewport.textScale == 2) {
          _expectActionPlacement(tester, primaryControls);
        }
        final fullSemanticLabel = switch (entry.key) {
          'account-consent' => 'Show QR with Quantum storage',
          'removal' => 'Slide to remove',
          _ => null,
        };
        if (fullSemanticLabel != null) {
          final semantics = tester.ensureSemantics();
          expect(find.semantics.byLabel(fullSemanticLabel), findsOneWidget);
          semantics.dispose();
          if (viewport.textScale == 2) {
            expect(_text(fullSemanticLabel), findsWidgets);
            expect(_text(primaryControls.single), findsWidgets);
          }
        }
        final controlPlacements = {
          for (final label in primaryControls) label: _placement(tester, label),
        };
        String? focusEvidence;
        if (viewport.textScale == 2 &&
            const {'create', 'restore'}.contains(entry.key)) {
          final actionLabel = entry.value.first;
          await _makeVisible(tester, actionLabel);
          final action = find.text(actionLabel).hitTestable();
          expect(action, findsOneWidget);
          final focusNode = Focus.of(tester.element(action));
          focusNode.requestFocus();
          await tester.pump();
          expect(focusNode.hasFocus, isTrue);
          final labelRect = tester.getRect(action);
          final viewportRect = Offset.zero & tester.view.physicalSize;
          expect(viewportRect.contains(labelRect.topLeft), isTrue);
          expect(viewportRect.contains(labelRect.bottomRight), isTrue);
          focusEvidence = 'Automatic protection: $actionLabel';
        }
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: entry.key,
          viewport: viewport,
          primaryControls: primaryControls,
          focusEvidence: focusEvidence,
          evidence: {
            'fixture': entry.key == 'account-reveal'
                ? '../fixtures/app/account-display.json'
                : entry.key == 'receive-verified'
                ? '../fixtures/native-vault/receive-addresses.json'
                : 'public synthetic custody inventory',
            'primaryControlPlacement': controlPlacements,
            if (entry.key == 'account-consent')
              'materialDisclosure': _accountPublicAddressDisclosure,
          },
        );
        _disposeProductRig(rig);
        rigDisposed = true;
        expect(tester.takeException(), isNull);
      });
    }
  }
}
