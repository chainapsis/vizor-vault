part of 'qr_frame_player.dart';

/// A rounded row of controls beneath a QR plate.
///
/// It sits below the plate and never overlays it. At large text the buttons
/// wrap under the part text instead of shrinking the plate.
class QrPlaybackControls extends StatelessWidget {
  const QrPlaybackControls({
    super.key,
    required this.part,
    required this.playing,
    required this.onTogglePlaying,
    required this.onNext,
    this.compact = false,
    this.onCoarserDensity,
  });

  final String? part;
  final bool playing;
  final VoidCallback? onTogglePlaying;
  final VoidCallback? onNext;
  final bool compact;
  final VoidCallback? onCoarserDensity;

  @override
  Widget build(BuildContext context) {
    final focusRing = Theme.of(context).colorScheme.onSurface;
    // Retain TextButton.icon's implicit 14-point gap normalization.
    final iconGapScale =
        (MediaQuery.textScalerOf(context).scale(14) / 14).clamp(1.0, 2.0) - 1;
    final iconLabelGap = 8.0 - 4.0 * iconGapScale;
    final style =
        TextButton.styleFrom(
          minimumSize: const Size.square(VaultSizing.iconTarget),
          padding: const EdgeInsets.symmetric(horizontal: VaultSpacing.xs),
          shape: const StadiumBorder(),
        ).copyWith(
          side: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.focused) &&
                    FocusManager.instance.highlightMode ==
                        FocusHighlightMode.traditional
                ? BorderSide(
                    color: focusRing,
                    width: 2,
                    strokeAlign: BorderSide.strokeAlignOutside,
                  )
                : null,
          ),
        );
    Widget playbackButton({
      required String id,
      required Key key,
      required VaultGlyph icon,
      required String label,
      required String semanticsLabel,
      required VoidCallback? onPressed,
    }) => MergeSemantics(
      child: VaultIdentifiedSemantics(
        identifier: id,
        child: compact
            ? TextButton(
                key: key,
                style: style.copyWith(
                  padding: const WidgetStatePropertyAll(EdgeInsets.zero),
                ),
                onPressed: onPressed,
                child: VaultCircularButton(
                  child: Semantics(
                    label: semanticsLabel,
                    child: VaultIcon(icon),
                  ),
                ),
              )
            : VaultTextLink(
                key: key,
                style: style,
                onPressed: onPressed,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    VaultIcon(icon),
                    SizedBox(width: iconLabelGap),
                    Flexible(
                      child: Text(label, semanticsLabel: semanticsLabel),
                    ),
                  ],
                ),
              ),
      ),
    );
    final playback = [
      playbackButton(
        id: playing ? VaultSemanticIds.qrPause : VaultSemanticIds.qrPlay,
        key: const ValueKey('qr-frame-play-pause'),
        icon: playing ? VaultGlyph.pause : VaultGlyph.play,
        label: playing ? ScreenCopy.pause : ScreenCopy.play,
        semanticsLabel: playing ? ScreenCopy.pauseQr : ScreenCopy.playQr,
        onPressed: onTogglePlaying,
      ),
      playbackButton(
        id: VaultSemanticIds.qrNextFrame,
        key: const ValueKey('qr-frame-next'),
        icon: VaultGlyph.skipNext,
        label: ScreenCopy.next,
        semanticsLabel: ScreenCopy.nextFrame,
        onPressed: onNext,
      ),
    ];
    return Container(
      key: const ValueKey('qr-frame-controls'),
      decoration: BoxDecoration(
        color: context.groupedSurface,
        borderRadius: BorderRadius.circular(VaultRadii.pill),
      ),
      padding: compact
          ? const EdgeInsets.symmetric(vertical: VaultSpacing.xxs)
          : const EdgeInsetsDirectional.fromSTEB(
              VaultSpacing.sm,
              VaultSpacing.xxs,
              VaultSpacing.xxs,
              VaultSpacing.xxs,
            ),
      child: Wrap(
        alignment: compact ? WrapAlignment.center : WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        runSpacing: VaultSpacing.xxs,
        children: [
          if (part != null)
            Wrap(
              spacing: VaultSpacing.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (part case final part?)
                  Text(
                    part,
                    style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                      color: context.secondaryText,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
              ],
            ),
          if (part != null)
            Wrap(
              spacing: VaultSpacing.xxs,
              runSpacing: VaultSpacing.xxs,
              children: playback,
            ),
          if (onCoarserDensity case final changeDensity?)
            Pressable(
              scale: 1,
              onPressed: changeDensity,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: VaultSpacing.xs,
                  ),
                  child: Center(
                    widthFactor: 1,
                    heightFactor: 1,
                    child: Text(
                      ScreenCopy.scanNotWorking,
                      style: Theme.of(context).textButtonTheme.style?.textStyle
                          ?.resolve({})
                          ?.copyWith(color: context.colors.ink),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
