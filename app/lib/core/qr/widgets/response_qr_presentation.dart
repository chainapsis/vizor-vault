part of 'qr_frame_player.dart';

/// Response-only chrome; source ownership and frame scheduling stay in the player.
class ResponseQrPresentation extends StatelessWidget {
  const ResponseQrPresentation({
    super.key,
    required this.plate,
    required this.side,
    required this.index,
    required this.count,
    required this.playing,
    required this.onTogglePlaying,
    required this.onNext,
    this.playbackLayoutCount,
    this.minimumControlTarget = 44,
  });
  final Widget plate;
  final double side;
  final int index, count;
  final bool playing;
  final VoidCallback? onTogglePlaying, onNext;
  final int? playbackLayoutCount;
  final double minimumControlTarget;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final hasControls = count > 1;
      final reserveControls = playbackLayoutCount != null;
      final decoration = BoxDecoration(
        color: context.qrPlate,
        borderRadius: BorderRadius.circular(VaultRadii.cameraQr),
      );
      final card = Container(
        key: const ValueKey('response-qr-card'),
        width: side,
        decoration: hasControls || !reserveControls ? decoration : null,
        child: hasControls || reserveControls
            ? Stack(
                children: [
                  PositionedDirectional(
                    top: 0,
                    start: 0,
                    end: 0,
                    height: side,
                    child: hasControls
                        ? plate
                        : DecoratedBox(decoration: decoration, child: plate),
                  ),
                  Padding(
                    padding: EdgeInsets.only(
                      top: side - ResponseQrControls.overlap,
                    ),
                    child: Visibility(
                      visible: hasControls,
                      maintainState: true,
                      maintainAnimation: true,
                      maintainSize: true,
                      child: ResponseQrControls(
                        index: index,
                        count: count,
                        playing: playing,
                        layoutCount: playbackLayoutCount,
                        minimumTarget: minimumControlTarget,
                        onTogglePlaying: onTogglePlaying,
                        onNext: onNext,
                      ),
                    ),
                  ),
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (bounds.hasBoundedHeight)
                    Flexible(child: plate)
                  else
                    plate,
                ],
              ),
      );
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (bounds.hasBoundedHeight) Flexible(child: card) else card,
        ],
      );
    },
  );
}

class ResponseQrControls extends StatelessWidget {
  const ResponseQrControls({
    super.key,
    required this.index,
    required this.count,
    required this.playing,
    required this.onTogglePlaying,
    required this.onNext,
    this.layoutCount,
    this.minimumTarget = 44,
  });
  final int index, count;
  final int? layoutCount;
  final double minimumTarget;
  final bool playing;
  final VoidCallback? onTogglePlaying, onNext;
  static const overlap = 22.0;

  @override
  Widget build(BuildContext context) {
    final foreground = VaultColors.light.ink;
    final textStyle = Theme.of(context).textTheme.bodyLarge!.copyWith(
      fontSize: 16,
      height: 22 / 16,
      fontWeight: FontWeight.w500,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final linkStyle = context.type.textLink.copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final buttonStyle =
        TextButton.styleFrom(
          foregroundColor: foreground,
          disabledForegroundColor: foreground.withValues(alpha: .38),
          minimumSize: Size.square(minimumTarget),
          padding: EdgeInsets.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          textStyle: linkStyle,
          shape: const StadiumBorder(),
        ).copyWith(
          side: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.focused) &&
                    FocusManager.instance.highlightMode ==
                        FocusHighlightMode.traditional
                ? BorderSide(
                    color: foreground,
                    width: 2,
                    strokeAlign: BorderSide.strokeAlignOutside,
                  )
                : null,
          ),
        );
    Widget button({
      required String id,
      required Key key,
      required String label,
      required String semanticsLabel,
      required VaultGlyph glyph,
      required VoidCallback? onPressed,
    }) => MergeSemantics(
      child: VaultIdentifiedSemantics(
        identifier: id,
        child: VaultTextLink(
          key: key,
          style: buttonStyle,
          onPressed: onPressed,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              VaultIcon(
                glyph,
                size: 16,
                color: onPressed == null
                    ? foreground.withValues(alpha: .38)
                    : foreground,
              ),
              const SizedBox(width: 6),
              Flexible(child: Text(label, semanticsLabel: semanticsLabel)),
            ],
          ),
        ),
      ),
    );
    final part = ScreenCopy.qrPart(index + 1, count);
    final label = playing ? ScreenCopy.pause : ScreenCopy.play;
    Size textSize(String value, {TextStyle? style}) {
      final painter = TextPainter(
        text: TextSpan(text: value, style: style ?? linkStyle),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      final size = painter.size;
      painter.dispose();
      return size;
    }

    return LayoutBuilder(
      builder: (context, bounds) {
        final labelSize = textSize(label);
        final nextSize = textSize(ScreenCopy.next);
        final partSize = textSize(
          layoutCount == null
              ? part
              : ScreenCopy.qrPart(layoutCount!, layoutCount!),
          style: textStyle,
        );
        final visibleActionHeight = math
            .max(
              16.0,
              math.max(labelSize.height, playing ? 0 : nextSize.height),
            )
            .toDouble();
        final actionTargetHeight = math
            .max(minimumTarget, visibleActionHeight)
            .toDouble();
        final actionInset = (actionTargetHeight - visibleActionHeight) / 2;
        final bottomPadding = math.max(0.0, 16 - actionInset);
        final actions = Wrap(
          alignment: WrapAlignment.end,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 18,
          runSpacing: 4,
          children: [
            button(
              id: playing ? VaultSemanticIds.qrPause : VaultSemanticIds.qrPlay,
              key: const ValueKey('qr-frame-play-pause'),
              label: label,
              semanticsLabel: playing ? ScreenCopy.pauseQr : ScreenCopy.playQr,
              glyph: playing ? VaultGlyph.pause : VaultGlyph.play,
              onPressed: onTogglePlaying,
            ),
            if (!playing)
              button(
                id: VaultSemanticIds.qrNextFrame,
                key: const ValueKey('qr-frame-next'),
                label: ScreenCopy.next,
                semanticsLabel: ScreenCopy.nextFrame,
                glyph: VaultGlyph.skipNext,
                onPressed: onNext,
              ),
          ],
        );
        final counter = Text(
          part,
          style: textStyle.copyWith(color: foreground),
        );
        double buttonWidth(Size size) =>
            math.max(minimumTarget, 22 + size.width.ceilToDouble());
        final widestButton = math.max(
          buttonWidth(labelSize),
          playing ? 0 : buttonWidth(nextSize),
        );
        final horizontalPadding = math.min(
          20.0,
          math.max(0.0, (bounds.maxWidth - widestButton) / 2),
        );
        final nextWidth = 18 + buttonWidth(nextSize);
        final actionWidth = layoutCount != null
            ? math.max(
                buttonWidth(textSize(ScreenCopy.pause)),
                buttonWidth(textSize(ScreenCopy.play)) + nextWidth,
              )
            : buttonWidth(labelSize) + (playing ? 0 : nextWidth);
        final wraps =
            partSize.width + 12 + actionWidth >
            bounds.maxWidth - 2 * horizontalPadding;
        if (wraps) {
          return Padding(
            padding: const EdgeInsets.only(top: overlap),
            child: Padding(
              key: const ValueKey('qr-frame-controls'),
              padding: EdgeInsets.fromLTRB(
                horizontalPadding,
                0,
                horizontalPadding,
                bottomPadding,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  counter,
                  const SizedBox(height: 4),
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: actions,
                  ),
                ],
              ),
            ),
          );
        }
        final visibleHeight = math.max(partSize.height, visibleActionHeight);
        return SizedBox(
          height: overlap + visibleHeight + 16,
          child: Stack(
            children: [
              PositionedDirectional(
                top: overlap,
                start: 0,
                end: 0,
                bottom: 0,
                child: Padding(
                  key: const ValueKey('qr-frame-controls'),
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Align(
                    alignment: AlignmentDirectional.topStart,
                    child: counter,
                  ),
                ),
              ),
              PositionedDirectional(
                top: overlap - actionInset,
                end: 20,
                height: actionTargetHeight,
                child: actions,
              ),
            ],
          ),
        );
      },
    );
  }
}
