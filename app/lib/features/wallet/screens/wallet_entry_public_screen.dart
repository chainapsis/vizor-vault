import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/widgets/vault_logo.dart';
import '../../../core/design/widgets/result_badge.dart';
import '../../../core/design/widgets/result_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';

/// Presentation only. Neither state confirms native Lock or wallet access.
enum WalletEntryPublicState { waiting, lockFailure }

/// Opaque public entry chrome, with no credential or native-operation owner.
/// Native operation admission and the one global privacy handshake belong to
/// the eventual caller; this widget issues no operation or acknowledgement.
class WalletEntryPublicScreen extends StatelessWidget {
  const WalletEntryPublicScreen({
    super.key,
    required this.state,
    this.retrying = false,
    this.retryFailed = false,
    this.onRetry,
  });

  final WalletEntryPublicState state;
  final bool retrying;
  final bool retryFailed;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final waiting = state == WalletEntryPublicState.waiting;
    final colors = context.colors;
    final type = context.type;
    return PopScope<void>(
      canPop: false,
      child: BlockSemantics(
        child: FocusScope(
          autofocus: true,
          descendantsAreFocusable: !waiting && !retrying && !retryFailed,
          includeSemantics: false,
          onKeyEvent: (_, _) => !waiting && !retrying && !retryFailed
              ? KeyEventResult.ignored
              : KeyEventResult.handled,
          child: Listener(
            behavior: HitTestBehavior.opaque,
            child: Semantics(
              container: true,
              identifier: waiting
                  ? VaultSemanticIds.screenWalletEntryWaiting
                  : VaultSemanticIds.screenWalletLockFailure,
              child: !waiting
                  ? ResultScaffold(
                      handlesSystemBack: false,
                      hero: const ResultBadge(tone: ResultTone.warn),
                      title: retryFailed
                          ? ScreenCopy.reopenApp
                          : retrying
                          ? ScreenCopy.checkingAgain
                          : ScreenCopy.closeCheckFailed,
                      detail: retryFailed
                          ? ScreenCopy.closeCheckStillFailed
                          : retrying
                          ? ScreenCopy.waitBeforeContinuing
                          : ScreenCopy.retryCloseCheck,
                      actions: [
                        if (!retryFailed)
                          VaultButton(
                            label: retrying
                                ? ScreenCopy.checkingAgainAction
                                : ScreenCopy.tryAgain,
                            identifier: VaultSemanticIds.walletFailureRetry,
                            onPressed: retrying ? null : onRetry,
                            icon: retrying
                                ? SizedBox.square(
                                    dimension: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: colors.inkSecondary,
                                    ),
                                  )
                                : null,
                          ),
                      ],
                    )
                  : Scaffold(
                      backgroundColor: colors.canvas,
                      body: SafeArea(
                        child: LayoutBuilder(
                          builder: (context, bounds) => SingleChildScrollView(
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                minHeight: bounds.maxHeight,
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 24,
                                  vertical: 24,
                                ),
                                child: Center(
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxWidth: 520,
                                    ),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const ExcludeSemantics(
                                          child: VaultLogoMetal(
                                            size: VaultLogoMetal.promptSize,
                                          ),
                                        ),
                                        const SizedBox(height: 28),
                                        Semantics(
                                          header: true,
                                          child: BalancedText(
                                            ScreenCopy.productName,
                                            textAlign: TextAlign.center,
                                            style: type.title.copyWith(
                                              color: colors.ink,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(height: 10),
                                        Semantics(
                                          liveRegion: true,
                                          child: BalancedText(
                                            ScreenCopy.finishingOnThisPhone,
                                            textAlign: TextAlign.center,
                                            style: type.body.copyWith(
                                              color: colors.inkSecondary,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
