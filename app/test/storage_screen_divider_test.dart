import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/grouped.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/app/storage/vault_problem.dart';

import 'support/custody_fakes.dart';

// Presentation-only combinations. Native inventory parsing and custody
// authority remain real; only the displayed problem classification is fixed.
class _StoragePresentation extends AppController {
  _StoragePresentation(
    super.signer, {
    required bool recoveryEligible,
    required this.inspectable,
  }) : super(initialStage: AppStage.storageBlocked) {
    inventory = VaultInventory.fromNative({
      'version': 1,
      'state': recoveryEligible ? 'locked' : 'unavailable',
      if (recoveryEligible) 'profile': 'android-strongbox',
      'recoveryEligible': recoveryEligible,
    });
  }

  final bool inspectable;

  @override
  VaultProblem get storageProblem => inspectable
      ? const VaultProblem.observation(VaultProblemKind.unavailable)
      : const VaultProblem.cleanup();
}

void main() {
  for (final recoveryEligible in [false, true]) {
    for (final canInspect in [false, true]) {
      testWidgets(
        'storage actions only divide two rows: recovery=$recoveryEligible inspect=$canInspect',
        (tester) async {
          final signer = VaultController(CustodyObservationNative());
          final controller = _StoragePresentation(
            signer,
            recoveryEligible: recoveryEligible,
            inspectable: canInspect,
          );
          addTearDown(() {
            controller.dispose();
            signer.dispose();
          });
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light),
              home: StorageScreen(controller: controller),
            ),
          );
          await tester.pumpAndSettle();

          final cards = tester
              .widgetList<GroupCard>(find.byType(GroupCard))
              .where(
                (surface) =>
                    surface.children.single is Padding &&
                    (surface.children.single as Padding).child is Column &&
                    ((surface.children.single as Padding).child as Column)
                        .children
                        .any((child) => child is VaultListRow),
              )
              .toList();
          final expectedRows =
              (recoveryEligible ? 1 : 0) + (canInspect ? 1 : 0);
          if (expectedRows == 0) {
            expect(cards, isEmpty);
          } else {
            expect(cards, hasLength(1));
            final children =
                ((cards.single.children.single as Padding).child as Column)
                    .children;
            expect(children.first, isA<VaultListRow>());
            expect(children.last, isA<VaultListRow>());
            expect(children.whereType<VaultListRow>(), hasLength(expectedRows));
            expect(
              children.whereType<Divider>(),
              hasLength(expectedRows == 2 ? 1 : 0),
            );
            if (expectedRows == 2) expect(children[1], isA<Divider>());
          }
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
