import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/grouped.dart';
import 'package:vizor_vault/core/design/widgets/settings_toggle.dart';
import 'package:vizor_vault/features/settings/native/qr_auto_close_client.dart';
import 'package:vizor_vault/features/setup/model/setup_lock_options.dart';
import 'package:vizor_vault/features/setup/screens/setup_lock_screen.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/vault_semantic_finders.dart';

final class _QrPreference implements QrAutoCloseClient {
  bool enabled = false;
  int revision = 0;
  final writes = <bool>[];
  Completer<QrAutoClosePreference>? pendingRead;
  @override
  Future<QrAutoClosePreference> read() async => pendingRead != null
      ? await pendingRead!.future
      : QrAutoClosePreference(
          enabled: enabled,
          revision: revision,
          retryRequired: false,
        );
  @override
  Future<QrAutoCloseResult> set(
    String id, {
    required bool enabled,
    required int expectedRevision,
  }) async {
    writes.add(enabled);
    this.enabled = enabled;
    revision++;
    return QrAutoCloseResult(await read(), QrAutoCloseOutcome.committed);
  }

  @override
  Future<void> cancel(String id) async {}
}

Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump();
}

void _platform(TargetPlatform platform) {
  debugDefaultTargetPlatformOverride = platform;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final impacts = <Object?>[];
  setUp(() {
    impacts.clear();
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') impacts.add(call.arguments);
      return null;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    debugDefaultTargetPlatformOverride = null;
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final setting in [
      (VaultSemanticIds.settingsQrAutoClose, 'Auto-close QR screens'),
      (
        VaultSemanticIds.settingsOneTimeAddressVerification,
        'One-time address signing',
      ),
      (VaultSemanticIds.settingsPqTransparentSigning, 'Quantum-Safe signing'),
    ]) {
      testWidgets(
        '${platform.name} ${setting.$2} row and control use one light impact',
        (tester) async {
          _platform(platform);
          tester.view.physicalSize = const Size(375, 812);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final preference = _QrPreference();
          final rig = RetirementRig(qrAutoCloseService: preference);
          var experimental = false;
          final experimentalWrites = <bool>[];
          var pqTransparent = false;
          final pqTransparentWrites = <bool>[];
          const native = MethodChannel('com.keplr.vizor.vault/native');
          messenger.setMockMethodCallHandler(native, (call) async {
            switch (call.method) {
              case 'walletSelectionSession':
                return {'version': 1, 'session': '0100000000000000'};
              case 'oneTimeAddressVerificationRead':
                return {'version': 1, 'enabled': experimental};
              case 'pqTransparentSigningRead':
                return {'version': 1, 'enabled': pqTransparent};
              case 'oneTimeAddressVerificationSet':
                experimental = (call.arguments as Map)['enabled'] as bool;
                experimentalWrites.add(experimental);
                return {'version': 1, 'enabled': experimental};
              case 'pqTransparentSigningSet':
                pqTransparent = (call.arguments as Map)['enabled'] as bool;
                pqTransparentWrites.add(pqTransparent);
                return {'version': 1, 'enabled': pqTransparent};
              default:
                throw MissingPluginException(call.method);
            }
          });
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox.shrink());
            await rig.dispose();
            messenger.setMockMethodCallHandler(native, null);
          });
          await rig.app.refreshInventory();
          rig.app.selectSection(AppSection.settings);
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light, platform: platform),
              home: ProductShell(controller: rig.app),
            ),
          );
          await _frames(tester);
          final row = vaultControl(setting.$1);
          await Scrollable.ensureVisible(tester.element(row), alignment: .5);
          await _frames(tester);
          final control = find.descendant(
            of: row,
            matching: find.byType(Switch),
          );
          final targetControl = find.descendant(
            of: row,
            matching: find.byType(VaultSettingsToggle),
          );
          for (final target in [
            find.text(setting.$2),
            find.text(setting.$2),
            targetControl,
            targetControl,
          ]) {
            final before = tester.widget<Switch>(control).value;
            impacts.clear();
            await tester.tap(target);
            await _frames(tester);
            expect(tester.widget<Switch>(control).value, !before);
            expect(impacts, ['HapticFeedbackType.lightImpact']);
          }
          for (final delta in [80.0, -80.0]) {
            impacts.clear();
            final before = tester.widget<Switch>(control).value;
            await tester.drag(targetControl, Offset(delta, 0));
            await _frames(tester);
            expect(tester.widget<Switch>(control).value, !before);
            expect(impacts, ['HapticFeedbackType.lightImpact']);
          }
          const toggled = [true, false, true, false, true, false];
          expect(
            setting.$1 == VaultSemanticIds.settingsQrAutoClose
                ? preference.writes
                : setting.$1 == VaultSemanticIds.settingsPqTransparentSigning
                ? pqTransparentWrites
                : experimentalWrites,
            toggled,
          );
          // Each Experimental setting writes only its own native preference.
          if (setting.$1 == VaultSemanticIds.settingsPqTransparentSigning) {
            expect(experimentalWrites, isEmpty);
          }
          if (setting.$1 ==
              VaultSemanticIds.settingsOneTimeAddressVerification) {
            expect(pqTransparentWrites, isEmpty);
          }
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets(
      '${platform.name} pending Settings row and control are silent',
      (tester) async {
        _platform(platform);
        tester.view.physicalSize = const Size(375, 812);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final preference = _QrPreference()
          ..pendingRead = Completer<QrAutoClosePreference>();
        final rig = RetirementRig(qrAutoCloseService: preference);
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          preference.pendingRead!.complete(
            const QrAutoClosePreference(
              enabled: false,
              revision: 0,
              retryRequired: false,
            ),
          );
          await tester.pump();
          await rig.dispose();
        });
        await rig.app.refreshInventory();
        rig.app.selectSection(AppSection.settings);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light, platform: platform),
            home: ProductShell(controller: rig.app),
          ),
        );
        await _frames(tester);
        final row = vaultControl(VaultSemanticIds.settingsQrAutoClose);
        await Scrollable.ensureVisible(tester.element(row), alignment: .5);
        await _frames(tester);
        final control = find.descendant(of: row, matching: find.byType(Switch));
        expect(tester.widget<Switch>(control).onChanged, isNull);
        impacts.clear();
        await tester.tap(find.text('Auto-close QR screens'));
        await tester.tap(
          find.descendant(of: row, matching: find.byType(VaultSettingsToggle)),
        );
        await _frames(tester);
        expect(impacts, isEmpty);
        expect(preference.writes, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '${platform.name} confirmation label and checkbox use the same light impact',
      (tester) async {
        _platform(platform);
        final checked = ValueNotifier(false);
        addTearDown(checked.dispose);
        var changes = 0;
        var enabled = true;
        Widget page() => MaterialApp(
          theme: buildAppTheme(Brightness.light, platform: platform),
          home: Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: checked,
              builder: (_, value, _) => ConfirmRow(
                label: 'Have pen and paper',
                checked: value,
                onChanged: enabled
                    ? (next) {
                        changes++;
                        checked.value = next;
                      }
                    : null,
              ),
            ),
          ),
        );
        await tester.pumpWidget(page());
        await _frames(tester);
        for (final target in [
          find.text('Have pen and paper'),
          find.text('Have pen and paper'),
          find.byType(VaultCheckbox),
          find.byType(VaultCheckbox),
        ]) {
          impacts.clear();
          final before = checked.value;
          await tester.tap(target);
          await _frames(tester);
          expect(checked.value, !before);
          expect(impacts, ['HapticFeedbackType.lightImpact']);
        }
        expect(changes, 4);
        enabled = false;
        await tester.pumpWidget(page());
        await _frames(tester);
        impacts.clear();
        await tester.tap(find.text('Have pen and paper'));
        await tester.tap(find.byType(VaultCheckbox));
        await _frames(tester);
        expect(changes, 4);
        expect(impacts, isEmpty);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      '${platform.name} setup adaptive switch emits one light impact and disabled emits none',
      (tester) async {
        _platform(platform);
        tester.view.physicalSize = const Size(375, 812);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final enabled = ValueNotifier(false);
        addTearDown(enabled.dispose);
        var available = true;
        var changes = 0;
        Widget page() => MaterialApp(
          theme: buildAppTheme(Brightness.light, platform: platform),
          home: ValueListenableBuilder<bool>(
            valueListenable: enabled,
            builder: (_, value, _) => SetupLockScreen(
              method: SetupCredentialMethod.pin,
              useBiometrics: value,
              biometricName: 'Biometrics',
              biometricAvailability: SetupBiometricAvailability.available,
              onMethodChanged: (_) {},
              onUseBiometricsChanged: available
                  ? (next) {
                      changes++;
                      enabled.value = next;
                    }
                  : null,
              onContinue: () {},
              onBack: () {},
            ),
          ),
        );
        await tester.pumpWidget(page());
        await _frames(tester);
        final control = find.byType(Switch);
        await Scrollable.ensureVisible(tester.element(control), alignment: .5);
        await _frames(tester);
        for (final next in [true, false]) {
          impacts.clear();
          await tester.tap(control);
          await _frames(tester);
          expect(enabled.value, next);
          expect(impacts, ['HapticFeedbackType.lightImpact']);
        }
        available = false;
        await tester.pumpWidget(page());
        await _frames(tester);
        impacts.clear();
        await tester.tap(control);
        await _frames(tester);
        expect(changes, 2);
        expect(impacts, isEmpty);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
