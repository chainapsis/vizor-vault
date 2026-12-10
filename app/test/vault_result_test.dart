import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/vault_icons.dart';
import 'package:vizor_vault/core/design/widgets/result_badge.dart';
import 'package:vizor_vault/core/design/widgets/result_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/vault_text_action.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart'
    show VaultSupportDetails, showVaultSheet;
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/widgets/vault_result.dart';

import 'support/vault_semantic_finders.dart';

void main() {
  for (final variant in VaultResultVariant.values) {
    testWidgets('result keeps its role palette and glyph for $variant', (
      t,
    ) async {
      await t.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: VaultResult(
            variant: variant,
            title: 'Public result',
            detail: '',
          ),
        ),
      );
      await t.pumpAndSettle();
      final badge = t.widget<ResultBadge>(find.byType(ResultBadge));
      final neutral =
          variant == VaultResultVariant.notice ||
          variant == VaultResultVariant.closeOnly ||
          variant == VaultResultVariant.preSignRefusal;
      expect(
        badge.icon,
        neutral
            ? VaultIcons.infoI
            : variant == VaultResultVariant.recoveryBlocked
            ? VaultIcons.close
            : VaultIcons.alert,
      );
      expect(
        badge.tone,
        neutral
            ? ResultTone.neutral
            : variant == VaultResultVariant.recoveryBlocked
            ? ResultTone.danger
            : ResultTone.warn,
      );
      expect(badge.size, variant == VaultResultVariant.notice ? 40 : 72);
      expect(
        badge.glyphDelay,
        variant == VaultResultVariant.notice
            ? const Duration(milliseconds: 45)
            : null,
      );
      expect(VaultIcons.infoI.codePoint, 0xf59b);
      expect(VaultIcons.infoI.fontFamily, VaultIcons.close.fontFamily);
    });
  }

  testWidgets(
    'large-text notice keeps every action reachable on a short phone',
    (t) async {
      t.view.physicalSize = const Size(320, 568);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      var choices = 0;
      await t.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showVaultSheet<void>(
                  context,
                  builder: (context, close) => VaultResult(
                    variant: VaultResultVariant.notice,
                    title: 'This phone is connected to a network',
                    detail: 'Turn on Airplane Mode before signing.',
                    supplement: const Text(
                      'Network settings are still on. Check this phone before continuing.',
                    ),
                    onClose: close,
                    primaryAction: const VaultResultAction(
                      label: 'Check again',
                      onPressed: null,
                    ),
                    secondaryActions: [
                      VaultResultAction(
                        label: 'Ignore until Vizor Vault locks',
                        onPressed: () => choices++,
                      ),
                    ],
                  ),
                ),
                child: const Text('Open notice'),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('Open notice'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      await t.ensureVisible(find.text('Ignore until Vizor Vault locks'));
      await t.pumpAndSettle();
      await t.tap(find.text('Ignore until Vizor Vault locks').hitTestable());
      expect(choices, 1);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('retry retains a disabled operation and the admitted Close', (
    t,
  ) async {
    var exits = 0;
    await t.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: VaultResult(
          variant: VaultResultVariant.retry,
          title: 'Could not complete the check',
          detail: 'Try again while this app is active.',
          primaryAction: const VaultResultAction(
            label: 'Try again',
            onPressed: null,
          ),
          secondaryActions: [
            VaultResultAction(label: 'Close', onPressed: () => exits++),
          ],
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(t.widget<VaultButton>(find.byType(VaultButton)).onPressed, isNull);
    expect(find.byType(VaultTextAction), findsOneWidget);
    await t.tap(find.text('Close'));
    expect(exits, 1);
    expect(
      t.widget<ResultScaffold>(find.byType(ResultScaffold)).close,
      isFalse,
    );
  });

  testWidgets('refusal has one Close and retains its corrective action', (
    t,
  ) async {
    var exits = 0;
    var corrections = 0;
    await t.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: VaultResult(
          variant: VaultResultVariant.preSignRefusal,
          title: 'This request cannot be signed',
          detail: 'Check the account in your wallet app.',
          assurance: 'Nothing was signed.',
          primaryAction: VaultResultAction(
            label: 'Close',
            onPressed: () => exits++,
          ),
          secondaryActions: [
            VaultResultAction(
              label: 'Scan again',
              onPressed: () => corrections++,
            ),
          ],
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.byType(VaultSupportDetails), findsNothing);
    expect(find.text('Close'), findsOneWidget);
    await t.tap(find.text('Scan again'));
    expect(corrections, 1);
    expect(exits, 0);
    await t.tap(find.text('Close'));
    expect(exits, 1);
  });

  testWidgets('notice closes only its own route through the header', (t) async {
    await t.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showVaultSheet<void>(
                context,
                builder: (context, close) => VaultResult(
                  variant: VaultResultVariant.notice,
                  title: 'Notice',
                  detail: 'This setting could not be checked.',
                  onClose: close,
                ),
              ),
              child: const Text('Open notice'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('Open notice'));
    await t.pumpAndSettle();
    expect(find.byType(VaultButton), findsNothing);
    expect(find.text('This setting could not be checked.'), findsOneWidget);
    await t.tap(vaultControl('vault.action.close'));
    await t.pumpAndSettle();
    expect(find.text('This setting could not be checked.'), findsNothing);
    expect(find.text('Open notice'), findsOneWidget);
  });
}
