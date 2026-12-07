import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/theme/theme.dart';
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
                      body: Stack(
                        fit: StackFit.expand,
                        children: [
                          Positioned(
                            top: MediaQuery.viewPaddingOf(context).top + 68,
                            left: 0,
                            right: 0,
                            child: ExcludeSemantics(
                              child: Center(
                                child: Image.asset(
                                  'ios/Runner/LiquidMetal/vault_mark_frame0_${colors.isDark ? 'dark' : 'light'}.png',
                                  width: 56,
                                  height: 56,
                                ),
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
    );
  }
}
