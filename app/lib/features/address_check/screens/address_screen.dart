import '../../../core/design/widgets/vault_identity.dart';

import 'package:material_ui/material_ui.dart';

import '../native/address_check_client.dart';
import '../state/address_controller.dart';
import '../../../core/native/widgets/scan_presentation_commit.dart';
import '../../../core/design/widgets/step_scaffold.dart' show Dock;
import '../../../core/design/widgets/vault_button.dart' as foundation;
import '../../../core/design/widgets/pool_badge.dart';
import '../../../core/design/widgets/balanced_title.dart';
import '../../../core/copy/controller_copy.dart';
import '../../../core/copy/controller_messages.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/review_parts.dart'
    show DetailRow, FoldableAddress;
import '../../../core/design/widgets/result_badge.dart';
import '../../../core/design/widgets/result_scaffold.dart';
import '../../../core/design/widgets/vault_components.dart';
import '../../../core/design/widgets/vault_window_layout.dart';
import '../../../core/design/widgets/scroll_affordance.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';

part 'address_outcome.dart';
part 'address_verdict.dart';

class AddressScreen extends StatelessWidget {
  const AddressScreen({
    super.key,
    required this.controller,
    required this.onExit,
    required this.walletName,
  });
  final AddressController controller;
  final Future<void> Function() onExit;
  final String walletName;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      if (controller.covered) {
        return const Scaffold(
          body: Center(child: Text(ScreenCopy.addressHidden)),
        );
      }
      final result = controller.verification;
      if (controller.phase == AddressPhase.closing &&
          controller.message == null) {
        return const Scaffold();
      }
      final page = ScanPresentationCommit(
        binding: controller.presentationPending ? result : null,
        onRendered: () => controller.acknowledgeRenderedResult(result!),
        child: Semantics(
          identifier: VaultSemanticIds.screenAddressScan,
          container: true,
          child: result == null || !_designedAddressResult(result)
              ? AbsorbPointer(
                  absorbing: controller.presentationPending,
                  child: _AddressOutcome(
                    result: result,
                    account: walletName,
                    message: controller.message,
                    presentationPending: controller.presentationPending,
                    onExit: onExit,
                  ),
                )
              : Scaffold(
                  appBar: vaultAppBar(
                    context,
                    leadingWidth: 58,
                    leadingPadding: const EdgeInsets.only(left: 10),
                    title: const SizedBox.shrink(),
                  ),
                  body: AbsorbPointer(
                    absorbing: controller.presentationPending,
                    child: SafeArea(
                      child: VaultPage(
                        maxWidth: double.infinity,
                        verticalInset: 32,
                        child: LayoutBuilder(
                          builder: (context, bounds) => ScrollAffordance(
                            fadeEnabled: true,
                            builder: (scroll) => SingleChildScrollView(
                              controller: scroll,
                              padding: EdgeInsets.zero,
                              child: ConstrainedBox(
                                constraints: BoxConstraints(
                                  minHeight: bounds.maxHeight,
                                ),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.start,
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    _AddressVerdictHeading(
                                      result: result,
                                      account: walletName,
                                    ),
                                    const SizedBox(height: 28),
                                    _AddressWell(
                                      address: result.address,
                                      kind: _addressKindLabel(result),
                                      shielded: switch (result.kind) {
                                        AddressKind.ua when result.isHybrid =>
                                          true,
                                        AddressKind.ua
                                            when result.isPqTransparent =>
                                          false,
                                        AddressKind.ua
                                            when result.receiverMask & ~0x05 ==
                                                0 =>
                                          true,
                                        AddressKind.sapling => true,
                                        AddressKind.p2pkh ||
                                        AddressKind.p2sh ||
                                        AddressKind.tex => false,
                                        _ => null,
                                      },
                                      wallet:
                                          result.verdict ==
                                              AddressVerdict.ownedReceive
                                          ? walletName
                                          : null,
                                    ),
                                    if (controller.message != null) ...[
                                      const SizedBox(height: 16),
                                      Semantics(
                                        liveRegion: true,
                                        child: Text(
                                          controllerMessageText(
                                            controller.message!,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  bottomNavigationBar: Dock(
                    key: const ValueKey('address-result-decision-dock'),
                    children: [
                      foundation.VaultButton(
                        label: ScreenCopy.done,
                        onPressed: controller.presentationPending
                            ? null
                            : onExit,
                        identifier: VaultSemanticIds.responseHideHome,
                      ),
                    ],
                  ),
                ),
        ),
      );
      return VaultTaskFrame(
        backgroundColor: context.colors.canvas,
        // Keep outcomes and their controls in the same pane.
        minimum: const Size(
          VaultTaskMinimum.width,
          kToolbarHeight + 72 + VaultSizing.primaryAction + 2 * VaultSpace.lg,
        ),
        child: page,
      );
    },
  );
}
