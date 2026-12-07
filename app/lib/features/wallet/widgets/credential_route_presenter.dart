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

class _CredentialPresentationState extends State<_CredentialPresentation>
    with SingleTickerProviderStateMixin {
  final _mark = GlobalKey();
  final _title = GlobalKey();
  late final _opacity = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 140),
    value: 1,
  );
  CredentialMethodShape Function()? _shape;
  CredentialMethodShape? _outgoing;

  @override
  void initState() {
    super.initState();
    _opacity.addStatusListener((status) {
      if (status == AnimationStatus.completed && _outgoing != null) {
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
      _opacity.stop();
      _opacity.value = 1;
    }
  }

  @override
  void didUpdateWidget(_CredentialPresentation oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.frame.identity != widget.frame.identity) {
      final start = _outgoing == null ? 0.0 : 1 - _opacity.value;
      final shape =
          oldWidget.frame.flow == CredentialFlow.unlock &&
              oldWidget.frame.method != widget.frame.method &&
              !MediaQuery.disableAnimationsOf(context)
          ? _shape?.call()
          : null;
      _shape = null;
      _outgoing = shape?.hasContent == true ? shape : null;
      if (_outgoing == null) {
        _opacity.stop();
        _opacity.value = 1;
      } else {
        _opacity.value = start;
        _opacity.animateTo(
          1,
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOut,
        );
      }
    }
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
        entryOpacity: _opacity,
        registerShape: _registerShape,
      ),
      if (_outgoing case final shape?)
        ExcludeSemantics(
          child: ExcludeFocus(
            child: IgnorePointer(
              child: FadeTransition(
                opacity: ReverseAnimation(_opacity),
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
    _opacity.dispose();
    super.dispose();
  }
}
