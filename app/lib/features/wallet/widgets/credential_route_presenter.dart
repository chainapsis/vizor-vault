import 'package:material_ui/material_ui.dart';

import '../../../core/native/credential_operation_contract.dart';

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
                    child: _CredentialEditorOverlay(
                      key: ValueKey((frame.context, frame.purpose)),
                      child: _CredentialPresentation(
                        controller: credentials,
                        frame: frame,
                      ),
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

/// Credential routes sit above the app Navigator. Standard selection handles
/// need an Overlay inside that same privacy and input-retirement boundary.
class _CredentialEditorOverlay extends StatefulWidget {
  const _CredentialEditorOverlay({super.key, required this.child});
  final Widget child;
  @override
  State<_CredentialEditorOverlay> createState() =>
      _CredentialEditorOverlayState();
}

class _CredentialEditorOverlayState extends State<_CredentialEditorOverlay> {
  late final _entry = OverlayEntry(builder: (_) => widget.child);
  @override
  void didUpdateWidget(_CredentialEditorOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    _entry.markNeedsBuild();
  }

  @override
  Widget build(BuildContext context) => Overlay(initialEntries: [_entry]);

  @override
  void dispose() {
    _entry.remove();
    _entry.dispose();
    super.dispose();
  }
}

/// Retains public heading paint only. Every input still has its own identity,
/// retirement registration, controllers and widget lifetime.
class _CredentialPresentation extends StatefulWidget {
  const _CredentialPresentation({
    required this.controller,
    required this.frame,
  });
  final CredentialRouteController controller;
  final CredentialFormState frame;
  @override
  State<_CredentialPresentation> createState() =>
      _CredentialPresentationState();
}

class _CredentialPresentationState extends State<_CredentialPresentation>
    with SingleTickerProviderStateMixin {
  final _mark = GlobalKey();
  final _title = GlobalKey();
  late final _transition = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 140),
    value: 1,
  );
  Animation<double> _incomingOpacity = const AlwaysStoppedAnimation(1);
  Animation<double> _outgoingOpacity = const AlwaysStoppedAnimation(0);
  CredentialMethodShape Function()? _shape;
  CredentialMethodShape? _outgoing;

  @override
  void initState() {
    super.initState();
    _transition.addListener(() {
      if (_transition.value >= .5 && _outgoing != null) {
        setState(() => _outgoing = null);
      }
    });
  }

  VoidCallback _registerShape(CredentialMethodShape Function() shape) {
    _shape = shape;
    return () {
      if (identical(_shape, shape)) _shape = null;
    };
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) && _outgoing != null) {
      _outgoing = null;
      _finishTransition();
    }
  }

  @override
  void didUpdateWidget(_CredentialPresentation oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.frame.identity != widget.frame.identity) {
      final incomingFrom = _outgoingOpacity.value;
      final outgoingFrom = _incomingOpacity.value;
      final shape =
          oldWidget.frame.flow == CredentialFlow.unlock &&
              oldWidget.frame.method != widget.frame.method &&
              !MediaQuery.disableAnimationsOf(context)
          ? _shape?.call()
          : null;
      _shape = null;
      _outgoing = shape?.hasContent == true ? shape : null;
      if (_outgoing == null) {
        _finishTransition();
      } else {
        _transition.stop();
        _transition.value = 0;
        _incomingOpacity = Tween(
          begin: incomingFrom,
          end: 1.0,
        ).chain(CurveTween(curve: Curves.easeOut)).animate(_transition);
        _outgoingOpacity = Tween(begin: outgoingFrom, end: 0.0)
            .chain(
              CurveTween(curve: const Interval(0, .5, curve: Curves.easeOut)),
            )
            .animate(_transition);
        _transition.forward();
      }
    }
  }

  void _finishTransition() {
    _transition.stop();
    _transition.value = 1;
    _incomingOpacity = const AlwaysStoppedAnimation(1);
    _outgoingOpacity = const AlwaysStoppedAnimation(0);
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      CredentialRouteForm(
        key: ValueKey(widget.frame.identity),
        controller: widget.controller,
        frame: widget.frame,
        markKey: _mark,
        titleKey: _title,
        entryOpacity: _incomingOpacity,
        registerShape: _registerShape,
      ),
      if (_outgoing case final shape?)
        ExcludeSemantics(
          child: ExcludeFocus(
            child: IgnorePointer(
              child: FadeTransition(
                opacity: _outgoingOpacity,
                child: Material(type: MaterialType.transparency, child: shape),
              ),
            ),
          ),
        ),
    ],
  );

  @override
  void dispose() {
    _shape = null;
    _outgoing = null;
    _transition.dispose();
    super.dispose();
  }
}
