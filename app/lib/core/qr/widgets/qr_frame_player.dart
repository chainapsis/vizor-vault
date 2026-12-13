import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../design/widgets/vault_text_link.dart';
import '../../design/widgets/vault_circular_button.dart';

import '../qr_frame.dart';
import '../../design/theme/app_theme.dart';
import '../../design/theme/theme.dart';
import '../../copy/screen_copy.dart';
import '../../design/theme/design_tokens.dart';
import '../../design/widgets/task_components.dart';
import '../../design/widgets/pressable.dart';
import '../../design/accessibility/vault_identified_semantics.dart';
import '../../design/accessibility/vault_semantic_ids.dart';
import '../../design/widgets/vault_icon.dart';
import '../../design/widgets/vault_icon_paths.g.dart' show vaultIconPath;
import '../../design/theme/tokens.dart';

class QrFramePlayer extends StatefulWidget {
  const QrFramePlayer({
    super.key,
    required this.frames,
    required this.isClosed,
    required this.label,
    this.maxSide = 360,
    this.preparing = false,
    this.showControls,
    this.compactControls = false,
    this.integratedPlayback = false,
    this.onCoarserDensity,
    this.quietZoneInPlate = false,
    this.platePadding = VaultQrPlate.quietZonePadding,
    this.semanticsIdentifierForPosition,
    this.frameOpacity = 1,
    this.accountPlayback = false,
    this.scanHelpOpen = false,
  });
  final List<QrFrame> frames;
  final bool Function() isClosed;
  final String label;
  final double maxSide;
  final double platePadding;
  final bool preparing;
  final double frameOpacity;
  final bool accountPlayback, scanHelpOpen;

  /// Counts the white plate padding toward the matrix quiet zone.
  final bool quietZoneInPlate;
  final String Function(int position)? semanticsIdentifierForPosition;

  /// Overrides the default multipart-only control policy for a caller whose
  /// authoritative frame count is owned outside this widget.
  final bool? showControls;
  final bool compactControls;
  final bool integratedPlayback;
  final VoidCallback? onCoarserDensity;
  @override
  State<QrFramePlayer> createState() => _QrFramePlayerState();
}

class _QrFramePlayerState extends State<QrFramePlayer> {
  int _index = 0;
  late int _frameCount;
  bool _playing = true;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _restartPlaybackTimer();
  }

  @override
  void didUpdateWidget(QrFramePlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.frames, widget.frames) ||
        _frameCount != widget.frames.length) {
      _index = 0;
      _restartPlaybackTimer();
    }
  }

  void _restartPlaybackTimer() {
    _timer?.cancel();
    _timer = null;
    _frameCount = widget.frames.length;
    if (_frameCount <= 1 || widget.isClosed()) return;
    _timer = Timer.periodic(const Duration(milliseconds: 500), (timer) {
      if (!mounted) return;
      if (widget.isClosed()) {
        timer.cancel();
        _timer = null;
        setState(() {});
      } else if (_playing && !widget.preparing) {
        setState(() => _index = (_index + 1) % _frameCount);
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _togglePlaying() => setState(() => _playing = !_playing);

  void _showNext() => setState(() {
    _playing = false;
    _index = (_index + 1) % _frameCount;
  });

  void _showPrevious() => setState(() {
    _playing = false;
    _index = (_index - 1) % _frameCount;
  });

  @override
  Widget build(BuildContext context) {
    final count = widget.frames.length;
    final showPlayback = widget.showControls ?? count > 1;
    return LayoutBuilder(
      builder: (context, constraints) {
        final controlExtent = widget.accountPlayback
            ? QrHelpPlayback.extentFor(context, constraints.maxWidth)
            : 48.0;
        final side = math.min(
          math.min(widget.maxSide, constraints.maxWidth),
          widget.accountPlayback && constraints.hasBoundedHeight
              ? math.max(0.0, constraints.maxHeight - controlExtent)
              : double.infinity,
        );
        if (widget.isClosed() || (count == 0 && !widget.preparing)) {
          return Center(
            heightFactor: 1,
            child: VaultQrPlate(
              size: side,
              padding: widget.platePadding,
              child: const SizedBox.expand(),
            ),
          );
        }
        final plate = Center(
          heightFactor: 1,
          child: Semantics(
            identifier: widget.semanticsIdentifierForPosition?.call(_index + 1),
            container: true,
            label: widget.preparing
                ? ScreenCopy.preparingQr
                : ScreenCopy.qrFrameSemantics(widget.label, _index + 1, count),
            image: !widget.preparing,
            child: ExcludeSemantics(
              child: VaultQrPlate(
                size: side,
                padding: widget.platePadding,
                child: widget.preparing
                    ? null
                    : Opacity(
                        opacity: widget.frameOpacity,
                        child: CustomPaint(
                          painter: QrMatrixPainter(
                            widget.frames[_index],
                            quietZoneOutside: widget.quietZoneInPlate
                                ? widget.platePadding
                                : 0,
                            background: context.qrPlate,
                          ),
                        ),
                      ),
              ),
            ),
          ),
        );
        if (widget.accountPlayback) {
          return QrHelpPlayback(
            plate: plate,
            index: _index,
            count: count,
            playing: _playing,
            helpOpen: widget.scanHelpOpen,
            onHelp: widget.preparing ? null : widget.onCoarserDensity,
            onPrevious: widget.preparing ? null : _showPrevious,
            onTogglePlaying: widget.preparing ? null : _togglePlaying,
            onNext: widget.preparing ? null : _showNext,
          );
        }
        if (showPlayback && widget.integratedPlayback) {
          return Center(
            child: ResponseQrPresentation(
              plate: plate,
              side: side,
              index: _index,
              count: count,
              playing: _playing,
              onTogglePlaying: widget.preparing ? null : _togglePlaying,
              onNext: widget.preparing ? null : _showNext,
              playbackLayoutCount: count,
              minimumControlTarget: VaultSizing.iconTarget,
            ),
          );
        }
        return QrPresentationLayout(
          maxSide: widget.compactControls ? constraints.maxWidth : side,
          plate: plate,
          controls: showPlayback || widget.compactControls
              ? QrPlaybackControls(
                  part: showPlayback
                      ? ScreenCopy.qrPart(_index + 1, count)
                      : null,
                  playing: _playing,
                  onTogglePlaying: widget.preparing ? null : _togglePlaying,
                  onNext: widget.preparing ? null : _showNext,
                  compact: widget.compactControls,
                  onCoarserDensity: widget.onCoarserDensity,
                )
              : null,
        );
      },
    );
  }
}

/// Shared help and playback chrome; callers retain frames, pacing and lifetime.
class QrHelpPlayback extends StatelessWidget {
  const QrHelpPlayback({
    super.key,
    required this.plate,
    required this.index,
    required this.count,
    required this.playing,
    required this.helpOpen,
    required this.onHelp,
    required this.onPrevious,
    required this.onTogglePlaying,
    required this.onNext,
  });
  final Widget plate;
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
                        index: index,
                        count: count,
                        playing: playing,
                        onPrevious: onPrevious,
                        onTogglePlaying: onTogglePlaying,
                        onNext: onNext,
                      )
                    : const SizedBox.shrink()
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
    required this.index,
    required this.count,
    required this.playing,
    required this.onPrevious,
    required this.onTogglePlaying,
    required this.onNext,
  });
  final int index, count;
  final bool playing;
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
      measure.dispose();
      Widget button(
        String id,
        Key key,
        String label,
        VaultGlyph icon,
        VoidCallback? action, {
        bool previous = false,
      }) => VaultIdentifiedSemantics(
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
            ],
          ),
        ),
      );
    },
  );
}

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
    this.timeLeft,
    this.compact = false,
    this.onCoarserDensity,
  });

  final String? part;
  final bool playing;
  final VoidCallback? onTogglePlaying;
  final VoidCallback? onNext;
  final Duration? timeLeft;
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
    }) => VaultIdentifiedSemantics(
      identifier: id,
      child: compact
          ? TextButton(
              key: key,
              style: style.copyWith(
                padding: const WidgetStatePropertyAll(EdgeInsets.zero),
              ),
              onPressed: onPressed,
              child: VaultCircularButton(
                child: Semantics(label: semanticsLabel, child: VaultIcon(icon)),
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
                  Flexible(child: Text(label, semanticsLabel: semanticsLabel)),
                ],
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
          if (part != null || timeLeft != null)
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
                if (timeLeft case final timeLeft?)
                  QrTimeLeftPill(remaining: timeLeft),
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

class QrTimeLeftPill extends StatelessWidget {
  const QrTimeLeftPill({super.key, required this.remaining});

  final Duration remaining;

  @override
  Widget build(BuildContext context) {
    final seconds = math.max(0, (remaining.inMilliseconds / 1000).ceil());
    final text = ScreenCopy.closesIn(seconds ~/ 60, seconds % 60);
    final colorScheme = Theme.of(context).colorScheme;
    return Semantics(
      key: const ValueKey('qr-time-left'),
      container: true,
      value: text,
      child: ExcludeSemantics(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: colorScheme.surface,
            borderRadius: BorderRadius.circular(VaultRadii.pill),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 32),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: VaultSpacing.sm),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  VaultIcon(
                    VaultGlyph.clock,
                    size: 16,
                    color: colorScheme.onSurface,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      text,
                      style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                        color: colorScheme.onSurface,
                        fontFeatures: const [FontFeature.tabularFigures()],
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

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
    this.timeLeft,
    this.playbackLayoutCount,
    this.minimumControlTarget = 44,
  });
  final Widget plate;
  final double side;
  final int index, count;
  final bool playing;
  final VoidCallback? onTogglePlaying, onNext;
  final Duration? timeLeft;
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
          if (timeLeft case final remaining?) ...[
            const SizedBox(height: 16),
            ResponseQrTimeLeft(remaining: remaining),
          ],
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
    }) => VaultIdentifiedSemantics(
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

class ResponseQrTimeLeft extends StatelessWidget {
  const ResponseQrTimeLeft({super.key, required this.remaining});
  final Duration remaining;
  @override
  Widget build(BuildContext context) {
    final seconds = math.max(0, (remaining.inMilliseconds / 1000).ceil());
    final label = ScreenCopy.closesIn(seconds ~/ 60, seconds % 60);
    final color = seconds <= 30 ? context.warningMark : context.secondaryText;
    return Semantics(
      key: const ValueKey('qr-time-left'),
      container: true,
      value: label,
      child: ExcludeSemantics(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            VaultIcon(VaultGlyph.clock, size: 14, color: color),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                  color: color,
                  fontSize: 16,
                  height: 22 / 16,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Square black modules, a four-module light quiet zone, and no interpolation.
class QrMatrixPainter extends CustomPainter {
  QrMatrixPainter(
    this.frame, {
    this.quietZoneOutside = 0,
    this.background = Colors.white,
  });
  final QrFrame frame;

  /// The plate colour under the modules and quiet zone.
  final Color background;

  /// White space already provided outside this painter, in logical pixels.
  final double quietZoneOutside;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = background);
    final side = math.min(size.width, size.height);
    // Account plates include their quiet zone. Small matrices still reserve
    // four complete modules per side instead of stretching into that margin.
    var step = side / (frame.size + 8);
    var inset = 4 * step;
    if (quietZoneOutside > 0) {
      inset = math
          .max(
            0.0,
            (4 * side - frame.size * quietZoneOutside) / (frame.size + 8),
          )
          .ceilToDouble();
      step = (side - 2 * inset) / frame.size;
    }
    final paint = Paint()
      ..color = Colors.black
      ..isAntiAlias = false;
    for (var y = 0; y < frame.size; y++) {
      var x = 0;
      while (x < frame.size) {
        if (!frame.isDark(x, y)) {
          x++;
          continue;
        }
        final start = x;
        do {
          x++;
        } while (x < frame.size && frame.isDark(x, y));
        // Adjacent modules share one horizontal run. Keep no derived matrix or
        // display-list cache beyond the frame's existing mutable owner.
        final left = quietZoneOutside > 0
            ? inset + start * step
            : (start + 4) * step;
        final top = quietZoneOutside > 0 ? inset + y * step : (y + 4) * step;
        // Retain the original last module's right edge, including its rounding.
        final right =
            (quietZoneOutside > 0 ? inset + (x - 1) * step : (x + 3) * step) +
            step;
        canvas.drawRect(Rect.fromLTRB(left, top, right, top + step), paint);
      }
    }
  }

  @override
  bool shouldRepaint(QrMatrixPainter oldDelegate) =>
      oldDelegate.frame != frame ||
      oldDelegate.quietZoneOutside != quietZoneOutside ||
      oldDelegate.background != background;
}

/// Reserves actual playback-control height before fitting the square QR plate.
/// Encoding, fragments and display admission are unchanged by this layout.
class QrPresentationLayout extends StatelessWidget {
  const QrPresentationLayout({
    super.key,
    required this.plate,
    required this.maxSide,
    this.controls,
  });

  final Widget plate;
  final Widget? controls;
  final double maxSide;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (bounds.hasBoundedHeight) Flexible(child: plate) else plate,
        if (controls case final controls?) ...[
          const SizedBox(height: VaultSpacing.sm),
          Center(
            child: SizedBox(
              width: math.min(maxSide, bounds.maxWidth),
              child: controls,
            ),
          ),
        ],
      ],
    ),
  );
}
