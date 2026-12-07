import 'package:material_ui/material_ui.dart';

import '../features/wallet/screens/wallet_entry_public_screen.dart';
import '../features/wallet/screens/pending_unlock_screen.dart';
import 'privacy_cover_controller.dart';

/// Private input joins the existing global cover without a new rendering ACK.
class AppPrivacyScope extends InheritedWidget {
  const AppPrivacyScope({
    super.key,
    required this.privacy,
    required super.child,
  });
  final PrivacyCoverController privacy;
  static PrivacyCoverController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppPrivacyScope>()?.privacy;
  @override
  bool updateShouldNotify(AppPrivacyScope oldWidget) =>
      privacy != oldWidget.privacy;
}

/// A single matching opaque app frame can acknowledge OS privacy protection.
class AppPrivacyHost extends StatefulWidget {
  const AppPrivacyHost({
    super.key,
    required this.privacy,
    required this.lockFailure,
    required this.child,
    this.retrying = false,
    this.retryFailed = false,
    this.preparingExplicitLock = false,
    this.explicitLockFrameKey,
    this.onExplicitLockPresented,
    this.onRetry,
  });
  final PrivacyCoverController privacy;
  final bool lockFailure;
  final bool retrying;
  final bool retryFailed;
  final bool preparingExplicitLock;
  final Key? explicitLockFrameKey;
  final VoidCallback? onExplicitLockPresented;
  final VoidCallback? onRetry;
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
      final failure =
          widget.lockFailure || widget.retrying || widget.retryFailed;
      final covered =
          privacy.covered || failure || widget.preparingExplicitLock;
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
            excluding: covered,
            child: IgnorePointer(
              ignoring: covered,
              child: ExcludeFocus(
                excluding: covered,
                child: AppPrivacyScope(privacy: privacy, child: widget.child),
              ),
            ),
          ),
          if (!failure && widget.preparingExplicitLock)
            PendingUnlockScreen(
              key: widget.explicitLockFrameKey,
              onPresented: widget.onExplicitLockPresented,
            )
          else if (covered)
            WalletEntryPublicScreen(
              state: failure
                  ? WalletEntryPublicState.lockFailure
                  : WalletEntryPublicState.waiting,
              retrying: widget.retrying,
              retryFailed: widget.retryFailed,
              onRetry: widget.onRetry,
            ),
        ],
      );
    },
  );
}
