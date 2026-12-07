import 'package:material_ui/material_ui.dart';

import '../../../app/app_controller.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/native/privacy_event_client.dart';
import '../../../core/native/secret_route_client.dart';
import '../screens/wallet_entry_public_screen.dart';
import '../state/credential_route_controller.dart';
import 'credential_route_form.dart';

/// One arbiter above every Navigator, including dialogs and native child flows.
class CredentialRoutePresenter extends StatefulWidget {
  const CredentialRoutePresenter({
    super.key,
    required this.credentials,
    required this.app,
    required this.child,
  });
  final CredentialRouteController credentials;
  final AppController app;
  final Widget child;

  @override
  State<CredentialRoutePresenter> createState() =>
      _CredentialRoutePresenterState();
}

class _CredentialRoutePresenterState extends State<CredentialRoutePresenter> {
  SecretRouteEvent? _queuedSecret;
  WalletEntryPresentation? _queuedPublic;
  WalletEntryPresentation? _queuedFinal;
  WalletEntryPresentation? _queuedSettings;

  void _afterFrame(VoidCallback acknowledge) {
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      WidgetsBinding.instance.scheduleFrame();
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) acknowledge();
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.credentials, widget.app]),
    builder: (context, _) {
      final credentials = widget.credentials;
      final app = widget.app;
      final phase = credentials.phase;
      final privateForm = credentials.paintsCredential;
      final settingsSuccessor =
          phase == CredentialRoutePhase.absent &&
          app.canRetireCredentialWaiting;
      final publicSurface = settingsSuccessor
          ? null
          : phase != CredentialRoutePhase.absent &&
                app.pendingPublicWalletEntryFrame != null
          ? app.pendingPublicWalletEntryFrame!.surface
          : app.publicWalletEntrySurface;
      final showPublic = !privateForm && publicSurface != null;
      final hiddenBarrier = credentials.hasOpaquePresentation && !showPublic;
      final obscured = privateForm || hiddenBarrier || showPublic;

      final secretEvent = credentials.pendingFrame;
      if (secretEvent != null && !identical(_queuedSecret, secretEvent)) {
        _queuedSecret = secretEvent;
        _afterFrame(() {
          if (identical(_queuedSecret, secretEvent)) _queuedSecret = null;
          if (identical(widget.credentials, credentials)) {
            credentials.acknowledgeFrame(secretEvent);
          }
        });
      }
      final publicFrame = app.pendingPublicWalletEntryFrame;
      if (showPublic &&
          publicFrame != null &&
          !identical(_queuedPublic, publicFrame)) {
        _queuedPublic = publicFrame;
        _afterFrame(() {
          if (identical(_queuedPublic, publicFrame)) _queuedPublic = null;
          if (identical(widget.app, app) &&
              !widget.credentials.paintsCredential) {
            app.acknowledgePublicWalletEntryFrame(publicFrame);
          }
        });
      }
      final finalFrame = app.pendingWalletEntryPresentation;
      final finalSurface = app.walletEntryPresentationSurface;
      if (!obscured &&
          finalFrame != null &&
          finalSurface != null &&
          !identical(_queuedFinal, finalFrame)) {
        _queuedFinal = finalFrame;
        _afterFrame(() {
          if (identical(_queuedFinal, finalFrame)) _queuedFinal = null;
          if (identical(widget.app, app) &&
              !widget.credentials.hasOpaquePresentation &&
              widget.app.publicWalletEntrySurface == null) {
            app.acknowledgeWalletEntryFrame(finalFrame, finalSurface);
          }
        });
      }
      if (settingsSuccessor &&
          publicFrame != null &&
          !identical(_queuedSettings, publicFrame)) {
        _queuedSettings = publicFrame;
        _afterFrame(() {
          if (identical(_queuedSettings, publicFrame)) _queuedSettings = null;
          if (identical(widget.app, app) &&
              widget.credentials.phase == CredentialRoutePhase.absent) {
            app.acknowledgeCredentialSuccessor(publicFrame);
          }
        });
      }
      return Stack(
        fit: StackFit.expand,
        children: [
          ExcludeSemantics(
            excluding: obscured,
            child: IgnorePointer(
              ignoring: obscured,
              child: ExcludeFocus(excluding: obscured, child: widget.child),
            ),
          ),
          if (privateForm && credentials.frame != null)
            BlockSemantics(
              child: CredentialRouteForm(
                key: ValueKey(credentials.frame!.ticket),
                controller: credentials,
                frame: credentials.frame!,
              ),
            ),
          if (showPublic)
            WalletEntryPublicScreen(
              state: publicSurface == WalletEntrySurface.waiting
                  ? WalletEntryPublicState.waiting
                  : WalletEntryPublicState.lockFailure,
            ),
          if (hiddenBarrier && !privateForm)
            PopScope<void>(
              canPop: false,
              child: BlockSemantics(
                child: FocusScope(
                  autofocus: true,
                  descendantsAreFocusable: false,
                  includeSemantics: false,
                  onKeyEvent: (_, _) => KeyEventResult.handled,
                  child: AbsorbPointer(
                    child: ColoredBox(color: context.colors.canvas),
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );
}
