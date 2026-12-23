import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/result_badge.dart';
import '../../../core/design/widgets/result_scaffold.dart';
import '../../../core/design/widgets/vault_result.dart';
import '../../../core/design/widgets/vault_window_layout.dart';

/// Presentation only. Neither state confirms native Lock or wallet access.
enum WalletEntryPublicState { waiting, lockFailure }

/// Opaque public entry chrome, with no credential or native-operation owner.
/// Native operation admission and the one global privacy handshake belong to
/// the eventual caller; this widget issues no operation or acknowledgement.
class WalletEntryPublicScreen extends StatelessWidget {
  const WalletEntryPublicScreen({
    super.key,
    required this.state,
    this.retrying = false,
    this.retryFailed = false,
    this.onRetry,
    this.onWaitingMark,
  });

  static const _mark = AssetImage('assets/marks/vault-lock.webp');

  /// Decodes the waiting mark for its first paint. An image that cannot load
  /// must not hold the cover, so a failure or a long wait completes as well.
  static Future<void> prepareMark() {
    final ready = Completer<void>();
    final stream = _mark.resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    void finish() {
      if (!ready.isCompleted) ready.complete();
      stream.removeListener(listener);
    }

    listener = ImageStreamListener((image, _) {
      image.dispose();
      finish();
    }, onError: (_, _) => finish());
    stream.addListener(listener);
    return ready.future.timeout(const Duration(seconds: 1), onTimeout: () {});
  }

  final WalletEntryPublicState state;
  final bool retrying;
  final bool retryFailed;
  final VoidCallback? onRetry;
  final ValueChanged<int?>? onWaitingMark;

  @override
  Widget build(BuildContext context) {
    final waiting = state == WalletEntryPublicState.waiting;
    final colors = context.colors;
    return PopScope<void>(
      canPop: false,
      child: BlockSemantics(
        child: FocusScope(
          autofocus: true,
          descendantsAreFocusable: !waiting && !retrying && !retryFailed,
          includeSemantics: false,
          onKeyEvent: (_, _) => !waiting && !retrying && !retryFailed
              ? KeyEventResult.ignored
              : KeyEventResult.handled,
          child: Listener(
            behavior: HitTestBehavior.opaque,
            child: Semantics(
              container: true,
              identifier: waiting
                  ? VaultSemanticIds.screenWalletEntryWaiting
                  : VaultSemanticIds.screenWalletLockFailure,
              child: !waiting
                  ? _failure(context)
                  : Scaffold(
                      backgroundColor: colors.canvas,
                      resizeToAvoidBottomInset: false,
                      body: waitingArtwork(context, onFrame: onWaitingMark),
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _failure(BuildContext context) {
    final result = retryFailed
        ? const ResultScaffold(
            handlesSystemBack: false,
            hero: ResultBadge(tone: ResultTone.warn),
            title: ScreenCopy.reopenApp,
            detail: ScreenCopy.closeCheckStillFailed,
            actions: [],
          )
        : VaultResult(
            variant: VaultResultVariant.retry,
            handlesSystemBack: false,
            title: retrying
                ? ScreenCopy.checkingAgain
                : ScreenCopy.closeCheckFailed,
            detail: retrying
                ? ScreenCopy.waitBeforeContinuing
                : ScreenCopy.retryCloseCheck,
            primaryAction: VaultResultAction(
              label: retrying
                  ? ScreenCopy.checkingAgainAction
                  : ScreenCopy.tryAgain,
              identifier: VaultSemanticIds.walletFailureRetry,
              onPressed: retrying ? null : onRetry,
            ),
          );
    if (MediaQuery.displayFeaturesOf(context).isEmpty) return result;
    // The opaque listener and focus barrier still span the whole window.
    return VaultTaskFrame(
      backgroundColor: context.colors.canvas,
      minimum: retryFailed
          ? VaultTaskMinimum.withoutDock(context, 22)
          : VaultTaskMinimum.withContent(context, 22),
      child: result,
    );
  }

  static Widget waitingArtwork(
    BuildContext context, {
    ValueChanged<int?>? onFrame,
  }) {
    const tileSize = 88.0;
    final canvas = MediaQuery.displayFeaturesOf(context).isEmpty
        ? context.colors.canvas.toARGB32()
        : null;
    // Keep the opaque scaffold window-wide. A retiring keyboard must not
    // change which pane holds the tile while the cover is visible.
    return MediaQuery(
      data: MediaQuery.of(context).copyWith(viewInsets: EdgeInsets.zero),
      child: VaultTaskFrame(
        minimum: const Size.square(tileSize),
        backgroundColor: context.colors.canvas,
        child: Center(
          child: ExcludeSemantics(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: Image(
                image: _mark,
                frameBuilder: onFrame == null
                    ? null
                    : (_, child, frame, _) {
                        onFrame(frame == null ? null : canvas);
                        return child;
                      },
                width: tileSize,
                height: tileSize,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
