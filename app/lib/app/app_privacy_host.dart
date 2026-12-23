import 'package:material_ui/material_ui.dart';

import '../features/wallet/screens/wallet_entry_public_screen.dart';
import '../features/wallet/screens/pending_unlock_screen.dart';
import 'privacy_cover_controller.dart';
import '../core/design/theme/design_tokens.dart';
import '../core/design/motion/credential_page_motion.dart';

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
  static bool effectiveCover({
    required bool nativeCovered,
    required bool failure,
    required bool preparingExplicitLock,
  }) => nativeCovered || failure || preparingExplicitLock;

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
    this.coverMarkReady,
  });
  final PrivacyCoverController privacy;

  /// Completes once the waiting mark can be painted. A frame without it would
  /// let the native cover fade to a blank page.
  final Future<void>? coverMarkReady;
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

class _AppPrivacyHostState extends State<AppPrivacyHost>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  int? _queuedGeneration;
  // Read after endOfFrame. The image can still be missing after a timeout,
  // or a PIN or failure page can replace it within the same cover generation.
  int? _waitingMarkCanvas;
  bool _wasPreparingLock = false;
  Object? _lockEntryIdentity;
  late final _lockEntry = AnimationController(
    vsync: this,
    duration: CredentialPageMotion.duration,
    value: 1,
  );
  late final Animation<double> _lockProgress = _lockEntry.drive(
    CurveTween(curve: CredentialPageMotion.curve),
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _lockEntry.stop();
      _lockEntry.value = 1;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _lockEntry.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.privacy,
    builder: (context, _) {
      _waitingMarkCanvas = null;
      final privacy = widget.privacy;
      final tuple = privacy.current;
      final failure =
          widget.lockFailure || widget.retrying || widget.retryFailed;
      final covered = AppPrivacyHost.effectiveCover(
        nativeCovered: privacy.covered,
        failure: failure,
        preparingExplicitLock: widget.preparingExplicitLock,
      );
      final active =
          WidgetsBinding.instance.lifecycleState == null ||
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
      final animate =
          active &&
          !privacy.covered &&
          !failure &&
          !VaultMotion.reduced(context);
      if (widget.preparingExplicitLock && !_wasPreparingLock) {
        _lockEntryIdentity = Object();
        _lockEntry.value = animate ? 0 : 1;
        if (animate) _lockEntry.forward();
      }
      if (!animate) {
        _lockEntry.stop();
        _lockEntry.value = 1;
      }
      _wasPreparingLock = widget.preparingExplicitLock;
      if (privacy.covered &&
          tuple != null &&
          _queuedGeneration != privacy.frameGeneration) {
        final generation = privacy.frameGeneration;
        _queuedGeneration = generation;
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          if (widget.coverMarkReady case final ready?) await ready;
          WidgetsBinding.instance.scheduleFrame();
          await WidgetsBinding.instance.endOfFrame;
          if (mounted &&
              identical(widget.privacy, privacy) &&
              privacy.current == tuple &&
              privacy.frameGeneration == generation) {
            await privacy.acknowledgeFrame(
              tuple,
              waitingMarkCanvas: _waitingMarkCanvas,
            );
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
                child: AppPrivacyScope(
                  privacy: privacy,
                  child: CredentialLockEntryScope(
                    identity: _lockEntryIdentity,
                    progress: _lockEntryIdentity == null ? null : _lockProgress,
                    child: widget.child,
                  ),
                ),
              ),
            ),
          ),
          if (!failure && widget.preparingExplicitLock)
            PendingUnlockScreen(
              key: widget.explicitLockFrameKey,
              onPresented: widget.onExplicitLockPresented,
              entryProgress: _lockProgress,
            )
          else if (covered)
            WalletEntryPublicScreen(
              state: failure
                  ? WalletEntryPublicState.lockFailure
                  : WalletEntryPublicState.waiting,
              retrying: widget.retrying,
              retryFailed: widget.retryFailed,
              onRetry: widget.onRetry,
              onWaitingMark: (canvas) => _waitingMarkCanvas = canvas,
            ),
        ],
      );
    },
  );
}
