import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/copy/app_copy.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/copy/controller_copy.dart';
import 'package:vizor_vault/core/copy/controller_messages.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/copy/shell_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/qr/qr_lifetime.dart';
import 'package:vizor_vault/core/qr/widgets/qr_frame_player.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/account/screens/account_screen.dart';
import 'package:vizor_vault/features/settings/native/qr_auto_close_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'account_service_test.dart' show fixture;
import 'retirement_controller_test.dart' show RetirementRig;
import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

const _viewports = <CaptureViewport>[
  (
    name: '393-light',
    size: Size(393, 852),
    textScale: 1,
    brightness: Brightness.light,
  ),
  (
    name: '320-200-dark',
    size: Size(320, 740),
    textScale: 2,
    brightness: Brightness.dark,
  ),
];
const _toast = ValueKey('vault-toast-card');

class _Preference implements QrAutoCloseClient {
  var preference = const QrAutoClosePreference(
    enabled: false,
    revision: 1,
    retryRequired: false,
  );
  final writes = <bool>[];
  final first = Completer<QrAutoCloseResult>();
  @override
  Future<QrAutoClosePreference> read() async => preference;
  @override
  Future<QrAutoCloseResult> set(
    String id, {
    required bool enabled,
    required int expectedRevision,
  }) async {
    writes.add(enabled);
    if (writes.length == 1) return first.future;
    preference = QrAutoClosePreference(
      enabled: enabled,
      revision: expectedRevision + 1,
      retryRequired: false,
    );
    return QrAutoCloseResult(preference, QrAutoCloseOutcome.committed);
  }

  @override
  Future<void> cancel(String id) async {}
}

class _Presentation implements QrPresentationClient {
  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async {}
  @override
  Future<void> end(String id) async {}
}

Future<void> _paint(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
}

Future<void> _show(WidgetTester tester, Finder finder) async {
  await Scrollable.ensureVisible(tester.element(finder), alignment: .5);
  await _paint(tester);
  expect(finder.hitTestable(), findsOneWidget);
}

Future<GlobalKey> _mount(
  WidgetTester tester,
  RetirementRig rig,
  CaptureViewport viewport, {
  TargetPlatform platform = TargetPlatform.iOS,
  Widget? page,
}) async {
  configureCaptureViewport(tester, viewport, safeArea: true);
  final boundary = GlobalKey();
  await tester.pumpWidget(
    RepaintBoundary(
      key: boundary,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildAppTheme(viewport.brightness, platform: platform),
        home: page ?? ProductShell(controller: rig.app),
      ),
    ),
  );
  await _paint(tester);
  return boundary;
}

Future<void> _capture(
  WidgetTester tester,
  GlobalKey key,
  String scene,
  CaptureViewport viewport,
) => captureDesignSurface(
  tester,
  boundaryKey: key,
  scenario: scene,
  viewport: viewport,
  primaryControls: const [],
  evidence: const {
    'scope': 'production Flutter screens with synthetic native services',
  },
);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  Future<RetirementRig> rigFor(
    WidgetTester tester, {
    QrAutoCloseClient? preference,
  }) async {
    final rig = RetirementRig(qrAutoCloseService: preference);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await rig.dispose();
    });
    await rig.app.refreshInventory();
    rig.app.selectSection(AppSection.settings);
    return rig;
  }

  for (final viewport in _viewports) {
    testWidgets(
      'preference stays inline through pending, unconfirmed and retry ${viewport.name}',
      (tester) async {
        final preference = _Preference();
        final rig = await rigFor(tester, preference: preference);
        await rig.app.qrAutoClose.load();
        final boundary = await _mount(tester, rig, viewport);
        final control = vaultControl(VaultSemanticIds.settingsQrAutoClose);
        await _show(tester, control);
        await _paint(tester);
        final rect = tester.getRect(control);
        await tester.tap(control);
        await _paint(tester);
        Switch toggle() => tester.widget<Switch>(
          find.descendant(of: control, matching: find.byType(Switch)),
        );
        expect(toggle().value, isFalse);
        expect(toggle().onChanged, isNotNull);
        expect(tester.widget<Semantics>(control).properties.enabled, isFalse);
        expect(tester.widget<Semantics>(control).properties.onTap, isNull);
        expect(tester.getRect(control), rect);
        await _capture(
          tester,
          boundary,
          'settings-preference-pending',
          viewport,
        );
        preference.preference = const QrAutoClosePreference(
          enabled: false,
          revision: 2,
          retryRequired: true,
        );
        preference.first.complete(
          QrAutoCloseResult(
            preference.preference,
            QrAutoCloseOutcome.unresolved,
          ),
        );
        await _paint(tester);
        final message = controllerMessageText(
          const ControllerMessage(ControllerMessageCode.qrSettingUnconfirmed),
        );
        expect(find.text(message), findsOneWidget);
        expect(find.text('Settings'), findsOneWidget);
        expect(find.byKey(_toast), findsNothing);
        expect(toggle().value, isFalse);
        expect(toggle().onChanged, isNotNull);
        await _show(tester, find.text(message));
        await _paint(tester);
        await _capture(
          tester,
          boundary,
          'settings-preference-notice',
          viewport,
        );
        await _show(tester, vaultControl(VaultSemanticIds.settingsRecheck));
        await tester.tap(vaultControl(VaultSemanticIds.settingsRecheck));
        await _paint(tester);
        expect(preference.writes, [true]);
        await _show(tester, control);
        await tester.tap(control);
        await _paint(tester);
        expect(preference.writes, [true, true]);
        expect(toggle().value, isTrue);
        expect(find.text(message), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    for (final (name, platform) in [
      ('Face ID', TargetPlatform.iOS),
      ('Touch ID', TargetPlatform.iOS),
      ('Biometrics', TargetPlatform.android),
      ('Fingerprint', TargetPlatform.android),
    ]) {
      for (final scene in [
        'unavailable',
        'failure',
        if (name == 'Face ID') 'failed-disable',
      ]) {
        testWidgets('unlock $name $scene ${viewport.name}', (tester) async {
          final rig = await rigFor(tester);
          final available = scene != 'unavailable';
          final enabled = scene == 'failed-disable';
          rig.vault.unlockSettings = VaultUnlockSettings(
            usesPassword: false,
            biometricName: name,
            biometricEnabled: enabled,
            biometricAvailable: available,
          );
          var changes = 0;
          rig.vault.onConfigureBiometrics = () async {
            changes++;
            throw const NativeFailure('vault_expired');
          };
          final boundary = await _mount(
            tester,
            rig,
            viewport,
            platform: platform,
          );
          await _show(
            tester,
            vaultControl(VaultSemanticIds.settingsUnlockMethod),
          );
          await tester.tap(vaultControl(VaultSemanticIds.settingsUnlockMethod));
          await _paint(tester);
          final control = vaultControl(VaultSemanticIds.settingsBiometrics);
          final toggle = find.descendant(
            of: control,
            matching: find.byType(Switch),
          );
          expect(tester.widget<Switch>(toggle).value, enabled);
          expect(
            find.textContaining('You can turn this on later'),
            findsNothing,
          );
          if (!available) {
            expect(tester.widget<Switch>(toggle).onChanged, isNull);
            expect(
              find.text(
                ShellCopy.biometricUnavailable(
                  name,
                  android: platform == TargetPlatform.android,
                ),
              ),
              findsOneWidget,
            );
            expect(
              find.text('No eligible biometric is enrolled on this device.'),
              findsNothing,
            );
            await _capture(
              tester,
              boundary,
              'unlock-unavailable-${name.replaceAll(' ', '-').toLowerCase()}',
              viewport,
            );
            expect(changes, 0);
          } else {
            await _show(tester, control);
            await tester.tap(control);
            await _paint(tester);
            expect(changes, 1);
            expect(tester.widget<Switch>(toggle).value, enabled);
            expect(tester.widget<Switch>(toggle).onChanged, isNotNull);
            final code = biometricChangeFailedAppMessage(name);
            expect(rig.app.walletSecurityMessage, code);
            expect(find.byKey(_toast), findsOneWidget);
            expect(find.text(ShellCopy.notice), findsNothing);
            final live = tester.widget<Semantics>(
              find.bySemanticsIdentifier(VaultSemanticIds.toast),
            );
            expect(live.properties.liveRegion, isTrue);
            expect(live.properties.label, AppCopy.message(code));
            final text = tester.widget<Text>(
              find.descendant(
                of: find.byKey(_toast),
                matching: find.byType(Text),
              ),
            );
            expect(text.data, AppCopy.message(code));
            expect(text.maxLines, 2);
            await _capture(
              tester,
              boundary,
              'unlock-$scene-${name.replaceAll(' ', '-').toLowerCase()}',
              viewport,
            );
            await tester.tap(find.byKey(_toast));
            await _paint(tester);
            expect(find.byKey(_toast), findsNothing);
            expect(find.text('Unlock method'), findsOneWidget);
            await _show(tester, control);
            await tester.tap(control);
            await _paint(tester);
            expect(changes, 2);
            expect(find.byKey(_toast), findsOneWidget);
          }
          expect(tester.takeException(), isNull);
        });
      }
    }

    for (final hidden in [false, true]) {
      testWidgets(
        'timed account QR has one exit and scoped metadata $hidden ${viewport.name}',
        (tester) async {
          final rig = await rigFor(tester);
          if (hidden) await rig.app.openPassphraseWallet();
          final display = AccountDisplay.fromNative(
            fixture(),
            lifetime: const TimedQrLifetime(Duration(seconds: 48)),
          );
          rig.account.onReveal = () async => display;
          rig.app.selectSection(AppSection.home);
          rig.app.openAccountReveal();
          rig.app.acknowledgeAccount(true);
          await rig.app.revealAccount();
          final boundary = await _mount(
            tester,
            rig,
            viewport,
            page: AccountScreen(
              controller: rig.app,
              presentationService: _Presentation(),
            ),
          );
          expect(rig.app.hasTimedAccountDisplay, isTrue);
          expect(find.byType(QrTimeLeftPill), findsOneWidget);
          expect(vaultControl(VaultSemanticIds.actionClose), findsNothing);
          expect(vaultControl(VaultSemanticIds.actionBack), findsNothing);
          if (hidden) {
            expect(find.text(AppCopy.passphraseWallet), findsOneWidget);
            expect(find.text(ScreenCopy.walletStarted), findsNothing);
            expect(
              find.text(ScreenCopy.pickWalletStartOnVizor),
              findsOneWidget,
            );
          }
          expect(find.textContaining('Account 0'), findsNothing);
          final deadline = rig.app.accountDisplayRemaining;
          await _show(tester, find.text(ScreenCopy.accountQrAccessCaution));
          await _paint(tester);
          final warning = tester.getRect(
            find.text(ScreenCopy.accountQrAccessCaution),
          );
          final done = vaultControl(VaultSemanticIds.accountExportHide);
          expect(warning.bottom, lessThanOrEqualTo(tester.getRect(done).top));
          await _capture(
            tester,
            boundary,
            hidden ? 'account-qr-hidden-timer' : 'account-qr-timer',
            viewport,
          );
          expect(rig.app.accountDisplayRemaining, lessThanOrEqualTo(deadline));
          await tester.tap(done);
          await _paint(tester);
          expect(display.isClosed, isTrue);
          expect(rig.account.cancellations, rig.account.reveals);
          expect(rig.app.stage, AppStage.shell);
          expect(rig.app.section, AppSection.home);
        },
      );
    }
  }
}
