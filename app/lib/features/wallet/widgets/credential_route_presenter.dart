import 'package:material_ui/material_ui.dart';

import '../state/credential_route_controller.dart';
import 'credential_route_form.dart';

/// Local credential form above the Navigator; terminal results remove it directly.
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
      return Stack(
        fit: StackFit.expand,
        children: [
          ExcludeSemantics(
            excluding: frame != null,
            child: IgnorePointer(
              ignoring: frame != null,
              child: ExcludeFocus(excluding: frame != null, child: child),
            ),
          ),
          if (frame != null)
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
