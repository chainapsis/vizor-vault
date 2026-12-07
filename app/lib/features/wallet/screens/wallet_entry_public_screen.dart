import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/widgets/vault_logo.dart';

/// Presentation only. Neither state confirms native Lock or wallet access.
enum WalletEntryPublicState { waiting, lockFailure }

/// Opaque public entry chrome, with no credential or native-operation owner.
/// Native operation admission and the one global privacy handshake belong to
/// the eventual caller; this widget issues no operation or acknowledgement.
class WalletEntryPublicScreen extends StatelessWidget {
  const WalletEntryPublicScreen({super.key, required this.state});

  final WalletEntryPublicState state;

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
          descendantsAreFocusable: false,
          includeSemantics: false,
          onKeyEvent: (_, _) => KeyEventResult.handled,
          child: Listener(
            behavior: HitTestBehavior.opaque,
            child: Semantics(
              container: true,
              identifier: waiting
                  ? VaultSemanticIds.screenWalletEntryWaiting
                  : VaultSemanticIds.screenWalletLockFailure,
              child: Scaffold(
                backgroundColor: colors.canvas,
                body: SafeArea(
                  child: LayoutBuilder(
                    builder: (context, bounds) => SingleChildScrollView(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: bounds.maxHeight,
                        ),
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: waiting ? 24 : 32,
                            vertical: 24,
                          ),
                          child: Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 520),
                              child: waiting
                                  ? Column(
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
                                    )
                                  : Semantics(
                                      liveRegion: true,
                                      child: BalancedText(
                                        ScreenCopy.reopenBeforeProtectedAction,
                                        textAlign: TextAlign.center,
                                        style: type.callout.copyWith(
                                          color: colors.ink,
                                          height: 24 / 16,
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
        ),
      ),
    );
  }
}
