import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_toolbar.dart';
import 'package:vizor_vault/core/l10n/vault_l10n.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/setup/screens/welcome_screen.dart';
import 'package:vizor_vault/features/setup/widgets/welcome_language_button.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_presenter.dart';
import 'package:vizor_vault/features/wallet/widgets/pin_entry_widgets.dart';

import 'support/app_language_fake.dart';
import 'support/connection_state_fake.dart';
import 'support/credential_operation_actor.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/vault_semantic_finders.dart';

/// Matches shipped Korean, whose joiners keep words whole and draw nothing.
Finder shown(String text) => find.byWidgetPredicate(
  (widget) => switch (widget) {
    Text(:final data?) => data.replaceAll('\u200d', '') == text,
    _ => false,
  },
  description: 'text "$text"',
);

Future<void> _paint(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
  }
}

void main() {
  tearDown(() => applyVaultLanguage(AppLanguage.en));

  Future<MemoryVaultService> mountWelcome(
    WidgetTester tester,
    MemoryAppLanguage language,
  ) async {
    RendererBinding.instance.resetFirstFrameSent();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final privacy = CredentialOperationActor();
    final signer = VaultController(CustodyObservationNative());
    final vault = MemoryVaultService()
      ..onInventory = () async => VaultInventory.fromNative(const {
        'version': 1,
        'state': 'empty',
        'recoveryEligible': false,
      });
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      signer.dispose();
      await privacy.dispose();
    });
    await tester.pumpWidget(
      VaultApp(
        credentialClient: privacy,
        controller: signer,
        vaultService: vault,
        languageClient: language,
        passphraseService: PassphraseFake(sessions: vault.sessions),
        connectionStateService: ConnectionFake(),
      ),
    );
    await _paint(tester);
    privacy.covers.add(const PrivacyCover(1, 1, PrivacyState.empty));
    await _paint(tester);
    await tester.pump(const Duration(seconds: 3));
    return vault;
  }

  testWidgets('Welcome offers the language without asking, applies it in place '
      'and keeps it', (tester) async {
    final native = MemoryAppLanguage();
    final vault = await mountWelcome(tester, native);
    expect(find.byType(WelcomeScreen), findsOneWidget);
    expect(find.text('Set up new vault'), findsOneWidget);
    expect(vaultControl(VaultSemanticIds.setupCreate), findsOneWidget);
    final welcome = tester.state(find.byType(Navigator).first);

    await tester.tap(vaultControl(VaultSemanticIds.setupLanguage));
    await tester.pumpAndSettle();
    expect(find.text('Device language'), findsOneWidget);
    for (final name in ['English', '한국어', '简体中文']) {
      expect(find.text(name), findsWidgets);
    }
    await tester.tap(vaultControl('vault.settings.language.ko'));
    await tester.pumpAndSettle();

    expect(native.value, AppLanguageChoice.ko);
    expect(shown('새 금고 만들기'), findsOneWidget);
    expect(shown('복구 문구로 금고 복구'), findsOneWidget);
    expect(find.text('Set up new vault'), findsNothing);
    expect(
      Localizations.localeOf(tester.element(find.byType(WelcomeScreen))),
      AppLanguage.ko.locale,
    );
    // The same route is still there, and nothing touched the vault.
    expect(tester.state(find.byType(Navigator).first), same(welcome));
    expect(vault.authenticatedInspections, 0);

    await tester.tap(vaultControl(VaultSemanticIds.setupLanguage));
    await tester.pumpAndSettle();
    await tester.tap(vaultControl('vault.settings.language.system'));
    await tester.pumpAndSettle();
    expect(native.value, AppLanguageChoice.system);
    expect(find.text('Set up new vault'), findsOneWidget);
  });

  testWidgets('a stored language is on the very first frame', (tester) async {
    await mountWelcome(tester, MemoryAppLanguage(AppLanguageChoice.zhHans));
    expect(RendererBinding.instance.sendFramesToEngine, isTrue);
    expect(find.text('创建新保险库'), findsOneWidget);
    expect(find.text('Set up new vault'), findsNothing);
  });

  testWidgets('launch waits for the language like the other preferences', (
    tester,
  ) async {
    final pending = Completer<AppLanguageChoice>();
    final native = _PendingLanguage(pending.future);
    RendererBinding.instance.resetFirstFrameSent();
    final signer = VaultController(CustodyObservationNative());
    final vault = MemoryVaultService();
    final privacy = CredentialOperationActor();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      signer.dispose();
      await privacy.dispose();
    });
    await tester.pumpWidget(
      VaultApp(
        credentialClient: privacy,
        controller: signer,
        vaultService: vault,
        languageClient: native,
        passphraseService: PassphraseFake(sessions: vault.sessions),
        connectionStateService: ConnectionFake(),
      ),
    );
    privacy.covers.add(const PrivacyCover(1, 1, PrivacyState.empty));
    await _paint(tester);
    expect(RendererBinding.instance.sendFramesToEngine, isFalse);
    pending.complete(AppLanguageChoice.ko);
    await _paint(tester);
    expect(RendererBinding.instance.sendFramesToEngine, isTrue);
    expect(vaultLanguage, AppLanguage.ko);
  });

  testWidgets('the device changing language follows only when asked to', (
    tester,
  ) async {
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await mountWelcome(tester, MemoryAppLanguage());
    tester.platformDispatcher.localesTestValue = [
      const Locale.fromSubtags(
        languageCode: 'zh',
        scriptCode: 'Hant',
        countryCode: 'TW',
      ),
      const Locale('ko', 'KR'),
    ];
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(shown('새 금고 만들기'), findsOneWidget);
  });

  testWidgets(
    'digits already typed survive a change, and native hears nothing',
    (tester) async {
      const operation =
          'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc';
      final actor = CredentialOperationActor();
      final controller = CredentialRouteController(actor);
      addTearDown(actor.dispose);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: VaultKeyboardToolbar(
            child: CredentialRoutePresenter(
              credentials: controller,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );
      final terminal = controller.run(
        operation,
        CredentialFlow.unlock,
        () async => actor.need(operation),
      );
      await _paint(tester);
      await tester.pumpAndSettle();
      expect(find.text("Enter a vault's PIN"), findsOneWidget);
      for (final digit in ['1', '2', '3']) {
        await tester.tap(vaultControl('vault.credential.pin.key.$digit'));
        await tester.pump(const Duration(milliseconds: 200));
      }
      int typed() =>
          tester.widget<VaultPinDots>(find.byType(VaultPinDots)).length;
      expect(typed(), 3);

      applyVaultLanguage(AppLanguage.ko);
      rebuildForLanguage(tester.element(find.byType(MaterialApp)));
      await tester.pumpAndSettle();

      expect(shown('금고 PIN을 입력해 주세요'), findsOneWidget);
      expect(typed(), 3);
      expect(controller.phase, CredentialRoutePhase.active);
      expect(actor.issued, 1);
      expect(actor.comparisons, 0);
      expect(actor.revokes, 0);
      await controller.revoke(operation);
      await terminal;
      await tester.pumpAndSettle();
    },
  );

  for (final language in AppLanguage.values) {
    for (final (width, height) in [(320.0, 568.0), (375.0, 667.0)]) {
      testWidgets('Welcome language control clears the actions in '
          '${language.name} at ${width.toInt()}', (tester) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = Size(width, height);
        addTearDown(tester.view.reset);
        await mountWelcome(
          tester,
          MemoryAppLanguage(
            AppLanguageChoice.values.firstWhere(
              (it) => it.language == language,
            ),
          ),
        );
        expect(tester.takeException(), isNull);
        final control = tester.getRect(find.byType(WelcomeLanguageButton));
        expect(control.right, lessThanOrEqualTo(width));
        expect(control.height, greaterThanOrEqualTo(44));
        expect(find.text(language.nativeName), findsOneWidget);
        // Without a Material above it, Flutter underlines the name in yellow.
        final name = tester.widget<RichText>(
          find.descendant(
            of: find.text(language.nativeName),
            matching: find.byType(RichText),
          ),
        );
        expect(name.text.style!.decoration, isNot(TextDecoration.underline));
        final create = tester.getRect(
          vaultControl(VaultSemanticIds.setupCreate),
        );
        expect(control.overlaps(create), isFalse);
      });
    }
  }

  testWidgets('every language can be reached at the largest text size', (
    tester,
  ) async {
    tester.view
      ..physicalSize = const Size(320, 568)
      ..devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    final language = MemoryAppLanguage(AppLanguageChoice.en);
    await mountWelcome(tester, language);
    await tester.tap(vaultControl(VaultSemanticIds.setupLanguage));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    final last = find.text(AppLanguage.zhHans.nativeName);
    await tester.ensureVisible(last);
    await tester.pump();
    expect(last.hitTestable(), findsOneWidget);
    await tester.tap(last);
    await _paint(tester);
    expect(language.value, AppLanguageChoice.zhHans);
  });
}

final class _PendingLanguage extends MemoryAppLanguage {
  _PendingLanguage(this._pending);
  final Future<AppLanguageChoice> _pending;

  @override
  Future<AppLanguageChoice> read() => _pending;
}
