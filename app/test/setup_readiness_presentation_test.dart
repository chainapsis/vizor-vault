import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/grouped.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/features/setup/native/screen_lock_advice_client.dart';
import 'package:vizor_vault/features/setup/screens/setup_screens.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/custody_fakes.dart';

class _Lock implements ScreenLockAdviceClient {
  @override
  Future<ScreenLockAdvice> read() async => ScreenLockAdvice.set;
}

void main() {
  testWidgets('an unavailable protection profile keeps the current result', (
    t,
  ) async {
    final native = CustodyObservationNative()..status = 'unsupported';
    final rig = RetirementRig(native: native)..empty();
    addTearDown(rig.dispose);
    await rig.app.refreshInventory();
    await rig.app.begin();
    rig.app.continueSetupIntroduction();
    await rig.app.inspectProtection();
    expect(rig.app.recoveryProfiles, isEmpty);
    await t.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: SetupPreparationScreen(
          controller: rig.app,
          connections: null,
          checking: true,
          screenLockAdvice: _Lock(),
        ),
      ),
    );
    await t.pump();
    expect(find.text('Protection could not be confirmed'), findsWidgets);
    expect(find.text('Checking this phone…'), findsNothing);
    expect(
      t.widgetList<StatusRow>(find.byType(StatusRow)).map((row) => row.state),
      everyElement(isNot(CheckState.pending)),
    );
    expect(find.text('Vault checks'), findsOneWidget);
    expect(find.text('You confirmed'), findsOneWidget);
    final buttons = t.widgetList<VaultButton>(find.byType(VaultButton));
    expect(buttons.first.onPressed, isNotNull);
    expect(buttons.last.onPressed, isNull);
    expect(rig.recovery.calls, isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('real probe gates the staged result and recovery action', (
    t,
  ) async {
    final probe = Completer<Map<String, dynamic>>();
    final native = CustodyObservationNative()..onProbe = () => probe.future;
    final rig = RetirementRig(native: native)..empty();
    addTearDown(rig.dispose);
    await rig.app.refreshInventory();
    await rig.app.begin();
    rig.app.continueSetupIntroduction();
    final checking = rig.app.inspectProtection();
    await t.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: SetupPreparationScreen(
          controller: rig.app,
          connections: null,
          checking: true,
          screenLockAdvice: _Lock(),
        ),
      ),
    );
    await t.pump();
    await t.pump(const Duration(seconds: 2));
    expect(
      t
          .widgetList<StatusRow>(find.byType(StatusRow))
          .take(3)
          .every((row) => row.state == CheckState.pending),
      isTrue,
    );
    expect(t.widget<VaultButton>(find.byType(VaultButton)).onPressed, isNull);
    probe.complete(await CustodyObservationNative().probe());
    await checking;
    await t.pump();
    for (var resolved = 1; resolved <= 3; resolved++) {
      await t.pump(const Duration(milliseconds: 420));
      final rows = t
          .widgetList<StatusRow>(find.byType(StatusRow))
          .take(3)
          .toList();
      expect(
        rows.take(resolved).every((row) => row.state != CheckState.pending),
        isTrue,
        reason: 'row $resolved, lifecycle=${t.binding.lifecycleState}',
      );
      expect(
        rows.skip(resolved).every((row) => row.state == CheckState.pending),
        isTrue,
      );
    }
    await t.pump(const Duration(milliseconds: 280));
    expect(find.text('This phone is ready for Vizor Vault'), findsOneWidget);
    expect(
      t.widget<VaultButton>(find.byType(VaultButton)).onPressed,
      isNotNull,
    );
    expect(rig.recovery.calls, isEmpty);
    await t.pumpWidget(const SizedBox());
  });
  for (final background in [false, true]) {
    testWidgets(
      'staged checks pause and resume without repeating the probe: background=$background',
      (t) async {
        var probes = 0;
        final native = CustodyObservationNative()
          ..onProbe = () {
            probes++;
            return CustodyObservationNative().probe();
          };
        final rig = RetirementRig(native: native)..empty();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        await rig.app.begin();
        rig.app.continueSetupIntroduction();
        await rig.app.inspectProtection();
        final visible = ValueNotifier(true);
        addTearDown(visible.dispose);
        await t.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: ValueListenableBuilder<bool>(
              valueListenable: visible,
              builder: (_, onStage, _) => TickerMode(
                enabled: onStage,
                child: SetupPreparationScreen(
                  controller: rig.app,
                  connections: null,
                  checking: true,
                  screenLockAdvice: _Lock(),
                ),
              ),
            ),
          ),
        );
        await t.pump();
        await t.pump(const Duration(milliseconds: 420));
        List<CheckState> states() => t
            .widgetList<StatusRow>(find.byType(StatusRow))
            .take(3)
            .map((r) => r.state)
            .toList();
        final first = states();
        expect(first.first, isNot(CheckState.pending));
        expect(first.skip(1), everyElement(CheckState.pending));
        if (background) {
          t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        } else {
          visible.value = false;
        }
        await t.pump();
        await t.pump(const Duration(seconds: 3));
        expect(states(), first);
        if (background) {
          t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        } else {
          visible.value = true;
        }
        await t.pump();
        await t.pump(const Duration(milliseconds: 420));
        expect(states().take(2), everyElement(isNot(CheckState.pending)));
        expect(states().last, CheckState.pending);
        await t.pump(const Duration(milliseconds: 420));
        await t.pump(const Duration(milliseconds: 280));
        expect(
          find.text('This phone is ready for Vizor Vault'),
          findsOneWidget,
        );
        expect(rig.recovery.calls, isEmpty);
        expect(probes, 1);
        await t.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets('confirmation direction emits one on/off impact per action', (
    t,
  ) async {
    final impacts = <Object?>[];
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') impacts.add(call.arguments);
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final checked = ValueNotifier(false);
    addTearDown(checked.dispose);
    await t.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: ValueListenableBuilder<bool>(
            valueListenable: checked,
            builder: (_, value, _) => ConfirmRow(
              label: 'Have pen and paper',
              checked: value,
              onChanged: (value) => checked.value = value,
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('Have pen and paper'));
    await t.pump();
    expect(impacts, ['HapticFeedbackType.heavyImpact']);
    await t.tap(find.text('Have pen and paper'));
    await t.pump();
    expect(impacts, [
      'HapticFeedbackType.heavyImpact',
      'HapticFeedbackType.mediumImpact',
    ]);
    await t.pumpWidget(const SizedBox());
  });
}
