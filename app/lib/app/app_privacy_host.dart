import 'package:material_ui/material_ui.dart';

import '../core/native/credential_operation_contract.dart';
import '../features/wallet/screens/wallet_entry_public_screen.dart';
import 'privacy_cover_controller.dart';

/// A single matching opaque app frame can acknowledge OS privacy protection.
class AppPrivacyHost extends StatefulWidget {
  const AppPrivacyHost({
    super.key,
    required this.privacy,
    required this.lockFailure,
    required this.child,
  });
  final PrivacyCoverController privacy;
  final bool lockFailure;
  final Widget child;
  @override
  State<AppPrivacyHost> createState() => _AppPrivacyHostState();
}

class _AppPrivacyHostState extends State<AppPrivacyHost> {
  int? _queuedGeneration;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.privacy,
    builder: (context, _) {
      final privacy = widget.privacy;
      final tuple = privacy.current;
      if (privacy.covered &&
          tuple != null &&
          _queuedGeneration != privacy.frameGeneration) {
        final generation = privacy.frameGeneration;
        _queuedGeneration = generation;
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          WidgetsBinding.instance.scheduleFrame();
          await WidgetsBinding.instance.endOfFrame;
          if (mounted &&
              identical(widget.privacy, privacy) &&
              privacy.current == tuple &&
              privacy.frameGeneration == generation) {
            await privacy.acknowledgeFrame(tuple);
          }
        });
      }
      return Stack(
        fit: StackFit.expand,
        children: [
          ExcludeSemantics(
            excluding: privacy.covered,
            child: IgnorePointer(
              ignoring: privacy.covered,
              child: ExcludeFocus(
                excluding: privacy.covered,
                child: widget.child,
              ),
            ),
          ),
          if (privacy.covered)
            WalletEntryPublicScreen(
              state:
                  tuple?.state == PrivacyState.unavailable && widget.lockFailure
                  ? WalletEntryPublicState.lockFailure
                  : WalletEntryPublicState.waiting,
            ),
        ],
      );
    },
  );
}
