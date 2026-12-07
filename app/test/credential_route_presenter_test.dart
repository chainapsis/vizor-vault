import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/widgets/vault_logo.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/native/secret_route_contract.dart';
import 'package:vizor_vault/features/wallet/widgets/pin_entry_widgets.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_form.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_heading_layout.dart';

import 'support/connection_state_fake.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/keyboard_geometry_fixture.dart';

const _codec = StandardMethodCodec();
const _shared = MethodChannel('com.keplr.vizor.vault/native');
const _identity = {'version': 1, 'id': 1, 'generation': 1, 'revision': 1};
Map<String, Object?> _frame({
  String flow = 'unlock',
  String purpose = 'unlock',
  String method = 'pin',
  List<String> actions = const ['switchToPassword'],
  Map<String, Object?>? signing,
}) => {
  ..._identity,
  'flow': flow,
  'purpose': purpose,
  'method': method,
  'actions': actions,
  'feedback': 'none',
  'remainingMs': 0,
  'vault': null,
  'signing': signing,
};

Future<Object?> _native(String method, Object? arguments) {
  final result = Completer<Object?>();
  unawaited(
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          secretRouteChannelName,
          _codec.encodeMethodCall(MethodCall(method, arguments)),
          (reply) => result.complete(
            reply == null ? null : _codec.decodeEnvelope(reply),
          ),
        ),
  );
  return result.future;
}

Future<void> _paint(WidgetTester tester, {bool settleKeyboard = true}) async {
  if (settleKeyboard) {
    // Static viewport actors use a settled OS frame. Animation actors supply
    // their own start/end frames and disable this fixture.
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
  final controls = <String>[];
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });
  setUp(() {
    submissions.clear();
    actions.clear();
    controls.clear();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_shared, (
      call,
    ) async {
      if (call.method == 'attachPublicPresentationClient') {
        return {'version': 2, 'attached': true};
      }
      return null;
    });
    binding.defaultBinaryMessenger.setMockMessageHandler(
      secretRouteChannelName,
      (packet) async {
        final call = _codec.decodeMethodCall(packet!);
        controls.add(call.method);
        if (call.method == 'submitCredential') {
          final args = Map<Object?, Object?>.from(call.arguments as Map);
          args['primary'] = Uint8List.fromList(args['primary'] as Uint8List);
          if (args['confirmation'] != null) {
            args['confirmation'] = Uint8List.fromList(
              args['confirmation'] as Uint8List,
            );
          }
          submissions.add(args);
        }
        if (call.method == 'credentialAction') {
          actions.add((call.arguments as Map)['action'] as String);
        }
        return _codec.encodeSuccessEnvelope(Uint8List.fromList([1, 0]));
      },
    );
  });
  tearDown(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_shared, null);
    binding.defaultBinaryMessenger.setMockMessageHandler(
      secretRouteChannelName,
      null,
    );
  });

  Future<void> mount(WidgetTester tester) async {
    final signer = VaultController(CustodyObservationNative());
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await _paint(tester);
      signer.dispose();
    });
    await tester.pumpWidget(
      VaultApp(
        controller: signer,
        vaultService: MemoryVaultService(),
        passphraseService: PassphraseFake(),
        connectionStateService: ConnectionFake(),
      ),
    );
    await _paint(tester);
  }

  Future<void> present(WidgetTester tester, Map<String, Object?> frame) async {
    final ack = _native('presentCredential', frame);
    await _paint(tester);
    expect((await ack as Map)['rendered'], isTrue);
    expect(tester.takeException(), isNull);
  }

  Future<void> activate(WidgetTester tester) async {
    expect(
      (await _native('activateCredential', _identity) as Map)['accepted'],
      isTrue,
    );
    await _paint(tester);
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
        '${platform.name} Option A shares keyboard progress across mark fields and dock setup=$setup',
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
          for (final t in [0.0, .125, .25, .5, .75, .875, 1.0]) {
            tester.view.viewInsets = FakeViewPadding(bottom: 340 * t);
            await _paint(tester, settleKeyboard: false);
            for (final field in find.byType(VaultSecretTextField).evaluate()) {
              expect(
                tester.getSize(find.byWidget(field.widget)).height,
                closeTo(76 - 12 * t, .01),
              );
            }
            if (!setup) {
              expect(
                tester
                    .widget<VaultLogoMetal>(
                      find.descendant(
                        of: find.byType(CredentialRouteForm),
                        matching: find.byType(VaultLogoMetal),
                      ),
                    )
                    .size,
                closeTo(56 - 20 * t, .01),
              );
            } else {
              expect(tester.getRect(title).top, closeTo(restingTitleTop, .01));
            }
            expect(tester.takeException(), isNull);
          }
          if (setup) {
            expect(find.text('Both entries match'), findsOneWidget);
            final rule = tester.getRect(find.text('Both entries match'));
            final action = tester.getRect(
              find.descendant(
                of: find.byType(CredentialRouteForm),
                matching: find.byType(VaultButton),
              ),
            );
            expect(rule.bottom, lessThanOrEqualTo(action.top - 12));
          }
          await announceKeyboardFrame(tester, startInset: 340, endInset: 0);
          for (final t in [.875, .5, .25, 0.0]) {
            tester.view.viewInsets = FakeViewPadding(bottom: 340 * t);
            await _paint(tester, settleKeyboard: false);
            expect(
              tester.getSize(find.byType(VaultSecretTextField).first).height,
              closeTo(76 - 12 * t, .01),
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
                lessThanOrEqualTo(viewport.bottom - lowerClearance),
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
              tester.testTextInput.enterText('PublicFixture1!');
              await _paint(tester);
              // Editing does not fight a deliberate scroll to read the title.
              expect(position.pixels, 0);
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
            if (scale == 1) {
              expect(
                tester.getRect(find.text('Both entries match')).bottom,
                lessThanOrEqualTo(viewport.bottom - 12),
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
      '${platform.name} current password keeps the native compact mark while IME is visible',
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
        expect(logo.height, 36);
        expect(title.top - logo.bottom, closeTo(12, .01));
        expect(actions, isEmpty);
        expect(submissions, isEmpty);
        tester.view.viewInsets = const FakeViewPadding();
        await _paint(tester);
        expect(tester.getSize(mark).height, 56);
        expect(tester.takeException(), isNull);
      },
    );

    for (final target in ['header', 'title', 'back', 'cancel']) {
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
              expect(actions, [target]);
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
        expect(tester.getRect(submit), before);
        expect(tester.takeException(), isNull);
      },
    );

    for (final method in ['pin', 'password']) {
      testWidgets(
        '${platform.name} cold $method has no navigation chrome and preserves native system cancellation',
        (tester) async {
          debugDefaultTargetPlatformOverride = platform;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          await mount(tester);
          await present(
            tester,
            _frame(method: method, actions: const ['cancel']),
          );
          final form = find.byType(CredentialRouteForm);
          expect(
            find.descendant(of: form, matching: find.text('Vizor Vault')),
            findsOneWidget,
          );
          expect(
            find.text(
              "Enter a vault's ${method == 'pin' ? 'PIN' : 'password'}",
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(of: form, matching: find.byType(BackChevron)),
            findsNothing,
          );
          expect(
            find.descendant(of: form, matching: find.byType(CloseButtonRound)),
            findsNothing,
          );
          await tester.binding.handlePopRoute();
          await _paint(tester);
          expect(actions, isEmpty);
          await activate(tester);
          await tester.binding.handlePopRoute();
          await _paint(tester);
          expect(actions, ['cancel']);
        },
      );

      testWidgets(
        '${platform.name} current $method navigation keeps cancel semantics and platform placement',
        (tester) async {
          final semantics = tester.ensureSemantics();
          debugDefaultTargetPlatformOverride = platform;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          try {
            await mount(tester);
            await present(tester, {
              ..._frame(
                flow: 'change',
                purpose: 'current',
                method: method,
                actions: const ['cancel'],
              ),
              'vault': {'name': 'Public Vault', 'number': 1},
            });
            expect(find.text('Public Vault'), findsNothing);
            expect(
              find.text(
                platform == TargetPlatform.android
                    ? "To change this vault's unlock method."
                    : 'To change how this vault unlocks.',
              ),
              findsOneWidget,
            );
            final control = find.bySemanticsIdentifier(
              VaultSemanticIds.actionCancel,
            );
            expect(tester.getSemantics(control).label, 'Close');
            final x = tester.getCenter(control).dx;
            expect(
              x,
              platform == TargetPlatform.android
                  ? greaterThan(400)
                  : lessThan(400),
            );
            await activate(tester);
            await tester.tap(control);
            await _paint(tester);
            expect(actions, ['cancel']);
          } finally {
            semantics.dispose();
          }
        },
      );
    }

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
      ('phrase', 'authorize'),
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

  testWidgets('wrong PIN resets painted dots and retry fills one at a time', (
    tester,
  ) async {
    await mount(tester);
    await present(tester, _frame());
    await activate(tester);
    for (var i = 0; i < 6; i++) {
      tester.widget<VaultPinKeypad>(find.byType(VaultPinKeypad)).onDigit(2);
    }
    await _paint(tester);
    expect(submissions, hasLength(1));
    final hidden = _native('concealCredential', {
      ..._identity,
      'revision': 2,
      'reason': 'replaced',
    });
    await _paint(tester);
    expect((await hidden as Map)['rendered'], isTrue);
    await present(tester, {..._frame(), 'revision': 3, 'feedback': 'mismatch'});
    expect(
      (await _native('activateCredential', {..._identity, 'revision': 3})
          as Map)['accepted'],
      isTrue,
    );
    await _paint(tester);
    for (var entered = 0; entered < 6; entered++) {
      final dots = find.byType(VaultPinDots);
      final colors = tester.element(dots).colors;
      final painted = tester
          .widgetList<Container>(
            find.descendant(
              of: dots,
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is Container && widget.decoration is BoxDecoration,
              ),
            ),
          )
          .map((widget) => (widget.decoration! as BoxDecoration).color)
          .toList();
      expect(painted, hasLength(6));
      expect(
        painted.where((color) => color == colors.surfacePressed),
        hasLength(6 - entered),
      );
      expect(tester.widget<VaultPinDots>(dots).length, entered);
      tester.widget<VaultPinKeypad>(find.byType(VaultPinKeypad)).onDigit(2);
      await _paint(tester);
    }
    expect(submissions, hasLength(2));
  });

  testWidgets(
    'global PIN is inert until native activation and submits exactly once',
    (tester) async {
      await mount(tester);
      await present(tester, _frame());
      final keypad = tester.widget<VaultPinKeypad>(find.byType(VaultPinKeypad));
      expect(keypad.enabled, isFalse);
      keypad.onDigit(2);
      expect(tester.widget<VaultPinDots>(find.byType(VaultPinDots)).length, 0);
      expect(tester.testTextInput.hasAnyClients, isFalse);
      await activate(tester);
      for (var i = 0; i < 6; i++) {
        tester.widget<VaultPinKeypad>(find.byType(VaultPinKeypad)).onDigit(2);
      }
      await _paint(tester);
      expect(submissions, hasLength(1));
      expect(submissions.single.keys.toSet(), {
        ..._identity.keys,
        'primary',
        'confirmation',
      });
      expect(submissions.single['confirmation'], isNull);
      expect(tester.widget<VaultPinDots>(find.byType(VaultPinDots)).length, 6);
      expect(
        tester.widget<VaultPinKeypad>(find.byType(VaultPinKeypad)).enabled,
        isFalse,
      );
      tester.widget<VaultPinKeypad>(find.byType(VaultPinKeypad)).onDigit(2);
      await _paint(tester);
      expect(submissions, hasLength(1));
    },
  );

  testWidgets(
    'password Next preserves first field; native owns combined comparison',
    (tester) async {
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
      expect(tester.testTextInput.hasAnyClients, isFalse);
      await activate(tester);
      expect(tester.testTextInput.hasAnyClients, isTrue);
      tester.testTextInput.enterText('PublicFixture1!');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await _paint(tester);
      expect(submissions, isEmpty);
      final fields = tester
          .widgetList<VaultSecretTextField>(find.byType(VaultSecretTextField))
          .toList();
      expect(fields.first.controller.length, 15);
      expect(fields.last.focusNode!.hasFocus, isTrue);
      // Live mismatch blocks submission; native still validates the full pair.
      tester.testTextInput.enterText('OtherFixture2!');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _paint(tester);
      expect(submissions, isEmpty);
      expect(tester.testTextInput.hasAnyClients, isTrue);
      tester.testTextInput.enterText('PublicFixture1!');
      await _paint(tester);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _paint(tester);
      expect(submissions, hasLength(1));
      expect((submissions.single['primary'] as Uint8List).length, 15);
      expect((submissions.single['confirmation'] as Uint8List).length, 15);
      expect(find.byType(VaultSecretTextField), findsNothing);
      expect(tester.testTextInput.hasAnyClients, isFalse);
      expect(find.text('Continue'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'conceal removes actual input before ACK and release cannot restore it',
    (tester) async {
      await mount(tester);
      await present(
        tester,
        _frame(method: 'password', actions: const ['switchToPin']),
      );
      await activate(tester);
      tester.testTextInput.enterText('PublicFixture1!');
      await tester.pump();
      final oldField = tester.widget<VaultSecretTextField>(
        find.byType(VaultSecretTextField),
      );
      final hidden = _native('concealCredential', {
        ..._identity,
        'revision': 2,
        'reason': 'background',
      });
      await _paint(tester);
      expect((await hidden as Map)['rendered'], isTrue);
      expect(oldField.controller.isEmpty, isTrue);
      expect(find.byType(VaultSecretTextField), findsNothing);
      expect(tester.testTextInput.hasAnyClients, isFalse);
      final released = _native('releaseCredential', {
        ..._identity,
        'revision': 2,
      });
      await _paint(tester);
      expect((await released as Map)['rendered'], isTrue);
      expect(find.byType(VaultSecretTextField), findsNothing);
      expect(submissions, isEmpty);
    },
  );

  testWidgets(
    'method action fences old input before requesting native switch',
    (tester) async {
      await mount(tester);
      await present(tester, _frame());
      await activate(tester);
      tester.widget<VaultPinKeypad>(find.byType(VaultPinKeypad)).onDigit(2);
      await tester.ensureVisible(find.text('Use a password'));
      await tester.tap(find.text('Use a password'));
      await _paint(tester);
      expect(actions, ['switchToPassword']);
      expect(find.byType(VaultSecretTextField), findsNothing);
      expect(
        tester.widget<VaultPinKeypad>(find.byType(VaultPinKeypad)).enabled,
        isFalse,
      );
      expect(submissions, isEmpty);
    },
  );

  testWidgets(
    'system Back is fenced while armed and delegates only an allowed active action',
    (tester) async {
      await mount(tester);
      await present(
        tester,
        _frame(flow: 'change', purpose: 'current', actions: const ['back']),
      );
      await tester.binding.handlePopRoute();
      await _paint(tester);
      expect(actions, isEmpty);
      await activate(tester);
      await tester.binding.handlePopRoute();
      await _paint(tester);
      expect(actions, ['back']);
      await tester.binding.handlePopRoute();
      await _paint(tester);
      expect(actions, ['back']);
    },
  );

  for (final method in ['pin', 'password']) {
    for (final action in ['back', 'cancel']) {
      for (final systemBack in [false, true]) {
        testWidgets(
          'cooldown $method $action is reachable with input disabled, systemBack=$systemBack',
          (tester) async {
            final semantics = tester.ensureSemantics();
            try {
              await mount(tester);
              await present(tester, {
                ..._frame(
                  flow: 'change',
                  purpose: 'current',
                  method: method,
                  actions: [action],
                ),
                'feedback': 'delayed',
                'remainingMs': 60000,
              });
              expect(
                (await _native('activateCredential', _identity)
                    as Map)['accepted'],
                isFalse,
              );
              if (method == 'pin') {
                expect(
                  tester
                      .widget<VaultPinKeypad>(find.byType(VaultPinKeypad))
                      .enabled,
                  isFalse,
                );
                tester
                    .widget<VaultPinKeypad>(find.byType(VaultPinKeypad))
                    .onDigit(2);
                expect(
                  tester.widget<VaultPinDots>(find.byType(VaultPinDots)).length,
                  0,
                );
              } else {
                expect(tester.testTextInput.hasAnyClients, isFalse);
                expect(find.byType(VaultSecretTextField), findsNothing);
              }
              expect(submissions, isEmpty);
              if (systemBack) {
                await tester.binding.handlePopRoute();
              } else {
                await tester.tap(
                  find.bySemanticsIdentifier(
                    action == 'back'
                        ? VaultSemanticIds.actionBack
                        : VaultSemanticIds.actionCancel,
                  ),
                );
              }
              await _paint(tester);
              expect(actions, [action]);
              expect(submissions, isEmpty);
              await tester.binding.handlePopRoute();
              await _paint(tester);
              expect(actions, [action]);
            } finally {
              semantics.dispose();
            }
          },
        );
      }
    }
  }

  testWidgets(
    'mounted resume sends one readiness and cannot reactivate old input',
    (tester) async {
      await mount(tester);
      expect(controls.where((method) => method == 'attach'), hasLength(1));
      await present(tester, _frame());
      await activate(tester);
      tester.widget<VaultPinKeypad>(find.byType(VaultPinKeypad)).onDigit(2);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await _paint(tester);
      expect(find.byType(VaultPinKeypad), findsNothing);
      final early = await _native('presentCredential', {
        ..._frame(),
        'revision': 2,
      });
      expect((early as Map)['rendered'], isFalse);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _paint(tester);
      expect(controls.where((method) => method == 'attach'), hasLength(2));
      expect(
        (await _native('activateCredential', _identity) as Map)['accepted'],
        isFalse,
      );
      final hidden = _native('concealCredential', {
        ..._identity,
        'revision': 2,
        'reason': 'background',
      });
      await _paint(tester);
      expect((await hidden as Map)['rendered'], isTrue);
      await present(tester, {..._frame(), 'revision': 3});
      expect(tester.widget<VaultPinDots>(find.byType(VaultPinDots)).length, 0);
      expect(
        tester.widget<VaultPinKeypad>(find.byType(VaultPinKeypad)).enabled,
        isFalse,
      );
      await _paint(tester);
      expect(controls.where((method) => method == 'attach'), hasLength(2));
      expect(submissions, isEmpty);
    },
  );

  testWidgets(
    'checking honors reduced motion without changing the busy caption or custody state',
    (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await mount(tester);
      await present(
        tester,
        _frame(method: 'password', actions: const ['switchToPin']),
      );
      await activate(tester);
      tester.testTextInput.enterText('PublicFixture1!');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('Unlock'), findsOneWidget);
      expect(find.byType(VaultSecretTextField), findsNothing);
      expect(
        TickerMode.valuesOf(
          tester.element(find.byType(CircularProgressIndicator)),
        ).enabled,
        isFalse,
      );
      expect(submissions, hasLength(1));
    },
  );

  testWidgets(
    'native password confirmation error stays on the confirmation field',
    (tester) async {
      await mount(tester);
      await present(tester, {
        ..._frame(
          flow: 'setupCreate',
          purpose: 'set',
          method: 'password',
          actions: const ['back'],
        ),
        'feedback': 'confirmationMismatch',
      });
      await activate(tester);
      final fields = tester
          .widgetList<VaultSecretTextField>(find.byType(VaultSecretTextField))
          .toList();
      expect(fields.map((field) => field.error), [false, true]);
      final message = find.text('Passwords didn’t match. Try again.');
      expect(message, findsOneWidget);
      expect(
        tester.getRect(message).top,
        greaterThanOrEqualTo(
          tester.getRect(find.byType(VaultSecretTextField).last).bottom,
        ),
      );
      expect(
        tester.getRect(message).bottom,
        lessThan(tester.getRect(find.text('8–64 characters')).top),
      );
      expect(tester.testTextInput.hasAnyClients, isTrue);
    },
  );

  for (final signingCase in [
    (
      detail: {'kind': 'amount', 'display': '1.2501 ZEC'},
      title: 'To sign 1.2501 ZEC',
    ),
    (
      detail: {'kind': 'amount', 'display': '0.0001 ZEC'},
      title: 'To sign 0.0001 ZEC',
    ),
    (
      detail: {'kind': 'amount', 'display': '0.0003 ZEC'},
      title: 'To sign 0.0003 ZEC',
    ),
    (
      detail: {'kind': 'amount', 'display': '0.0002 ZEC'},
      title: 'To sign 0.0002 ZEC',
    ),
    (detail: {'kind': 'vote'}, title: 'To sign the vote'),
  ]) {
    testWidgets('signing displays the native heading ${signingCase.title}', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      try {
        await mount(tester);
        await present(
          tester,
          _frame(
            flow: 'signing',
            purpose: 'authorize',
            actions: const ['cancel'],
            signing: signingCase.detail,
          ),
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

  testWidgets(
    'signing uses only the verified native amount and keeps long title scrollable',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        tester.view.physicalSize = const Size(320, 740);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await mount(tester);
        await present(
          tester,
          _frame(
            flow: 'signing',
            purpose: 'authorize',
            actions: const ['cancel'],
            signing: {'kind': 'amount', 'display': '20999999.12345678 ZEC'},
          ),
        );
        expect(find.text('Enter your PIN'), findsOneWidget);
        expect(
          find.bySemanticsLabel('To sign 20999999.12345678 ZEC'),
          findsOneWidget,
        );
        expect(find.text('20999999.12345678 ZEC'), findsOneWidget);
        expect(find.byType(VaultPinKeypad), findsOneWidget);
        final amountViewport = find.byWidgetPredicate(
          (widget) =>
              widget is SingleChildScrollView &&
              widget.scrollDirection == Axis.horizontal,
        );
        await tester.drag(amountViewport, const Offset(-1500, 0));
        await tester.pumpAndSettle();
        ScrollPosition amountPosition() => tester
            .state<ScrollableState>(
              find.descendant(
                of: amountViewport,
                matching: find.byType(Scrollable),
              ),
            )
            .position;
        expect(amountPosition().pixels, amountPosition().maxScrollExtent);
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
        final hidden = _native('concealCredential', {
          ..._identity,
          'revision': 2,
          'reason': 'replaced',
        });
        await _paint(tester);
        expect((await hidden as Map)['rendered'], isTrue);
        await present(tester, {
          ..._frame(
            flow: 'signing',
            purpose: 'authorize',
            actions: const ['cancel'],
            signing: {'kind': 'amount', 'display': '20999999.12345678 ZEC'},
          ),
          'id': 2,
        });
        expect(amountPosition().pixels, 0);
        expect(tester.takeException(), isNull);
      } finally {
        semantics.dispose();
      }
    },
  );
}
