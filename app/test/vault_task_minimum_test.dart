import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/design_tokens.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart' show Dock;
import 'package:vizor_vault/core/design/widgets/vault_window_layout.dart';

class _NonlinearScaler extends TextScaler {
  const _NonlinearScaler();

  @override
  double scale(double fontSize) =>
      fontSize <= 24 ? fontSize * 2 : 48 + (fontSize - 24) * 1.17;

  @override
  double get textScaleFactor => 2;
}

void main() {
  test('fixed frame dimensions keep the compact width and dock height', () {
    expect(VaultTaskMinimum.width, 272);
    expect(VaultTaskMinimum.bar, 52);
    expect(VaultTaskMinimum.dock, 74);
    expect(VaultTaskMinimum.barAndDock, 52 + 74);
    expect(VaultTaskMinimum.extraAction, 54 + 12);
  });

  for (final (name, scaler) in const [
    ('default', TextScaler.noScaling),
    ('large', TextScaler.linear(2)),
    ('nonlinear', _NonlinearScaler()),
  ]) {
    testWidgets('task minima scale only the visible content at $name size', (
      tester,
    ) async {
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(textScaler: scaler),
          child: const SizedBox.shrink(),
        ),
      );
      final context = tester.element(find.byType(SizedBox));
      for (final content in [22.0, 54.0, 76.0, 100.0]) {
        expect(
          VaultTaskMinimum.withContent(context, content),
          Size(272, 52 + 74 + scaler.scale(content)),
        );
      }
      for (final content in [54.0, 60.0]) {
        expect(
          VaultTaskMinimum.withoutDock(context, content),
          Size(272, 52 + scaler.scale(content)),
        );
      }

      void check(double fixed, double content, double expectedHeight) {
        expect(
          VaultTaskMinimum.withContent(context, content, fixedHeight: fixed),
          Size(272, expectedHeight),
        );
      }

      const bar = VaultTaskMinimum.bar;
      const dock = VaultTaskMinimum.barAndDock;
      check(
        VaultTaskMinimum.barAndTwoActions,
        22,
        52 + 74 + 54 + 12 + scaler.scale(22),
      );
      check(bar + 2 * VaultSpacing.md, 58, 52 + 2 * 16 + scaler.scale(58));
      check(bar + 84, 54, 52 + 84 + scaler.scale(54));
      check(dock + 68 + 22, 54, 52 + 74 + 68 + 22 + scaler.scale(54));
      check(dock + 56, 76, 52 + 74 + 56 + scaler.scale(76));
      check(
        2 * VaultSizing.primaryAction + Dock.gap,
        54,
        2 * 54 + 12 + scaler.scale(54),
      );
      check(
        kToolbarHeight + VaultSizing.slider + VaultSpacing.md,
        54,
        56 + 56 + 16 + scaler.scale(54),
      );

      for (final action in [false, true]) {
        final controls = bar + (action ? VaultTaskMinimum.dock : 0);
        final retry = dock + (action ? VaultTaskMinimum.extraAction : 0);
        check(controls, 22, 52 + (action ? 74 : 0) + scaler.scale(22));
        check(retry, 22, 52 + 74 + (action ? 54 + 12 : 0) + scaler.scale(22));
        for (final support in [false, true]) {
          check(
            controls + (support ? 64 : 0),
            54,
            52 + (action ? 74 : 0) + (support ? 64 : 0) + scaler.scale(54),
          );
          check(
            dock + (support ? 56 : 0) + (action ? 56 : 0),
            22,
            52 + 74 + (support ? 56 : 0) + (action ? 56 : 0) + scaler.scale(22),
          );
          check(
            retry + (support ? 48 + 16 : 0),
            22,
            52 +
                74 +
                (action ? 54 + 12 : 0) +
                (support ? 48 + 16 : 0) +
                scaler.scale(22),
          );
        }
      }
    });
  }
}
