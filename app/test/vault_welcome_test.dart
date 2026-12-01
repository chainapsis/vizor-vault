import 'package:vizor_vault/core/design/widgets/vault_logo.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/app_copy.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/features/setup/screens/welcome_screen.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:flutter/rendering.dart';

import 'support/vault_semantic_finders.dart';

import 'support/design_capture.dart';

void main() {
  setUpAll(loadCaptureFonts);
  for (final viewport in [
    ...captureViewports,
    (
      name: '320-568-200-light',
      size: const Size(320, 568),
      textScale: 2.0,
      brightness: Brightness.light,
    ),
  ]) {
    for (final notice in [null, AppCopy.message(AppMessage.walletRemoved)]) {
      testWidgets(
        'draft Welcome actions and status at ${viewport.name} notice=${notice != null}',
        (t) async {
          configureCaptureViewport(t, viewport, safeArea: true);
          final semantics = t.ensureSemantics();
          try {
            final actions = <String>[];
            await t.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(viewport.brightness),
                home: WelcomeScreen(
                  onCreate: () => actions.add('create'),
                  onRestore: () => actions.add('restore'),
                  notice: notice,
                ),
              ),
            );
            await t.pumpAndSettle();
            expect(
              t.getTopLeft(find.byType(SingleChildScrollView)).dy,
              t.view.padding.top / t.view.devicePixelRatio,
              reason: 'Scrolling content stays below the status bar.',
            );
            expect(
              find.bySemanticsIdentifier(VaultSemanticIds.screenWelcome),
              findsOneWidget,
            );
            expect(find.text('Haze'), findsNothing);
            expect(find.text('Vizor Vault'), findsOneWidget);
            expect(find.bySemanticsLabel('Vizor Vault'), findsOneWidget);
            final mark = find.byType(VaultLogoMetal);
            final testnet = find.text('Zcash testnet');
            expect(
              testnet,
              kSignerNetwork == 'testnet' ? findsOneWidget : findsNothing,
            );
            if (kSignerNetwork == 'testnet') {
              expect(
                t.getRect(testnet).bottom,
                lessThanOrEqualTo(t.getRect(mark).top),
              );
            }
            final subtitle = find.text(
              'Offline transaction signer for Vizor Wallet',
            );
            expect(mark, findsOneWidget);
            expect(subtitle, findsOneWidget);
            expect(
              t.getRect(mark).bottom,
              lessThanOrEqualTo(t.getRect(find.text('Vizor Vault')).top),
            );
            expect(
              t.getRect(subtitle).bottom,
              lessThan(
                t.getRect(find.byKey(const ValueKey('welcome-create'))).top,
              ),
            );
            expect(
              find.bySemanticsIdentifier(VaultSemanticIds.settingsEntry),
              findsNothing,
            );
            final create = find.byKey(const ValueKey('welcome-create'));
            final restore = find.byKey(const ValueKey('welcome-restore'));
            final heading = t.widget<Text>(find.text('Vizor Vault'));
            expect(heading.style!.fontWeight, FontWeight.w500);
            expect(heading.style!.fontSize, greaterThanOrEqualTo(36));
            expect(
              t.getSemantics(find.text('Vizor Vault')).flagsCollection.isHeader,
              isTrue,
            );
            if (notice != null) {
              expect(
                t.getRect(find.text(notice)).bottom,
                lessThan(t.getRect(create).top),
              );
            }
            expect(
              t.getRect(create).center.dx,
              closeTo(viewport.size.width / 2, .01),
            );
            expect(
              t.getRect(restore).center.dx,
              closeTo(viewport.size.width / 2, .01),
            );
            if (notice == null &&
                viewport.textScale == 1 &&
                viewport.size.height >= 812) {
              expect(create.hitTestable(), findsOneWidget);
              expect(restore.hitTestable(), findsOneWidget);
              expect(
                t.getRect(create).top,
                greaterThan(viewport.size.height * .65),
              );
              expect(
                t.getRect(restore).bottom,
                lessThanOrEqualTo(viewport.size.height - 34),
              );
            }
            for (final (button, label, event, id) in [
              (
                create,
                'Set up new vault',
                'create',
                VaultSemanticIds.setupCreate,
              ),
              (
                restore,
                'Restore from secret passphrase',
                'restore',
                VaultSemanticIds.setupRestore,
              ),
            ]) {
              await t.ensureVisible(button);
              await t.pumpAndSettle();
              expect(button.hitTestable(), findsOneWidget);
              expect(t.getSize(button).height, greaterThanOrEqualTo(54));
              final text = find.descendant(
                of: button,
                matching: find.text(label),
              );
              expect(
                t.getRect(text).center.dx,
                closeTo(t.getRect(button).center.dx, .01),
              );
              expect(
                t.getRect(text).bottom,
                lessThanOrEqualTo(t.getRect(button).bottom),
              );
              final paragraph = t.renderObject<RenderParagraph>(text);
              expect(t.widget<Text>(text).textAlign, TextAlign.center);
              expect(paragraph.didExceedMaxLines, isFalse);
              expect(
                t.getRect(text).top,
                greaterThan(t.getRect(button).top + 8),
              );
              expect(
                paragraph.textScaler.scale(paragraph.text.style!.fontSize!),
                (t.widget<Text>(text).style!.fontSize!) * viewport.textScale,
              );
              final control = find.bySemanticsIdentifier(id);
              expect(control, findsOneWidget);
              expect(
                t
                    .getSemantics(control)
                    .getSemanticsData()
                    .hasAction(SemanticsAction.tap),
                isTrue,
              );
              expect(t.getSemantics(control).getSemanticsData().label, label);
              t.semantics.tap(vaultSemanticsControl(id));
              await t.pump();
              expect(actions.last, event);
              await t.tap(text);
              expect(actions.last, event);
            }
            expect(actions, ['create', 'create', 'restore', 'restore']);
            expect(t.takeException(), isNull);
          } finally {
            semantics.dispose();
          }
        },
      );
    }
  }
  testWidgets('Welcome keeps actual Testnet warning and Back route', (t) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var network = 2;
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.keplr.vizor.vault/native'),
      (_) async => {
        'version': 1,
        'network': network,
        'epoch': signerNetworkState.epoch + 1,
      },
    );
    await verifyNativeSignerNetwork();
    addTearDown(() async {
      network = 1;
      await verifyNativeSignerNetwork();
      messenger.setMockMethodCallHandler(
        const MethodChannel('com.keplr.vizor.vault/native'),
        null,
      );
    });
    var backs = 0;
    await t.pumpWidget(
      MaterialApp(
        home: WelcomeScreen(
          onCreate: () {},
          onRestore: () {},
          onBack: () => backs++,
        ),
      ),
    );
    expect(find.text('Zcash testnet'), findsOneWidget);
    final scope = t.widget<VaultScopeLine>(find.byType(VaultScopeLine));
    expect(scope.cautionLabels, contains('Zcash testnet'));
    expect(
      t.widget<Text>(find.text('Zcash testnet')).style!.color,
      AppColors.warning,
    );
    expect(
      t.getRect(find.text('Zcash testnet')).center.dx,
      closeTo(t.getRect(find.text('Vizor Vault')).center.dx, .01),
    );
    await t.tap(vaultControl(VaultSemanticIds.actionBack));
    expect(backs, 1);
  });
}
