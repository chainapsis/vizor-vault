part of 'qr_frame_player.dart';

/// Shared help and playback chrome; callers retain frames, pacing and ownership.
class QrHelpPlayback extends StatelessWidget {
  const QrHelpPlayback({
    super.key,
    required this.plate,
    required this.index,
    required this.count,
    required this.playing,
    required this.helpOpen,
    required this.onHelp,
    this.onExpand,
    required this.onPrevious,
    required this.onTogglePlaying,
    required this.onNext,
  });
  final Widget plate;
  final VoidCallback? onExpand;
  final int index, count;
  final bool playing, helpOpen;
  final VoidCallback? onHelp, onPrevious, onTogglePlaying, onNext;

  // Equal leading centers line boxes, but these labels' visible SF/Roboto ink
  // still differs from the box center. Measured at 16pt; scale with the text.
  static double _labelOffset(BuildContext context, {bool part = false}) {
    final apple = switch (Theme.of(context).platform) {
      TargetPlatform.iOS || TargetPlatform.macOS => true,
      _ => false,
    };
    final emScale = MediaQuery.textScalerOf(context).scale(16) / 16;
    return emScale * (part ? (apple ? 0 : 7 / 6) : (apple ? -4 / 3 : -2 / 3));
  }

  static TextStyle _helpStyle(BuildContext context) =>
      context.type.callout.copyWith(
        leadingDistribution: TextLeadingDistribution.even,
        fontWeight: MediaQuery.boldTextOf(context)
            ? FontWeight.bold
            : FontWeight.w500,
      );

  /// Reserve the same readable row and plate separation at every density.
  static double extentFor(BuildContext context, double width) {
    final text = TextPainter(
      text: TextSpan(
        text: ScreenCopy.scanNotWorking,
        style: _helpStyle(context),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout(maxWidth: math.max(1, width - 16));
    final height = 8.0 + math.max(48.0, text.height + 8);
    text.dispose();
    return height;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        plate,
        const SizedBox(height: 8),
        SizedBox(
          key: const ValueKey('account-qr-controls-slot'),
          width: double.infinity,
          height: extentFor(context, bounds.maxWidth) - 8,
          child: helpOpen
              ? count > 1
                    ? _HelpPlaybackControls(
                        onExpand: onExpand,
                        index: index,
                        count: count,
                        playing: playing,
                        onPrevious: onPrevious,
                        onTogglePlaying: onTogglePlaying,
                        onNext: onNext,
                      )
                    : Center(
                        child: TextButton(
                          onPressed: onExpand,
                          child: const Text(ScreenCopy.showFullscreen),
                        ),
                      )
              : Center(
                  child: Pressable(
                    scale: 1,
                    onPressed: onHelp,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: Center(
                        widthFactor: 1,
                        heightFactor: 1,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          child: Transform.translate(
                            offset: Offset(0, _labelOffset(context)),
                            child: Text(
                              ScreenCopy.scanNotWorking,
                              style: _helpStyle(context)
                                  .copyWith(color: context.colors.ink),
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
        ),
      ],
    ),
  );
}

class _HelpPlaybackControls extends StatelessWidget {
  const _HelpPlaybackControls({
    required this.onExpand,

    required this.index,
    required this.count,
    required this.playing,
    required this.onPrevious,
    required this.onTogglePlaying,
    required this.onNext,
  });
  final int index, count;
  final bool playing;
  final VoidCallback? onExpand;
  final VoidCallback? onPrevious, onTogglePlaying, onNext;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final part = ScreenCopy.qrPart(index + 1, count);
      final style = Theme.of(context).textTheme.bodySmall!.copyWith(
        leadingDistribution: TextLeadingDistribution.even,
        fontFeatures: const [FontFeature.tabularFigures()],
        fontWeight: MediaQuery.boldTextOf(context)
            ? FontWeight.bold
            : Theme.of(context).textTheme.bodySmall!.fontWeight,
      );
      final measure = TextPainter(
        text: TextSpan(text: ScreenCopy.qrPart(count, count), style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      final partWidth = measure.width;
      // Balance the drawing's inset within Previous's 48pt target at the
      // group's far end, rather than centering the invisible button padding.
      final previousInset =
          (48 - 22) / 2 +
          (24 - vaultIconPath(VaultGlyph.skipNext).getBounds().right) * 22 / 24;
      final trailingInkInset = style.fontFamily == 'CupertinoSystemText'
          ? MediaQuery.textScalerOf(context).scale(16) / 24
          : 0.0;
      final showPart =
          partWidth + 12 + 3 * 48 + previousInset <= bounds.maxWidth &&
          measure.height <= 48;
      final showExpand =
          bounds.maxWidth >= 4 * 48 &&
          (!showPart ||
              partWidth + 12 + 4 * 48 + previousInset <= bounds.maxWidth);
      measure.dispose();
      Widget button(
        String id,
        Key key,
        String label,
        VaultGlyph icon,
        VoidCallback? action, {
        bool previous = false,
      }) => MergeSemantics(
        child: VaultIdentifiedSemantics(
          identifier: id,
          child: TextButton(
            key: key,
            style: TextButton.styleFrom(
              fixedSize: const Size.square(48),
              minimumSize: const Size.square(48),
              padding: EdgeInsets.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: action,
            child: VaultCircularButton(
              child: Semantics(
                label: label,
                child: Transform.flip(
                  flipX: previous,
                  child: VaultIcon(icon, size: 22),
                ),
              ),
            ),
          ),
        ),
      );
      return Center(
        child: Padding(
          padding: EdgeInsets.only(
            right: showPart ? previousInset - trailingInkInset : 0,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              button(
                VaultSemanticIds.qrPreviousFrame,
                const ValueKey('qr-frame-previous'),
                'Previous frame',
                VaultGlyph.skipNext,
                onPrevious,
                previous: true,
              ),
              button(
                playing ? VaultSemanticIds.qrPause : VaultSemanticIds.qrPlay,
                const ValueKey('qr-frame-play-pause'),
                playing ? ScreenCopy.pauseQr : ScreenCopy.playQr,
                playing ? VaultGlyph.pause : VaultGlyph.play,
                onTogglePlaying,
              ),
              button(
                VaultSemanticIds.qrNextFrame,
                const ValueKey('qr-frame-next'),
                ScreenCopy.nextFrame,
                VaultGlyph.skipNext,
                onNext,
              ),
              if (showPart) ...[
                const SizedBox(width: 12),
                SizedBox(
                  width: partWidth,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: Transform.translate(
                      offset: Offset(
                        0,
                        QrHelpPlayback._labelOffset(context, part: true),
                      ),
                      child: Text(part, style: style),
                    ),
                  ),
                ),
              ],
              if (showExpand)
                IconButton(
                  key: const ValueKey('qr-expand'),
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 48,
                    height: 48,
                  ),
                  tooltip: ScreenCopy.enlargeQr,
                  onPressed: onExpand,
                  icon: VaultCircularButton(child: _ExpandMark()),
                ),
            ],
          ),
        ),
      );
    },
  );
}
