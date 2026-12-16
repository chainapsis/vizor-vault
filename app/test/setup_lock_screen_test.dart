import 'dart:ui' show CheckedState, SemanticsAction, Tristate;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/step_progress.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/features/setup/model/setup_lock_options.dart';
import 'package:vizor_vault/features/setup/screens/setup_lock_screen.dart';

import 'support/design_capture.dart';
import 'support/material_symbols_test_font.dart';
import 'support/vault_semantic_finders.dart';

const _screen = 'vault.screen.setup_lock';
const _pin = 'vault.setup.lock.method.pin';
const _password = 'vault.setup.lock.method.password';
const _biometrics = 'vault.setup.lock.biometrics.switch';
const _continue = 'vault.setup.lock.continue';
const _later = 'You can turn this on later in Settings › Unlock method.';

void main() {
  setUpAll(() async {
    await loadCaptureFonts();
    await loadMaterialSymbolsTestFont();
  });

  Future<void> mount(
    WidgetTester tester, {
    SetupCredentialMethod method = SetupCredentialMethod.pin,
    bool useBiometrics = false,
    bool? shuffle,
    GlobalKey? boundary,
    String biometricName = 'Face ID',
    SetupBiometricAvailability availability =
        SetupBiometricAvailability.available,
    bool enabled = true,
    ValueChanged<SetupCredentialMethod>? onMethodChanged,
    ValueChanged<bool>? onUseBiometricsChanged,
    VoidCallback? onContinue,
    VoidCallback? onBack,
    Size size = const Size(320, 740),
    double scale = 1,
    Brightness brightness = Brightness.light,
    TargetPlatform platform = TargetPlatform.iOS,
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    if (boundary != null) {
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 20);
      tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 20);
    }
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(brightness, platform: platform),
        builder: (context, child) => MediaQuery(
          data: MediaQueryData(
            size: size,
            padding: const EdgeInsets.only(top: 24, bottom: 20),
            viewPadding: const EdgeInsets.only(top: 24, bottom: 20),
            textScaler: TextScaler.linear(scale),
            disableAnimations: true,
          ),
          child: child!,
        ),
        home: RepaintBoundary(
          key: boundary,
          child: SetupLockScreen(
            shuffle: shuffle,
            onShuffleChanged: (_) {},
            method: method,
            useBiometrics: useBiometrics,
            biometricName: biometricName,
            biometricAvailability: availability,
            onMethodChanged: enabled ? onMethodChanged ?? (_) {} : null,
            onUseBiometricsChanged: enabled
                ? onUseBiometricsChanged ?? (_) {}
                : null,
            onContinue: enabled ? onContinue ?? () {} : null,
            onBack: enabled ? onBack ?? () {} : null,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  testWidgets('shuffle layout on first creation with PIN only', (tester) async {
    final boundary = GlobalKey();
    const size = Size(393, 852);
    await mount(
      tester,
      shuffle: true,
      boundary: boundary,
      size: size,
      platform: TargetPlatform.android,
      biometricName: 'Fingerprint',
    );
    expect(vaultControl(VaultSemanticIds.setupPinShuffle), findsOneWidget);
    if (const String.fromEnvironment('VAULT_CAPTURE_DIRECTORY').isNotEmpty) {
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'lock',
        viewport: (
          name: '393',
          size: size,
          textScale: 1,
          brightness: Brightness.light,
        ),
        primaryControls: [_continue],
      );
    }
    await mount(
      tester,
      shuffle: false,
      availability: SetupBiometricAvailability.noHardware,
      scale: 2,
    );
    expect(vaultControl(_biometrics), findsNothing);
    expect(vaultControl(VaultSemanticIds.setupPinShuffle), findsOneWidget);
    await mount(tester, shuffle: true, method: SetupCredentialMethod.password);
    expect(vaultControl(VaultSemanticIds.setupPinShuffle), findsNothing);
  });

  Future<void> reveal(WidgetTester tester, Finder finder) async {
    await Scrollable.ensureVisible(tester.element(finder), alignment: .5);
    await tester.pumpAndSettle();
    expect(finder.hitTestable(), findsOneWidget);
  }

  bool checked(WidgetTester tester, String id) =>
      tester.widget<Semantics>(vaultControl(id)).properties.checked!;

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets(
      '${platform.name} biometric row owns label taps and semantics',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          final optIns = <bool>[];
          final haptics = <Object?>[];
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            (call) async {
              if (call.method == 'HapticFeedback.vibrate') {
                haptics.add(call.arguments);
              }
              return null;
            },
          );
          addTearDown(
            () => tester.binding.defaultBinaryMessenger
                .setMockMethodCallHandler(SystemChannels.platform, null),
          );
          await mount(
            tester,
            platform: platform,
            onUseBiometricsChanged: optIns.add,
          );
          await reveal(tester, find.text('Face ID'));
          await tester.tap(find.text('Face ID'));
          await tester.pumpAndSettle();
          expect(optIns, [true]);
          expect(haptics, ['HapticFeedbackType.lightImpact']);
          final row = tester.getSemantics(vaultControl(_biometrics));
          expect(
            row.getSemanticsData().flagsCollection.isToggled,
            Tristate.isFalse,
          );
          var children = 0;
          row.visitChildren((_) {
            children++;
            return true;
          });
          expect(children, 0);
          await tester.tap(
            find.text('An extra check after your PIN or password.'),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byType(Switch));
          await tester.pumpAndSettle();
          expect(optIns, [true, true, true]);
          expect(haptics, List.filled(3, 'HapticFeedbackType.lightImpact'));
          await mount(
            tester,
            platform: platform,
            useBiometrics: true,
            onUseBiometricsChanged: optIns.add,
          );
          await reveal(tester, find.text('Face ID'));
          await tester.tap(find.text('Face ID'));
          await tester.pumpAndSettle();
          expect(optIns, [true, true, true, false]);
          expect(haptics, List.filled(4, 'HapticFeedbackType.lightImpact'));
        } finally {
          semantics.dispose();
        }
      },
    );

    for (final availability in [
      SetupBiometricAvailability.available,
      SetupBiometricAvailability.notEnrolled,
      SetupBiometricAvailability.lockedOut,
      SetupBiometricAvailability.unavailable,
    ]) {
      testWidgets(
        '${platform.name} disabled ${availability.name} row stays inert',
        (tester) async {
          final semantics = tester.ensureSemantics();
          try {
            final optIns = <bool>[];
            await mount(
              tester,
              platform: platform,
              availability: availability,
              enabled: availability != SetupBiometricAvailability.available,
              onUseBiometricsChanged: optIns.add,
            );
            await reveal(tester, find.text('Face ID'));
            await tester.tap(find.text('Face ID'));
            await tester.pumpAndSettle();
            expect(optIns, isEmpty);
            final row = tester
                .getSemantics(vaultControl(_biometrics))
                .getSemanticsData();
            expect(row.hasAction(SemanticsAction.tap), isFalse);
            expect(row.flagsCollection.isEnabled, Tristate.isFalse);
            expect(
              tester.widget<Switch>(find.byType(Switch)).onChanged,
              isNull,
            );
            if (availability != SetupBiometricAvailability.available) {
              expect(find.text(_later), findsOneWidget);
            }
          } finally {
            semantics.dispose();
          }
        },
      );
    }
  }

  testWidgets('method and opt-in changes wait for caller state', (
    tester,
  ) async {
    final methods = <SetupCredentialMethod>[];
    final optIns = <bool>[];
    var continued = 0;
    var backed = 0;
    await mount(
      tester,
      onMethodChanged: methods.add,
      onUseBiometricsChanged: optIns.add,
      onContinue: () => continued++,
      onBack: () => backed++,
    );
    expect(vaultControl(_screen), findsOneWidget);
    expect(checked(tester, _pin), isTrue);
    expect(checked(tester, _password), isFalse);

    await reveal(tester, vaultControl(_password));
    await tester.tap(vaultControl(_password));
    await tester.pumpAndSettle();
    expect(methods, [SetupCredentialMethod.password]);
    expect(checked(tester, _pin), isTrue);
    expect(checked(tester, _password), isFalse);

    await reveal(tester, vaultControl(_biometrics));
    await tester.tap(vaultControl(_biometrics));
    await tester.pumpAndSettle();
    expect(optIns, [true]);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    await tester.tap(vaultControl(_continue));
    await tester.pumpAndSettle();
    await tester.tap(vaultControl(VaultSemanticIds.actionBack));
    expect(continued, 1);
    expect(backed, 1);

    await mount(
      tester,
      method: SetupCredentialMethod.password,
      useBiometrics: true,
    );
    expect(checked(tester, _password), isTrue);
    expect(checked(tester, _pin), isFalse);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
  });

  testWidgets('null callbacks disable controls and hide Back', (tester) async {
    final semantics = tester.ensureSemantics();
    await mount(tester, enabled: false);
    expect(vaultControl(VaultSemanticIds.actionBack), findsNothing);
    for (final id in [_pin, _password, _continue]) {
      final data = tester.getSemantics(vaultControl(id)).getSemanticsData();
      expect(data.hasAction(SemanticsAction.tap), isFalse);
      expect(data.flagsCollection.isEnabled, Tristate.isFalse);
    }
    expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNull);
    expect(checked(tester, _pin), isTrue);
    final scaffold = tester.widget<StepScaffold>(find.byType(StepScaffold));
    expect(scaffold.showBack, isFalse);
    expect(scaffold.handlesSystemBack, isFalse);
    semantics.dispose();
  });

  for (final (availability, detail) in [
    (
      SetupBiometricAvailability.notEnrolled,
      "Touch ID isn't set up on this device.",
    ),
    (SetupBiometricAvailability.lockedOut, 'Touch ID is temporarily locked.'),
    (
      SetupBiometricAvailability.unavailable,
      "Touch ID isn't available for Vizor Vault right now.",
    ),
  ]) {
    testWidgets('${availability.name} disables opt-in but permits Continue', (
      tester,
    ) async {
      var continued = 0;
      final optIns = <bool>[];
      await mount(
        tester,
        availability: availability,
        biometricName: 'Touch ID',
        onContinue: () => continued++,
        onUseBiometricsChanged: optIns.add,
      );
      expect(find.text(detail), findsOneWidget);
      expect(find.text(_later), findsOneWidget);
      expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNull);
      expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
      await tester.tap(vaultControl(_continue));
      expect(continued, 1);
      expect(optIns, isEmpty);
    });
  }

  testWidgets('no hardware hides all optional biometric content', (
    tester,
  ) async {
    await mount(tester, availability: SetupBiometricAvailability.noHardware);
    expect(vaultControl(_biometrics), findsNothing);
    expect(find.byType(Switch), findsNothing);
    expect(find.text('Extra security'), findsNothing);
    expect(find.text('Face ID'), findsNothing);
    expect(find.text(_later), findsNothing);
    expect(vaultControl(_continue).hitTestable(), findsOneWidget);
  });

  testWidgets('Android enrollment guidance names the strong requirement', (
    tester,
  ) async {
    await mount(
      tester,
      platform: TargetPlatform.android,
      biometricName: 'Biometrics',
      availability: SetupBiometricAvailability.notEnrolled,
    );
    expect(
      find.text('Set up a strong fingerprint or face on this phone first.'),
      findsOneWidget,
    );
    expect(find.text("Biometrics isn't set up on this device."), findsNothing);
  });

  testWidgets('choice semantics and keyboard activation retain one owner', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final methods = <SetupCredentialMethod>[];
    await mount(tester, onMethodChanged: methods.add);
    final pin = tester.getSemantics(vaultControl(_pin)).getSemanticsData();
    expect(pin.flagsCollection.isChecked, CheckedState.isTrue);
    expect(pin.flagsCollection.isInMutuallyExclusiveGroup, isTrue);
    final password = vaultControl(_password);
    await reveal(tester, password);
    final focus = find.descendant(
      of: password,
      matching: find.byType(FocusableActionDetector),
    );
    Focus.of(
      tester.element(
        find.descendant(of: focus, matching: find.byType(Listener)).first,
      ),
    ).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(methods, [SetupCredentialMethod.password]);
    expect(checked(tester, _pin), isTrue);
    await reveal(tester, vaultControl(_biometrics));
    final toggle = tester
        .getSemantics(vaultControl(_biometrics))
        .getSemanticsData();
    expect(toggle.label, contains('Use Face ID after the PIN or password'));
    expect(toggle.hasAction(SemanticsAction.tap), isTrue);
    semantics.dispose();
  });

  for (final (size, scale, brightness) in [
    (const Size(320, 740), 1.0, Brightness.light),
    (const Size(320, 740), 2.0, Brightness.light),
    (const Size(320, 740), 2.0, Brightness.dark),
    (const Size(1024, 768), 2.0, Brightness.light),
  ]) {
    testWidgets('Lock reachability $size $scale ${brightness.name}', (
      tester,
    ) async {
      var backed = 0;
      var continued = 0;
      final methods = <SetupCredentialMethod>[];
      await mount(
        tester,
        size: size,
        scale: scale,
        brightness: brightness,
        availability: SetupBiometricAvailability.notEnrolled,
        biometricName: 'Touch ID',
        onBack: () => backed++,
        onContinue: () => continued++,
        onMethodChanged: methods.add,
      );
      final scaffold = tester.widget<StepScaffold>(find.byType(StepScaffold));
      expect(scaffold.progress!.count, 3);
      expect(scaffold.progress!.index, SetupStage.lock.index);
      expect(scaffold.progress!.fraction, SetupLockProgress.unlockMethod);
      final next = vaultControl(_continue);
      expect(next.hitTestable(), findsOneWidget);
      final dockTop = tester.getRect(next).top;
      expect(tester.getRect(next).bottom, lessThanOrEqualTo(size.height - 20));
      expect(tester.getSize(next).width, lessThanOrEqualTo(520));
      for (final id in [_pin, _password]) {
        final choice = vaultControl(id);
        await reveal(tester, choice);
        expect(tester.getRect(choice).bottom, lessThanOrEqualTo(dockTop));
        await tester.tap(choice);
        await tester.pumpAndSettle();
      }
      expect(methods, [
        SetupCredentialMethod.pin,
        SetupCredentialMethod.password,
      ]);
      await reveal(tester, find.text(_later));
      expect(
        tester.getRect(find.text(_later)).bottom,
        lessThanOrEqualTo(dockTop),
      );
      for (final paragraph in tester.renderObjectList<RenderParagraph>(
        find.byType(RichText),
      )) {
        expect(paragraph.didExceedMaxLines, isFalse);
      }
      await tester.tap(next);
      await tester.tap(vaultControl(VaultSemanticIds.actionBack));
      expect(continued, 1);
      expect(backed, 1);
      expect(tester.takeException(), isNull);
    });
  }
}
