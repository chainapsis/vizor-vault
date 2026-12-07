import 'package:material_ui/material_ui.dart';

import '../state/credential_route_controller.dart';
import '../state/credential_form_state.dart';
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
                    child: _CredentialPresentation(
                      key: ValueKey((frame.context, frame.purpose)),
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

/// Retains public heading paint only. Every input still has its own identity,
/// retirement registration, controllers and widget lifetime.
class _CredentialPresentation extends StatefulWidget {
  const _CredentialPresentation({
    super.key,
    required this.controller,
    required this.frame,
  });
  final CredentialRouteController controller;
  final CredentialFormState frame;
  @override
  State<_CredentialPresentation> createState() =>
      _CredentialPresentationState();
}

class _CredentialPresentationState extends State<_CredentialPresentation> {
  final _mark = GlobalKey();
  final _title = GlobalKey();
  bool _animateEntry = false;
  @override
  void didUpdateWidget(_CredentialPresentation oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.frame.identity != widget.frame.identity) {
      _animateEntry = oldWidget.frame.method != widget.frame.method;
    }
  }

  @override
  Widget build(BuildContext context) => CredentialRouteForm(
    key: ValueKey(widget.frame.identity),
    controller: widget.controller,
    frame: widget.frame,
    markKey: _mark,
    titleKey: _title,
    animateEntry: _animateEntry,
  );
}
