import 'package:material_ui/material_ui.dart';

import '../state/credential_route_controller.dart';
import 'credential_route_form.dart';
import '../screens/wallet_entry_public_screen.dart';

/// Local credential form above the Navigator, retained cleared until adoption.
class CredentialRoutePresenter extends StatelessWidget {
  const CredentialRoutePresenter({
    super.key,
    required this.credentials,
    required this.child,
  });
  final CredentialRouteController credentials;
  final Widget child;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: credentials,
    builder: (context, _) {
      final frame = credentials.frame;
      final checking = credentials.phase == CredentialRoutePhase.checking;
      final covered = credentials.showsCheckingCover;
      return Stack(
        fit: StackFit.expand,
        children: [
          ExcludeSemantics(
            excluding: frame != null || covered,
            child: IgnorePointer(
              ignoring: frame != null || covered,
              child: ExcludeFocus(
                excluding: frame != null || covered,
                child: child,
              ),
            ),
          ),
          if (covered)
            const WalletEntryPublicScreen(state: WalletEntryPublicState.waiting)
          else if (frame != null)
            BlockSemantics(
              child: ExcludeSemantics(
                excluding: checking,
                child: IgnorePointer(
                  ignoring: checking,
                  child: ExcludeFocus(
                    excluding: checking,
                    child: CredentialRouteForm(
                      key: ValueKey(frame.identity),
                      controller: credentials,
                      frame: frame,
                    ),
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );
}
