import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/copy/shell_copy.dart';
import 'package:vizor_vault/core/design/widgets/note.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart'
    show showVaultDetailsSheet;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app.dart';
import 'package:vizor_vault/app/app_privacy_host.dart';
import 'package:vizor_vault/app/privacy_cover_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/design_tokens.dart'
    show VaultMotion;
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/design/widgets/retired_secret_field.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/design/motion/reveal.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_account_contract.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/screens/passphrase_account_screen.dart';
import 'package:vizor_vault/features/wallet/state/passphrase_account_route_controller.dart';

import 'package:vizor_vault/app/app_controller.dart' show AppSection;

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/credential_operation_actor.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';

class _Client implements PassphraseAccountInputClient {
  int begins = 0, submits = 0, cancels = 0;
  PassphraseAccountFeedback? retryFeedback;
  Completer<void>? submitGate, cancelGate;
  final terminal = Completer<bool>();
  @override
  Future<PassphraseAccountInput> begin(String id) async {
    ++begins;
    return PassphraseAccountInput(
      CredentialToken.parse(Uint8List.fromList(List.filled(32, 1)))!,
      PassphraseAccountFeedback.none,
    );
  }

  @override
  Future<PassphraseAccountInput?> submit(
    String id,
    CredentialToken token,
    PassphraseAccountPayload payload,
  ) async {
    ++submits;
    final bytes = token.take();
    bytes.fillRange(0, bytes.length, 0);
    payload.encodeOnce((first, second) => ByteData(1));
    await submitGate?.future;
    if (retryFeedback case final feedback?) {
      return PassphraseAccountInput(
        CredentialToken.parse(Uint8List.fromList(List.filled(32, 2)))!,
        feedback,
      );
    }
    return null;
  }

  @override
  Future<bool> awaitOpened(String id) => terminal.future;
  @override
  Future<void> cancelInput(String id) async {
    ++cancels;
    await cancelGate?.future;
  }
}

void main() {
  const limitMessage = 'This passphrase is too long. Enter a shorter one.';
  const spaceMessage =
      'The passphrase has a space at the start or end, or two spaces in a row. Spaces are part of the passphrase.';
  Future<(PassphraseAccountRouteController, _Client)> mountInput(
    WidgetTester tester, {
    bool settle = true,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.viewInsets = const FakeViewPadding(bottom: 316);
    addTearDown(tester.view.reset);
    final route = PassphraseAccountRouteController(), client = _Client();
    unawaited(route.run('public-bound-feedback', client));
    route.admit();
    addTearDown(() {
      if (!client.terminal.isCompleted) client.terminal.complete(false);
      route.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: PassphraseAccountScreen(controller: route),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
    return (route, client);
  }

  Future<void> enter(WidgetTester tester, String label, String value) async {
    await tester.tap(find.bySemanticsLabel(label));
    tester.testTextInput.enterText(value);
    await tester.pumpAndSettle();
  }

  Finder openButton() => find.byWidgetPredicate(
    (widget) => widget is VaultButton && widget.label == 'Unlock',
  );
  Future<void> reachFeedback(WidgetTester tester, String message) async {
    final text = find.text(message);
    await tester.scrollUntilVisible(
      text,
      80,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    final bounds = tester.getRect(text);
    expect(
      bounds.top,
      greaterThanOrEqualTo(tester.getRect(find.byType(Scrollable).first).top),
    );
    expect(bounds.bottom, lessThanOrEqualTo(tester.getRect(openButton()).top));
  }

  testWidgets('six typed characters rebuild neither page nor scaffold', (
    tester,
  ) async {
    await mountInput(tester);
    await tester.tap(find.bySemanticsLabel('Passphrase'));
    await tester.pumpAndSettle();
    final previous = debugOnRebuildDirtyWidget;
    var pages = 0, scaffolds = 0, editors = 0;
    try {
      debugOnRebuildDirtyWidget = (element, _) {
        if (element.widget is PassphraseAccountScreen) pages++;
        if (element.widget is StepScaffold) scaffolds++;
        if (element.widget is VaultSecretTextField) editors++;
      };
      for (var i = 1; i <= 6; i++) {
        tester.testTextInput.enterText('abcdef'.substring(0, i));
        await tester.pump(const Duration(milliseconds: 16));
      }
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    expect(
      tester
          .widget<VaultSecretTextField>(find.byType(VaultSecretTextField).first)
          .controller
          .length,
      6,
    );
    expect(editors, greaterThanOrEqualTo(6));
    expect(pages, 0);
    expect(scaffolds, 0);
  });

  for (final swipe in [true, false]) {
    testWidgets(
      'cancel retires inputs on back commit without unlocking or rebounding, swipe=$swipe',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.reset);
        final rig = RetirementRig();
        final client = _Client()..cancelGate = Completer<void>();
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          if (!client.cancelGate!.isCompleted) client.cancelGate!.complete();
          client.terminal.complete(false);
          await rig.dispose();
        });
        await rig.app.refreshInventory();
        rig.app.selectSection(AppSection.settings);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(
              Brightness.light,
              platform: TargetPlatform.iOS,
            ),
            home: ProductShell(controller: rig.app),
          ),
        );
        await tester.pumpAndSettle();
        final route = rig.app.passphraseAccounts;
        final result = route.run('swipe-draft', client);
        route.admit();
        await tester.pumpAndSettle();
        await enter(tester, 'Passphrase', 'abcdef');
        await enter(tester, 'Confirm passphrase', 'abcdef');
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();
        final fields = tester
            .widgetList<VaultSecretTextField>(find.byType(VaultSecretTextField))
            .toList();
        expect(fields, hasLength(2));
        expect(fields.every((field) => field.controller.length == 6), isTrue);
        final page = find.byType(PassphraseAccountScreen);
        if (swipe) {
          final drag = await tester.startGesture(const Offset(2, 360));
          await drag.moveBy(const Offset(156, 0));
          await tester.pump();
          expect(tester.getTopLeft(page).dx, closeTo(156, .1));
          await drag.up();
          await tester.pump();
          expect(tester.getTopLeft(page).dx, closeTo(156, .1));
          final settle = VaultMotion.base * (1 - 156 / 390);
          await tester.pump(settle ~/ 2);
          expect(tester.getTopLeft(page).dx, inExclusiveRange(156, 390));
          expect(client.cancels, 0);
          expect(find.text('Unlocking…'), findsNothing);
          await tester.pump(settle ~/ 2 + const Duration(milliseconds: 1));
        } else {
          await tester.tap(find.bySemanticsLabel('Back').first);
        }
        expect(client.cancels, 1);
        expect(fields.every((field) => field.controller.isEmpty), isTrue);
        for (var frame = 0; frame < 20; frame++) {
          if (frame == 12) client.cancelGate!.complete();
          await tester.pump(
            frame == 0 ? Duration.zero : const Duration(milliseconds: 16),
          );
          expect(find.byType(VaultSecretTextField), findsNothing);
          expect(find.text('Unlocking…'), findsNothing);
          if (swipe) {
            expect(tester.getTopLeft(page).dx, closeTo(390, .1));
            expect(find.byType(SettingsScreen), findsOneWidget);
          }
        }
        expect(await result, isFalse);
        expect(client.cancels, 1);
        expect(client.submits, 0);
        route.release();
        await tester.pumpAndSettle();
        expect(page, findsNothing);
        expect(tester.getTopLeft(find.byType(SettingsScreen)).dx, 0);
      },
    );
  }

  for (final leave in [
    'cover',
    'inactive',
    'hidden',
    'paused',
    'detached',
    'locked',
    'selectionReplaced',
    'unavailable',
    'revoked',
  ]) {
    testWidgets(
      'passphrase draft retains only transient cover/inactive and retires on $leave',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        addTearDown(
          () => tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          ),
        );
        final native = CredentialOperationActor();
        final route = PassphraseAccountRouteController();
        final client = _Client();
        final privacy = PrivacyCoverController(native, clearInput: () {});
        const first = PrivacyCover(1, 1, PrivacyState.open);
        final next = switch (leave) {
          'locked' => const PrivacyCover(2, 1, PrivacyState.locked),
          'selectionReplaced' => const PrivacyCover(2, 2, PrivacyState.open),
          'unavailable' => const PrivacyCover(2, 1, PrivacyState.unavailable),
          _ => const PrivacyCover(2, 1, PrivacyState.open),
        };
        final survives = leave == 'cover' || leave == 'inactive';
        native.covers.add(first);
        final opened = route.run('draft', client);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: AppPrivacyScope(
              privacy: privacy,
              child: PassphraseAccountScreen(controller: route),
            ),
          ),
        );
        await privacy.acknowledgeFrame(first);
        await tester.pumpAndSettle();
        await enter(tester, 'Passphrase', 'Example');
        await tester.tap(find.bySemanticsLabel('Show passphrase').first);
        await tester.pump();
        expect(find.text('Example'), findsOneWidget);
        await enter(tester, 'Confirm passphrase', 'Ex');
        final fields = tester
            .widgetList<VaultSecretTextField>(find.byType(VaultSecretTextField))
            .toList();
        expect(fields.last.focusNode!.hasFocus, isTrue);
        native.covers.add(next);
        switch (leave) {
          case 'inactive' || 'revoked':
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.inactive,
            );
          case 'hidden':
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.inactive,
            );
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.hidden,
            );
          case 'paused':
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.inactive,
            );
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.paused,
            );
          case 'detached':
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.detached,
            );
          case 'cover' || 'locked' || 'selectionReplaced' || 'unavailable':
            break;
        }
        await tester.pump();
        expect(tester.testTextInput.hasAnyClients, isFalse);
        expect(
          tester.widget<VaultButton>(find.byType(VaultButton)).onPressed,
          isNull,
        );
        if (leave == 'revoked') {
          client.terminal.complete(false);
          await tester.pump();
        }
        if (!survives) {
          expect(route.inputEnabled, isFalse);
          expect(fields.every((field) => field.controller.isEmpty), isTrue);
          if (leave != 'revoked') {
            expect(client.cancels, 1);
          }
        }
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(tester.testTextInput.hasAnyClients, isFalse);
        await privacy.acknowledgeFrame(next);
        await tester.pumpAndSettle();
        expect(client.begins, 1);
        if (survives) {
          expect(route.inputEnabled, isTrue);
          expect(fields.first.controller.length, 7);
          expect(fields.last.controller.length, 2);
          expect(fields.last.focusNode!.hasFocus, isTrue);
          expect(tester.testTextInput.hasAnyClients, isTrue);
          expect(find.text('Example'), findsNothing);
          await route.cancel();
          expect(fields.every((field) => field.controller.isEmpty), isTrue);
        } else {
          expect(route.inputEnabled, isFalse);
          expect(find.byType(VaultSecretTextField), findsNothing);
          expect(fields.every((field) => field.controller.isEmpty), isTrue);
          expect(tester.testTextInput.hasAnyClients, isFalse);
          expect(
            tester.widget<VaultButton>(find.byType(VaultButton)).onPressed,
            isNull,
          );
        }
        expect(await opened, isFalse);
        await tester.pumpWidget(const SizedBox.shrink());
        route.dispose();
        privacy.dispose();
        await native.dispose();
      },
    );
  }

  for (final leave in ['inactive', 'hidden', 'paused', 'locked']) {
    testWidgets('VaultApp passphrase draft handles $leave', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      final native = CredentialOperationActor();
      final signer = VaultController(CustodyObservationNative());
      final client = _Client();
      const first = PrivacyCover(1, 1, PrivacyState.open);
      final next = leave == 'locked'
          ? const PrivacyCover(2, 1, PrivacyState.locked)
          : const PrivacyCover(2, 1, PrivacyState.open);
      addTearDown(() async {
        signer.dispose();
        await native.dispose();
      });
      await tester.pumpWidget(
        VaultApp(
          controller: signer,
          credentialClient: native,
          passphraseService: PassphraseFake(),
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: RecoveryProfile.androidStrongBox.wireId,
          ),
        ),
      );
      native.covers.add(first);
      await tester.pumpAndSettle();
      final app = tester
          .widget<ProductShell>(find.byType(ProductShell))
          .controller;
      final opened = app.passphraseAccounts.run('app-draft', client);
      await tester.pumpAndSettle();
      await enter(tester, 'Passphrase', 'Example');
      await enter(tester, 'Confirm passphrase', 'Example');
      final fields = tester
          .widgetList<VaultSecretTextField>(find.byType(VaultSecretTextField))
          .toList();
      native.covers.add(next);
      switch (leave) {
        case 'inactive':
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
        case 'hidden':
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.hidden,
          );
        case 'paused':
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.paused,
          );
        case 'locked':
          break;
      }
      await tester.pump();
      if (leave == 'inactive') {
        expect(app.passphraseAccounts.inputEnabled, isTrue);
        expect(fields.first.controller.length, 7);
        expect(fields.last.controller.length, 7);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(app.passphraseAccounts.inputEnabled, isTrue);
        expect(fields.first.controller.length, 7);
        await app.passphraseAccounts.cancel();
      } else {
        expect(app.passphraseAccounts.inputEnabled, isFalse);
        expect(fields.every((field) => field.controller.isEmpty), isTrue);
        expect(client.cancels, 1);
      }
      expect(await opened, isFalse);
      app.passphraseAccounts.release();
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final cover in [false, true]) {
    testWidgets('initial focus waits for entrance, covered=$cover', (
      tester,
    ) async {
      final (route, _) = await mountInput(tester, settle: false);
      final focus = tester
          .widget<VaultSecretTextField>(find.byType(VaultSecretTextField).first)
          .focusNode!;
      expect(focus.hasFocus, isFalse);
      if (cover) route.clearForPrivacy();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(focus.hasFocus, !cover);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('Next reveals the confirmation above Open', (tester) async {
    await mountInput(tester);
    tester.view.physicalSize = const Size(360, 667);
    await tester.pumpAndSettle();
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pumpAndSettle();
    final rect = tester.getRect(find.bySemanticsLabel('Confirm passphrase'));
    expect(rect.bottom, lessThanOrEqualTo(tester.getRect(openButton()).top));
    expect(
      rect.top,
      greaterThanOrEqualTo(tester.getRect(find.byType(Scrollable).first).top),
    );
  });

  testWidgets(
    'screenshot sheet over passphrase-account entry keeps typed input',
    (tester) async {
      final (_, client) = await mountInput(tester);
      await enter(tester, 'Passphrase', 'public fixture');
      await enter(tester, 'Confirm passphrase', 'public fixture');
      final context = tester.element(find.byType(PassphraseAccountScreen));
      unawaited(
        showVaultDetailsSheet<void>(
          context,
          title: ShellCopy.screenshotBlockedTitle,
          child: const Note(ShellCopy.screenshotBlockedBody),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(ShellCopy.screenshotBlockedTitle), findsOneWidget);
      Navigator.of(context).pop();
      await tester.pumpAndSettle();
      expect(find.text(ShellCopy.screenshotBlockedTitle), findsNothing);
      await tester.ensureVisible(openButton());
      await tester.tap(openButton());
      await tester.pump();
      expect(client.submits, 1);
      client.terminal.complete(true);
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'Open keeps the frame and masks; retry replaces only field owners',
    (tester) async {
      final (route, client) = await mountInput(tester);
      client.submitGate = Completer<void>();
      client.retryFeedback = PassphraseAccountFeedback.mismatch;
      const fixture = 'Public 😀 fixture';
      await enter(tester, 'Passphrase', fixture);
      await enter(tester, 'Confirm passphrase', fixture);
      final oldFields = tester
          .widgetList<VaultSecretTextField>(find.byType(VaultSecretTextField))
          .toList();
      final oldStates = tester
          .stateList(find.byType(VaultSecretTextField))
          .toList();
      final frame = tester.element(find.byType(StepScaffold));
      final reveals = tester.elementList(find.byType(Reveal)).toList();
      final bounds = tester.getRect(find.byType(VaultSecretTextField).first);
      final title = tester.getRect(find.text('Unlock passphrase account'));
      await tester.tap(find.bySemanticsLabel('Show passphrase'));
      await tester.pump();
      await tester.tap(openButton());
      await tester.pump();
      expect(route.submissionPending, isTrue);
      expect(tester.element(find.byType(StepScaffold)), same(frame));
      expect(tester.elementList(find.byType(Reveal)), orderedEquals(reveals));
      expect(
        tester.getRect(find.byType(VaultRetiredSecretField).first),
        bounds,
      );
      expect(tester.getRect(find.text('Unlock passphrase account')), title);
      for (final field in tester.widgetList<VaultRetiredSecretField>(
        find.byType(VaultRetiredSecretField),
      )) {
        expect(field.obscuredLength, fixture.length);
      }
      expect(find.text(fixture), findsNothing);
      expect(oldFields.every((field) => field.controller.isEmpty), isTrue);
      expect(tester.testTextInput.hasAnyClients, isFalse);
      client.submitGate!.complete();
      await tester.pump();
      expect(route.inputEnabled, isTrue);
      expect(tester.element(find.byType(StepScaffold)), same(frame));
      // Existing entrance animations are still at their completed state on the
      // first retry frame, not merely settled after replaying an entrance.
      expect(
        tester.elementList(find.byType(Reveal)).take(reveals.length),
        orderedEquals(reveals),
      );
      for (final element in reveals) {
        expect(
          tester
              .widget<FadeTransition>(
                find
                    .descendant(
                      of: find.byElementPredicate(
                        (candidate) => identical(candidate, element),
                      ),
                      matching: find.byType(FadeTransition),
                    )
                    .first,
              )
              .opacity
              .value,
          1,
        );
      }
      expect(tester.getRect(find.byType(VaultSecretTextField).first), bounds);
      final fresh = tester
          .widgetList<VaultSecretTextField>(find.byType(VaultSecretTextField))
          .toList();
      final states = tester
          .stateList(find.byType(VaultSecretTextField))
          .toList();
      for (var index = 0; index < 2; index++) {
        expect(
          fresh[index].controller,
          isNot(same(oldFields[index].controller)),
        );
        expect(fresh[index].focusNode, isNot(same(oldFields[index].focusNode)));
        expect(states[index], isNot(same(oldStates[index])));
        expect(fresh[index].controller.isEmpty, isTrue);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final ending in ['success', 'cancel', 'hidden', 'background', 'exit']) {
    testWidgets('checking mask counts clear on $ending', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      final (route, client) = await mountInput(tester);
      await enter(tester, 'Passphrase', 'Public fixture');
      await enter(tester, 'Confirm passphrase', 'Public fixture');
      await tester.tap(openButton());
      await tester.pump();
      expect(
        tester
            .widgetList<VaultRetiredSecretField>(
              find.byType(VaultRetiredSecretField),
            )
            .every((field) => field.obscuredLength == 14),
        isTrue,
      );
      if (ending == 'success') {
        client.terminal.complete(true);
      } else if (ending == 'cancel') {
        client.cancelGate = Completer<void>();
        unawaited(route.cancel());
      } else if (ending == 'exit') {
        await tester.pumpWidget(const SizedBox.shrink());
      } else {
        tester.binding.handleAppLifecycleStateChanged(
          ending == 'hidden'
              ? AppLifecycleState.hidden
              : AppLifecycleState.paused,
        );
      }
      await tester.pump();
      if (ending != 'exit') {
        expect(
          tester
              .widgetList<VaultRetiredSecretField>(
                find.byType(VaultRetiredSecretField),
              )
              .every((field) => field.obscuredLength == 0),
          isTrue,
        );
      }
      if (ending == 'cancel') {
        client.cancelGate!.complete();
        await tester.pump();
      }
      if (ending == 'hidden' || ending == 'background') {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(
          tester
              .widgetList<VaultRetiredSecretField>(
                find.byType(VaultRetiredSecretField),
              )
              .every((field) => field.obscuredLength == 0),
          isTrue,
        );
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.text('Unlocking…'), findsOneWidget);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final field in ['Passphrase', 'Confirm passphrase']) {
    testWidgets('editing $field disables Open and keyboard Done until equal', (
      tester,
    ) async {
      final (_, client) = await mountInput(tester);
      await enter(tester, 'Passphrase', 'Public fixture');
      await enter(tester, 'Confirm passphrase', 'Public fixture');
      expect(tester.widget<VaultButton>(openButton()).onPressed, isNotNull);
      await enter(tester, field, 'Different public fixture');
      expect(tester.widget<VaultButton>(openButton()).onPressed, isNull);
      await tester.tap(openButton());
      await enter(
        tester,
        'Confirm passphrase',
        field == 'Passphrase' ? 'Public fixture' : 'Different public fixture',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(client.submits, 0);
      await enter(tester, field, 'Public fixture');
      expect(tester.widget<VaultButton>(openButton()).onPressed, isNotNull);
      await tester.tap(openButton());
      await tester.pump();
      expect(client.submits, 1);
    });
  }

  testWidgets('raw encodings must match before Rust normalizes submission', (
    tester,
  ) async {
    final (_, client) = await mountInput(tester);
    await enter(tester, 'Passphrase', 'Café');
    await enter(tester, 'Confirm passphrase', 'Cafe\u0301');
    expect(tester.widget<VaultButton>(openButton()).onPressed, isNull);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(client.submits, 0);
    await enter(tester, 'Passphrase', 'Cafe\u0301');
    expect(tester.widget<VaultButton>(openButton()).onPressed, isNotNull);
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pumpAndSettle();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(client.submits, 1);
  });

  for (final field in ['Passphrase', 'Confirm passphrase']) {
    for (final (name, value) in [
      ('257 ASCII', 'a' * 257),
      ('65 emoji', '😀' * 65),
    ]) {
      testWidgets(
        '$field reports $name raw byte limit and permits correction',
        (tester) async {
          final (route, client) = await mountInput(tester);
          final revision = route.revision;
          await enter(tester, 'Passphrase', 'Public fixture');
          await enter(tester, 'Confirm passphrase', 'Public fixture');
          await enter(tester, field, value);
          expect(find.text(limitMessage), findsOneWidget);
          expect(tester.widget<VaultButton>(openButton()).onPressed, isNull);
          expect(client.submits, 0);
          await reachFeedback(tester, limitMessage);
          await tester.ensureVisible(find.bySemanticsLabel(field));
          await enter(tester, field, 'Public fixture');
          expect(find.text(limitMessage), findsNothing);
          expect(tester.widget<VaultButton>(openButton()).onPressed, isNotNull);
          expect(route.revision, revision);
          expect(client.begins, 1);
          expect(client.submits, 0);
        },
      );
    }
  }
  testWidgets(
    'space and mismatch feedback remain reachable above the keyboard dock',
    (tester) async {
      final (_, client) = await mountInput(tester);
      client.retryFeedback = PassphraseAccountFeedback.mismatch;
      await enter(tester, 'Passphrase', ' Public fixture ');
      await enter(tester, 'Confirm passphrase', ' Public fixture ');
      await reachFeedback(tester, spaceMessage);
      await tester.tap(openButton());
      await tester.pumpAndSettle();
      expect(client.submits, 1);
      await reachFeedback(
        tester,
        'The entries do not match. Enter the passphrase again.',
      );
      expect(tester.widget<VaultButton>(openButton()).onPressed, isNull);
    },
  );

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        '$platform $brightness waits for global privacy then retains value-free checking',
        (tester) async {
          final semantics = tester.ensureSemantics();
          final native = CredentialOperationActor();
          final route = PassphraseAccountRouteController();
          final client = _Client();
          final privacy = PrivacyCoverController(native, clearInput: () {});
          const tuple = PrivacyCover(1, 1, PrivacyState.open);
          native.covers.add(tuple);
          final opened = route.run('public-operation', client);
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(brightness).copyWith(platform: platform),
              home: AppPrivacyScope(
                privacy: privacy,
                child: PassphraseAccountScreen(controller: route),
              ),
            ),
          );
          expect(client.begins, 0);
          expect(find.byType(VaultSecretTextField), findsNothing);
          expect(find.byType(VaultRetiredSecretField), findsNWidgets(2));
          await privacy.acknowledgeFrame(tuple);
          await tester.pump();
          await tester.pump();
          expect(client.begins, 1);
          expect(find.byType(VaultSecretTextField), findsNWidgets(2));
          await tester.tap(find.bySemanticsLabel('Passphrase'));
          tester.testTextInput.enterText('Public fixture');
          await tester.pump();
          await tester.tap(find.bySemanticsLabel('Confirm passphrase'));
          tester.testTextInput.enterText('Public fixture');
          await tester.pump();
          expect(find.bySemanticsLabel('Public fixture'), findsNothing);
          await tester.tap(
            find.byWidgetPredicate(
              (widget) => widget is VaultButton && widget.label == 'Unlock',
            ),
          );
          await tester.pump();
          expect(client.submits, 1);
          expect(find.byType(VaultSecretTextField), findsNothing);
          expect(find.byType(VaultRetiredSecretField), findsNWidgets(2));
          expect(tester.testTextInput.hasAnyClients, isFalse);
          native.covers.add(const PrivacyCover(2, 1, PrivacyState.open));
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          await tester.pump();
          expect(
            tester
                .widgetList<VaultRetiredSecretField>(
                  find.byType(VaultRetiredSecretField),
                )
                .every((field) => field.obscuredLength == 14),
            isTrue,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await privacy.acknowledgeFrame(
            const PrivacyCover(2, 1, PrivacyState.open),
          );
          await tester.pump();
          expect(route.submissionPending, isTrue);
          expect(
            tester
                .widgetList<VaultRetiredSecretField>(
                  find.byType(VaultRetiredSecretField),
                )
                .every((field) => field.obscuredLength == 14),
            isTrue,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.paused,
          );
          await tester.pump();
          expect(
            tester
                .widgetList<VaultRetiredSecretField>(
                  find.byType(VaultRetiredSecretField),
                )
                .every((field) => field.obscuredLength == 0),
            isTrue,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          client.terminal.complete(true);
          await tester.pump();
          expect(await opened, isTrue);
          expect(find.byType(VaultRetiredSecretField), findsNWidgets(2));
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
          route.release();
          route.dispose();
          privacy.dispose();
          await native.dispose();
          semantics.dispose();
        },
      );
    }
  }
}
