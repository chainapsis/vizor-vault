import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/widgets/retired_secret_field.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/widgets/vault_logo.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_toolbar.dart';
import 'package:vizor_vault/core/design/widgets/grouped.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/theme/vault_icons.dart';
import 'package:vizor_vault/core/design/motion/vault_motion.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/wallet/state/credential_form_state.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_presenter.dart';
import 'package:vizor_vault/features/wallet/widgets/pin_entry_widgets.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_form.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_heading_layout.dart';

import 'support/credential_operation_actor.dart';
import 'support/design_capture.dart';
import 'support/keyboard_geometry_fixture.dart';

Map<String, Object?> _frame({
  String flow = 'unlock',
  String purpose = 'unlock',
  String method = 'pin',
  List<String> actions = const ['switchToPassword'],
  Map<String, Object?>? signing,
}) => {'flow': flow, 'purpose': purpose, 'method': method, 'signing': signing};

Future<void> _paint(WidgetTester tester, {bool settleKeyboard = true}) async {
  if (settleKeyboard) {
    final inset = tester.view.viewInsets.bottom / tester.view.devicePixelRatio;
    await announceKeyboardFrame(tester, startInset: inset, endInset: inset);
  }
  for (var i = 0; i < 3; i++) {
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final submissions = <Map<Object?, Object?>>[];
  final actions = <String>[];
  late CredentialOperationActor native;
  late CredentialRouteController controller;
  CredentialContext context = const CredentialContext(CredentialFlow.unlock);
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });
  setUp(() {
    submissions.clear();
    actions.clear();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    native = CredentialOperationActor();
    native.onSubmit = (_, _) => Completer<CredentialStep>().future;
    native.onPayload = (primary, confirmation) => submissions.add({
      'primary': Uint8List.fromList(primary),
      'confirmation': confirmation == null
          ? null
          : Uint8List.fromList(confirmation),
    });
    controller = CredentialRouteController(native, contextFor: (_) => context);
  });
  Future<void> mount(WidgetTester tester, {TargetPlatform? platform}) async {
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      await _paint(tester);
      await native.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light, platform: platform),
        builder: (context, child) => VaultKeyboardToolbar(
          child: CredentialRoutePresenter(
            credentials: controller,
            child: child!,
          ),
        ),
        home: const Scaffold(body: Text('Underlying private route')),
      ),
    );
    await _paint(tester);
  }

  Future<void> present(
    WidgetTester tester,
    Map<String, Object?> frame, {
    CredentialSigningHeader? signingHeader,
    CredentialVaultLabel? vault,
  }) async {
    final flow = CredentialFlow.values.byName(frame['flow'] as String);
    final signing = frame['signing'] as Map?;
    context = CredentialContext(
      flow,
      vault: vault,
      signing:
          signingHeader ??
          (signing == null
              ? null
              : CredentialSigningHeader.amount(signing['display'] as String)),
    );
    unawaited(
      controller.run(
        '1'.padLeft(64, '0'),
        flow,
        () async => native.need(
          '1'.padLeft(64, '0'),
          purpose: CredentialPurpose.values.byName(frame['purpose'] as String),
          method: CredentialMethod.values.byName(frame['method'] as String),
          feedback: CredentialFeedback.values.byName(
            frame['feedback'] as String? ?? 'none',
          ),
        ),
      ),
    );
    await _paint(tester);
    expect(tester.takeException(), isNull);
  }

  Future<void> activate(WidgetTester tester) => _paint(tester);

  for (final (size, hinge, pane) in const [
    (
      Size(864, 800),
      Rect.fromLTWH(420, 0, 24, 800),
      Rect.fromLTWH(0, 0, 420, 800),
    ),
    (
      Size(1114, 720),
      Rect.fromLTWH(500, 0, 34, 720),
      Rect.fromLTWH(534, 0, 580, 720),
    ),
  ]) {
    testWidgets(
      'admitted PIN keeps dots, keys and method switch together at $size',
      (tester) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = size
          ..displayFeatures = [
            ui.DisplayFeature(
              bounds: hinge,
              type: ui.DisplayFeatureType.hinge,
              state: ui.DisplayFeatureState.postureHalfOpened,
            ),
          ];
        addTearDown(tester.view.reset);
        await mount(tester);
        await present(tester, _frame());
        await tester.pump(const Duration(seconds: 1));
        final dots = find.byType(VaultPinDots);
        final keypad = find.byType(VaultPinKeypad);
        final method = find.text('Use a password');
        final digit = find.bySemanticsIdentifier(
          VaultSemanticIds.credentialPinKeys[2],
        );
        final delete = find.bySemanticsIdentifier(
          VaultSemanticIds.credentialPinDelete,
        );
        expect(tester.widget<VaultPinDots>(dots).length, 0);
        expect(tester.widget<VaultPinKeypad>(keypad).enabled, isTrue);
        await tester.tap(digit);
        await tester.pump();
        expect(tester.widget<VaultPinDots>(dots).length, 1);
        for (final target in [dots, keypad, method, delete]) {
          final rect = tester.getRect(target);
          expect(rect.intersect(pane), rect);
        }
        expect(method.hitTestable(), findsOneWidget);
        await tester.tap(delete);
        await tester.pump();
        expect(tester.widget<VaultPinDots>(dots).length, 0);
        expect(submissions, isEmpty);
      },
    );
  }

  for (final (flow, purpose, copy) in [
    ('account', 'authorize', "To show the account QR for Vault."),
    ('removal', 'delete', 'This removes Vault from this phone.'),
  ]) {
    testWidgets('hidden $flow credential detail never names the base vault', (
      tester,
    ) async {
      await mount(tester);
      await present(
        tester,
        _frame(flow: flow, purpose: purpose),
        vault: CredentialVaultLabel('Vault', 1),
      );
      expect(find.text(copy), findsOneWidget);
      expect(find.textContaining('Public base vault'), findsNothing);
      expect(find.textContaining('Vault 1'), findsNothing);
    });
  }

  testWidgets('hidden account credential detail fits one iOS line at 375pt', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await mount(tester, platform: TargetPlatform.iOS);
    await present(
      tester,
      _frame(flow: 'account', purpose: 'authorize'),
      vault: CredentialVaultLabel('Vault', 1),
    );
    const detail = "To show the account QR for Vault.";
    final paragraph = tester.renderObject<RenderParagraph>(find.text(detail));
    final boxes = paragraph.getBoxesForSelection(
      const TextSelection(baseOffset: 0, extentOffset: detail.length),
    );
    expect(boxes.map((box) => box.top).toSet(), hasLength(1));
    expect(
      tester.getRect(find.byType(VaultPinDots)).top,
      greaterThan(tester.getRect(find.text(detail)).bottom),
    );
    expect(tester.takeException(), isNull);
  });

  for (final reduced in [false, true]) {
    testWidgets(
      'credential entry and return animate paint only, reduced $reduced',
      (tester) async {
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            FakeAccessibilityFeatures(disableAnimations: reduced);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
        await mount(tester);
        final navigator = tester.state(find.byType(Navigator));
        await present(
          tester,
          _frame(flow: 'account', purpose: 'authorize', method: 'password'),
        );
        final entry = find
            .ancestor(
              of: find.byType(CredentialRouteForm),
              matching: find.byType(FadeTransition),
            )
            .first;
        expect(
          tester.widget<FadeTransition>(entry).opacity.value,
          reduced ? 1 : lessThan(1),
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          tester.widget<FadeTransition>(entry).opacity.value,
          greaterThan(0),
        );
        await tester.pump(const Duration(seconds: 1));
        final field = tester.widget<VaultSecretTextField>(
          find.byType(VaultSecretTextField),
        );
        await tester.tap(find.byType(VaultSecretTextField));
        await tester.pump();
        tester.testTextInput.enterText('PublicFixture1!');
        await tester.pump();
        final cancellation = controller.perform(CredentialAction.cancel);
        // Erasure precedes both the native cancellation and the return paint.
        expect(field.controller.isEmpty, isTrue);
        await cancellation;
        await tester.pump();
        expect(tester.testTextInput.hasAnyClients, isFalse);
        expect(find.byType(VaultSecretTextField), findsNothing);
        expect(find.byType(CredentialRouteForm), findsNothing);
        expect(tester.state(find.byType(Navigator)), same(navigator));
        final exit = tester.widget<FadeTransition>(
          find
              .descendant(
                of: find.byType(VaultBodyReveal),
                matching: find.byType(FadeTransition),
              )
              .first,
        );
        expect(exit.opacity.value, 1);
        expect(
          find.byKey(const ValueKey('credential-return-ground')),
          reduced ? findsNothing : findsOneWidget,
        );
        expect(find.byType(VaultRetiredSecretField), findsNothing);
        await tester.pumpAndSettle();
        expect(find.text('Underlying private route'), findsOneWidget);
      },
    );
  }

  for (final signingCase in [
    (
      header: CredentialSigningHeader.amount('1.2501 ZEC'),
      title: 'To sign 1.2501 ZEC',
    ),
    (
      header: CredentialSigningHeader.amount('0.0001 ZEC'),
      title: 'To sign 0.0001 ZEC',
    ),
    (
      header: CredentialSigningHeader.amount('0.0003 ZEC'),
      title: 'To sign 0.0003 ZEC',
    ),
    (
      header: CredentialSigningHeader.amount('0.0002 ZEC'),
      title: 'To sign 0.0002 ZEC',
    ),
    (header: const CredentialSigningHeader.vote(), title: 'To sign the vote'),
  ]) {
    testWidgets('signing displays the verified heading ${signingCase.title}', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      try {
        await mount(tester);
        await present(
          tester,
          _frame(flow: 'signing', purpose: 'authorize'),
          signingHeader: signingCase.header,
        );
        expect(find.text('Enter your PIN'), findsOneWidget);
        expect(find.bySemanticsLabel(signingCase.title), findsOneWidget);
        expect(find.text('To sign this request'), findsNothing);
        expect(find.byType(VaultPinKeypad), findsOneWidget);
      } finally {
        semantics.dispose();
      }
    });
  }

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final purpose in ['current', 'set', 'confirm']) {
      testWidgets(
        '${platform.name} change $purpose preserves Cancel or Confirm Back semantics',
        (tester) async {
          final semantics = tester.ensureSemantics();
          debugDefaultTargetPlatformOverride = platform;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          await mount(tester);
          await present(tester, _frame(flow: 'change', purpose: purpose));
          final back = purpose == 'confirm';
          final control = find.bySemanticsIdentifier(
            back ? VaultSemanticIds.actionBack : VaultSemanticIds.actionCancel,
          );
          expect(control, findsOneWidget);
          expect(
            find.bySemanticsIdentifier(
              back
                  ? VaultSemanticIds.actionCancel
                  : VaultSemanticIds.actionBack,
            ),
            findsNothing,
          );
          expect(tester.getSemantics(control).label, back ? 'Back' : 'Cancel');
          expect(
            find.byType(CloseButtonRound),
            back ? findsNothing : findsOneWidget,
          );
          expect(
            find.byType(BackChevron),
            back ? findsOneWidget : findsNothing,
          );
          expect(
            find.byIcon(
              back
                  ? platform == TargetPlatform.iOS
                        ? VaultIcons.back
                        : VaultIcons.backAndroid
                  : VaultIcons.close,
            ),
            findsOneWidget,
          );
          final scaffold = tester.widget<StepScaffold>(
            find.byType(StepScaffold),
          );
          expect(scaffold.navigationAtEnd, isFalse);
          expect(tester.getCenter(control).dx, lessThan(60));
          expect(tester.getSize(control), const Size(48, 48));
          await tester.tap(control);
          await _paint(tester);
          if (back) {
            expect(native.revokes, 0);
            expect(find.byType(CredentialRouteForm), findsOneWidget);
            await tester.tap(
              find.bySemanticsIdentifier(VaultSemanticIds.actionCancel),
            );
            await _paint(tester);
          }
          expect(native.revokes, 1);
          expect(find.byType(CredentialRouteForm), findsNothing);
          expect(native.submissions, isEmpty);
          semantics.dispose();
        },
      );
    }
  }

  for (final height in [812.0, 568.0]) {
    testWidgets(
      'duplicate PIN feedback remains readable at 200 percent / height=$height',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(375, height);
        tester.view.padding = const FakeViewPadding(top: 50, bottom: 34);
        tester.view.viewPadding = const FakeViewPadding(top: 50, bottom: 34);
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          tester.view.resetDevicePixelRatio();
          tester.view.resetPhysicalSize();
          tester.view.resetPadding();
          tester.view.resetViewPadding();
          tester.platformDispatcher.clearTextScaleFactorTestValue();
        });
        await mount(tester);
        await present(tester, {
          ..._frame(
            flow: 'setupCreate',
            purpose: 'set',
            actions: const ['back'],
          ),
          'feedback': 'duplicate',
        });
        await activate(tester);
        await tester.pumpAndSettle();
        final feedback = find.text(
          'Another vault uses this PIN. Choose a different PIN.',
        );
        await tester.ensureVisible(feedback);
        await tester.pumpAndSettle();
        final scroll = find.descendant(
          of: find.byType(CredentialRouteForm),
          matching: find.byType(CustomScrollView),
        );
        final viewport = tester.getRect(scroll);
        final message = tester.getRect(feedback);
        expect(message.top, greaterThanOrEqualTo(viewport.top));
        expect(message.bottom, lessThanOrEqualTo(viewport.bottom));
        final zero = find.bySemanticsIdentifier('vault.credential.pin.key.0');
        await tester.ensureVisible(zero);
        await tester.pumpAndSettle();
        expect(tester.getSize(zero).shortestSide, greaterThanOrEqualTo(44));
        expect(tester.getRect(zero).bottom, lessThanOrEqualTo(height - 34));
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final scenario in [
    (name: 'unlock', frame: _frame()),
    (
      name: 'set',
      frame: _frame(
        flow: 'setupCreate',
        purpose: 'set',
        actions: const ['back'],
      ),
    ),
    (
      name: 'confirm',
      frame: _frame(
        flow: 'setupRestore',
        purpose: 'confirm',
        actions: const ['back'],
      ),
    ),
    (
      name: 'current',
      frame: _frame(
        flow: 'change',
        purpose: 'current',
        actions: const ['back'],
      ),
    ),
    (
      name: 'remove',
      frame: _frame(
        flow: 'removal',
        purpose: 'delete',
        actions: const ['cancel'],
      ),
    ),
    (
      name: 'sign',
      frame: _frame(
        flow: 'signing',
        purpose: 'authorize',
        actions: const ['cancel'],
        signing: {'kind': 'amount', 'display': '0.0003 ZEC'},
      ),
    ),
  ]) {
    for (final largeText in [false, true]) {
      testWidgets(
        '12 mini PIN fits or retains accessible scrolling: ${scenario.name} / large=$largeText',
        (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = largeText
              ? const Size(375, 568)
              : const Size(375, 812);
          tester.view.padding = const FakeViewPadding(top: 50, bottom: 34);
          tester.view.viewPadding = const FakeViewPadding(top: 50, bottom: 34);
          if (largeText) tester.platformDispatcher.textScaleFactorTestValue = 2;
          addTearDown(() {
            debugDefaultTargetPlatformOverride = null;
            tester.view.resetDevicePixelRatio();
            tester.view.resetPhysicalSize();
            tester.view.resetPadding();
            tester.view.resetViewPadding();
            tester.platformDispatcher.clearTextScaleFactorTestValue();
          });
          await mount(tester);
          await present(tester, scenario.frame);
          await activate(tester);
          await tester.pumpAndSettle();
          final scroll = find.descendant(
            of: find.byType(CredentialRouteForm),
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is Scrollable &&
                  axisDirectionToAxis(widget.axisDirection) == Axis.vertical,
            ),
          );
          final position = tester.state<ScrollableState>(scroll).position;
          if (largeText) {
            expect(position.maxScrollExtent, greaterThan(0));
            await tester.drag(scroll, const Offset(0, -1200));
            await tester.pumpAndSettle();
          } else {
            expect(
              position.maxScrollExtent,
              closeTo(0, .01),
              reason:
                  'viewport=${position.viewportDimension}, '
                  'keypad=${tester.getSize(find.byType(VaultPinKeypad)).height}',
            );
          }
          final key = find.bySemanticsIdentifier('vault.credential.pin.key.0');
          expect(tester.getSize(key).shortestSide, greaterThanOrEqualTo(44));
          expect(
            tester.getRect(key).bottom,
            lessThanOrEqualTo(largeText ? 568 - 34 : 812 - 34),
          );
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final flow in [CredentialFlow.setupCreate, CredentialFlow.change]) {
      for (final reduced in [false, true]) {
        testWidgets(
          '${platform.name} ${flow.name} PIN confirmation mismatch returns to Set and accepts a new PIN (reduced motion: $reduced)',
          (tester) async {
            debugDefaultTargetPlatformOverride = platform;
            tester.view
              ..devicePixelRatio = 1
              ..physicalSize = const Size(390, 844);
            tester.platformDispatcher.accessibilityFeaturesTestValue =
                FakeAccessibilityFeatures(disableAnimations: reduced);
            final messenger = tester.binding.defaultBinaryMessenger;
            final haptics = <Object?>[];
            messenger.setMockMethodCallHandler(SystemChannels.platform, (
              call,
            ) async {
              if (call.method == 'HapticFeedback.vibrate') {
                haptics.add(call.arguments);
              }
              return null;
            });
            addTearDown(() {
              messenger.setMockMethodCallHandler(SystemChannels.platform, null);
              tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
              tester.view.reset();
              debugDefaultTargetPlatformOverride = null;
            });

            final changing = flow == CredentialFlow.change;
            context = CredentialContext(
              flow,
              vault: changing ? CredentialVaultLabel('Vault', 1) : null,
            );
            await mount(tester, platform: platform);
            // Only the native boundary is simulated. Compare the actual keypad
            // payloads and discard the candidate after each confirmation.
            var purpose = changing
                ? CredentialPurpose.current
                : CredentialPurpose.set;
            Uint8List? candidate;
            final commits = <bool>[];
            native.onSubmit = (operation, commit) async {
              commits.add(commit);
              final digits = submissions.last['primary']! as Uint8List;
              var feedback = CredentialFeedback.none;
              switch (purpose) {
                case CredentialPurpose.current:
                  purpose = CredentialPurpose.set;
                case CredentialPurpose.set:
                  candidate = digits;
                  purpose = CredentialPurpose.confirm;
                case CredentialPurpose.confirm:
                  final matches = listEquals(candidate, digits);
                  candidate = null;
                  if (matches) {
                    return CredentialDone(
                      operation,
                      CredentialResult(
                        CredentialOutcome.completed,
                        changing ? '0100000000000000' : null,
                        false,
                        null,
                      ),
                    );
                  }
                  purpose = CredentialPurpose.set;
                  feedback = CredentialFeedback.confirmationMismatch;
                default:
                  fail('Unexpected PIN prompt');
              }
              return native.need(
                operation,
                purpose: purpose,
                feedback: feedback,
              );
            };
            final id = '1'.padLeft(64, '0');
            final result = controller.run(
              id,
              flow,
              () async => native.need(id, purpose: purpose),
            );
            await tester.pumpAndSettle();
            Future<void> type(String digits) async {
              for (final digit in digits.split('')) {
                await tester.tap(find.text(digit));
                await tester.pump();
              }
              await tester.pump();
            }

            Future<void> checkSetupEdge() async {
              if (changing || platform != TargetPlatform.iOS) return;
              final frame = controller.frame;
              await tester.dragFrom(const Offset(2, 320), const Offset(160, 0));
              await tester.pumpAndSettle();
              expect(controller.frame, same(frame));
              expect(native.revokes, 0);
            }

            final current = find.text('Enter your current PIN');
            final set = find.text('Set a PIN');
            final confirm = find.text('Confirm PIN');
            final message = find.text('PINs didn’t match. Try again.');
            final dots = find.byType(VaultPinDots);
            if (changing) {
              expect(current, findsOneWidget);
              await type('246810');
            }
            expect(set, findsOneWidget);
            await checkSetupEdge();
            await type('123456');
            expect(confirm, findsOneWidget);
            await checkSetupEdge();
            expect(message, findsNothing);
            await type('12345');
            expect(tester.widget<VaultPinDots>(dots).length, 5);
            haptics.clear();
            await type('7');
            expect(set, findsOneWidget);
            expect(current, findsNothing);
            expect(confirm, findsNothing);
            expect(message, findsOneWidget);
            expect(
              tester.widget<Text>(message).style!.color,
              tester.element(message).colors.danger,
            );
            expect(tester.widget<VaultPinDots>(dots).length, 0);
            expect(tester.widget<VaultPinDots>(dots).error, isTrue);
            final fills = tester
                .widgetList<Container>(
                  find.descendant(of: dots, matching: find.byType(Container)),
                )
                .map((dot) => (dot.decoration! as BoxDecoration).color);
            expect(
              fills,
              List.filled(6, tester.element(dots).colors.surfacePressed),
            );
            final center = tester.getCenter(dots).dx;
            await tester.pump(const Duration(milliseconds: 32));
            expect(
              tester.getCenter(dots).dx - center,
              reduced ? equals(0) : greaterThan(0),
            );
            await tester.pump(const Duration(milliseconds: 64));
            expect(
              tester.getCenter(dots).dx - center,
              reduced ? equals(0) : lessThan(0),
            );
            final warning = platform == TargetPlatform.iOS
                ? 'HapticFeedbackType.warningNotification'
                : 'HapticFeedbackType.heavyImpact';
            expect(haptics.where((value) => value == warning), hasLength(1));

            await type('6');
            expect(message, findsNothing);
            expect(tester.widget<VaultPinDots>(dots).length, 1);
            expect(tester.widget<VaultPinDots>(dots).error, isFalse);
            await type('54321');
            expect(confirm, findsOneWidget);
            await type('654321');
            await tester.pumpAndSettle();
            expect(dots, findsNothing);
            expect(find.text('Underlying private route'), findsOneWidget);
            expect((await result).outcome, CredentialOutcome.completed);
            expect(commits, [if (changing) false, true, true, true, true]);
            expect(submissions.map((entry) => entry['primary']), [
              if (changing) '246810'.codeUnits,
              '123456'.codeUnits,
              '123457'.codeUnits,
              '654321'.codeUnits,
              '654321'.codeUnits,
            ]);
            expect(native.revokes, 0);
          },
        );
      }
    }

    for (final exit in ['retry', 'background', 'privacy']) {
      testWidgets('${platform.name} submitted password checks clear on $exit', (
        tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final pending = Completer<CredentialStep>();
        native.onSubmit = (_, _) => pending.future;
        await mount(tester);
        await present(
          tester,
          _frame(flow: 'setupCreate', purpose: 'set', method: 'password'),
        );
        tester.testTextInput.enterText('PublicFixture1!');
        await tester.testTextInput.receiveAction(TextInputAction.next);
        await _paint(tester);
        tester.testTextInput.enterText('PublicFixture1!');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await _paint(tester);
        List<CheckState> checks() => tester
            .widgetList<StatusGlyph>(find.byType(StatusGlyph))
            .map((glyph) => glyph.state)
            .toList();
        expect(checks(), [CheckState.ok, CheckState.ok, CheckState.ok]);
        if (exit == 'retry') {
          pending.complete(
            native.need(
              '1'.padLeft(64, '0'),
              purpose: CredentialPurpose.set,
              method: CredentialMethod.password,
              feedback: CredentialFeedback.duplicate,
            ),
          );
        } else if (exit == 'privacy') {
          controller.clearForPrivacy();
        } else {
          controller.setForeground(false);
          await _paint(tester);
          controller.setForeground(true);
        }
        await _paint(tester);
        expect(checks().where((state) => state == CheckState.ok), isEmpty);
        expect(tester.takeException(), isNull);
      });
    }
    for (final state in ['empty', 'mismatching', 'matching']) {
      testWidgets('${platform.name} password match guidance: $state', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
        });
        await mount(tester);
        await present(
          tester,
          _frame(
            flow: 'setupCreate',
            purpose: 'set',
            method: 'password',
            actions: const ['back'],
          ),
        );
        await activate(tester);
        expect(
          find.bySemanticsLabel('Both entries match, not met'),
          findsOneWidget,
        );
        if (state != 'empty') {
          tester.testTextInput.enterText('PublicFixture1!');
          await _paint(tester);
          await tester.testTextInput.receiveAction(TextInputAction.next);
          await _paint(tester);
          tester.testTextInput.enterText(
            state == 'matching' ? 'PublicFixture1!' : 'OtherFixture2!',
          );
          await _paint(tester);
        }
        final ready = state == 'matching';
        expect(
          find.bySemanticsLabel(
            'Both entries match, ${ready ? 'met' : 'not met'}',
          ),
          findsOneWidget,
        );
        expect(find.text('8–64 characters'), findsOneWidget);
        expect(
          find.text('English letters, numbers and symbols'),
          findsOneWidget,
        );
        final submit = find.descendant(
          of: find.byType(CredentialRouteForm),
          matching: find.byType(VaultButton),
        );
        expect(tester.widget<VaultButton>(submit).onPressed != null, ready);
        expect(submissions, isEmpty);
        if (ready) {
          final primary = tester.widget<VaultSecretTextField>(
            find.byType(VaultSecretTextField).first,
          );
          primary.focusNode!.requestFocus();
          await _paint(tester);
          tester.testTextInput.enterText('OtherFixture2!');
          await _paint(tester);
          expect(
            find.bySemanticsLabel('Both entries match, not met'),
            findsOneWidget,
          );
          expect(tester.widget<VaultButton>(submit).onPressed, isNull);
          tester.testTextInput.enterText('');
          await _paint(tester);
          expect(
            find.bySemanticsLabel('Both entries match, not met'),
            findsOneWidget,
          );
        }
        expect(actions, isEmpty);
        expect(submissions, isEmpty);
        semantics.dispose();
      });
    }
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final setup in [false, true]) {
      testWidgets(
        '${platform.name} Option B keeps cards fixed while body and dock follow keyboard setup=$setup',
        (tester) async {
          debugDefaultTargetPlatformOverride = platform;
          tester.view
            ..devicePixelRatio = 1
            ..physicalSize = const Size(375, 812)
            ..padding = const FakeViewPadding(top: 50, bottom: 34)
            ..viewPadding = const FakeViewPadding(top: 50, bottom: 34);
          addTearDown(() {
            tester.view.reset();
            debugDefaultTargetPlatformOverride = null;
          });
          await mount(tester);
          await present(
            tester,
            _frame(
              flow: setup ? 'setupCreate' : 'unlock',
              purpose: setup ? 'set' : 'unlock',
              method: 'password',
              actions: setup ? const ['back'] : const ['switchToPin'],
            ),
          );
          await activate(tester);
          final title = find.byType(CredentialTitle);
          final restingTitleTop = tester.getRect(title).top;
          await announceKeyboardFrame(tester, startInset: 0, endInset: 340);
          double? markTravel;
          for (final t in [0.0, .125, .25, .5, .75, .875, 1.0]) {
            tester.view.viewInsets = FakeViewPadding(bottom: 340 * t);
            await _paint(tester, settleKeyboard: false);
            for (final field in find.byType(VaultSecretTextField).evaluate()) {
              expect(
                tester.getSize(find.byWidget(field.widget)).height,
                closeTo(76, .01),
              );
            }
            if (!setup) {
              final mark = tester
                  .widget<VaultLogoMetal>(
                    find.descendant(
                      of: find.byType(CredentialRouteForm),
                      matching: find.byType(VaultLogoMetal),
                    ),
                  )
                  .size;
              if (t > 0) markTravel ??= (56 - mark) / t;
              expect(mark, inInclusiveRange(36, 56));
              expect(
                mark,
                closeTo(56 - (markTravel ?? 0) * t, .01),
                reason: 'Fit-based compression follows the same IME progress.',
              );
            } else {
              expect(
                tester.getRect(title).top,
                inInclusiveRange(restingTitleTop - 16, restingTitleTop),
                reason:
                    'Paired forms spend only the missing heading inset '
                    'to preserve the field and rule spacing above the IME.',
              );
            }
            expect(tester.takeException(), isNull);
          }
          if (setup) {
            await tester.testTextInput.receiveAction(TextInputAction.next);
            await _paint(tester);
            expect(find.text('Both entries match'), findsOneWidget);
            final rule = tester.getRect(find.text('Both entries match'));
            final action = tester.getRect(
              find.descendant(
                of: find.byType(CredentialRouteForm),
                matching: find.byType(VaultButton),
              ),
            );
            expect(rule.bottom, lessThanOrEqualTo(action.top - 4));
          }
          await announceKeyboardFrame(tester, startInset: 340, endInset: 0);
          for (final t in [.875, .5, .25, 0.0]) {
            tester.view.viewInsets = FakeViewPadding(bottom: 340 * t);
            await _paint(tester, settleKeyboard: false);
            expect(
              tester.getSize(find.byType(VaultSecretTextField).first).height,
              closeTo(76, .01),
            );
          }
          expect(tester.getRect(title).top, closeTo(restingTitleTop, .01));
        },
      );
    }
    for (final scenario in [
      'rising keyboard',
      'initial inset',
      'refocus',
      'confirmation',
      'confirmation at 200%',
      'enlarged text',
      'resized window',
    ]) {
      testWidgets(
        '${platform.name} automatically reveals the whole focused password above the dock: $scenario',
        (tester) async {
          final semantics = tester.ensureSemantics();
          debugDefaultTargetPlatformOverride = platform;
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = const Size(375, 812);
          tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
          tester.view.viewPadding = const FakeViewPadding(top: 44, bottom: 34);
          if (scenario == 'enlarged text' ||
              scenario == 'confirmation at 200%') {
            tester.platformDispatcher.textScaleFactorTestValue = 2;
          }
          addTearDown(() {
            debugDefaultTargetPlatformOverride = null;
            tester.view.resetDevicePixelRatio();
            tester.view.resetPhysicalSize();
            tester.view.resetPadding();
            tester.view.resetViewPadding();
            tester.view.resetViewInsets();
            tester.platformDispatcher.clearTextScaleFactorTestValue();
          });
          try {
            await mount(tester);
            if (scenario == 'initial inset') {
              tester.view.viewInsets = const FakeViewPadding(bottom: 340);
            }
            await present(
              tester,
              _frame(
                flow: scenario.startsWith('confirmation')
                    ? 'setupCreate'
                    : 'unlock',
                purpose: scenario.startsWith('confirmation') ? 'set' : 'unlock',
                method: 'password',
                actions: scenario.startsWith('confirmation')
                    ? const ['back']
                    : const ['switchToPin'],
              ),
            );
            await activate(tester);
            final clients = tester.testTextInput.log
                .where((call) => call.method == 'TextInput.setClient')
                .length;
            if (scenario != 'initial inset') {
              tester.view.viewInsets = const FakeViewPadding(bottom: 340);
              await _paint(tester);
            }
            if (scenario == 'resized window') {
              tester.view.physicalSize = const Size(320, 740);
              await _paint(tester);
            }
            if (scenario == 'refocus') {
              final focus = tester
                  .widget<VaultSecretTextField>(
                    find.byType(VaultSecretTextField),
                  )
                  .focusNode!;
              focus.unfocus();
              await _paint(tester);
              focus.requestFocus();
              await _paint(tester);
            }
            if (scenario.startsWith('confirmation')) {
              await tester.testTextInput.receiveAction(TextInputAction.next);
              await _paint(tester);
            }
            await tester.pumpAndSettle();
            // No actor ensureVisible/drag: focus and metrics must reveal it.
            final focusedField = scenario.startsWith('confirmation')
                ? find.byType(VaultSecretTextField).last
                : find.byType(VaultSecretTextField).first;
            final field = tester.getRect(focusedField);
            final scrollable = Scrollable.of(
              tester.element(focusedField),
              axis: Axis.vertical,
            );
            final viewport = tester.getRect(find.byWidget(scrollable.widget));
            const lowerClearance = 12.0;
            final dock = tester.getRect(
              find.descendant(
                of: find.byType(CredentialRouteForm),
                matching: find.byType(Dock),
              ),
            );
            expect(viewport.bottom, closeTo(dock.top, .01));
            expect(field.top, greaterThanOrEqualTo(viewport.top));
            expect(
              field.bottom,
              lessThanOrEqualTo(viewport.bottom - lowerClearance),
            );
            expect(
              dock.bottom,
              closeTo(tester.view.physicalSize.height - 340, .01),
            );
            if (scenario == 'confirmation') {
              final rule = tester.getRect(find.text('Both entries match'));
              expect(rule.top, greaterThan(field.bottom));
              expect(
                rule.bottom,
                lessThanOrEqualTo(dock.top),
                reason: 'Consume empty space down to the dock, whose action has 4pt top padding.',
              );
            }
            if (scenario == 'rising keyboard' ||
                scenario == 'initial inset' ||
                scenario == 'refocus') {
              final logo = tester.getRect(
                find.descendant(
                  of: find.byType(CredentialRouteForm),
                  matching: find.byType(VaultLogoMetal),
                ),
              );
              expect(logo.top, greaterThanOrEqualTo(viewport.top));
              expect(logo.bottom, lessThan(field.top));
            }
            if (scenario == 'confirmation at 200%') {
              // Large text can exceed the focused-input viewport. Guidance
              // still scrolls into the reserved body without retiring input.
              await tester.ensureVisible(find.text('Both entries match'));
              await tester.pumpAndSettle();
              final rule = tester.getRect(find.text('Both entries match'));
              expect(rule.top, greaterThanOrEqualTo(viewport.top));
              expect(
                rule.bottom,
                lessThanOrEqualTo(viewport.bottom - lowerClearance),
              );
              expect(
                tester
                    .widget<VaultSecretTextField>(focusedField)
                    .focusNode!
                    .hasFocus,
                isTrue,
              );
            }
            if (!scenario.startsWith('confirmation') && scenario != 'refocus') {
              expect(
                tester.testTextInput.log
                    .where((call) => call.method == 'TextInput.setClient')
                    .length,
                clients,
              );
            }
            if (scenario == 'enlarged text') {
              final position = Scrollable.of(
                tester.element(find.byType(VaultSecretTextField)),
                axis: Axis.vertical,
              ).position;
              expect(position.pixels, greaterThan(0));
              position.jumpTo(0);
              await _paint(tester);
              // Reading keeps the chosen offset until the next real edit.
              expect(position.pixels, 0);
              tester.testTextInput.enterText('P');
              await _paint(tester);
              final revealed = tester.getRect(focusedField);
              expect(revealed.top, closeTo(viewport.top + 8, .01));
              expect(
                revealed.bottom,
                lessThanOrEqualTo(dock.top - lowerClearance),
              );
              tester.testTextInput.enterText('PublicFixture1!');
              await _paint(tester);
              expect(tester.getRect(focusedField), revealed);
              expect(submissions, isEmpty);
            }
            expect(tester.takeException(), isNull);
          } finally {
            semantics.dispose();
          }
        },
      );
    }
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final target in ['primary', 'confirmation', 'refocus']) {
      for (final scale in [1.0, 2.0]) {
        testWidgets(
          '${platform.name} setup password heading never straddles the pinned header on $target focus at ${scale}x',
          (tester) async {
            debugDefaultTargetPlatformOverride = platform;
            tester.view
              ..devicePixelRatio = 1
              ..physicalSize = const Size(375, 812)
              ..padding = const FakeViewPadding(top: 47, bottom: 34)
              ..viewPadding = const FakeViewPadding(top: 47, bottom: 34);
            tester.platformDispatcher.textScaleFactorTestValue = scale;
            addTearDown(() {
              debugDefaultTargetPlatformOverride = null;
              tester.view.reset();
              tester.platformDispatcher.clearTextScaleFactorTestValue();
            });
            await mount(tester);
            await present(
              tester,
              _frame(
                flow: 'setupCreate',
                purpose: 'set',
                method: 'password',
                actions: const ['back'],
              ),
            );
            await activate(tester);
            tester.view.viewInsets = const FakeViewPadding(bottom: 344);
            await _paint(tester);
            final fields = find.byType(VaultSecretTextField);
            if (target == 'confirmation') {
              await tester.testTextInput.receiveAction(TextInputAction.next);
            } else if (target == 'refocus') {
              final focus = tester
                  .widget<VaultSecretTextField>(fields.first)
                  .focusNode!;
              focus.unfocus();
              await _paint(tester);
              focus.requestFocus();
            }
            await _paint(tester);
            await tester.pumpAndSettle();
            final focused = target == 'confirmation'
                ? fields.last
                : fields.first;
            final scroll = Scrollable.of(
              tester.element(focused),
              axis: Axis.vertical,
            );
            final viewport = tester.getRect(find.byWidget(scroll.widget));
            final title = tester.getRect(find.text('Set a password'));
            expect(
              title.top >= viewport.top - .01 ||
                  title.bottom <= viewport.top + .01,
              isTrue,
              reason:
                  'The complete title stays below the header or scrolls past it: $title / $viewport',
            );
            final field = tester.getRect(focused);
            expect(field.top, greaterThanOrEqualTo(viewport.top));
            expect(field.bottom, lessThanOrEqualTo(viewport.bottom - 12));
            if (scale == 1 && target == 'confirmation') {
              expect(
                tester.getRect(find.text('Both entries match')).bottom,
                lessThanOrEqualTo(viewport.bottom),
                reason:
                    'Rules remain fully above the dock and its 4pt action gap.',
              );
            }
            expect(tester.testTextInput.hasAnyClients, isTrue);
            expect(actions, isEmpty);
            expect(submissions, isEmpty);
            expect(tester.takeException(), isNull);
          },
        );
      }
    }

    testWidgets(
      '${platform.name} current password keeps its full mark when gaps and top-bar room suffice',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(375, 812)
          ..padding = const FakeViewPadding(top: 47, bottom: 34)
          ..viewPadding = const FakeViewPadding(top: 47, bottom: 34);
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          tester.view.reset();
        });
        await mount(tester);
        await present(
          tester,
          _frame(
            flow: 'change',
            purpose: 'current',
            method: 'password',
            actions: const ['cancel'],
          ),
        );
        await activate(tester);
        final mark = find.descendant(
          of: find.byType(CredentialRouteForm),
          matching: find.byType(VaultLogoMetal),
        );
        expect(tester.getSize(mark).height, 56);
        tester.view.viewInsets = const FakeViewPadding(bottom: 344);
        await _paint(tester);
        await tester.pumpAndSettle();
        final logo = tester.getRect(mark);
        final title = tester.getRect(find.text('Enter your current password'));
        expect(logo.height, 56);
        expect(title.top - logo.bottom, closeTo(12, .01));
        expect(actions, isEmpty);
        expect(submissions, isEmpty);
        tester.view.viewInsets = const FakeViewPadding();
        await _paint(tester);
        expect(tester.getSize(mark).height, 56);
        expect(tester.takeException(), isNull);
      },
    );

    for (final target in ['header', 'title', 'back']) {
      testWidgets(
        '${platform.name} confirmation focus clears on $target without consuming navigation',
        (tester) async {
          final semantics = tester.ensureSemantics();
          debugDefaultTargetPlatformOverride = platform;
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = const Size(375, 812);
          tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
          tester.view.viewPadding = const FakeViewPadding(top: 44, bottom: 34);
          tester.view.viewInsets = const FakeViewPadding(bottom: 340);
          addTearDown(() {
            debugDefaultTargetPlatformOverride = null;
            tester.view.reset();
          });
          try {
            await mount(tester);
            await present(
              tester,
              _frame(
                flow: 'setupCreate',
                purpose: 'set',
                method: 'password',
                actions: [target == 'back' ? 'back' : 'cancel'],
              ),
            );
            await activate(tester);
            await tester.testTextInput.receiveAction(TextInputAction.next);
            await _paint(tester);
            final input = find.bySemanticsIdentifier(
              VaultSemanticIds.credentialPasswordConfirmation,
            );
            final focus = tester
                .widget<VaultSecretTextField>(
                  find.byType(VaultSecretTextField).last,
                )
                .focusNode!;
            expect(focus.hasFocus, isTrue);
            expect(
              tester
                  .getSemantics(input)
                  .getSemanticsData()
                  .flagsCollection
                  .isFocused,
              ui.Tristate.isTrue,
            );
            if (target == 'header') {
              // Pinned progress/header, outside the scrolling password body.
              await tester.tapAt(const Offset(187, 70));
            } else if (target == 'title') {
              await tester.tap(find.text('Set a password'));
            } else {
              await tester.tap(
                find.bySemanticsIdentifier(
                  target == 'back'
                      ? VaultSemanticIds.actionBack
                      : VaultSemanticIds.actionCancel,
                ),
              );
            }
            await _paint(tester);
            expect(focus.hasFocus, isFalse);
            expect(tester.testTextInput.hasAnyClients, isFalse);
            if (target == 'back' || target == 'cancel') {
              expect(native.revokes, 1);
              expect(find.byType(VaultSecretTextField), findsNothing);
            } else {
              expect(actions, isEmpty);
              expect(
                tester
                    .getSemantics(input)
                    .getSemanticsData()
                    .flagsCollection
                    .isFocused,
                ui.Tristate.isFalse,
              );
              expect(find.byType(VaultSecretTextField), findsNWidgets(2));
            }
            expect(submissions, isEmpty);
          } finally {
            semantics.dispose();
          }
        },
      );
    }

    testWidgets(
      '${platform.name} password dock rides above IME and returns after outside dismissal',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(375, 812);
        tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
        tester.view.viewPadding = const FakeViewPadding(top: 44, bottom: 34);
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          tester.view.reset();
        });
        await mount(tester);
        await present(
          tester,
          _frame(method: 'password', actions: const ['switchToPin']),
        );
        await activate(tester);
        await tester.pump(const Duration(milliseconds: 320));
        final submit = find.descendant(
          of: find.byType(CredentialRouteForm),
          matching: find.byType(VaultButton),
        );
        final before = tester.getRect(submit);
        expect(before.width, 327);
        tester.testTextInput.enterText('PublicFixture1!');
        tester.view.padding = const FakeViewPadding(top: 44);
        tester.view.viewInsets = const FakeViewPadding(bottom: 340);
        await _paint(tester);
        await tester.pumpAndSettle();
        expect(tester.getRect(submit).width, before.width);
        expect(
          tester.getRect(find.bySemanticsLabel('Use a 6-digit PIN')).bottom,
          closeTo(812 - 340 - 12, .01),
        );
        final field = find.byType(VaultSecretTextField);
        expect(tester.getRect(field).bottom, lessThanOrEqualTo(812 - 340 - 12));
        final scrollable = Scrollable.of(
          tester.element(field),
          axis: Axis.vertical,
        );
        final viewport = tester.getRect(find.byWidget(scrollable.widget));
        await tester.tapAt(Offset(4, viewport.top + 4));
        await _paint(tester);
        expect(tester.testTextInput.hasAnyClients, isFalse);
        expect(field, findsOneWidget);
        expect(
          tester.widget<VaultSecretTextField>(field).controller.length,
          15,
        );
        expect(actions, isEmpty);
        expect(submissions, isEmpty);
        tester.view.viewInsets = const FakeViewPadding();
        tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
        await _paint(tester);
        await tester.pumpAndSettle();
        expect(tester.getRect(submit), before);
        expect(tester.takeException(), isNull);
      },
    );

    for (final scale in [1.0, 2.0]) {
      testWidgets(
        '${platform.name} checking keeps password card geometry after removing input at ${scale}x',
        (tester) async {
          debugDefaultTargetPlatformOverride = platform;
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = const Size(375, 812);
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(() {
            debugDefaultTargetPlatformOverride = null;
            tester.view.resetDevicePixelRatio();
            tester.view.resetPhysicalSize();
            tester.platformDispatcher.clearTextScaleFactorTestValue();
          });
          await mount(tester);
          await present(
            tester,
            _frame(
              flow: 'setupCreate',
              purpose: 'set',
              method: 'password',
              actions: const ['back'],
            ),
          );
          await activate(tester);
          final fields = find.byType(VaultSecretTextField);
          final before = [
            tester.getSize(fields.first),
            tester.getSize(fields.last),
          ];
          tester.testTextInput.enterText('PublicFixture1!');
          await tester.testTextInput.receiveAction(TextInputAction.next);
          await _paint(tester);
          tester.testTextInput.enterText('PublicFixture1!');
          await tester.testTextInput.receiveAction(TextInputAction.done);
          await _paint(tester);
          expect(fields, findsNothing);
          expect(tester.testTextInput.hasAnyClients, isFalse);
          expect(
            tester
                .widgetList<StatusGlyph>(find.byType(StatusGlyph))
                .map((glyph) => glyph.state),
            [CheckState.ok, CheckState.ok, CheckState.ok],
            reason: 'The submitted mask keeps the already satisfied checklist',
          );
          for (final (index, label) in ['Password', 'Enter it again'].indexed) {
            final card = find
                .ancestor(
                  of: find.text(label),
                  matching: find.byType(Container),
                )
                .first;
            expect(tester.getSize(card), before[index]);
          }
          expect(find.text('Show'), findsNothing);
          expect(submissions, hasLength(1));
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final (flow, purpose) in const [
      ('unlock', 'unlock'),
      ('setupCreate', 'set'),
      ('setupRestore', 'set'),
      ('change', 'current'),
      ('change', 'set'),
      ('signing', 'authorize'),
      ('account', 'authorize'),
      ('removal', 'delete'),
      ('biometricRemoval', 'authorize'),
      ('signingPolicy', 'authorize'),
    ]) {
      testWidgets(
        '${platform.name} $flow $purpose keeps invalid-format passwords editable before native submission',
        (tester) async {
          debugDefaultTargetPlatformOverride = platform;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          await mount(tester);
          await present(
            tester,
            _frame(
              flow: flow,
              purpose: purpose,
              method: 'password',
              actions: flow == 'unlock'
                  ? const ['switchToPin']
                  : const ['back'],
              signing: flow == 'signing'
                  ? {'kind': 'amount', 'display': '1.25 ZEC'}
                  : null,
            ),
          );
          await activate(tester);
          final combined = purpose == 'set';
          final fields = find.byType(VaultSecretTextField);
          final submit = find.descendant(
            of: find.byType(CredentialRouteForm),
            matching: find.byType(VaultButton),
          );
          Future<void> enterAt(int index, String fixture) async {
            await tester.ensureVisible(fields.at(index));
            await tester.tap(fields.at(index));
            tester.testTextInput.enterText(fixture);
            await _paint(tester);
          }

          Future<void> staysEditable() async {
            expect(tester.widget<VaultButton>(submit).onPressed, isNull);
            await tester.testTextInput.receiveAction(TextInputAction.done);
            await _paint(tester);
            expect(submissions, isEmpty);
            expect(fields, findsNWidgets(combined ? 2 : 1));
            expect(tester.testTextInput.hasAnyClients, isTrue);
          }

          if (combined) await enterAt(1, 'OtherFixture2!');
          for (final fixture in ['1234567!', 'Password!', 'Password1']) {
            await enterAt(0, fixture);
            if (combined) {
              tester
                  .widget<VaultSecretTextField>(fields.last)
                  .focusNode!
                  .requestFocus();
              await _paint(tester);
            }
            await staysEditable();
          }
          await enterAt(0, 'PublicFixture1!');
          if (combined) {
            for (final fixture in ['1234567!', 'Password!', 'Password1']) {
              await enterAt(1, fixture);
              await staysEditable();
            }
            await enterAt(1, 'OtherFixture2!');
            await staysEditable();
            await enterAt(1, 'PublicFixture1!');
          }
          expect(tester.widget<VaultButton>(submit).onPressed, isNotNull);
          await tester.testTextInput.receiveAction(TextInputAction.done);
          await _paint(tester);
          expect(submissions, hasLength(1));
          expect(submissions.single['primary'], 'PublicFixture1!'.codeUnits);
          if (combined) {
            expect(
              submissions.single['confirmation'],
              'PublicFixture1!'.codeUnits,
            );
          }
          expect(fields, findsNothing);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets(
    'static PIN roles drive actual controls without credential values in IDs',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await mount(tester);
        await present(tester, _frame());
        expect(
          find.bySemanticsIdentifier(VaultSemanticIds.screenCredential),
          findsOneWidget,
        );
        expect(
          find.bySemanticsIdentifier(VaultSemanticIds.credentialPinDelete),
          findsNothing,
        );
        await activate(tester);
        await tester.ensureVisible(
          find.bySemanticsIdentifier(VaultSemanticIds.credentialPinKeys[2]),
        );
        await tester.tap(
          find.bySemanticsIdentifier(VaultSemanticIds.credentialPinKeys[2]),
        );
        await _paint(tester);
        expect(
          tester.widget<VaultPinDots>(find.byType(VaultPinDots)).length,
          1,
        );
        expect(
          find.bySemanticsIdentifier(VaultSemanticIds.credentialPinDelete),
          findsOneWidget,
        );
        expect(submissions, isEmpty);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'static password role drives the real editor and excludes its value',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await mount(tester);
        await present(
          tester,
          _frame(method: 'password', actions: const ['switchToPin']),
        );
        await activate(tester);
        final field = find.bySemanticsIdentifier(
          VaultSemanticIds.credentialPasswordPrimary,
        );
        expect(field, findsOneWidget);
        await tester.tap(field);
        tester.testTextInput.enterText('PublicFixture1!');
        await tester.pump();
        expect(tester.getSemantics(field).getSemanticsData().value, isEmpty);
        expect(
          find.bySemanticsIdentifier(
            VaultSemanticIds.credentialPasswordConfirmation,
          ),
          findsNothing,
        );
        expect(
          find.bySemanticsIdentifier(VaultSemanticIds.credentialSubmit),
          findsOneWidget,
        );
      } finally {
        semantics.dispose();
      }
    },
  );
}
